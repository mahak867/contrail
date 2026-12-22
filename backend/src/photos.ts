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

/** Largest photo accepted. The app sends a JPEG at most 1600 points on its long side, usually 200-600 KB. */
export const MAX_PHOTO_BYTES = 1_500_000;
/** Largest thumbnail the helper may store. */
export const MAX_THUMB_BYTES = 300_000;
/** An upload URL is good for this long. */
export const UPLOAD_TTL = 15 * 60;
/** Read URLs last until the end of the next full hour, so the same URL repeats and the app's image cache works. */
export const READ_TTL = 3600;
export const PHOTO_TYPES = ["image/jpeg", "image/png"] as const;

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

/** Deletes a photo's bytes (both variants) and its row. */
export async function deletePhoto(env: Env, photoId: string): Promise<void> {
  const row = await env.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(photoId).first<{ storage: string }>();
  if (row?.storage === "r2" && env.PHOTOS) await env.PHOTOS.delete([r2Key(photoId, "full"), r2Key(photoId, "thumb")]);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM photo_blobs WHERE photo_id = ?1").bind(photoId),
    env.DB.prepare("DELETE FROM photos WHERE photo_id = ?1").bind(photoId),
    env.DB.prepare("DELETE FROM jobs WHERE target = ?1").bind(photoId),
  ]);
}
