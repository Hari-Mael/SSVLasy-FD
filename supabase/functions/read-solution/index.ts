import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { unsealSolution } from "../_shared/answer.ts";

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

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

function fromBytea(value: string): Uint8Array {
  const hex = value.startsWith("\\x") ? value.slice(2) : value;
  const bytes = new Uint8Array(hex.length / 2);
  for (let index = 0; index < bytes.length; index++) {
    bytes[index] = parseInt(hex.slice(index * 2, index * 2 + 2), 16);
  }
  return bytes;
}

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method !== "POST") {
    return json({ error: "Méthode non autorisée" }, 405);
  }

  const token = bearerToken(request);
  if (!token) {
    return json({ error: "Authentification requise" }, 401);
  }

  const solutionKey = Deno.env.get("SOLUTION_KEY");
  if (!solutionKey) {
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
    .select("role, active")
    .eq("id", userId)
    .maybeSingle();
  if (!profile || !profile.active || (profile.role !== "chef" && profile.role !== "super_admin")) {
    return json({ error: "Réservé aux chefs et au super admin" }, 403);
  }

  let body: Record<string, unknown>;
  try {
    body = await request.json();
  } catch {
    return json({ error: "Corps de requête invalide" }, 400);
  }

  const activityId = String(body.activity_id ?? "");
  if (!UUID_PATTERN.test(activityId)) {
    return json({ error: "Activité invalide" }, 422);
  }

  const { data: activity } = await admin
    .from("activities")
    .select("campaign_id")
    .eq("id", activityId)
    .maybeSingle();
  if (!activity) {
    return json({ error: "Activité introuvable" }, 404);
  }

  const { data: campaign } = await admin
    .from("campaigns")
    .select("owner_id")
    .eq("id", activity.campaign_id)
    .maybeSingle();
  const isAuthor = campaign?.owner_id === userId;
  if (profile.role !== "super_admin" && !isAuthor) {
    return json({ error: "Message réservé à son auteur" }, 403);
  }

  const { data: secret } = await admin
    .from("activity_secrets")
    .select("solution_sealed")
    .eq("activity_id", activityId)
    .maybeSingle();
  if (!secret) {
    return json({ error: "Message introuvable" }, 404);
  }

  const plain = await unsealSolution(solutionKey, fromBytea(secret.solution_sealed as string));
  return json({ activity_id: activityId, message: plain });
});
