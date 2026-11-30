import { createClient } from "npm:@supabase/supabase-js@2.45.4";
import { answerDigest } from "../_shared/answer.ts";

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_ANSWER_LENGTH = 500;
const CHOICES = ["retry", "skip"] as const;

const MESSAGES: Readonly<Record<string, string>> = {
  NON_MEMBRE: "Réservé aux membres d'une équipe",
  ACTIVITE_INCONNUE: "Activité introuvable",
  CAMPAGNE_NON_EN_COURS: "La campagne n'est pas en cours",
  ACTIVITE_NON_DEBLOQUEE: "L'activité n'est pas débloquée",
  HORS_CRENEAU: "Hors du créneau de l'activité",
  EQUIPE_MALADE: "L'équipe est malade : contacter le chef",
  EQUIPE_BLOQUEE_NOTIFIEE: "L'équipe est bloquée : contacter le chef pour débloquer",
  EQUIPE_BLOQUEE: "L'équipe est bloquée : en attente du chef",
  ACTIVITE_TERMINEE: "Activité terminée pour cette équipe",
  SKIP_ONLY: "Après un échec en « refaire », seul « passer » est possible",
  NUIT_RESERVEE: "Activité de nuit réservée aux équipes ayant terminé les tâches du jour",
  AUCUNE_ERREUR: "Aucune erreur : pas de choix à faire",
  CHOIX_INDISPONIBLE: "Ce choix n'est pas disponible à ce stade",
  ESSAI_NON_DEMARRE: "Démarrez d'abord l'essai avant de répondre",
};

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

function mapPlayError(message: string): { status: number; error: string } {
  const delay = message.match(/DELAI_ATTENTE:(\d+)/);
  if (delay) {
    return { status: 409, error: `Délai d'attente : encore ${delay[1]} min` };
  }
  const code = Object.keys(MESSAGES).find((key) => message.includes(key));
  if (!code) {
    return { status: 500, error: "Action impossible" };
  }
  const status = code === "NON_MEMBRE" ? 403 : code === "ACTIVITE_INCONNUE" ? 404 : 409;
  return { status, error: MESSAGES[code] };
}

function equalHex(left: string, right: string): boolean {
  if (left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index++) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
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
  if (!answerSecret) {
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
  if (!profile || !profile.active || profile.role !== "member") {
    return json({ error: "Réservé aux membres" }, 403);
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

  const action = String(body.action ?? "");

  if (action === "start") {
    const { data, error } = await admin.rpc("play_start", { p_user: userId, p_activity: activityId });
    if (error) {
      const mapped = mapPlayError(error.message);
      return json({ error: mapped.error }, mapped.status);
    }
    return json({ progress: data });
  }

  if (action === "choose") {
    const choice = String(body.choice ?? "");
    if (!(CHOICES as readonly string[]).includes(choice)) {
      return json({ error: "Choix invalide" }, 422);
    }
    const { data, error } = await admin.rpc("play_choose", {
      p_user: userId,
      p_activity: activityId,
      p_choice: choice,
    });
    if (error) {
      const mapped = mapPlayError(error.message);
      return json({ error: mapped.error }, mapped.status);
    }
    return json({ progress: data });
  }

  if (action === "submit") {
    const answer = String(body.answer ?? "").trim();
    if (!answer || answer.length > MAX_ANSWER_LENGTH) {
      return json({ error: "Réponse invalide" }, 422);
    }

    const { data: secret } = await admin
      .from("activity_secrets")
      .select("answer_digest")
      .eq("activity_id", activityId)
      .maybeSingle();
    if (!secret) {
      return json({ error: "Activité introuvable" }, 404);
    }

    const candidate = await answerDigest(answerSecret, activityId, answer);
    const isCorrect = equalHex(candidate, secret.answer_digest);

    const { data, error } = await admin.rpc("play_submit", {
      p_user: userId,
      p_activity: activityId,
      p_is_correct: isCorrect,
    });
    if (error) {
      const mapped = mapPlayError(error.message);
      return json({ error: mapped.error }, mapped.status);
    }
    return json(data);
  }

  return json({ error: "Action inconnue" }, 422);
});
