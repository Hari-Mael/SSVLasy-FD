import {
  CHIFFRE_TABLE,
  CODE_Q_TABLE,
  LOHATENY_TABLE,
  MORSE_TABLE,
  OTAN_TABLE,
} from "./game_tables.ts";

export class ValidationError extends Error {}

const LETTERS = "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
const WORD_SEPARATOR = " / ";
const POLYBIUS_LETTERS = LETTERS.replace("J", "");
const POLYBIUS_SIZE = 5;
const MIN_SHIFT = 1;
const MAX_SHIFT = 25;
const PYRAMID_ROWS = ["A", "BC", "DEF", "GHIJ", "KLMNO", "PQRSTU", "VWXYZ12", "34567890"];
const MONTRE_MURALE: Readonly<Record<string, string>> = {
  A: "121", M: "122", Y: "123", J: "91", V: "92", Q: "42",
};

export const IMPLEMENTED_KINDS = [
  "morse", "morse_lampe", "morse_sifflet", "caesar", "atbash", "vigenere", "polybius",
  "a1z26", "reversed", "otan", "semaphore", "montre_murale", "pyramide", "code_q",
  "chiffre", "lohateny", "code_code",
] as const;

export type CipherKind = (typeof IMPLEMENTED_KINDS)[number];

export interface CipherSpec {
  kind: string;
  shift?: number | null;
  key?: string | null;
  naval?: boolean;
}

export interface ValidatedSpec {
  kind: CipherKind;
  shift: number | null;
  key: string | null;
  naval: boolean;
}

export interface EncodedMessage {
  cipher: ValidatedSpec;
  encoded: string;
}

const has = (table: Readonly<Record<string, string>>, char: string): boolean =>
  Object.hasOwn(table, char);

const isLetter = (char: string): boolean => char.length === 1 && LETTERS.includes(char);

const words = (text: string): string[] => text.split(" ").filter((word) => word.length > 0);

const rotate = (char: string, offset: number): string =>
  LETTERS[(LETTERS.indexOf(char) + offset) % LETTERS.length];

export function normalizeAnswer(text: string): string {
  const stripped = text.normalize("NFKD").replace(/\p{M}/gu, "");
  const kept = [...stripped.toUpperCase()]
    .map((char) => (/^[A-Z0-9]$/.test(char) ? char : " "))
    .join("");
  return kept.split(" ").filter((part) => part.length > 0).join(" ");
}

export function answerKey(text: string): string {
  return normalizeAnswer(text).replaceAll(" ", "");
}

function checkedShift(shift: number | null | undefined): number {
  if (shift == null || !Number.isInteger(shift) || shift < MIN_SHIFT || shift > MAX_SHIFT) {
    throw new ValidationError(`Le décalage doit être compris entre ${MIN_SHIFT} et ${MAX_SHIFT}`);
  }
  return shift;
}

function checkedKey(key: string | null | undefined): string {
  const normalized = answerKey(key ?? "");
  if (!normalized || !/^[A-Z]+$/.test(normalized)) {
    throw new ValidationError("La clé doit contenir uniquement des lettres");
  }
  return normalized;
}

export function validateSpec(spec: CipherSpec): ValidatedSpec {
  const naval = spec.naval ?? false;
  if (!(IMPLEMENTED_KINDS as readonly string[]).includes(spec.kind)) {
    throw new ValidationError(
      `Le code ${spec.kind} n'est pas encore défini : ses règles doivent être fournies`,
    );
  }
  const kind = spec.kind as CipherKind;
  if (kind === "semaphore" && !naval) {
    throw new ValidationError("Le sémaphore n'est autorisé que pour une activité navale");
  }
  if (kind === "caesar") {
    return { kind, shift: checkedShift(spec.shift), key: null, naval };
  }
  if (kind === "vigenere") {
    return { kind, shift: null, key: checkedKey(spec.key), naval };
  }
  return { kind, shift: null, key: null, naval };
}

function morseWords(text: string): string {
  return words(text)
    .map((word) => [...word].filter((char) => has(MORSE_TABLE, char)).map((char) => MORSE_TABLE[char]).join(" "))
    .join(WORD_SEPARATOR);
}

function polybiusPair(char: string): string {
  const index = POLYBIUS_LETTERS.indexOf(char === "J" ? "I" : char);
  return `${Math.floor(index / POLYBIUS_SIZE) + 1}${(index % POLYBIUS_SIZE) + 1}`;
}

