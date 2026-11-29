import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { encodeMessage, ValidationError, type CipherSpec } from "../_shared/ciphers.ts";
import { answerDigest, sealSolution, toBytea } from "../_shared/answer.ts";

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const TIME_PATTERN = /^([01]\d|2[0-3]):[0-5]\d(:[0-5]\d)?$/;
const MAX_TITLE_LENGTH = 160;
const MAX_DAYS = 11;
const MAX_POINTS = 1000;

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json" },
  });
}

function bearerToken(request: Request): string | null {
  const header = request.headers.get("Authorization") ?? "";
  return header.startsWith("Bearer ") ? header.slice(7) : null;
}

function normalizeTime(value: unknown): string | null {
  const text = String(value ?? "").trim();
  if (!TIME_PATTERN.test(text)) return null;
  return text.length === 5 ? `${text}:00` : text;
}

function integerIn(value: unknown, min: number, max: number): number | null {
  const number = Number(value);
  return Number.isInteger(number) && number >= min && number <= max ? number : null;
}

function mapRpcError(message: string): { status: number; error: string } {
  if (message.includes("CAMPAGNE_TERMINEE")) return { status: 409, error: "La campagne est terminée" };
  if (message.includes("CAMPAGNE_INCONNUE")) return { status: 404, error: "Campagne introuvable" };
  if (message.includes("DAY_OUT_OF_CAMPAIGN")) return { status: 422, error: "Jour hors de la campagne" };
  if (message.includes("QUOTA_ACTIVITIES_PER_DAY")) {
    return { status: 409, error: "Maximum d'activités par jour atteint" };
  }
  return { status: 500, error: "Création impossible" };
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method !== "POST") {
    return json({ error: "Méthode non autorisée" }, 405);
  }

  const token = bearerToken(request);
  if (!token) {
    return json({ error: "Authentification requise" }, 401);
  }

  const answerSecret = Deno.env.get("ANSWER_HMAC_SECRET");
  const solutionKey = Deno.env.get("SOLUTION_KEY");
  if (!answerSecret || !solutionKey) {
    return json({ error: "Configuration serveur incomplète" }, 500);
  }

  const admin = createClient(
    Deno.env.get("SUPABASE_URL")!,
    Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    { auth: { autoRefreshToken: false, persistSession: false } },
  );

  const { data: userData, error: userError } = await admin.auth.getUser(token);
  if (userError || !userData.user) {
    return json({ error: "Authentification invalide" }, 401);
  }
  const userId = userData.user.id;

  const { data: profile } = await admin
    .from("profiles")
    .select("role, active, animator_of")
    .eq("id", userId)
    .maybeSingle();
  const isStaff = profile?.active && (profile.role === "chef" || profile.role === "super_admin" || profile.role === "animateur");
  if (!isStaff) {
    return json({ error: "Réservé aux chefs, animateurs et super admin" }, 403);
  }

  let body: Record<string, unknown>;
  try {
    body = await request.json();
  } catch {
    return json({ error: "Corps de requête invalide" }, 400);
  }

  const campaignId = String(body.campaign_id ?? "");
  if (!UUID_PATTERN.test(campaignId)) {
    return json({ error: "Campagne invalide" }, 422);
  }

  const title = String(body.title ?? "").trim();
  if (!title || title.length > MAX_TITLE_LENGTH) {
    return json({ error: "Titre invalide" }, 422);
  }

  const day = integerIn(body.day, 1, MAX_DAYS);
  if (day === null) {
    return json({ error: "Jour invalide" }, 422);
  }

  const slotStart = normalizeTime(body.slot_start);
  const slotEnd = normalizeTime(body.slot_end);
  if (!slotStart || !slotEnd || slotStart >= slotEnd) {
    return json({ error: "Créneau invalide" }, 422);
  }

  const points = integerIn(body.points, 1, MAX_POINTS);
  if (points === null) {
    return json({ error: "Points invalides" }, 422);
  }

  const plain = String(body.plain_text ?? "");
  const rawCipher = (body.cipher ?? {}) as Record<string, unknown>;
  const spec: CipherSpec = {
    kind: String(rawCipher.kind ?? ""),
    shift: rawCipher.shift == null ? null : Number(rawCipher.shift),
    key: rawCipher.key == null ? null : String(rawCipher.key),
    naval: rawCipher.naval === true,
  };

  const { data: campaign } = await admin
    .from("campaigns")
    .select("owner_id, state, days")
    .eq("id", campaignId)
    .maybeSingle();
  const isOwner = profile.role === "super_admin" || campaign?.owner_id === userId
    || (profile.role === "animateur" && campaign?.owner_id === profile.animator_of);
  if (!campaign || !isOwner) {
    return json({ error: "Campagne introuvable" }, 404);
  }
  if (campaign.state === "finished") {
    return json({ error: "La campagne est terminée" }, 409);
  }
  if (day > campaign.days) {
    return json({ error: "Jour hors de la campagne" }, 422);
  }

  let encoded;
  try {
    encoded = encodeMessage(plain, spec);
  } catch (error) {
    if (error instanceof ValidationError) {
      return json({ error: error.message }, 422);
    }
    throw error;
  }

  const activityId = crypto.randomUUID();
  const answerDigestValue = await answerDigest(answerSecret, activityId, plain);
  const sealed = await sealSolution(solutionKey, plain);

  const { error: rpcError } = await admin.rpc("insert_activity", {
    p_activity_id: activityId,
    p_campaign_id: campaignId,
    p_title: title,
    p_day: day,
    p_slot_start: slotStart,
    p_slot_end: slotEnd,
    p_points: points,
    p_cipher: encoded.cipher.kind,
    p_encoded_text: encoded.encoded,
    p_answer_digest: answerDigestValue,
    p_solution_sealed: toBytea(sealed),
    p_cipher_shift: encoded.cipher.shift,
    p_cipher_key: encoded.cipher.key,
  });
  if (rpcError) {
    const mapped = mapRpcError(rpcError.message);
    return json({ error: mapped.error }, mapped.status);
  }

  return json(
    { id: activityId, cipher: encoded.cipher.kind, encoded_text: encoded.encoded },
    201,
  );
});
