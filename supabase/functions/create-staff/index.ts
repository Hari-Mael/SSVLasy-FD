import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const MIN_PASSWORD_BYTES = 8;
const MAX_PASSWORD_BYTES = 72;
const MAX_NAME_LENGTH = 40;
const ALLOWED_ROLES = ["chef", "super_admin", "animateur"] as const;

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

Deno.serve(async (request: Request): Promise<Response> => {
  if (request.method !== "POST") {
    return json({ error: "Méthode non autorisée" }, 405);
  }

  const token = bearerToken(request);
  if (!token) {
    return json({ error: "Authentification requise" }, 401);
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

  const { data: caller } = await admin
    .from("profiles")
    .select("role, active")
    .eq("id", userData.user.id)
    .maybeSingle();
  if (!caller || !caller.active || caller.role !== "super_admin") {
    return json({ error: "Réservé au super admin" }, 403);
  }

  let body: Record<string, unknown>;
  try {
    body = await request.json();
  } catch {
    return json({ error: "Corps de requête invalide" }, 400);
  }

  const email = String(body.email ?? "").trim().toLowerCase();
  const password = String(body.password ?? "");
  const displayName = String(body.display_name ?? "").trim().replace(/\s+/g, " ");
  const role = String(body.role ?? "");
  const animatorOf = String(body.animator_of ?? "");
  const passwordBytes = new TextEncoder().encode(password).length;

  if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email) || email.length > 254) {
    return json({ error: "Adresse e-mail invalide" }, 422);
  }
  if (passwordBytes < MIN_PASSWORD_BYTES || passwordBytes > MAX_PASSWORD_BYTES) {
    return json({ error: "Mot de passe : entre 8 et 72 octets" }, 422);
  }
  if (!displayName || displayName.length > MAX_NAME_LENGTH) {
    return json({ error: "Nom affiché invalide" }, 422);
  }
  if (!(ALLOWED_ROLES as readonly string[]).includes(role)) {
    return json({ error: "Rôle invalide" }, 422);
  }
  if (role === "animateur" && !/^[0-9a-f-]{36}$/i.test(animatorOf)) {
    return json({ error: "Un animateur doit être rattaché à un chef" }, 422);
  }

  const { data: created, error: createError } = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
  });
  if (createError || !created.user) {
    const taken = /already|registered|exists/i.test(createError?.message ?? "");
    return json(
      { error: taken ? "Adresse e-mail déjà utilisée" : "Création impossible" },
      taken ? 409 : 422,
    );
  }

  const { error: profileError } = await admin.from("profiles").insert({
    id: created.user.id,
    role,
    display_name: displayName,
    animator_of: role === "animateur" ? animatorOf : null,
  });
  if (profileError) {
    await admin.auth.admin.deleteUser(created.user.id);
    const quota = profileError.message.includes("QUOTA_");
    return json(
      { error: quota ? "Quota atteint pour ce rôle" : "Création impossible" },
      quota ? 409 : 500,
    );
  }

  return json({ id: created.user.id, role }, 201);
});