function inverseTable(table: Readonly<Record<string, string>>): Map<string, string> {
  const inverse = new Map<string, string>();
  for (const [code, value] of Object.entries(table)) {
    inverse.set(normalizeAnswer(value), code);
  }
  return inverse;
}

function lookupWords(text: string, table: Readonly<Record<string, string>>): string {
  const inverse = inverseTable(table);
  if (inverse.has(text)) {
    return inverse.get(text)!;
  }
  return words(text).map((word) => inverse.get(word) ?? "[?]").join(" | ");
}

function lookupCharacters(text: string, table: Readonly<Record<string, string>>): string {
  const inverse = inverseTable(table);
  return [...text]
    .filter((char) => char !== " ")
    .map((char) => inverse.get(char) ?? "[?]")
    .join(" ");
}

function otan(text: string): string {
  return [...text].filter((char) => has(OTAN_TABLE, char)).map((char) => OTAN_TABLE[char]).join(", ");
}

const ENCODERS: Readonly<Record<CipherKind, (text: string, spec: ValidatedSpec) => string>> = {
  morse: (text) => morseWords(text),
  morse_lampe: (text) => "LAMPE: " + morseWords(text),
  morse_sifflet: (text) => "SIFFLET: " + morseWords(text),
  caesar: (text, spec) => {
    const shift = checkedShift(spec.shift);
    return [...text].map((char) => (isLetter(char) ? rotate(char, shift) : char)).join("");
  },
  atbash: (text) =>
    [...text].map((char) => (isLetter(char) ? LETTERS[LETTERS.length - 1 - LETTERS.indexOf(char)] : char)).join(""),
  vigenere: (text, spec) => {
    const offsets = [...checkedKey(spec.key)].map((char) => LETTERS.indexOf(char));
    let position = 0;
    return [...text]
      .map((char) => {
        if (!isLetter(char)) {
          return char;
        }
        const offset = offsets[position % offsets.length];
        position += 1;
        return rotate(char, offset);
      })
      .join("");
  },
  polybius: (text) =>
    words(text)
      .map((word) =>
        [...word]
          .filter((char) => POLYBIUS_LETTERS.includes(char) || char === "J")
          .map(polybiusPair)
          .join(" "),
      )
      .join(WORD_SEPARATOR),
  a1z26: (text) =>
    words(text)
      .map((word) =>
        [...word].filter(isLetter).map((char) => String(LETTERS.indexOf(char) + 1)).join(" "),
      )
      .join(WORD_SEPARATOR),
  reversed: (text) => [...text].reverse().join(""),
  otan: (text) => otan(text),
  semaphore: (text) =>
    [...text]
      .filter(isLetter)
      .map((char) => `SEM${String(LETTERS.indexOf(char) + 1).padStart(2, "0")}`)
      .join(" "),
  montre_murale: (text) => [...text].map((char) => (has(MONTRE_MURALE, char) ? MONTRE_MURALE[char] : "?")).join(" "),
  pyramide: (text) => {
    const positions = new Map<string, string>();
    PYRAMID_ROWS.forEach((row, rowIndex) => {
      [...row].forEach((char, columnIndex) => {
        positions.set(char, `${rowIndex + 1}${columnIndex + 1}`);
      });
    });
    return [...text]
      .filter((char) => char === " " || positions.has(char))
      .map((char) => (char === " " ? "/" : positions.get(char)!))
      .join("-");
  },
  code_q: (text) => lookupWords(text, CODE_Q_TABLE),
  chiffre: (text) => lookupWords(text, CHIFFRE_TABLE),
  lohateny: (text) => lookupCharacters(text, LOHATENY_TABLE),
  code_code: (text) =>
    "DINGANA 1 OTAN / ÉTAPE 1 OTAN: " +
    otan(text) +
    " → DINGANA 2 MORSE / ÉTAPE 2 MORSE: " +
    morseWords(text) +
    " → DINGANA 3 VOANJO / ÉTAPE 3 VOANJO: jereo p.30 / voir p.30",
};

export function encodeMessage(plain: string, spec: CipherSpec): EncodedMessage {
  const checked = validateSpec(spec);
  const normalized = normalizeAnswer(plain);
  if (!normalized) {
    throw new ValidationError("Le message est vide");
  }
  return { cipher: checked, encoded: ENCODERS[checked.kind](normalized, checked) };
}
