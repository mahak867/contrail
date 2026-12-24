// The HTTP API the app calls. Every route but /v1/info needs "Authorization: Bearer <token>".
// Nothing here logs request or response bodies.

import { fromBase64, wrapSecret } from "./crypto";
import type { Env } from "./env";
import { HttpError, authId, checkCors, clientIP, errorResponse, json, readJSON } from "./http";
import { check, limits, minuteLimit, minuteLimits } from "./ratelimit";
import { validateWatches } from "./schedule";
import { handleJobs } from "./jobs";
import { handleMod } from "./modqueue";
import { deleteShare, handleShareRead, putShare } from "./share";
import { bearerMatches, handlePhotoRead, handleSocial, socialFeatures } from "./social";
import { activityFeatures, afterSocialRequest } from "./activity";
import { handlePay, handlePlan, planFeatures } from "./plans";

/** Largest sync document (base64 of the sealed JSON). */
export const MAX_BLOB = 1_000_000;
const MAX_BODY = MAX_BLOB + 4_096;
const SMALL_BODY = 16_384;
export const API_VERSION = 1;

export function features(env: Env) {
  const domain = env.EMAIL_DOMAIN?.trim().toLowerCase() || null;
  return {
    sync: true,
    watch: Boolean(env.AERODATABOX_KEY || env.KEY_WRAP_SECRET),
    // The server has no key of its own: a device must share its AeroDataBox key for checks to run.
    watchNeedsKey: !env.AERODATABOX_KEY && Boolean(env.KEY_WRAP_SECRET),
    email: Boolean(domain),
    // Live pages (/s/<id>): always on, no setup.
    share: true,
    // Flight feed: on once the FEED_SECRET secret is set (see README.md, "Flight feed").
    ...socialFeatures(env),
    ...activityFeatures(env),
    // Contrail Premium: "off" until PLAN_MODE is set (docs/PREMIUM.md).
    ...planFeatures(env),
  };
}

