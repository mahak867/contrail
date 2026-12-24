// Photo sizes and qualities, kept pure (FeedMediaRules.swift; the server's limits are in backend/src/photos.ts and
// media.ts). The canvas work is in prepare.ts.

export interface Size { width: number; height: number }
export const PHOTO = { side: 2048, target: 900_000, cap: 1_500_000, min: 640, qualities: [0.82, 0.74, 0.66, 0.58, 0.5, 0.42] };
export const THUMB = { side: 1080, target: 180_000, cap: 250_000, min: 320, qualities: [0.72, 0.64, 0.56, 0.48, 0.4] };
export type Plan = typeof PHOTO;
const SMALLEST = 16, MAX_ASPECT = 8;

/** Scaled so the long side is at most `side`, never enlarged, in whole pixels. */
export function fitted(s: Size, side: number): Size {
  const k = Math.min(1, side / Math.max(s.width, s.height));
  return { width: Math.max(1, Math.round(s.width * k)), height: Math.max(1, Math.round(s.height * k)) };
}
/** Why a photo of this size can't be posted, or null. */
export function shapeProblem(s: Size): "small" | "strip" | null {
  const f = fitted(s, PHOTO.side);
  if (Math.max(s.width, s.height) / Math.min(s.width, s.height) > MAX_ASPECT) return "strip";
  return Math.min(f.width, f.height) < SMALLEST ? "small" : null;
}
/** The square in the middle, for a profile photo. */
export function middleSquare(s: Size): { x: number; y: number; side: number } {
  const side = Math.min(s.width, s.height);
  return { x: Math.floor((s.width - side) / 2), y: Math.floor((s.height - side) / 2), side };
}
export interface Encoded<B> extends Size { blob: B }
/**
 * Tries each quality at each size and keeps the first result under the target. When none gets there the photo
 * shrinks by a fifth and tries again, down to `min`; then the smallest result under the hard cap is used.
 */
export async function encodeWithin<B extends { size: number }>(start: Size, plan: Plan, encode: (s: Size, quality: number) => Promise<B | null>): Promise<Encoded<B> | null> {
  let size = fitted(start, plan.side), best: Encoded<B> | null = null;
  for (;;) {
    for (const q of plan.qualities) {
      const blob = await encode(size, q);
      if (!blob) continue;
      if (blob.size <= plan.target) return { ...size, blob };
      if (blob.size <= plan.cap && blob.size < (best?.blob.size ?? Infinity)) best = { ...size, blob };
    }
    const long = Math.max(size.width, size.height);
    if (long <= plan.min) return best;
    size = fitted(start, Math.max(plan.min, Math.floor(long * 0.8)));
  }
}
/** The average colour of RGBA pixels as "#rrggbb". */
export function averageTint(px: ArrayLike<number>): string {
  let r = 0, g = 0, b = 0;
  const n = Math.floor(px.length / 4) || 1;
  for (let i = 0; i + 3 < px.length; i += 4) { r += px[i]!; g += px[i + 1]!; b += px[i + 2]!; }
  return "#" + [r, g, b].map((v) => Math.round(v / n).toString(16).padStart(2, "0")).join("");
}
/** An iPhone HEIC photo, by its first bytes (the name and type are often missing or wrong). */
export function isHeic(name: string, type: string, head: Uint8Array): boolean {
  const brand = String.fromCharCode(...head.slice(4, 12));
  return /^ftyp(hei|hev|mif1|msf1)/.test(brand) || /hei[cf]/i.test(type) || /\.hei[cf]$/i.test(name);
}
