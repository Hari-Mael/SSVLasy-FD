import fixtures from "./fixtures/cipher_vectors.json" with { type: "json" };
import { answerKey, encodeMessage, normalizeAnswer, ValidationError } from "./ciphers.ts";
import { answerDigest, sealSolution, toBytea, unsealSolution } from "./answer.ts";

type Vector = {
  kind: string;
  shift: number | null;
  key: string | null;
  naval: boolean;
  plain: string;
  encoded?: string;
  error?: boolean;
};

Deno.test("chiffrements identiques au backend Python", () => {
  for (const vector of fixtures.vectors as Vector[]) {
    const spec = { kind: vector.kind, shift: vector.shift, key: vector.key, naval: vector.naval };
    if (vector.error) {
      let thrown = false;
      try {
        encodeMessage(vector.plain, spec);
      } catch (error) {
        thrown = error instanceof ValidationError;
      }
      if (!thrown) throw new Error(`Erreur attendue : ${vector.kind} / ${vector.plain}`);
      continue;
    }
    const actual = encodeMessage(vector.plain, spec).encoded;
    if (actual !== vector.encoded) {
      throw new Error(`${vector.kind} (${vector.plain}) : attendu « ${vector.encoded} », obtenu « ${actual} »`);
    }
  }
});

Deno.test("cas d'erreur rejetés", () => {
  for (const vector of fixtures.errors as Vector[]) {
    let thrown = false;
    try {
      encodeMessage(vector.plain, { kind: vector.kind, shift: vector.shift, key: vector.key, naval: vector.naval });
    } catch (error) {
      thrown = error instanceof ValidationError;
    }
    if (!thrown) throw new Error(`Erreur attendue pour ${vector.kind}`);
  }
});

Deno.test("normalisation des réponses", () => {
  if (normalizeAnswer("  Ô  Été, à Antsirabe 2026 ! ") !== "O ETE A ANTSIRABE 2026") {
    throw new Error("normalisation inattendue");
  }
  if (answerKey("Jeu scout : Sahavola") !== "JEUSCOUTSAHAVOLA") {
    throw new Error("clé de réponse inattendue");
  }
});

Deno.test("signature HMAC identique au backend Python", async () => {
  for (const item of fixtures.digests) {
    const digest = await answerDigest(fixtures.secret, item.activity_id, item.plain);
    if (digest !== item.digest) throw new Error(`signature différente pour ${item.plain}`);
  }
});

Deno.test("aller-retour du chiffrement de la solution", async () => {
  const keyBytes = crypto.getRandomValues(new Uint8Array(32));
  const keyBase64 = btoa(String.fromCharCode(...keyBytes));
  const sealed = await sealSolution(keyBase64, "  Bonjour le monde  ");
  if (await unsealSolution(keyBase64, sealed) !== "Bonjour le monde") {
    throw new Error("solution déchiffrée inattendue");
  }
  if (!toBytea(sealed).startsWith("\\x")) throw new Error("format bytea inattendu");
});