export async function handleFetch(req: Request, env: Env, ctx?: ExecutionContext): Promise<Response> {
  try {
    const url = new URL(req.url);
    const isPage = url.pathname.startsWith("/s/");
    const isPhoto = url.pathname.startsWith("/ph/");
    checkCors(req, isPage || isPhoto);
    const now = Math.floor(Date.now() / 1000);
    const lim = limits(env);
    // Feed photos have their own, larger allowance (one feed page shows up to 20 of them), counted only when the
    // edge cache can't answer: a cached photo costs no D1 write and no D1 read.
    if (isPhoto) return await handlePhotoRead(req, env, url, clientIP(req), now, ctx);
    // Payment webhooks carry the provider's signature instead of a token, and are checked before D1 is touched. They come
    // in bursts from few addresses, so they don't share the per-IP allowance.
    if (url.pathname.startsWith("/v1/pay/")) return await handlePay(req, env, url, now);
    const isInfo = url.pathname === "/v1/info" && req.method === "GET";
    const isHelper = url.pathname.startsWith("/v1/jobs/") || url.pathname.startsWith("/v1/mod/");
    // A device request counts its IP and its key together below, all or nothing, so a refused one writes no row.
    const isDevice = url.pathname.startsWith("/v1/") && !isInfo && !isHelper;
    if (!isDevice) await minuteLimit(env.DB, env.IP_LIMITER, `ip:${clientIP(req)}`, lim.ipPerMinute, now);

    if (isInfo) {
      const domain = env.EMAIL_DOMAIN?.trim().toLowerCase() || null;
      return json({ api: API_VERSION, features: features(env), email: domain ? { local: env.EMAIL_LOCAL?.trim() || "trips", domain } : null });
    }
    if (isPage) return await handleShareRead(req, env, url, now);
    if (!url.pathname.startsWith("/v1/")) throw new HttpError(404, "not_found");

    // The background helper (oracle/) and the moderator use long secrets of their own, not device tokens.
    if (url.pathname.startsWith("/v1/jobs/")) {
      if (!env.FEED_SECRET || !env.JOBS_TOKEN) throw new HttpError(404, "not_found");
      if (!(await bearerMatches(req, env.JOBS_TOKEN))) throw new HttpError(401, "unauthorized");
      return await handleJobs(req, env, url, now);
    }
    if (url.pathname.startsWith("/v1/mod/")) {
      if (!env.FEED_SECRET || !env.MOD_TOKEN) throw new HttpError(404, "not_found");
      if (!(await bearerMatches(req, env.MOD_TOKEN))) throw new HttpError(401, "unauthorized");
      return await handleMod(req, env, url);
    }

    // A missing or malformed token is refused before D1 is touched.
    const id = await authId(req);
    await minuteLimits(env.DB, now, [
      [env.IP_LIMITER, `ip:${clientIP(req)}`, lim.ipPerMinute],
      [env.KEY_LIMITER, `id:${id}`, lim.keyPerMinute],
    ]);
    if (url.pathname.startsWith("/v1/social/")) return afterSocialRequest(env, req, ctx, await handleSocial(req, env, url, id, clientIP(req), now, ctx));
    if (url.pathname === "/v1/plan" || url.pathname.startsWith("/v1/plan/")) return await handlePlan(req, env, url, id, clientIP(req), now);
    const share = /^\/v1\/share\/([^/]+)$/.exec(url.pathname);
    if (share) {
      if (req.method === "PUT") return await putShare(env, share[1], id, await readJSON(req, SMALL_BODY), clientIP(req), now);
      if (req.method === "DELETE") return await deleteShare(env, share[1], id);
      throw new HttpError(405, "method_not_allowed");
    }
    const route = `${req.method} ${url.pathname}`;
    switch (route) {
      case "GET /v1/sync": return await getSync(env, id);
      case "PUT /v1/sync": return await putSync(env, id, await readJSON(req, MAX_BODY));
      case "DELETE /v1/data": return await deleteAll(env, id);
      case "PUT /v1/watch": return await putWatch(env, id, await readJSON(req, SMALL_BODY), now);
      case "PUT /v1/provider-key": return await putProviderKey(env, id, await readJSON(req, SMALL_BODY));
      case "DELETE /v1/provider-key": return await deleteProviderKey(env, id);
      case "GET /v1/feed": return await getFeed(env, id, url);
      case "PUT /v1/inbox": return await putInbox(env, id, await readJSON(req, SMALL_BODY), clientIP(req), now);
      case "GET /v1/inbox": return await getInbox(env, id);
      case "POST /v1/inbox/ack": return await ackInbox(env, id, await readJSON(req, SMALL_BODY));
      default: throw new HttpError(404, "not_found");
    }
  } catch (e) {
    if (e instanceof HttpError) return errorResponse(e);
    // Never echo internals or the payload.
    return json({ error: "server_error" }, 500);
  }
}

// MARK: Sync

async function getSync(env: Env, id: string): Promise<Response> {
  const row = await env.DB.prepare("SELECT version, updated_at, blob FROM sync_docs WHERE id = ?1").bind(id).first<{ version: number; updated_at: number; blob: string }>();
  if (!row) return json({ version: 0, updatedAt: null, blob: null });
  return json({ version: row.version, updatedAt: row.updated_at, blob: row.blob });
}

