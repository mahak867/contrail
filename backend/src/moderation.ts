// Text checks for the flight feed, and the moderation queue's thresholds.
//
// Two lists, both matched against whole words after folding case, accents and look-alike digits
// ("sh1t" → "shit", "fuuuck" → "fuck"):
//   MASKED   common swear words: kept out of sight ("f***") but the post goes through.
//   BLOCKED  slurs: the post, comment or display name is refused. Kept as SHA-256 hashes so the list isn't spelled
//            out in the repository; add a word with `node -e 'console.log(require("crypto").createHash("sha256").update("word").digest("hex"))'`.
// This is a first filter, not a moderator: reports (REPORT_HIDE_THRESHOLD) and the optional Oracle helper's
// checks catch what a word list can't.

import { sha256Hex } from "./crypto";

const MASKED = new Set([
  "fuck", "fucker", "fucking", "fucked", "motherfucker", "shit", "shitty", "bullshit", "bitch", "bitches", "bastard",
  "asshole", "arsehole", "dick", "dickhead", "cunt", "twat", "wanker", "prick", "pussy", "slut", "whore", "crap",
  "piss", "pissed", "bollocks", "douche", "douchebag", "jackass", "dumbass",
]);

const BLOCKED = new Set([
  "120f6e5b4ea32f65bda68452fcfaaef06b0136e1d0e4a6f60bc3771fa0936dd6",
  "08a841e996781e9e77d30a4e4420a8f501a280b00624e6d1224bf54aaff73eba",
  "8f5083e3e5c7dc8932f2bf58212f963f3a44752618c96297f82623f736c52738",
  "9915ba2d822280f22c283df4e76584a40e0119fc58f73c5f84d4fdb04d04fa6f",
  "158869a97379229b7681efae9d7f9c9214134e836d649ba53477c0c111414d59",
  "f9d0d9b18ae9033a5ea36df19bf279b059e887a9ae785db81117bceaecc95933",
  "98b52c4b6b7d1f48e7477a5ccc10955dd195d0ac5a38c8281bfeb08762634909",
  "c3de533e9b7fe63b79f648687a30d2861edd92fe7c3cd1f2c485e0a605367624",
  "16ea09fc78ca83ca502cbcf2377acdf280bf18f61e259153f0868405eedab5ef",
  "eef3bd091670c3447022d619c06ad15de96da72b5a66f28bb8b75d1b1c12a05f",
  "3b1e0d7c5dd45583867e897943e37a940a7e7321022317dd3deea01963ee365e",
  "e7b98c6aa5b944e0b315d350d423f895ac9e44fb84f1534b18c2572370a67b9e",
  "cc02032349c833ac5e97bac094560ed40e09acf34cb1978ab7a9840b9bf15b4d",
]);

const LEET: Record<string, string> = { "0": "o", "1": "i", "3": "e", "4": "a", "5": "s", "7": "t", "@": "a", "$": "s", "!": "i" };

/** Lower case, accents dropped, look-alike digits and symbols turned into letters. */
export function fold(word: string): string {
  let out = "";
  for (const ch of word.normalize("NFKD").toLowerCase()) {
    if (/\p{M}/u.test(ch)) continue;
    out += LEET[ch] ?? ch;
  }
  return out.replace(/[^a-z]/g, "");
}

/** "fuuuck" → "fuck": a letter written three or more times in a row becomes one. Doubles stay ("niger" ≠ "nigger"). */
export function squeeze(word: string): string {
  return word.replace(/(.)\1{2,}/g, "$1");
}

/** The spellings a stretched word could stand for: as written, stretched letters once, or twice ("faaagggot"). */
function variants(folded: string): string[] {
  return [...new Set([folded, squeeze(folded), folded.replace(/(.)\1{2,}/g, "$1$1")])];
}

/** Words as they appear in the text, with their position, so a match can be masked in place. */
function words(text: string): Array<{ start: number; end: number; raw: string }> {
  const out: Array<{ start: number; end: number; raw: string }> = [];
  // Letters, digits and the look-alike symbols above; anything else separates words.
  const re = /[\p{L}\p{M}\p{N}@$!]+/gu;
  for (let m = re.exec(text); m; m = re.exec(text)) out.push({ start: m.index, end: m.index + m[0].length, raw: m[0] });
  return out;
}

function isMasked(folded: string): boolean {
  return variants(folded).some((v) => MASKED.has(v));
}

async function isBlocked(folded: string): Promise<boolean> {
  if (!folded) return false;
  for (const v of variants(folded)) if (BLOCKED.has(await sha256Hex(v))) return true;
  return false;
}

export interface TextCheck {
  /** The text with swear words masked ("f***"). */
  text: string;
  /** True when the text holds a slur and must be refused. */
  blocked: boolean;
  /** How many words were masked. */
  masked: number;
  /** True when the text holds a web address (refused in posts and comments, to keep spam out). */
  hasLink: boolean;
}

const LINK = /(https?:\/\/|www\.|\b[a-z0-9-]+\.(com|net|org|io|ly|co|xyz|ru|cn|info|biz|me|app|link|shop|top)\b)/i;

/** Checks one caption, comment or display name. */
export async function checkText(text: string): Promise<TextCheck> {
  let out = "";
  let last = 0;
  let masked = 0;
  let blocked = false;
  for (const w of words(text)) {
    const f = fold(w.raw);
    if (await isBlocked(f)) blocked = true;
    if (isMasked(f)) {
      out += text.slice(last, w.start) + w.raw[0] + "*".repeat(Math.max(1, [...w.raw].length - 1));
      last = w.end;
      masked++;
    }
  }
  out += text.slice(last);
  return { text: out, blocked, masked, hasLink: LINK.test(text) };
}

/**
 * Trims and tidies user text: no control characters, line breaks kept (at most two in a row), spaces collapsed.
 * Returns null when nothing is left or it is longer than `max` characters.
 */
export function cleanText(raw: unknown, max: number, allowEmpty = false): string | null {
  if (typeof raw !== "string") return allowEmpty && raw == null ? "" : null;
  const t = raw
    .normalize("NFC")
    .replace(/\r\n?/g, "\n")
    // Control and invisible formatting characters (bidi overrides, zero-width), except the line break.
    .replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/g, "")
    .replace(/[ \t]+/g, " ")
    .replace(/ *\n */g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
  if (!t && !allowEmpty) return null;
  if ([...t].length > max) return null;
  return t;
}

/** Distinct people's open reports that hide a post or comment until a moderator looks at it. */
export function reportThreshold(raw: string | undefined): number {
  const n = Number(raw ?? "");
  return Number.isInteger(n) && n >= 1 && n <= 100 ? n : 3;
}
