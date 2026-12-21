// Checks on a new post's caption. Pure functions, unit-tested in test/checks.test.mjs.
//
// The Worker already masks swear words and refuses slurs and links before a post is saved. This adds the slower,
// fuzzier signals that a word list can't catch: spam patterns. A flag only holds the post for a person to look at;
// it never deletes anything, so the rules lean towards flagging.
//
// Image checks: the helper makes sure the photo decodes (see jobs.mjs). An image classifier (nudity, violence) is
// the natural next step and fits this VM (Always Free gives up to 24 GB of memory), but none is bundled: the
// common open models need a native runtime that is awkward to build for ARM, and a wrong model would hold good
// posts. Add one behind `imageLabels` in jobs.mjs if the feed grows.

/** Phrases that almost only appear in spam and scams under travel posts. Lower case. */
export const SPAM_PHRASES = [
  "dm me", "dm for", "whatsapp", "telegram", "text me at", "call me at", "free followers", "buy followers",
  "giveaway", "crypto", "bitcoin", "forex", "earn money", "make money", "work from home",
  "promo code", "discount code", "cheap tickets", "cheap flights", "click the link", "link in bio", "onlyfans",
];

/** Normalises for matching: lower case, accents dropped, any run of spaces or punctuation becomes one space. */
export function normalise(text) {
  return text
    .normalize("NFKD")
    .replace(/\p{M}/gu, "")
    .toLowerCase()
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();
}

/**
 * Labels for a caption. An empty list means nothing stood out.
 *   spam_phrase   one of SPAM_PHRASES
 *   contact       a phone number or an email address
 *   shouting      mostly capital letters over 20 letters
 *   repetition    one character or word repeated over and over
 */
export function captionLabels(caption) {
  const labels = [];
  if (typeof caption !== "string" || caption.trim() === "") return labels;
  const n = ` ${normalise(caption)} `;
  if (SPAM_PHRASES.some((p) => n.includes(` ${p} `))) labels.push("spam_phrase");
  // Seven or more digits in one run (spaces, dots and dashes allowed between them), or an email address.
  if (/(?:\+?\d[\s.-]?){7,}/.test(caption) || /[^\s@]+@[^\s@]+\.[a-z]{2,}/i.test(caption)) labels.push("contact");
  const letters = caption.match(/\p{L}/gu) ?? [];
  const upper = caption.match(/\p{Lu}/gu) ?? [];
  if (letters.length > 20 && upper.length / letters.length > 0.8) labels.push("shouting");
  const words = n.split(" ").filter(Boolean);
  const counts = new Map();
  for (const w of words) counts.set(w, (counts.get(w) ?? 0) + 1);
  const most = Math.max(0, ...counts.values());
  if (/(.)\1{9,}/u.test(caption) || (words.length >= 8 && most / words.length > 0.5)) labels.push("repetition");
  return labels;
}

/** "flag" when any label is worth a person's look, otherwise "ok". */
export function verdictFor(labels) {
  return labels.length > 0 ? "flag" : "ok";
}

/** The long side of a thumbnail, in pixels. Feed cards are at most about 400 points wide (1200 pixels at 3x)... */
export const THUMB_LONG_SIDE = 640;
/** ...but a thumbnail is for scrolling, so it stays small. The Worker refuses anything over 300 KB. */
export const THUMB_MAX_BYTES = 300_000;

/** Pixel size of a thumbnail for a photo of this size: the long side at most THUMB_LONG_SIDE, never enlarged. */
export function thumbSize(width, height, longSide = THUMB_LONG_SIDE) {
  if (!(width > 0 && height > 0)) return null;
  const scale = Math.min(1, longSide / Math.max(width, height));
  return { width: Math.max(1, Math.round(width * scale)), height: Math.max(1, Math.round(height * scale)) };
}

/** Seconds to wait after `failures` failed polls in a row: 20 s, doubling, at most 5 minutes. */
export function backoffSeconds(failures, base = 20) {
  if (failures <= 0) return base;
  return Math.min(300, base * 2 ** Math.min(failures, 10));
}