/** Compare-and-swap on the version: a device that missed another device's write gets 409 and the current copy. */
async function putSync(env: Env, id: string, body: Record<string, unknown>): Promise<Response> {
  const { baseVersion, blob } = body;
  if (typeof baseVersion !== "number" || !Number.isInteger(baseVersion) || baseVersion < 0) throw new HttpError(400, "bad_version");
  if (typeof blob !== "string" || blob.length === 0 || blob.length > MAX_BLOB) throw new HttpError(400, "bad_blob");
  const bytes = fromBase64(blob);
  // 12-byte nonce + 16-byte tag at least: anything shorter cannot be a sealed box.
  if (!bytes || bytes.length < 28) throw new HttpError(400, "bad_blob");
  const now = Date.now();
  const row =
    baseVersion === 0
      ? await env.DB.prepare("INSERT INTO sync_docs (id, version, updated_at, blob) VALUES (?1, 1, ?2, ?3) ON CONFLICT (id) DO NOTHING RETURNING version, updated_at")
          .bind(id, now, blob)
          .first<{ version: number; updated_at: number }>()
      : await env.DB.prepare("UPDATE sync_docs SET version = version + 1, updated_at = ?2, blob = ?3 WHERE id = ?1 AND version = ?4 RETURNING version, updated_at")
          .bind(id, now, blob, baseVersion)
          .first<{ version: number; updated_at: number }>();
  if (row) return json({ version: row.version, updatedAt: row.updated_at });
  const current = await env.DB.prepare("SELECT version, updated_at, blob FROM sync_docs WHERE id = ?1").bind(id).first<{ version: number; updated_at: number; blob: string }>();
  return json({ error: "conflict", version: current?.version ?? 0, updatedAt: current?.updated_at ?? null, blob: current?.blob ?? null }, 409);
}

/** Forgets everything stored for this sync key. */
async function deleteAll(env: Env, id: string): Promise<Response> {
  await env.DB.batch([
    env.DB.prepare("DELETE FROM sync_docs WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM watches WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM provider_keys WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM inbox_items WHERE id = ?1").bind(id),
    env.DB.prepare("DELETE FROM inboxes WHERE id = ?1").bind(id),
  ]);
  return json({ deleted: true });
}

// MARK: Flight checks

/** Replaces this key's watched flights. An empty list stops all checks. */
async function putWatch(env: Env, id: string, body: Record<string, unknown>, now: number): Promise<Response> {
  if (!features(env).watch) throw new HttpError(501, "watch_disabled");
  const list = validateWatches(body.flights, now);
  if (!list) throw new HttpError(400, "bad_flights");
  const stmts = [env.DB.prepare("DELETE FROM watches WHERE id = ?1").bind(id)];
  for (const w of list) {
    stmts.push(env.DB.prepare("INSERT INTO watches (id, fkey, dep, arr) VALUES (?1, ?2, ?3, ?4)").bind(id, w.key, w.dep, w.arr));
    // A new flight is checked on the next cron run; an existing one keeps its schedule and cache.
    stmts.push(
      env.DB.prepare(
        "INSERT INTO statuses (fkey, dep, arr, next_poll) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (fkey) DO UPDATE SET dep = excluded.dep, arr = excluded.arr",
      ).bind(w.key, w.dep, w.arr, now),
    );
  }
  await env.DB.batch(stmts);
  return json({ watching: list.map((w) => w.key) });
}

async function putProviderKey(env: Env, id: string, body: Record<string, unknown>): Promise<Response> {
  if (!env.KEY_WRAP_SECRET) throw new HttpError(501, "key_sharing_disabled");
  const key = body.key;
  if (typeof key !== "string" || !/^[A-Za-z0-9_-]{10,100}$/.test(key)) throw new HttpError(400, "bad_key");
  const wrapped = await wrapSecret(env.KEY_WRAP_SECRET, key, id);
  await env.DB.prepare("INSERT INTO provider_keys (id, wrapped) VALUES (?1, ?2) ON CONFLICT (id) DO UPDATE SET wrapped = excluded.wrapped").bind(id, wrapped).run();
  return json({ stored: true });
}

async function deleteProviderKey(env: Env, id: string): Promise<Response> {
  await env.DB.prepare("DELETE FROM provider_keys WHERE id = ?1").bind(id).run();
  return json({ deleted: true });
}

/**
 * One cheap call for a background refresh: the sync version (pull only when it moved), how many emails
 * wait, and every watched flight's cached status fetched after `since` (ms).
 */
