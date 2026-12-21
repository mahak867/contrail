// Live pages: one flight shared as a web page anyone can open without the app.
//
// The app makes a random share id, a random 256-bit page key and a random write token. It seals a small
// flight summary with AES-256-GCM (CryptoKit's combined layout, additional data "contrail-share-v1:<id>")
// and uploads only the ciphertext here. The link is https://<worker>/s/<id>#<key>: browsers never send the
// #fragment, so the key never reaches this server. The page decrypts in the browser with WebCrypto.
//
//   PUT    /v1/share/<id>   create or update (Bearer <write token>; the first upload claims the id)
//   DELETE /v1/share/<id>   stop sharing (same token)
//   GET    /s/<id>          the page: static HTML, inline CSS and JS, strict CSP, no cookies
//   GET    /s/<id>/data     the ciphertext, until landing + 6 hours
//   GET    /s/map/land-v1.json  the coastline the page draws under its map (shareMap.ts), the same for every page

import { fromBase64 } from "./crypto";
import type { Env } from "./env";
import { HttpError, json } from "./http";
import { LIMITS, allow } from "./ratelimit";
import { handleMapAsset } from "./shareMap";
import { pageHeaders, pageHTML } from "./sharePage";

/** 16 random bytes, base64url without padding. */
export const SHARE_ID = /^[A-Za-z0-9_-]{22}$/;
/** Largest sealed summary (base64). A summary is well under 1 KB; this leaves room and nothing more. */
export const MAX_SHARE_BLOB = 8_192;
/** A page stays readable this long after the flight lands. */
export const SHARE_GRACE_SECONDS = 6 * 3600;
/** How far ahead a landing time may be: a share can be made early, but not parked for months. */
export const SHARE_MAX_AHEAD_SECONDS = 30 * 86400;
/** Live pages at once on one server. Keeps a public write path from filling the database. */
export const MAX_ACTIVE_SHARES = 500;

export const SHARE_HEADERS: Record<string, string> = { "cross-origin-resource-policy": "same-origin", "x-robots-tag": "noindex, nofollow" };

/** PUT /v1/share/<id>. `owner` is SHA-256 of the bearer token (from authId). */
export async function putShare(env: Env, sid: string, owner: string, body: Record<string, unknown>, ip: string, now: number): Promise<Response> {
  if (!SHARE_ID.test(sid)) throw new HttpError(404, "not_found");
  const { blob, arrival } = body;
  if (typeof arrival !== "number" || !Number.isInteger(arrival)) throw new HttpError(400, "bad_arrival");
  const expires = arrival + SHARE_GRACE_SECONDS;
  // The flight landed more than 6 hours ago: the page is over, and an upload can't bring it back.
  if (expires <= now) throw new HttpError(410, "share_ended");
  if (arrival > now + SHARE_MAX_AHEAD_SECONDS) throw new HttpError(400, "bad_arrival");
  if (typeof blob !== "string" || blob.length === 0 || blob.length > MAX_SHARE_BLOB) throw new HttpError(400, "bad_blob");
  const bytes = fromBase64(blob);
  if (!bytes || bytes.length < 28) throw new HttpError(400, "bad_blob");

  const existing = await env.DB.prepare("SELECT owner, expires_at FROM shares WHERE sid = ?1").bind(sid).first<{ owner: string; expires_at: number }>();
  if (existing && existing.owner !== owner) throw new HttpError(403, "not_owner");
  if (!existing || existing.expires_at <= now) {
    // A new page: limited per IP, and in total.
    if (!(await allow(env.DB, `share:${ip}`, LIMITS.sharesPerHour, 3600, now))) throw new HttpError(429, "rate_limited");
    const active = await env.DB.prepare("SELECT COUNT(*) AS n FROM shares WHERE expires_at > ?1").bind(now).first<{ n: number }>();
    if ((active?.n ?? 0) >= MAX_ACTIVE_SHARES) throw new HttpError(503, "too_many_shares");
  }
  const updated = Date.now();
  const row = await env.DB.prepare(
    `INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?5)
     ON CONFLICT (sid) DO UPDATE SET blob = excluded.blob, updated_at = excluded.updated_at, expires_at = excluded.expires_at
     WHERE shares.owner = excluded.owner
     RETURNING updated_at, expires_at`,
  )
    .bind(sid, owner, blob, updated, expires)
    .first<{ updated_at: number; expires_at: number }>();
  // Someone else claimed the id between the read and the write.
  if (!row) throw new HttpError(403, "not_owner");
  return json({ id: sid, updatedAt: row.updated_at, expiresAt: row.expires_at * 1000 });
}

/** DELETE /v1/share/<id>. Only the token that made the page can end it. Deleting a page that is gone is fine. */
export async function deleteShare(env: Env, sid: string, owner: string): Promise<Response> {
  if (!SHARE_ID.test(sid)) throw new HttpError(404, "not_found");
  const r = await env.DB.prepare("DELETE FROM shares WHERE sid = ?1 AND owner = ?2").bind(sid, owner).run();
  return json({ deleted: (r.meta.changes ?? 0) > 0 });
}

/** GET /s/<id> and GET /s/<id>/data, with no auth: the page and its ciphertext. */
export async function handleShareRead(req: Request, env: Env, url: URL, now: number): Promise<Response> {
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  const asset = handleMapAsset(req, url);
  if (asset) return asset;
  const m = /^\/s\/([^/]+)(\/data)?\/?$/.exec(url.pathname);
  if (!m || !SHARE_ID.test(m[1])) throw new HttpError(404, "not_found");
  if (!m[2]) {
    // The page is the same for every id and reads nothing from the database.
    return new Response(req.method === "HEAD" ? null : pageHTML, { headers: await pageHeaders() });
  }
  const row = await env.DB.prepare("SELECT blob, updated_at, expires_at FROM shares WHERE sid = ?1 AND expires_at > ?2")
    .bind(m[1], now)
    .first<{ blob: string; updated_at: number; expires_at: number }>();
  if (!row) throw new HttpError(404, "share_not_found");
  return json({ v: 1, blob: row.blob, updatedAt: row.updated_at, expiresAt: row.expires_at * 1000 }, 200, SHARE_HEADERS);
}
