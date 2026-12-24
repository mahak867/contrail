// How pages of posts fit together, kept pure: no duplicates, nothing moves under the reader, likes always add up.
import type { Photo, Post } from "./types";

/** The next page's ids below the ones on show; a post that moved between pages stays where it was first. */
export function append(have: readonly string[], more: readonly string[]): string[] {
  const seen = new Set(have);
  return [...have, ...more.filter((id) => !seen.has(id) && seen.add(id))];
}
/** Your posts of the last hour on top: "For you" leaves your own out, and they should be there after posting. */
export function withFresh(ids: readonly string[], fresh: readonly Post[], now: number): string[] {
  const top = fresh.filter((p) => now - p.createdAt < 3600_000 && !ids.includes(p.id)).map((p) => p.id);
  return top.length ? [...top, ...ids] : [...ids];
}
/** Posts in a fresh page that are really new: not listed, and made after everything that is. */
export function newer(have: readonly Post[], page: readonly Post[]): Post[] {
  const ids = new Set(have.map((p) => p.id)), last = Math.max(0, ...have.map((p) => p.createdAt));
  return page.filter((p) => !ids.has(p.id) && !p.mine && p.createdAt > last);
}
export function withLike(p: Post, on: boolean): Post {
  return p.likedByMe === on ? p : { ...p, likedByMe: on, likes: Math.max(on ? 1 : 0, p.likes + (on ? 1 : -1)) };
}

/** The frame a photo gets in the feed: portrait 4:5, square or landscape 16:10, by its own shape. */
export function frame(p: Pick<Photo, "width" | "height">): number {
  const r = p.width > 0 && p.height > 0 ? p.width / p.height : 1.6;
  return r < 0.9 ? 0.8 : r < 1.25 ? 1 : 1.6;
}
/** The frame on a post's own page: its real shape, within what fits on a screen. */
export const fullFrame = (p: Pick<Photo, "width" | "height">): number => (p.width > 0 && p.height > 0 ? Math.min(3, Math.max(0.66, p.width / p.height)) : 1.6);
export const okTint = (t: string | null | undefined): string | undefined => (t && /^#[0-9a-f]{6}$/i.test(t) ? t : undefined);

/** A signed address from the server, as a path on this site. Null for anything else. */
export function local(url: string | null | undefined): string | null {
  if (!url) return null;
  // A photo chosen here and not sent yet.
  if (url.startsWith("blob:")) return url;
  try { const u = new URL(url, location.origin); return /^https?:$/.test(u.protocol) ? u.pathname + u.search : null; } catch { return null; }
}
export const okId = (s: string): boolean => /^[A-Za-z0-9_-]{22}$/.test(s);