async function getFeed(env: Env, id: string, url: URL): Promise<Response> {
  const sinceRaw = Number(url.searchParams.get("since") ?? "0");
  const since = Number.isFinite(sinceRaw) && sinceRaw > 0 ? Math.floor(sinceRaw) : 0;
  const [sync, inbox, statuses] = await env.DB.batch([
    env.DB.prepare("SELECT version, updated_at FROM sync_docs WHERE id = ?1").bind(id),
    env.DB.prepare("SELECT COUNT(*) AS n FROM inbox_items WHERE id = ?1").bind(id),
    env.DB.prepare(
      "SELECT s.fkey, s.fetched_at, s.changed_at, s.data FROM watches w JOIN statuses s ON s.fkey = w.fkey WHERE w.id = ?1 AND s.data IS NOT NULL AND s.fetched_at > ?2",
    ).bind(id, since),
  ]);
  const s = (sync.results as Array<{ version: number; updated_at: number }>)[0];
  return json({
    now: Date.now(),
    sync: s ? { version: s.version, updatedAt: s.updated_at } : null,
    inbox: (inbox.results as Array<{ n: number }>)[0]?.n ?? 0,
    statuses: (statuses.results as Array<{ fkey: string; fetched_at: number; changed_at: number; data: string }>).map((r) => ({
      key: r.fkey,
      fetchedAt: r.fetched_at,
      changedAt: r.changed_at,
      data: r.data,
    })),
  });
}

// MARK: Email inbox

async function putInbox(env: Env, id: string, body: Record<string, unknown>, ip: string, now: number): Promise<Response> {
  if (!features(env).email) throw new HttpError(501, "email_disabled");
  await check(env.DB, `inbox:${ip}`, limits(env).inboxPerHour, 3600, now);
  const { code, publicKey } = body;
  if (typeof code !== "string" || !/^[a-z2-7]{12}$/.test(code)) throw new HttpError(400, "bad_code");
  const pub = typeof publicKey === "string" ? fromBase64(publicKey) : null;
  if (!pub || pub.length !== 32) throw new HttpError(400, "bad_public_key");
  await env.DB.batch([
    env.DB.prepare("DELETE FROM inboxes WHERE id = ?1 AND code <> ?2").bind(id, code),
    env.DB.prepare(
      "INSERT INTO inboxes (code, id, public_key, created_at) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (code) DO UPDATE SET public_key = excluded.public_key WHERE inboxes.id = excluded.id",
    ).bind(code, id, publicKey, Date.now()),
  ]);
  const owner = await env.DB.prepare("SELECT id FROM inboxes WHERE code = ?1").bind(code).first<{ id: string }>();
  if (owner?.id !== id) throw new HttpError(409, "code_taken");
  const local = env.EMAIL_LOCAL?.trim() || "trips";
  return json({ address: `${local}+${code}@${env.EMAIL_DOMAIN!.trim().toLowerCase()}` });
}

async function getInbox(env: Env, id: string): Promise<Response> {
  const rows = await env.DB.prepare("SELECT item_id, received_at, box FROM inbox_items WHERE id = ?1 ORDER BY received_at LIMIT 50").bind(id).all<{ item_id: string; received_at: number; box: string }>();
  return json({ items: rows.results.map((r) => ({ id: r.item_id, receivedAt: r.received_at, box: JSON.parse(r.box) })) });
}

async function ackInbox(env: Env, id: string, body: Record<string, unknown>): Promise<Response> {
  const ids = body.ids;
  if (!Array.isArray(ids) || ids.length > 50 || !ids.every((x) => typeof x === "string" && /^[0-9a-f-]{36}$/.test(x))) throw new HttpError(400, "bad_ids");
  if (ids.length) await env.DB.batch(ids.map((x) => env.DB.prepare("DELETE FROM inbox_items WHERE id = ?1 AND item_id = ?2").bind(id, x)));
  return json({ deleted: ids.length });
}
