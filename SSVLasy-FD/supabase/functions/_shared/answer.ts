import { answerKey } from "./ciphers.ts";

const encoder = new TextEncoder();

function toHex(bytes: Uint8Array): string {
  return [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function answerDigest(secret: string, activityId: string, plain: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, encoder.encode(`${activityId}:${answerKey(plain)}`));
  return toHex(new Uint8Array(signature));
}

async function importSolutionKey(keyBase64: string): Promise<CryptoKey> {
  const raw = Uint8Array.from(atob(keyBase64), (char) => char.charCodeAt(0));
  if (raw.length !== 32) {
    throw new Error("SOLUTION_KEY doit contenir 32 octets en base64");
  }
  return crypto.subtle.importKey("raw", raw, "AES-GCM", false, ["encrypt", "decrypt"]);
}

export async function sealSolution(keyBase64: string, plain: string): Promise<Uint8Array> {
  const key = await importSolutionKey(keyBase64);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ciphertext = new Uint8Array(
    await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, encoder.encode(plain.trim())),
  );
  const sealed = new Uint8Array(iv.length + ciphertext.length);
  sealed.set(iv);
  sealed.set(ciphertext, iv.length);
  return sealed;
}

export async function unsealSolution(keyBase64: string, sealed: Uint8Array): Promise<string> {
  const key = await importSolutionKey(keyBase64);
  const plain = await crypto.subtle.decrypt(
    { name: "AES-GCM", iv: sealed.slice(0, 12) },
    key,
    sealed.slice(12),
  );
  return new TextDecoder().decode(plain);
}

export function toBytea(bytes: Uint8Array): string {
  return `\\x${toHex(bytes)}`;
}
