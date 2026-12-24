// Photo storage and signed URLs for the flight feed.
//
// Bytes go to the R2 bucket bound as PHOTOS when there is one (10 GB free), and otherwise into D1 (photo_blobs),
// which is enough for a small group of friends. Every URL the app gets is signed with HMAC-SHA256 under the
// FEED_SECRET Worker secret and expires, so nobody can enumerate photos or upload without asking first:
//
//   PUT /v1/social/uploads/<id>?exp=<s>&sig=<hex>   upload (also needs the owner's bearer token)
//   GET /ph/<id>/<full|thumb>?exp=<s>&sig=<hex>     read, for as long as the post is up

import type { Env } from "./env";
import { toHex } from "./crypto";

/**
 * Largest photo accepted. The app sends a JPEG at most 2048 pixels on its long side and under about 900 KB
 * (Contrail/Services/FeedMediaPipeline.swift). Without R2 the bytes sit in one D1 row, and D1 caps a row (and a
 * BLOB) at 2 MB, so this stays well under that.
 */
export const MAX_PHOTO_BYTES = 1_500_000;
/** Largest thumbnail the helper may store. Full photo + thumbnail stay under 2 MB together. Thumbnails the app sends
 * itself have their own, smaller cap (media.ts). */
export const MAX_THUMB_BYTES = 300_000;
/** Smallest and largest side in pixels, and the most pixels, a photo may declare. The app sends 2048 at most. */
export const MIN_PHOTO_SIDE = 16;
export const MAX_PHOTO_SIDE = 4096;
export const MAX_PHOTO_PIXELS = 4096 * 3072;
/** An upload URL is good for this long. */
export const UPLOAD_TTL = 15 * 60;
/**
 * Read URLs last until the end of the next full 6-hour block (6 to 12 hours), so the same URL repeats for hours, the
 * app's image cache keeps hitting, and the browser-style cache headers on photos can be long and immutable.
 */
export const READ_TTL = 6 * 3600;
/** How long a photo stays in the edge cache (per Cloudflare location). A photo a moderator removes may linger there this long. */
export const PHOTO_EDGE_SECONDS = 600;
/** HEIC is turned into JPEG on the device; WebP is accepted for other clients. Older PNG photos are still served. */
export const PHOTO_TYPES = ["image/jpeg", "image/webp"] as const;

/** 16 random bytes, base64url without padding (22 characters). Used for every feed id. */
export function newId(): string {
  const b = crypto.getRandomValues(new Uint8Array(16));
  return btoa(String.fromCharCode(...b)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}
export const ID = /^[A-Za-z0-9_-]{22}$/;

async function hmac(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return toHex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)));
}

/** Constant-time comparison of two hex strings of the same length. */
export function sameHex(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function signUpload(secret: string, photoId: string, owner: string, exp: number): Promise<string> {
  return hmac(secret, `up:${photoId}:${owner}:${exp}`);
}

export async function signRead(secret: string, photoId: string, variant: string, exp: number): Promise<string> {
  return hmac(secret, `ph:${photoId}:${variant}:${exp}`);
}

/** Path and query of a read URL, relative to the Worker's origin. */
export async function readPath(secret: string, photoId: string, variant: "full" | "thumb", now: number): Promise<string> {
  const exp = (Math.floor(now / READ_TTL) + 2) * READ_TTL;
  return `/ph/${photoId}/${variant}?exp=${exp}&sig=${await signRead(secret, photoId, variant, exp)}`;
}

/** True when the bytes start like the declared image type. */
export function looksLike(type: string, b: Uint8Array): boolean {
  if (type === "image/jpeg") return b.length > 3 && b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff;
  if (type === "image/png") return b.length > 8 && b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47;
  // "RIFF" <size> "WEBP"
  if (type === "image/webp") {
    return b.length > 12 && b[0] === 0x52 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x46 && b[8] === 0x57 && b[9] === 0x45 && b[10] === 0x42 && b[11] === 0x50;
  }
  return false;
}

/** Where the bytes go: "r2" with a bucket, otherwise "d1". */
export function storageKind(env: Env): "r2" | "d1" {
  return env.PHOTOS ? "r2" : "d1";
}

function r2Key(photoId: string, variant: string): string {
  return `feed/${photoId}/${variant}`;
}

export async function putBytes(env: Env, storage: string, photoId: string, variant: "full" | "thumb", type: string, bytes: Uint8Array): Promise<void> {
  if (storage === "r2" && env.PHOTOS) {
    await env.PHOTOS.put(r2Key(photoId, variant), bytes, { httpMetadata: { contentType: type } });
    return;
  }
  await env.DB.prepare("INSERT INTO photo_blobs (photo_id, variant, data) VALUES (?1, ?2, ?3) ON CONFLICT (photo_id, variant) DO UPDATE SET data = excluded.data")
    .bind(photoId, variant, bytes)
    .run();
}

export async function getBytes(env: Env, storage: string, photoId: string, variant: "full" | "thumb"): Promise<Uint8Array | null> {
  if (storage === "r2" && env.PHOTOS) {
    const obj = await env.PHOTOS.get(r2Key(photoId, variant));
    return obj ? new Uint8Array(await obj.arrayBuffer()) : null;
  }
  const row = await env.DB.prepare("SELECT data FROM photo_blobs WHERE photo_id = ?1 AND variant = ?2").bind(photoId, variant).first<{ data: ArrayBuffer | number[] }>();
  if (!row) return null;
  return row.data instanceof ArrayBuffer ? new Uint8Array(row.data) : new Uint8Array(row.data);
}

/**
 * Drops a photo's copies from this location's edge cache (GET /ph keeps one per variant for PHOTO_EDGE_SECONDS), so
 * a held or deleted photo stops showing here at once. Other locations keep theirs until they expire.
 */
export async function forgetCachedPhoto(origin: string, photoId: string): Promise<void> {
  if (typeof caches === "undefined") return;
  await Promise.all((["full", "thumb"] as const).map((v) => caches.default.delete(new Request(`${origin}/ph-cache/${photoId}/${v}`)).catch(() => false)));
}

/** Deletes a photo's bytes (both variants) and its row. */
export async function deletePhoto(env: Env, photoId: string): Promise<void> {
  const row = await env.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(photoId).first<{ storage: string }>();
  await deletePhotos(env, row ? [{ photo_id: photoId, storage: row.storage }] : []);
}

/**
 * Deletes many photos in one R2 call and one D1 batch, whatever their number: the free plan allows 50 D1 queries per
 * invocation, so clean-ups never loop over deletePhoto. The ids travel as one JSON parameter (D1 binds at most 100).
 */
export async function deletePhotos(env: Env, photos: ReadonlyArray<{ photo_id: string; storage: string }>): Promise<void> {
  if (photos.length === 0) return;
  const inR2 = photos.filter((p) => p.storage === "r2").flatMap((p) => [r2Key(p.photo_id, "full"), r2Key(p.photo_id, "thumb")]);
  // R2 deletes up to 1000 keys per call.
  if (env.PHOTOS) for (let i = 0; i < inR2.length; i += 1000) await env.PHOTOS.delete(inR2.slice(i, i + 1000));
  const ids = JSON.stringify(photos.map((p) => p.photo_id));
  await env.DB.batch([
    env.DB.prepare("DELETE FROM photo_blobs WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(ids),
    env.DB.prepare("DELETE FROM photos WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(ids),
    env.DB.prepare("DELETE FROM jobs WHERE target IN (SELECT value FROM json_each(?1))").bind(ids),
  ]);
}
