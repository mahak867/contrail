// The flight feed: a public feed of flight photos with captions, likes and comments, tied to Contrail flights.
// Off until the FEED_SECRET Worker secret is set (see README.md, "Flight feed").
//
// Accounts. Sign in with Apple needs the paid Apple Developer Program, so for now each device makes its own random
// 256-bit feed key and sends it as "Authorization: Bearer <64 hex>", exactly like sync and live pages. The server
// stores only SHA-256 of the token (account_keys.key_id) and never learns who you are; a display name is all
// others see. The feed key is not the sync key, so a public post is never linked to anyone's synced flights.
// account_keys.kind = "apple" is reserved for linking Sign in with Apple to the same account later.
//
//   PUT    /v1/social/me                  {displayName}  make or rename this device's account
//   GET    /v1/social/me                  the account
//   DELETE /v1/social/me                  delete the account and everything it posted
//   POST   /v1/social/uploads             {type, bytes, width, height, tint?}  → signed upload URLs
//   PUT    /v1/social/uploads/<id>?exp&sig  the photo's bytes (image/jpeg or image/webp)
//   PUT    /v1/social/uploads/<id>/thumb?exp&sig  the app's own thumbnail (media.ts)
//   GET    /v1/social/posts               ?scope=all|following|mine &author= &routes=LHR-DEL,… &before= &limit=
//   POST   /v1/social/posts               {caption, photoId?, flight?}
//   GET    /v1/social/posts/<id>          one post
//   DELETE /v1/social/posts/<id>          your own post
//   PUT    /v1/social/posts/<id>/like     like; DELETE to unlike
//   GET    /v1/social/posts/<id>/comments ?after=
//   POST   /v1/social/posts/<id>/comments {text}
//   DELETE /v1/social/comments/<id>       your own comment, or one on your post
//   POST   /v1/social/reports             {kind: post|comment|account, id, reason, note?} (account: its avatar and bio)
//   PUT    /v1/social/follows/<account>   follow; DELETE to stop; GET /v1/social/follows lists them
//   PUT    /v1/social/blocks/<account>    block; DELETE to unblock; GET /v1/social/blocks lists them
//   POST   /v1/social/links               a code another browser or phone can join this account with (links.ts)
//   GET    /ph/<photo>/<full|thumb>?exp&sig  a photo, no auth (signed URLs from the posts above)
//
// A new post, comment or upload ticket may carry an Idempotency-Key header; a repeat with the same key within 24 hours
// gets the first answer back instead of a second post or comment (idempotency.ts).
//
// Built for the free plans (README.md, "Scaling the flight feed"): every list is a keyset page on an index
// (migrations/0004_feed_scale.sql) with a hard size cap, counters change by one in the same batch as the row they
// count, and the first page of "Everyone" and the photos are served from the edge cache when it is available.

import { sha256Hex } from "./crypto";
import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { enqueue, enqueuePostChecks, holdAvatarStatement, profileJobTargets } from "./jobs";
import { declaredSizeProblem, etagMatches, photoETag, photoShapeProblem, photoTint, putClientThumb, thumbUploadURL } from "./media";
import { checkText, cleanText, reportThreshold } from "./moderation";
import {
  ID,
  MAX_PHOTO_BYTES,
  MAX_PHOTO_PIXELS,
  MAX_PHOTO_SIDE,
  MIN_PHOTO_SIDE,
  PHOTO_EDGE_SECONDS,
  PHOTO_TYPES,
  READ_TTL,
  UPLOAD_TTL,
  deletePhoto,
  deletePhotos,
  forgetCachedPhoto,
  getBytes,
  looksLike,
  newId,
  putBytes,
  readPath,
  sameHex,
  signRead,
  signUpload,
  storageKind,
} from "./photos";
import { type Rule, add, configured, current, enforce, minuteLimit, retryAfter } from "./ratelimit";
import { handleRanking } from "./ranking";
import { accountActivityDeletes, blockActivity, captionActivity, commentActivity, followActivity, handleActivity, likeActivity } from "./activity";
import { handleProfiles } from "./profiles";
import { type Claim, idempotencyKey, once } from "./idempotency";
import { isPremium, planAccountFor, planDeletes, premiumColumn, premiumMark } from "./plans";
import { accountLinkDeletes, expiredLinkCodes, handleLinks } from "./links";

const SMALL_BODY = 16_384;
export const MAX_CAPTION = 500;
export const MAX_COMMENT = 300;
export const MAX_NAME = 30;
/** Posts per page when the app doesn't say, and the most it may ask for. */
export const PAGE_SIZE = 20;
export const MAX_PAGE_SIZE = 50;
/** Comments per page. */
export const COMMENTS_PAGE = 50;
/** Routes one "Your routes" request may name (each read in both directions). */
export const MAX_ROUTES = 40;
/** Accounts one person may follow, and block. Both lists are read on every feed page, so both are capped. */
export const MAX_FOLLOWS = 1000;
export const MAX_BLOCKS = 1000;
/** Uploads that aren't in a post yet, per account. */
export const MAX_UNPOSTED_UPLOADS = 10;
/** Rows one cron run may clean up per kind, so a run stays inside the free plan's CPU and query limits. */
export const CLEANUP_BATCH = 50;
export const CLEANUP_ROWS = 500;

/**
 * Defaults for the feed's rate limits. Each can be overridden with a Worker variable RATE_<NAME>
 * (postsPerHourPerIp → RATE_POSTS_PER_HOUR_PER_IP). Per-IP limits are higher than per-account ones because many
 * people can share one IP (mobile carriers, offices, schools).
 */
export const SOCIAL_LIMITS = {
  /** New accounts per hour from one IP. */
  accountsPerHour: 5,
  postsPerHour: 10,
  postsPerDay: 30,
  /** With Contrail Premium (docs/PREMIUM.md). */
  premiumPostsPerHour: 30,
  premiumPostsPerDay: 100,
  postsPerHourPerIp: 60,
  uploadsPerHour: 20,
  premiumUploadsPerHour: 40,
  uploadsPerHourPerIp: 120,
  commentsPerHour: 60,
  commentsPerHourPerIp: 300,
  /** Likes and unlikes. */
  likesPerHour: 300,
  likesPerHourPerIp: 1500,
  reportsPerDay: 20,
  reportsPerDayPerIp: 100,
  /** Follows, blocks and undoing either. */
  followsPerHour: 60,
  followsPerHourPerIp: 300,
  /** Photo reads per minute from one IP that miss the edge cache (a feed page shows up to 20 photos). */
  photoReadsPerMinute: 600,
  /**
   * D1 rows one account's "Following" pages may read in a day on the per-followee path (see queryPage). About 35 to
   * 80 of the dearest pages (1,000 quiet follows), hundreds for most people; 4% of the free plan's 5 million a day.
   */
  feedRowsPerDay: 200_000,
};

/** SOCIAL_LIMITS with the Worker's RATE_* overrides. */
export function socialLimits(env: Env): typeof SOCIAL_LIMITS {
  return configured(env, SOCIAL_LIMITS);
}

/** Seconds the first page of "Everyone" stays in the edge cache: FEED_CACHE_SECONDS, default 30, 0 = off, at most 300. */
export function feedCacheSeconds(env: Env): number {
  const raw = env.FEED_CACHE_SECONDS?.trim();
  if (!raw) return 30;
  const n = Number(raw);
  return Number.isInteger(n) && n >= 0 ? Math.min(n, 300) : 30;
}

/** The Worker's edge cache, or null where there is none. On a workers.dev address it accepts writes but never hits. */
export function edgeCache(): Cache | null {
  return typeof caches === "undefined" ? null : caches.default;
}

/** Runs `work` after the response when the runtime allows it, otherwise waits for it. */
export async function later(ctx: ExecutionContext | undefined, work: Promise<unknown>): Promise<void> {
  if (ctx) ctx.waitUntil(work.catch(() => undefined));
  else await work.catch(() => undefined);
}

export function socialFeatures(env: Env) {
  const on = Boolean(env.FEED_SECRET);
  return { social: on, socialPhotos: on ? storageKind(env) : null, socialJobs: on && Boolean(env.JOBS_TOKEN) };
}

export interface Account {
  account_id: string;
  display_name: string;
  status: string;
  created_at: number;
  /** Unix seconds; see src/plans.ts. */
  premium_until: number;
  show_badge: number;
}

/** The device's feed account. One a purchase made that has no name yet counts as none (planAccountFor finds it). */
export async function accountFor(env: Env, keyId: string): Promise<Account | null> {
  return env.DB.prepare(
    `SELECT a.account_id, a.display_name, a.status, a.created_at, a.premium_until, a.show_badge FROM account_keys k JOIN accounts a ON a.account_id = k.account_id
     WHERE k.key_id = ?1 AND a.status <> 'unnamed'`,
  )
    .bind(keyId)
    .first<Account>();
}

async function requireAccount(env: Env, keyId: string): Promise<Account> {
  const a = await accountFor(env, keyId);
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active") throw new HttpError(403, "account_suspended");
  return a;
}

/** One action's limits, per account and per IP, counted in one D1 batch. */
function limitAction(env: Env, now: number, rules: Rule[]): Promise<void> {
  return enforce(env.DB, now, rules);
}

export function accountJSON(a: Account) {
  return { id: a.account_id, displayName: a.display_name, createdAt: a.created_at, signIn: ["device"] };
}

// MARK: Routing

export async function handleSocial(
  req: Request,
  env: Env,
  url: URL,
  keyId: string,
  ip: string,
  now: number,
  ctx?: ExecutionContext,
): Promise<Response> {
  if (!env.FEED_SECRET) throw new HttpError(501, "social_disabled");
  const secret = env.FEED_SECRET;
  const origin = url.origin;
  const path = url.pathname.slice("/v1/social".length);
  const m = req.method;
  let r: RegExpExecArray | null;
  if (path === "/me/profile" || path.startsWith("/profiles/")) return handleProfiles(req, env, url, path, keyId, ip, now, ctx);
  if (path === "/links" || path.startsWith("/links/")) return handleLinks(req, env, secret, path, keyId, ip, now);

  if (path === "/me") {
    if (m === "GET") {
      const a = await accountFor(env, keyId);
      if (!a) throw new HttpError(404, "no_account");
      return json({ account: accountJSON(a) });
    }
    if (m === "PUT") return putMe(env, keyId, await readJSON(req, SMALL_BODY), ip, now);
    if (m === "DELETE") return deleteMe(env, keyId);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path === "/uploads" && m === "POST") {
    const a = await requireAccount(env, keyId);
    return once(env, a.account_id, idempotencyKey(req), "upload", now,
      async (claim) => newUpload(env, secret, origin, a, await readJSON(req, SMALL_BODY), ip, now, claim),
      (r: { photoId: string }) => replayUpload(env, secret, origin, a, r.photoId, now));
  }
  if ((r = /^\/uploads\/([^/]+)$/.exec(path)) && m === "PUT") {
    // Refuse an oversize or wrongly typed photo before touching D1 or reading a byte of it.
    precheckUpload(req);
    return putUpload(req, env, secret, url, r[1], await requireAccount(env, keyId), now);
  }
  if ((r = /^\/uploads\/([^/]+)\/thumb$/.exec(path)) && m === "PUT") return putClientThumb(req, env, secret, url, r[1], () => requireAccount(env, keyId), now);

  const ranked = await handleRanking(env, url, path, m, keyId, ctx);
  if (ranked) return ranked;
  if (path === "/posts") {
    if (m === "GET") return listPosts(env, secret, origin, url, await viewerId(env, keyId), now, ctx);
    if (m === "POST") {
      const a = await requireAccount(env, keyId);
      return once(env, a.account_id, idempotencyKey(req), "post", now,
        async (claim) => createPost(env, secret, origin, a, await readJSON(req, SMALL_BODY), ip, now, claim),
        (r: { postId: string }) => replayPost(env, secret, origin, a, r.postId, now));
    }
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)$/.exec(path))) {
    if (m === "GET") return getPost(env, secret, origin, r[1], await viewerId(env, keyId), now);
    if (m === "DELETE") return deletePost(env, r[1], await requireAccount(env, keyId));
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)\/like$/.exec(path))) {
    if (m === "PUT" || m === "DELETE") return like(env, r[1], await requireAccount(env, keyId), m === "PUT", ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)\/comments$/.exec(path))) {
    if (m === "GET") return listComments(env, r[1], url, await viewerId(env, keyId));
    if (m === "POST") {
      const a = await requireAccount(env, keyId);
      const postId = r[1];
      return once(env, a.account_id, idempotencyKey(req), `comment:${postId}`, now,
        async (claim) => addComment(env, postId, a, await readJSON(req, SMALL_BODY), ip, now, claim),
        async (stored: { comment: unknown }) => json({ comment: stored.comment }));
    }
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/comments\/([^/]+)$/.exec(path)) && m === "DELETE") return deleteComment(env, r[1], await requireAccount(env, keyId));
  if (path === "/reports" && m === "POST") return report(env, await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), ip, now, url.origin);

  if (path === "/follows" && m === "GET") return listRelations(env, "follows", await requireAccount(env, keyId));
  if (path === "/blocks" && m === "GET") return listRelations(env, "blocks", await requireAccount(env, keyId));
  if ((r = /^\/(follows|blocks)\/([^/]+)$/.exec(path))) {
    const kind = r[1] as "follows" | "blocks";
    if (m === "PUT") return relate(env, kind, await requireAccount(env, keyId), r[2], ip, now);
    if (m === "DELETE") return unrelate(env, kind, await requireAccount(env, keyId), r[2], ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path.startsWith("/activity") || path === "/push") return handleActivity(req, env, url, path, keyId);
  throw new HttpError(404, "not_found");
}

/** The reader's account id, or "" when this device has no account yet (reading the feed needs none). */
export async function viewerId(env: Env, keyId: string): Promise<string> {
  const a = await accountFor(env, keyId);
  return a && a.status === "active" ? a.account_id : "";
}

// MARK: Account

export async function cleanName(raw: unknown): Promise<string> {
  const name = cleanText(raw, MAX_NAME);
  if (!name || name.includes("\n") || [...name].length < 2) throw new HttpError(400, "bad_name");
  const check = await checkText(name);
  if (check.blocked || check.masked > 0 || check.hasLink) throw new HttpError(400, "name_not_allowed");
  return name;
}

async function putMe(env: Env, keyId: string, body: Record<string, unknown>, ip: string, now: number): Promise<Response> {
  const name = await cleanName(body.displayName);
  const existing = await accountFor(env, keyId);
  if (existing) {
    if (existing.status !== "active") throw new HttpError(403, "account_suspended");
    await env.DB.prepare("UPDATE accounts SET display_name = ?2 WHERE account_id = ?1").bind(existing.account_id, name).run();
    return json({ account: accountJSON({ ...existing, display_name: name }) });
  }
  await limitAction(env, now, [[`acct:${ip}`, socialLimits(env).accountsPerHour, 3600]]);
  // A device that bought Premium first already has an account: this gives it its name.
  const unnamed = await planAccountFor(env, keyId);
  if (unnamed) {
    await env.DB.prepare("UPDATE accounts SET display_name = ?2, status = 'active' WHERE account_id = ?1 AND status = 'unnamed'").bind(unnamed.account_id, name).run();
    return json({ account: accountJSON((await accountFor(env, keyId))!) });
  }
  const a: Account = { account_id: newId(), display_name: name, status: "active", created_at: Date.now(), premium_until: 0, show_badge: 1 };
  await env.DB.batch([
    env.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, ?2, ?3, 'active')").bind(a.account_id, name, a.created_at),
    env.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'device', ?3)").bind(keyId, a.account_id, a.created_at),
  ]);
  return json({ account: accountJSON(a) });
}

/** Deletes the account with its posts, photos, comments, likes, follows, blocks, reports and stored replies. */
export async function deleteAccount(env: Env, accountId: string): Promise<void> {
  const photos = await env.DB.prepare("SELECT photo_id, storage FROM photos WHERE owner = ?1").bind(accountId).all<{ photo_id: string; storage: string }>();
  await deletePhotos(env, photos.results);
  const posts = "SELECT post_id FROM posts WHERE author = ?1";
  // Every statement reads through an index (account, author, post or reporter), so this costs about as many rows
  // as the account made, not a scan of the whole feed.
  await env.DB.batch([
    // Counts on other people's posts first, while the likes and comments are still there.
    env.DB.prepare("UPDATE posts SET like_count = MAX(0, like_count - 1) WHERE post_id IN (SELECT post_id FROM likes WHERE account_id = ?1)").bind(accountId),
    env.DB.prepare(
      `UPDATE posts SET comment_count = MAX(0, comment_count -
         (SELECT COUNT(*) FROM comments c WHERE c.post_id = posts.post_id AND c.author = ?1 AND c.status = 'visible'))
       WHERE post_id IN (SELECT post_id FROM comments WHERE author = ?1 AND status = 'visible')`,
    ).bind(accountId),
    env.DB.prepare("DELETE FROM likes WHERE account_id = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM likes WHERE post_id IN (${posts})`).bind(accountId),
    env.DB.prepare(
      `DELETE FROM reports WHERE kind = 'comment' AND target IN (SELECT comment_id FROM comments WHERE author = ?1 OR post_id IN (${posts}))`,
    ).bind(accountId),
    env.DB.prepare("DELETE FROM comments WHERE author = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM comments WHERE post_id IN (${posts})`).bind(accountId),
    env.DB.prepare("DELETE FROM reports WHERE reporter = ?1").bind(accountId),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'post' AND target IN (${posts})`).bind(accountId),
    env.DB.prepare(`DELETE FROM jobs WHERE target IN (${posts}) OR target IN (SELECT 'thumb:' || post_id FROM posts WHERE author = ?1)`).bind(accountId),
    env.DB.prepare("DELETE FROM jobs WHERE target IN (?1, ?2)").bind(...profileJobTargets(accountId)),
    env.DB.prepare("DELETE FROM reports WHERE kind = 'account' AND target = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM posts WHERE author = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM follows WHERE follower = ?1 OR followee = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 OR blocked = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM account_keys WHERE account_id = ?1").bind(accountId),
    // Stored replies to repeated requests hold the account's own comments and name (src/idempotency.ts).
    env.DB.prepare("DELETE FROM idempotency WHERE account_id = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM accounts WHERE account_id = ?1").bind(accountId),
    ...accountActivityDeletes(env, accountId),
    ...planDeletes(env, accountId),
    ...accountLinkDeletes(env, accountId),
  ]);
}

async function deleteMe(env: Env, keyId: string): Promise<Response> {
  const a = await planAccountFor(env, keyId);
  if (a) await deleteAccount(env, a.account_id);
  return json({ deleted: Boolean(a) });
}

// MARK: Photos

async function newUpload(env: Env, secret: string, origin: string, a: Account, body: Record<string, unknown>, ip: string, now: number, claim: Claim | null = null): Promise<Response> {
  const { type, bytes, width, height } = body;
  if (typeof type !== "string" || !(PHOTO_TYPES as readonly string[]).includes(type)) throw new HttpError(400, "bad_type");
  if (typeof bytes !== "number" || !Number.isInteger(bytes) || bytes < 100 || bytes > MAX_PHOTO_BYTES) throw new HttpError(400, "bad_size");
  for (const d of [width, height]) {
    if (typeof d !== "number" || !Number.isInteger(d) || d < MIN_PHOTO_SIDE || d > MAX_PHOTO_SIDE) throw new HttpError(400, "bad_dimensions");
  }
  if ((width as number) * (height as number) > MAX_PHOTO_PIXELS) throw new HttpError(400, "bad_dimensions");
  const odd = photoShapeProblem(width as number, height as number);
  if (odd) throw new HttpError(400, odd);
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`upl:${a.account_id}`, isPremium(env, a.premium_until, now) ? lim.premiumUploadsPerHour : lim.uploadsPerHour, 3600],
    [`upl:ip:${ip}`, lim.uploadsPerHourPerIp, 3600],
  ]);
  const pending = await env.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE owner = ?1 AND status IN ('pending', 'uploaded')")
    .bind(a.account_id)
    .first<{ n: number }>();
  if ((pending?.n ?? 0) >= MAX_UNPOSTED_UPLOADS) throw new HttpError(429, "too_many_uploads");
  const id = newId();
  const insert = env.DB.prepare(
    "INSERT INTO photos (photo_id, owner, status, content_type, bytes, width, height, storage, created_at, tint) VALUES (?1, ?2, 'pending', ?3, ?4, ?5, ?6, ?7, ?8, ?9)",
  ).bind(id, a.account_id, type, bytes, width, height, storageKind(env), now, photoTint(body.tint));
  await env.DB.batch(claim ? [insert, ...claim.done({ photoId: id })] : [insert]);
  return uploadTicket(secret, origin, a, id, now);
}

async function uploadTicket(secret: string, origin: string, a: Account, id: string, now: number): Promise<Response> {
  const exp = now + UPLOAD_TTL;
  const sig = await signUpload(secret, id, a.account_id, exp);
  return json({ photoId: id, uploadURL: `${origin}/v1/social/uploads/${id}?exp=${exp}&sig=${sig}`, thumbUploadURL: thumbUploadURL(origin, id, exp, sig), expiresAt: exp * 1000 });
}

/**
 * A repeated upload ticket: the same photo with freshly signed URLs while it still waits for its bytes. Once the
 * bytes are in (or the photo is gone) the old ticket is no use, and null has the request make a new one.
 */
async function replayUpload(env: Env, secret: string, origin: string, a: Account, photoId: string, now: number): Promise<Response | null> {
  const row = await env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(photoId).first<{ owner: string; status: string }>();
  if (!row || row.owner !== a.account_id || row.status !== "pending") return null;
  return uploadTicket(secret, origin, a, photoId, now);
}

function uploadType(req: Request): string {
  return (req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim();
}

/** Checks a photo upload's headers before anything else: a declared size over the cap or a type we never accept. */
export function precheckUpload(req: Request): void {
  const declared = req.headers.get("content-length");
  if (declared !== null && (!/^\d+$/.test(declared) || Number(declared) > MAX_PHOTO_BYTES)) throw new HttpError(413, "too_large");
  if (!(PHOTO_TYPES as readonly string[]).includes(uploadType(req))) throw new HttpError(415, "wrong_type");
}

async function putUpload(req: Request, env: Env, secret: string, url: URL, id: string, a: Account, now: number): Promise<Response> {
  if (!ID.test(id)) throw new HttpError(404, "not_found");
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signUpload(secret, id, a.account_id, exp))) throw new HttpError(403, "bad_signature");
  const row = await env.DB.prepare("SELECT owner, status, content_type, storage, width, height FROM photos WHERE photo_id = ?1")
    .bind(id)
    .first<{ owner: string; status: string; content_type: string; storage: string; width: number; height: number }>();
  if (!row || row.owner !== a.account_id) throw new HttpError(404, "not_found");
  if (row.status !== "pending") throw new HttpError(409, "already_uploaded");
  const type = uploadType(req);
  if (type !== row.content_type) throw new HttpError(415, "wrong_type");
  // Streams at most MAX_PHOTO_BYTES and stops there, whatever Content-Length said (or if it said nothing).
  const bytes = await readBody(req, MAX_PHOTO_BYTES);
  if (!looksLike(type, bytes)) throw new HttpError(400, "not_an_image");
  const mismatch = declaredSizeProblem(type, bytes, row);
  if (mismatch) throw new HttpError(400, mismatch);
  await putBytes(env, row.storage, id, "full", type, bytes);
  await env.DB.prepare("UPDATE photos SET status = 'uploaded', bytes = ?2 WHERE photo_id = ?1").bind(id, bytes.byteLength).run();
  await enqueue(env, "thumbnail", id, now);
  return json({ photoId: id, bytes: bytes.byteLength });
}

/**
 * Headers for a photo. Its URL is signed and stops working at `exp`, and the bytes behind a photo id never change,
 * so the app may keep it until then without asking again ("immutable"). "private": shared caches go through the
 * Worker's own edge cache instead, which keeps a removed photo around for minutes, not hours.
 */
export function photoHeaders(contentType: string, exp: number, now: number): Record<string, string> {
  const maxAge = Math.max(0, Math.min(exp - now, 2 * READ_TTL));
  return {
    "content-type": contentType,
    "cache-control": `private, max-age=${maxAge}, immutable`,
    "x-content-type-options": "nosniff",
    "content-security-policy": "default-src 'none'",
    "cross-origin-resource-policy": "same-origin",
    "referrer-policy": "no-referrer",
  };
}

/**
 * GET /ph/<id>/<full|thumb>?exp&sig. No auth: the signature is the permission. A valid request is answered from the
 * edge cache when it can be (no D1 read, no rate-limit write); only a miss reads D1 and counts against the per-IP
 * photo allowance.
 */
export async function handlePhotoRead(req: Request, env: Env, url: URL, ip: string, now: number, ctx?: ExecutionContext): Promise<Response> {
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  if (!env.FEED_SECRET) throw new HttpError(404, "not_found");
  const m = /^\/ph\/([^/]+)\/(full|thumb)$/.exec(url.pathname);
  if (!m || !ID.test(m[1])) throw new HttpError(404, "not_found");
  const [, id, variant] = m;
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signRead(env.FEED_SECRET, id, variant, exp))) throw new HttpError(403, "bad_signature");
  // The app already has these bytes (they never change): no cache lookup, no D1 read, no rate-limit write.
  const etag = photoETag(id, variant);
  if (etagMatches(req, etag)) return new Response(null, { status: 304, headers: { etag, "cache-control": photoHeaders("", exp, now)["cache-control"] } });

  // One cache entry per photo and variant, whatever the URL's expiry: the signature was checked above.
  const cache = edgeCache();
  const key = new Request(`${url.origin}/ph-cache/${id}/${variant}`);
  const cached = cache ? await cache.match(key) : undefined;
  if (cached) {
    const type = cached.headers.get("content-type") ?? "image/jpeg";
    if (req.method === "HEAD") await cached.body?.cancel();
    return new Response(req.method === "HEAD" ? null : cached.body, { headers: { ...photoHeaders(type, exp, now), etag, "x-photo-cache": "hit" } });
  }

  await minuteLimit(env.DB, env.PHOTO_LIMITER, `ph:${ip}`, socialLimits(env).photoReadsPerMinute, now);
  const row = await env.DB.prepare("SELECT status, content_type, storage, has_thumb FROM photos WHERE photo_id = ?1")
    .bind(id)
    .first<{ status: string; content_type: string; storage: string; has_thumb: number }>();
  // "held": an avatar waiting for a moderator (src/jobs.ts holdAvatarStatement).
  if (!row || row.status === "pending" || row.status === "held" || (variant === "thumb" && !row.has_thumb)) throw new HttpError(404, "not_found");
  const bytes = await getBytes(env, row.storage, id, variant as "full" | "thumb");
  if (!bytes) throw new HttpError(404, "not_found");
  const type = variant === "thumb" ? "image/jpeg" : row.content_type;
  if (cache) {
    const copy = new Response(bytes, { headers: { "content-type": type, "cache-control": `public, max-age=${PHOTO_EDGE_SECONDS}` } });
    await later(ctx, cache.put(key, copy));
  }
  return new Response(req.method === "HEAD" ? null : bytes, { headers: { ...photoHeaders(type, exp, now), etag, "x-photo-cache": "miss" } });
}


// MARK: Posts

export interface FlightTag {
  number: string;
  airline: string | null;
  from: string;
  to: string;
  date: string;
  aircraft: string | null;
  registration: string | null;
}

/** Validates the flight a post is about. Null when the post has none; throws when it is malformed. */
export function parseFlight(raw: unknown): FlightTag | null {
  if (raw == null) return null;
  if (typeof raw !== "object" || Array.isArray(raw)) throw new HttpError(400, "bad_flight");
  const f = raw as Record<string, unknown>;
  const number = typeof f.number === "string" ? f.number.trim().toUpperCase().replace(/\s+/g, " ") : "";
  const from = typeof f.from === "string" ? f.from.trim().toUpperCase() : "";
  const to = typeof f.to === "string" ? f.to.trim().toUpperCase() : "";
  const date = typeof f.date === "string" ? f.date : "";
  if (!/^[A-Z0-9]{2,3} ?\d{1,4}[A-Z]?$/.test(number)) throw new HttpError(400, "bad_flight");
  if (!/^[A-Z]{3}$/.test(from) || !/^[A-Z]{3}$/.test(to) || from === to) throw new HttpError(400, "bad_flight");
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date) || Number.isNaN(Date.parse(date + "T00:00:00Z"))) throw new HttpError(400, "bad_flight");
  const opt = (v: unknown, max: number): string | null => {
    if (v == null || v === "") return null;
    const t = cleanText(v, max);
    if (t === null || t.includes("\n")) throw new HttpError(400, "bad_flight");
    return t;
  };
  const registration = opt(f.registration, 10);
  if (registration && !/^[A-Za-z0-9-]{2,10}$/.test(registration)) throw new HttpError(400, "bad_flight");
  return { number, airline: opt(f.airline, 60), from, to, date, aircraft: opt(f.aircraft, 60), registration: registration?.toUpperCase() ?? null };
}

export interface PostRow {
  post_id: string;
  author: string;
  author_name: string;
  caption: string;
  photo_id: string | null;
  flight_number: string | null;
  airline: string | null;
  dep: string | null;
  arr: string | null;
  flight_date: string | null;
  aircraft: string | null;
  registration: string | null;
  status: string;
  like_count: number;
  comment_count: number;
  created_at: number;
  width: number | null;
  height: number | null;
  has_thumb: number | null;
  tint: string | null;
  /** The author's profile photo, if they set one (rows from an older edge cache don't have these). */
  author_avatar?: string | null;
  author_avatar_thumb?: number | null;
  /** Unix seconds until which the author's Premium mark shows; 0 when they have none or hide it. */
  author_premium?: number;
  liked: number;
}

export async function postJSON(row: PostRow, viewer: string, secret: string, origin: string, now: number) {
  return {
    id: row.post_id,
    author: { id: row.author, displayName: row.author_name, avatar: await authorAvatar(row, secret, origin, now), ...premiumMark(row.author_premium, now) },
    caption: row.caption,
    flight: row.flight_number
      ? { number: row.flight_number, airline: row.airline, from: row.dep, to: row.arr, date: row.flight_date, aircraft: row.aircraft, registration: row.registration }
      : null,
    photo:
      row.photo_id && row.width && row.height
        ? {
            url: origin + (await readPath(secret, row.photo_id, "full", now)),
            // No thumbnail until the background helper makes one (or ever, without it): the app shows the full photo.
            thumbURL: row.has_thumb ? origin + (await readPath(secret, row.photo_id, "thumb", now)) : null,
            width: row.width,
            height: row.height,
            tint: row.tint ?? null,
          }
        : null,
    likes: row.like_count,
    comments: row.comment_count,
    likedByMe: row.liked === 1,
    mine: viewer !== "" && row.author === viewer,
    // Only ever "held" on your own posts: everyone else sees visible posts only.
    status: row.status,
    createdAt: row.created_at,
  };
}


export type PostOut = Awaited<ReturnType<typeof postJSON>>;

/** The author's profile photo as signed URLs, so a post card can show their face; null for the app's initial. */
async function authorAvatar(row: PostRow, secret: string, origin: string, now: number) {
  if (!row.author_avatar) return null;
  return {
    url: origin + (await readPath(secret, row.author_avatar, "full", now)),
    thumbURL: row.author_avatar_thumb ? origin + (await readPath(secret, row.author_avatar, "thumb", now)) : null,
  };
}

const POST_COLUMNS = `p.post_id, p.author, a.display_name AS author_name, p.caption, p.photo_id, p.flight_number, p.airline, p.dep, p.arr,
  p.flight_date, p.aircraft, p.registration, p.status, p.like_count, p.comment_count, p.created_at,
  ph.width, ph.height, ph.has_thumb, ph.tint, pf.avatar_photo_id AS author_avatar, av.has_thumb AS author_avatar_thumb,
  ${premiumColumn("a")} AS author_premium`;
// Each join is on a primary key, so the author's profile photo costs two lookups per post and no scan.
const POST_FROM = `FROM posts p JOIN accounts a ON a.account_id = p.author LEFT JOIN photos ph ON ph.photo_id = p.photo_id
  LEFT JOIN profiles pf ON pf.account_id = p.author LEFT JOIN photos av ON av.photo_id = pf.avatar_photo_id`;
/** The post columns plus `liked` for the reader (one ? for the reader's id, or none with `withViewer` false). */
export function postSelect(withViewer: boolean): string {
  const liked = withViewer ? "EXISTS (SELECT 1 FROM likes l WHERE l.post_id = p.post_id AND l.account_id = ?)" : "0";
  return `SELECT ${POST_COLUMNS}, ${liked} AS liked ${POST_FROM}`;
}
const POST_SELECT = postSelect(true);

/** Posts this reader may see: visible ones (and their own unless removed), none from people blocked either way. */
const POST_VISIBLE = `a.status = 'active'
  AND (p.status = 'visible' OR (p.author = ? AND p.status <> 'removed'))
  AND p.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?)
  AND p.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)`;

export interface Cursor {
  t: number;
  id: string;
}

export function parseCursor(raw: string | null): Cursor | null {
  if (!raw) return null;
  const m = /^(\d{1,15})_([A-Za-z0-9_-]{22})$/.exec(raw);
  return m ? { t: Number(m[1]), id: m[2] } : null;
}

function cursorOf(createdAt: number, id: string): string {
  return `${createdAt}_${id}`;
}

/** SQL text and its parameters, appended left to right so every ? lines up with its value. */
class Sql {
  text = "";
  params: unknown[] = [];
  add(text: string, ...params: unknown[]): this {
    this.text += text;
    this.params.push(...params);
    return this;
  }
  append(other: Sql): this {
    return this.add(other.text, ...other.params);
  }
}

export type FeedScope = "all" | "following" | "mine";

export interface FeedFilter {
  scope: FeedScope;
  /** Only this author's posts. */
  author: string | null;
  /** "LHR-DEL" strings, both directions already included. */
  routes: string[] | null;
  /** Posts strictly older than this. */
  cursor: Cursor | null;
  n: number;
  /** "Following" only: read it by walking this many of the newest posts (see visibleIds); unset or 0 reads per followee. */
  window?: number;
}

/** Newest posts the "Following" walk looks through before it falls back to reading each followed account. */
export const FOLLOWING_WINDOW = 500;
/** The walk is tried only for readers who follow at least this many accounts; below it the per-account read is cheap. */
export const FOLLOWING_WALK_MIN = 20;

const NEWEST_FIRST = "ORDER BY q.created_at DESC, q.post_id DESC";

/**
 * `author` is not blocked by the reader and hasn't blocked them. Most people block nobody, so the two lists are first
 * checked for being empty (two lookups, once per query) and probed per post only when they aren't.
 */
function notBlocked(viewer: string, author: string): Sql {
  return new Sql().add(
    ` AND ((NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?) AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocked = ?))` +
      ` OR (${author} NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND ${author} NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)))`,
    viewer, viewer, viewer, viewer,
  );
}

/** Conditions on posts `q` that every branch of a page shares. `skip` leaves out the one its driving loop already applies. */
function postConditions(viewer: string, f: FeedFilter, opts: { skip?: "routes" | "following"; blocks?: boolean } = {}): Sql {
  // A lookup per post, not EXISTS: once D1 has table statistics (ANALYZE), EXISTS lets the planner build a bloom
  // filter over the whole accounts table on every page, thousands of rows read for 20 posts. See LOADTEST.md.
  const s = new Sql();
  s.add(" AND (SELECT x.status FROM accounts x WHERE x.account_id = q.author) = 'active'");
  if (viewer && opts.blocks !== false) s.append(notBlocked(viewer, "q.author"));
  if (f.author) s.add(" AND q.author = ?", f.author);
  if (f.scope === "following" && opts.skip !== "following") s.add(" AND q.author IN (SELECT followee FROM follows WHERE follower = ?)", viewer);
  if (f.routes && opts.skip !== "routes") s.add(" AND (q.dep || '-' || q.arr) IN (SELECT value FROM json_each(?))", JSON.stringify(f.routes));
  // A row-value comparison, so the index seeks straight to the cursor instead of reading every newer post.
  if (f.cursor) s.add(" AND (q.created_at, q.post_id) < (?, ?)", f.cursor.t, f.cursor.id);
  return s;
}

/**
 * Row ids of the visible posts on one page. Each shape reads through an index in feed order and stops after about n
 * rows, never a whole history.
 */
function visibleIds(viewer: string, f: FeedFilter): Sql {
  const s = new Sql();
  if (f.routes && !f.author && f.scope !== "mine") {
    // A merge of one index range per route and direction (posts_route_feed), newest first, as a recursive query
    // whose queue is ordered by time: it starts with each route's newest visible post, and every post taken from the
    // front brings in the next older one on its route. It stops after n, so a page reads about n posts plus one per
    // route and direction, where reading up to n from every range read up to 80 times that. (A UNION of one arm per
    // route would do the same, but D1 allows only 5 terms in a compound SELECT.) "+q.status" keeps each step on its
    // route's range rather than on posts_feed.
    const conditions = postConditions(viewer, f, { skip: "routes" });
    const step = postConditions(viewer, { ...f, cursor: null }, { skip: "routes" });
    s.add("WITH RECURSIVE m(rid, t, pid, dep, arr) AS (SELECT p.rowid, p.created_at, p.post_id, p.dep, p.arr FROM json_each(?) r", JSON.stringify(f.routes));
    s.add(" JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q WHERE q.dep = substr(r.value, 1, 3) AND q.arr = substr(r.value, 5, 3) AND +q.status = 'visible'");
    s.append(conditions).add(` ${NEWEST_FIRST} LIMIT 1)`);
    s.add(" UNION ALL SELECT p.rowid, p.created_at, p.post_id, p.dep, p.arr FROM m JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q");
    s.add(" WHERE q.dep = m.dep AND q.arr = m.arr AND +q.status = 'visible' AND (q.created_at, q.post_id) < (m.t, m.pid)");
    s.append(step).add(` ${NEWEST_FIRST} LIMIT 1)`);
    return s.add(" ORDER BY 2 DESC, 3 DESC LIMIT ?) SELECT rid FROM m", f.n);
  }
  if (f.scope === "following" && !f.author && f.window) {
    // Walk the newest `window` visible posts before the cursor and keep the followed ones: about n / (their share
    // of all posts) rows, never more than the window, however many accounts the reader follows. queryPage falls
    // back to the per-followee read below when the window holds fewer than n of them.
    s.add("SELECT rid FROM (SELECT q.rid FROM (SELECT q0.rowid AS rid, q0.author, q0.created_at, q0.post_id FROM posts q0 WHERE q0.status = 'visible'");
    if (f.cursor) s.add(" AND (q0.created_at, q0.post_id) < (?, ?)", f.cursor.t, f.cursor.id);
    s.add(" ORDER BY q0.created_at DESC, q0.post_id DESC LIMIT ?) q WHERE q.author IN (SELECT followee FROM follows WHERE follower = ?)", f.window, viewer);
    s.append(postConditions(viewer, { ...f, cursor: null }, { skip: "following" }));
    return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
  }
  if (f.scope === "following" && !f.author) {
    // The same merge over the followed accounts' ranges of posts_author_feed: the queue starts with each followee's
    // newest visible post before the cursor and takes the next older one from whoever's post was taken. A page reads
    // the follow and one index entry per followee, and for followees with a post that post's row and the account's
    // status, plus the page; reading up to n posts from every followee read up to n times as much.
    // CROSS JOIN fixes the order, so the status is looked up and the blocks checked only for followees with a post.
    const cursor = f.cursor ? new Sql().add(" AND (q.created_at, q.post_id) < (?, ?)", f.cursor.t, f.cursor.id) : new Sql();
    s.add("WITH RECURSIVE m(rid, t, pid, author) AS (SELECT p.rowid, p.created_at, p.post_id, p.author FROM follows fo");
    s.add(" CROSS JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q WHERE q.author = fo.followee AND q.status = 'visible'").append(cursor);
    s.add(` ${NEWEST_FIRST} LIMIT 1)`);
    s.add(" CROSS JOIN accounts fa ON fa.account_id = fo.followee AND fa.status = 'active' WHERE fo.follower = ?", viewer);
    s.append(notBlocked(viewer, "p.author"));
    s.add(" UNION ALL SELECT p.rowid, p.created_at, p.post_id, p.author FROM m JOIN posts p ON p.rowid = (SELECT q.rowid FROM posts q");
    s.add(` WHERE q.author = m.author AND q.status = 'visible' AND (q.created_at, q.post_id) < (m.t, m.pid) ${NEWEST_FIRST} LIMIT 1)`);
    return s.add(" ORDER BY 2 DESC, 3 DESC LIMIT ?) SELECT rid FROM m", f.n);
  }
  s.add("SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.status = 'visible'");
  if (f.scope === "mine") s.add(" AND q.author = ?", viewer);
  // Nobody blocks themselves: your own posts need no block checks.
  s.append(postConditions(viewer, f, { blocks: !(f.scope === "mine" || (f.author && f.author === viewer)) }));
  return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
}

/** Row ids of the reader's own held posts on the page (held posts are shown to their author only). */
function ownHeldIds(viewer: string, f: FeedFilter): Sql | null {
  if (!viewer || f.scope === "following" || (f.author && f.author !== viewer)) return null;
  const s = new Sql().add("SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.author = ? AND q.status = 'held'", viewer);
  s.append(postConditions(viewer, f, { blocks: false }));
  return s.add(` ${NEWEST_FIRST} LIMIT ?)`, f.n);
}

/** The query for one page of posts as `viewer` sees them. Exported for the query-plan tests. */
export function feedQuery(viewer: string, f: FeedFilter): { text: string; params: unknown[] } {
  const q = new Sql().add(postSelect(Boolean(viewer)), ...(viewer ? [viewer] : []));
  q.add(" WHERE p.rowid IN (").append(visibleIds(viewer, f));
  const own = ownHeldIds(viewer, f);
  if (own) q.add(" UNION ALL ").append(own);
  q.add(") ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?", f.n);
  return numbered(q);
}

/**
 * The query with every "?" numbered, the same value always getting the same number, so a value the query repeats
 * (the reader's id, the cursor, the page size) is bound once: fewer bound parameters, well under D1's 100.
 */
function numbered(q: Sql): { text: string; params: unknown[] } {
  const values: unknown[] = [];
  let i = 0;
  const text = q.text.replace(/\?(?!\d)/g, () => {
    const v = q.params[i++];
    let k = values.indexOf(v);
    if (k < 0) k = values.push(v) - 1;
    return `?${k + 1}`;
  });
  if (i !== q.params.length) throw new Error("parameter count mismatch");
  return { text, params: values };
}

/** One page of posts as `viewer` sees them ("" = no account). */
async function queryPage(env: Env, secret: string, origin: string, viewer: string, f: FeedFilter, now: number): Promise<{ posts: PostOut[]; next: string | null }> {
  if ((f.scope === "mine" || f.scope === "following") && !viewer) return { posts: [], next: null };
  let spent = 0;
  const read = async (g: FeedFilter): Promise<PostRow[]> => {
    const q = feedQuery(viewer, g);
    const r = await env.DB.prepare(q.text).bind(...q.params).all<PostRow>();
    spent += r.meta?.rows_read ?? 0;
    return r.results;
  };
  let rows: PostRow[];
  if (f.scope === "following" && !f.author && !f.routes && f.window === undefined) {
    // The walk is exact once it finds n posts; otherwise the per-followee read decides. Someone who follows only a
    // few accounts skips the walk: reading each of them is cheaper than a failed walk.
    const few = await env.DB.prepare("SELECT count(*) AS n FROM (SELECT 1 FROM follows WHERE follower = ?1 LIMIT ?2)")
      .bind(viewer, FOLLOWING_WALK_MIN)
      .first<{ n: number }>();
    const many = (few?.n ?? 0) >= FOLLOWING_WALK_MIN;
    rows = many ? await read({ ...f, window: FOLLOWING_WINDOW }) : [];
    if (rows.length < f.n) {
      // The per-followee read costs about two rows per followed account, so for someone who follows hundreds of
      // quiet accounts it is the dearest page in the app. Those pages draw on a daily budget of rows per account
      // (FEED_ROWS_PER_DAY): far more than anyone reads by hand, small enough that one account paging on purpose
      // can't spend the database's day. Past it, "Following" answers 429 until the day ends (UTC).
      const bucket = `feedrows:${viewer}`;
      if (many && (await current(env.DB, bucket, 86400, now)) >= socialLimits(env).feedRowsPerDay) {
        throw new HttpError(429, "feed_budget", retryAfter(now, 86400));
      }
      rows = await read({ ...f, window: 0 });
      if (many) await add(env.DB, bucket, spent, 86400, now);
    }
  } else {
    rows = await read(f);
  }
  const posts = await Promise.all(rows.map((r) => postJSON(r, viewer, secret, origin, now)));
  const last = rows[rows.length - 1];
  return { posts, next: rows.length === f.n && last ? cursorOf(last.created_at, last.post_id) : null };
}

async function listPosts(env: Env, secret: string, origin: string, url: URL, viewer: string, now: number, ctx?: ExecutionContext): Promise<Response> {
  const q = url.searchParams;
  const n = Math.min(MAX_PAGE_SIZE, Math.max(1, Math.floor(Number(q.get("limit") ?? PAGE_SIZE)) || PAGE_SIZE));
  const scope = q.get("scope") ?? "all";
  if (scope !== "all" && scope !== "following" && scope !== "mine") throw new HttpError(400, "bad_scope");
  const author = q.get("author") || null;
  if (author && !ID.test(author)) throw new HttpError(400, "bad_author");
  let routes: string[] | null = null;
  const rawRoutes = q.get("routes");
  if (rawRoutes) {
    const list = [...new Set(rawRoutes.toUpperCase().split(","))];
    if (list.length > MAX_ROUTES || !list.every((r) => /^[A-Z]{3}-[A-Z]{3}$/.test(r))) throw new HttpError(400, "bad_routes");
    // Either direction counts as the same route.
    routes = [...new Set(list.flatMap((r) => [r, r.slice(4) + "-" + r.slice(0, 3)]))];
  }
  const before = q.get("before");
  const cursor = before ? parseCursor(before) : null;
  if (before && !cursor) throw new HttpError(400, "bad_cursor");
  const f: FeedFilter = { scope, author, routes, cursor, n };

  const ttl = feedCacheSeconds(env);
  if (scope === "all" && !author && !routes && !cursor && ttl > 0) return everyoneFirstPage(env, secret, origin, url, viewer, n, ttl, now, ctx);
  return json(await queryPage(env, secret, origin, viewer, f, now));
}

/**
 * The first page of "Everyone", the busiest read in the app. The page as someone without an account sees it is the
 * same for everyone, so it is kept in the edge cache for FEED_CACHE_SECONDS. Nothing about any reader is cached:
 * for a reader with an account, three small indexed reads then add what is theirs (likes, blocks both ways, and
 * their own newest posts, so a post they just made or deleted shows at once). The response itself is no-store.
 */
async function everyoneFirstPage(
  env: Env,
  secret: string,
  origin: string,
  url: URL,
  viewer: string,
  n: number,
  ttl: number,
  now: number,
  ctx?: ExecutionContext,
): Promise<Response> {
  const cache = edgeCache();
  const key = new Request(`${url.origin}/feed-cache/v1/everyone?limit=${n}`);
  let page: { posts: PostOut[]; next: string | null } | null = null;
  let state = "miss";
  const hit = cache ? await cache.match(key) : undefined;
  if (hit) {
    page = await hit.json();
    state = "hit";
  }
  if (!page) {
    page = await queryPage(env, secret, origin, "", { scope: "all", author: null, routes: null, cursor: null, n }, now);
    if (cache) {
      const copy = new Response(JSON.stringify(page), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${ttl}` } });
      await later(ctx, cache.put(key, copy));
    }
  }
  const out = viewer ? await personalise(env, secret, origin, page, viewer, n, now) : page;
  return json(out, 200, { "x-feed-cache": state });
}

/** Adds one reader's view to the shared first page: their likes, their blocks and their own newest posts. */
async function personalise(
  env: Env,
  secret: string,
  origin: string,
  page: { posts: PostOut[]; next: string | null },
  viewer: string,
  n: number,
  now: number,
): Promise<{ posts: PostOut[]; next: string | null }> {
  const full = page.next !== null;
  const last = page.posts[page.posts.length - 1];
  // Their own posts in the page's time span (all of them when the shared page is the whole feed): fresh, so a post
  // they just made, or one held for review, shows at once, and one they just deleted doesn't.
  const own = new Sql().add(POST_SELECT, viewer).add(" WHERE p.author = ? AND p.status IN ('visible', 'held')", viewer);
  if (full && last) own.add(" AND (p.created_at, p.post_id) >= (?, ?)", last.createdAt, last.id);
  own.add(" ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?", n);
  const [liked, blocked, mine] = await env.DB.batch([
    env.DB.prepare("SELECT post_id FROM likes WHERE account_id = ?1 AND post_id IN (SELECT value FROM json_each(?2))").bind(viewer, JSON.stringify(page.posts.map((p) => p.id))),
    env.DB.prepare("SELECT blocked AS id FROM blocks WHERE blocker = ?1 UNION SELECT blocker FROM blocks WHERE blocked = ?1").bind(viewer),
    env.DB.prepare(own.text).bind(...own.params),
  ]);
  const likedIds = new Set((liked.results as Array<{ post_id: string }>).map((r) => r.post_id));
  const blockedIds = new Set((blocked.results as Array<{ id: string }>).map((r) => r.id));
  const merged = new Map<string, PostOut>();
  for (const p of page.posts) {
    if (blockedIds.has(p.author.id) || p.author.id === viewer) continue;
    const likedByMe = likedIds.has(p.id);
    // The shared copy may be a few seconds older than the reader's own like.
    merged.set(p.id, { ...p, likedByMe, likes: likedByMe ? Math.max(1, p.likes) : p.likes, mine: false });
  }
  for (const r of mine.results as PostRow[]) merged.set(r.post_id, await postJSON(r, viewer, secret, origin, now));
  const all = [...merged.values()].sort((a, b) => b.createdAt - a.createdAt || (a.id < b.id ? 1 : a.id > b.id ? -1 : 0));
  const posts = all.slice(0, n);
  const end = posts[posts.length - 1];
  // The next page starts after the last post shown, through the ordinary (uncached) query.
  const next = (full || all.length > n) && end ? cursorOf(end.createdAt, end.id) : null;
  return { posts, next };
}

async function visiblePost(env: Env, postId: string, viewer: string): Promise<PostRow | null> {
  if (!ID.test(postId)) return null;
  return env.DB.prepare(`${POST_SELECT} WHERE p.post_id = ? AND ${POST_VISIBLE}`).bind(viewer, postId, viewer, viewer, viewer).first<PostRow>();
}

async function getPost(env: Env, secret: string, origin: string, postId: string, viewer: string, now: number): Promise<Response> {
  const row = await visiblePost(env, postId, viewer);
  if (!row) throw new HttpError(404, "post_not_found");
  return json({ post: await postJSON(row, viewer, secret, origin, now) });
}

async function postText(raw: unknown, max: number, allowEmpty: boolean): Promise<string> {
  const t = cleanText(raw, max, allowEmpty);
  if (t === null) throw new HttpError(400, "bad_text");
  const check = await checkText(t);
  if (check.blocked) throw new HttpError(400, "text_not_allowed");
  if (check.hasLink) throw new HttpError(400, "links_not_allowed");
  return check.text;
}

async function createPost(env: Env, secret: string, origin: string, a: Account, body: Record<string, unknown>, ip: string, now: number, claim: Claim | null = null): Promise<Response> {
  const caption = await postText(body.caption ?? "", MAX_CAPTION, true);
  const flight = parseFlight(body.flight);
  const photoId = body.photoId == null ? null : body.photoId;
  if (photoId !== null && (typeof photoId !== "string" || !ID.test(photoId))) throw new HttpError(400, "bad_photo");
  if (!photoId && !caption) throw new HttpError(400, "empty_post");
  if (photoId) {
    const p = await env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(photoId).first<{ owner: string; status: string }>();
    if (!p || p.owner !== a.account_id || p.status !== "uploaded") throw new HttpError(400, "bad_photo");
  }
  const lim = socialLimits(env);
  const premium = isPremium(env, a.premium_until, now);
  await limitAction(env, now, [
    [`post:h:${a.account_id}`, premium ? lim.premiumPostsPerHour : lim.postsPerHour, 3600],
    [`post:d:${a.account_id}`, premium ? lim.premiumPostsPerDay : lim.postsPerDay, 86400],
    [`post:ip:${ip}`, lim.postsPerHourPerIp, 3600],
  ]);
  const id = newId();
  const stmts = [
    env.DB.prepare(
      `INSERT INTO posts (post_id, author, caption, photo_id, flight_number, airline, dep, arr, flight_date, aircraft, registration, status, created_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 'visible', ?12)`,
    ).bind(id, a.account_id, caption, photoId, flight?.number ?? null, flight?.airline ?? null, flight?.from ?? null, flight?.to ?? null,
      flight?.date ?? null, flight?.aircraft ?? null, flight?.registration ?? null, Date.now()),
  ];
  // From here the photo takes no thumbnail from the app (src/media.ts), so has_thumb read here is the one to check.
  if (photoId) stmts.push(env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1 RETURNING has_thumb").bind(photoId));
  stmts.push(...(await captionActivity(env, a.account_id, id, caption, ip, now)));
  if (claim) stmts.push(...claim.done({ postId: id }));
  const results = await env.DB.batch(stmts);
  const attached = photoId ? (results[1].results as Array<{ has_thumb: number }>)[0] : undefined;
  await enqueuePostChecks(env, id, Boolean(attached?.has_thumb), now);
  const row = await visiblePost(env, id, a.account_id);
  return json({ post: await postJSON(row!, a.account_id, secret, origin, now) });
}

/** A repeated new post: the post the first request made, as it is now. */
async function replayPost(env: Env, secret: string, origin: string, a: Account, postId: string, now: number): Promise<Response> {
  const row = await visiblePost(env, postId, a.account_id);
  // Deleted since, or removed by a moderator: say so rather than post it again.
  if (!row) throw new HttpError(404, "post_not_found");
  return json({ post: await postJSON(row, a.account_id, secret, origin, now) });
}

/** Deletes a post with its photo, likes, comments, reports and jobs. */
export async function removePostCompletely(env: Env, postId: string): Promise<void> {
  const p = await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(postId).first<{ photo_id: string | null }>();
  if (p?.photo_id) await deletePhoto(env, p.photo_id);
  await env.DB.batch(removePostsStatements(env, JSON.stringify([postId])));
}

/** Statements that delete the posts in a JSON list of ids, with their likes, comments, reports and jobs (not photos). */
function removePostsStatements(env: Env, ids: string): D1PreparedStatement[] {
  const list = "SELECT value FROM json_each(?1)";
  return [
    env.DB.prepare(`DELETE FROM likes WHERE post_id IN (${list})`).bind(ids),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'comment' AND target IN (SELECT comment_id FROM comments WHERE post_id IN (${list}))`).bind(ids),
    env.DB.prepare(`DELETE FROM comments WHERE post_id IN (${list})`).bind(ids),
    env.DB.prepare(`DELETE FROM reports WHERE kind = 'post' AND target IN (${list})`).bind(ids),
    env.DB.prepare(`DELETE FROM jobs WHERE target IN (${list}) OR target IN (SELECT 'thumb:' || value FROM json_each(?1))`).bind(ids),
    env.DB.prepare(`DELETE FROM posts WHERE post_id IN (${list})`).bind(ids),
  ];
}

async function deletePost(env: Env, postId: string, a: Account): Promise<Response> {
  if (!ID.test(postId)) throw new HttpError(404, "post_not_found");
  const p = await env.DB.prepare("SELECT author FROM posts WHERE post_id = ?1").bind(postId).first<{ author: string }>();
  if (!p) return json({ deleted: false });
  if (p.author !== a.account_id) throw new HttpError(403, "not_yours");
  await removePostCompletely(env, postId);
  return json({ deleted: true });
}

/**
 * Like or unlike. Idempotent: the like row is written (or deleted) at most once, and like_count moves by one only
 * when it was, in the same batch (changes() is the row count of the statement just before). A repeat costs no
 * counter write, and no COUNT(*) over a popular post's likes ever runs.
 */
async function like(env: Env, postId: string, a: Account, on: boolean, ip: string, now: number): Promise<Response> {
  const row = await visiblePost(env, postId, a.account_id);
  if (!row) throw new HttpError(404, "post_not_found");
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`like:${a.account_id}`, lim.likesPerHour, 3600],
    [`like:ip:${ip}`, lim.likesPerHourPerIp, 3600],
  ]);
  const [, , counted] = await env.DB.batch([
    on
      ? env.DB.prepare("INSERT INTO likes (post_id, account_id, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(postId, a.account_id, Date.now())
      : env.DB.prepare("DELETE FROM likes WHERE post_id = ?1 AND account_id = ?2").bind(postId, a.account_id),
    env.DB.prepare(
      on
        ? "UPDATE posts SET like_count = like_count + 1 WHERE post_id = ?1 AND changes() = 1"
        : "UPDATE posts SET like_count = MAX(0, like_count - 1) WHERE post_id = ?1 AND changes() = 1",
    ).bind(postId),
    env.DB.prepare("SELECT like_count FROM posts WHERE post_id = ?1").bind(postId),
    ...likeActivity(env, row.author, a.account_id, postId, on),
  ]);
  const likes = (counted.results as Array<{ like_count: number }>)[0]?.like_count ?? 0;
  return json({ liked: on, likes });
}

// MARK: Comments

interface CommentRow {
  comment_id: string;
  post_id: string;
  author: string;
  author_name: string;
  author_premium: number;
  body: string;
  status: string;
  created_at: number;
}

function commentJSON(c: CommentRow, viewer: string, postAuthor: string, now: number) {
  return {
    id: c.comment_id,
    author: { id: c.author, displayName: c.author_name, ...premiumMark(c.author_premium, now) },
    text: c.body,
    status: c.status,
    createdAt: c.created_at,
    mine: viewer !== "" && c.author === viewer,
    // The post's author may delete comments on their post.
    canDelete: viewer !== "" && (c.author === viewer || postAuthor === viewer),
  };
}

async function listComments(env: Env, postId: string, url: URL, viewer: string): Promise<Response> {
  const post = await visiblePost(env, postId, viewer);
  if (!post) throw new HttpError(404, "post_not_found");
  const after = parseCursor(url.searchParams.get("after"));
  const n = COMMENTS_PAGE;
  const q = new Sql().add(
    `SELECT c.comment_id, c.post_id, c.author, a.display_name AS author_name, ${premiumColumn("a")} AS author_premium, c.body, c.status, c.created_at
     FROM comments c JOIN accounts a ON a.account_id = c.author
     WHERE c.post_id = ? AND a.status = 'active'`,
    postId,
  );
  if (viewer) {
    q.add(" AND (c.status = 'visible' OR (c.author = ? AND c.status <> 'removed'))", viewer);
    q.add(" AND c.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND c.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)", viewer, viewer);
  } else {
    q.add(" AND c.status = 'visible'");
  }
  if (after) q.add(" AND (c.created_at, c.comment_id) > (?, ?)", after.t, after.id);
  q.add(" ORDER BY c.created_at ASC, c.comment_id ASC LIMIT ?", n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all<CommentRow>();
  const last = rows.results[rows.results.length - 1];
  return json({
    comments: rows.results.map((c) => commentJSON(c, viewer, post.author, Math.floor(Date.now() / 1000))),
    next: rows.results.length === n && last ? cursorOf(last.created_at, last.comment_id) : null,
  });
}

async function addComment(env: Env, postId: string, a: Account, body: Record<string, unknown>, ip: string, now: number, claim: Claim | null = null): Promise<Response> {
  const post = await visiblePost(env, postId, a.account_id);
  if (!post || post.status !== "visible") throw new HttpError(404, "post_not_found");
  const text = await postText(body.text, MAX_COMMENT, false);
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`cmt:${a.account_id}`, lim.commentsPerHour, 3600],
    [`cmt:ip:${ip}`, lim.commentsPerHourPerIp, 3600],
  ]);
  const c: CommentRow = { comment_id: newId(), post_id: postId, author: a.account_id, author_name: a.display_name, author_premium: a.show_badge === 1 ? a.premium_until : 0, body: text, status: "visible", created_at: Date.now() };
  const out = commentJSON(c, a.account_id, post.author, now);
  await env.DB.batch([
    env.DB.prepare("INSERT INTO comments (comment_id, post_id, author, body, status, created_at) VALUES (?1, ?2, ?3, ?4, 'visible', ?5)").bind(
      c.comment_id, postId, a.account_id, text, c.created_at),
    env.DB.prepare("UPDATE posts SET comment_count = comment_count + 1 WHERE post_id = ?1").bind(postId),
    ...(await commentActivity(env, post.author, a.account_id, postId, c.comment_id, text, ip, now)),
    ...(claim ? claim.done({ comment: out }) : []),
  ]);
  return json({ comment: out });
}

/** Sets a post's comment count from its visible comments. For moderation, which is rare; everyday paths add or take one. */
export function recountComments(env: Env, postId: string): D1PreparedStatement {
  return env.DB.prepare("UPDATE posts SET comment_count = (SELECT COUNT(*) FROM comments WHERE post_id = ?1 AND status = 'visible') WHERE post_id = ?1").bind(postId);
}

async function deleteComment(env: Env, commentId: string, a: Account): Promise<Response> {
  if (!ID.test(commentId)) throw new HttpError(404, "comment_not_found");
  const c = await env.DB.prepare("SELECT c.author, c.post_id, p.author AS post_author FROM comments c JOIN posts p ON p.post_id = c.post_id WHERE c.comment_id = ?1")
    .bind(commentId)
    .first<{ author: string; post_id: string; post_author: string }>();
  if (!c) return json({ deleted: false });
  if (c.author !== a.account_id && c.post_author !== a.account_id) throw new HttpError(403, "not_yours");
  await env.DB.batch([
    env.DB.prepare("DELETE FROM reports WHERE kind = 'comment' AND target = ?1").bind(commentId),
    // A visible comment takes one off the count, in the same batch; a held one was never counted.
    env.DB.prepare("DELETE FROM comments WHERE comment_id = ?1 AND status = 'visible'").bind(commentId),
    env.DB.prepare("UPDATE posts SET comment_count = MAX(0, comment_count - 1) WHERE post_id = ?1 AND changes() = 1").bind(c.post_id),
    env.DB.prepare("DELETE FROM comments WHERE comment_id = ?1").bind(commentId),
  ]);
  return json({ deleted: true });
}

// MARK: Reports

export const REPORT_REASONS = ["spam", "offensive", "unsafe", "other"] as const;

async function report(env: Env, a: Account, body: Record<string, unknown>, ip: string, now: number, origin: string): Promise<Response> {
  const { kind, id, reason } = body;
  if (kind !== "post" && kind !== "comment" && kind !== "account") throw new HttpError(400, "bad_kind");
  if (typeof id !== "string" || !ID.test(id)) throw new HttpError(400, "bad_id");
  if (typeof reason !== "string" || !(REPORT_REASONS as readonly string[]).includes(reason)) throw new HttpError(400, "bad_reason");
  const note = body.note == null || body.note === "" ? null : cleanText(body.note, 200);
  if (note === null && body.note != null && body.note !== "") throw new HttpError(400, "bad_note");
  // An account report is about what its profile shows everywhere: the avatar and the bio. "held" there means the
  // avatar is held (no longer served) while it waits for a moderator.
  const target =
    kind === "post"
      ? await env.DB.prepare("SELECT author, status, post_id FROM posts WHERE post_id = ?1").bind(id).first<{ author: string; status: string; post_id: string }>()
      : kind === "comment"
        ? await env.DB.prepare("SELECT author, status, post_id FROM comments WHERE comment_id = ?1").bind(id).first<{ author: string; status: string; post_id: string }>()
        : await env.DB.prepare(
            `SELECT a.account_id AS author, CASE WHEN a.status <> 'active' THEN 'removed' WHEN ph.status = 'held' THEN 'held' ELSE 'visible' END AS status, '' AS post_id
             FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
             WHERE a.account_id = ?1`,
          ).bind(id).first<{ author: string; status: string; post_id: string }>();
  if (!target || target.status === "removed") throw new HttpError(404, "not_found");
  if (target.author === a.account_id) throw new HttpError(400, "own_content");
  const lim = socialLimits(env);
  await limitAction(env, now, [
    [`rep:${a.account_id}`, lim.reportsPerDay, 86400],
    [`rep:ip:${ip}`, lim.reportsPerDayPerIp, 86400],
  ]);
  const threshold = reportThreshold(env.REPORT_HIDE_THRESHOLD);
  // Counting stops at the threshold: a much-reported post never costs more than that many rows.
  const [, counted] = await env.DB.batch([
    env.DB.prepare("INSERT INTO reports (kind, target, reporter, reason, note, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT DO NOTHING").bind(
      kind, id, a.account_id, reason, note, Date.now()),
    env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM reports WHERE kind = ?1 AND target = ?2 AND resolved = 0 LIMIT ?3)").bind(kind, id, threshold),
  ]);
  const open = (counted.results as Array<{ n: number }>)[0]?.n ?? 0;
  let hidden = target.status === "held";
  if (!hidden && open >= threshold) {
    hidden = true;
    if (kind === "post") {
      await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'reports' WHERE post_id = ?1 AND status = 'visible'").bind(id).run();
    } else if (kind === "account") {
      // The avatar stops showing; the bio stays until a moderator clears it (an account has no "held" state).
      const held = await holdAvatarStatement(env, id).all<{ photo_id: string }>();
      hidden = held.results.length > 0;
      for (const h of held.results) await forgetCachedPhoto(origin, h.photo_id);
    } else {
      await env.DB.batch([
        env.DB.prepare("UPDATE comments SET status = 'held' WHERE comment_id = ?1 AND status = 'visible'").bind(id),
        env.DB.prepare("UPDATE posts SET comment_count = MAX(0, comment_count - 1) WHERE post_id = ?1 AND changes() = 1").bind(target.post_id),
      ]);
    }
  }
  return json({ reported: true, hidden });
}

// MARK: Follows and blocks

async function relate(env: Env, kind: "follows" | "blocks", a: Account, other: string, ip: string, now: number): Promise<Response> {
  if (!ID.test(other) || other === a.account_id) throw new HttpError(400, "bad_account");
  const exists = await env.DB.prepare("SELECT status FROM accounts WHERE account_id = ?1").bind(other).first<{ status: string }>();
  if (!exists) throw new HttpError(404, "account_not_found");
  await relationLimit(env, a, ip, now);
  if (kind === "follows") {
    const [blocked, count] = await env.DB.batch([
      env.DB.prepare("SELECT 1 AS x FROM blocks WHERE (blocker = ?1 AND blocked = ?2) OR (blocker = ?2 AND blocked = ?1) LIMIT 1").bind(a.account_id, other),
      env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM follows WHERE follower = ?1 LIMIT ?2)").bind(a.account_id, MAX_FOLLOWS),
    ]);
    if (blocked.results.length) throw new HttpError(403, "blocked");
    if (((count.results as Array<{ n: number }>)[0]?.n ?? 0) >= MAX_FOLLOWS) throw new HttpError(429, "too_many_follows");
    await env.DB.batch([
      env.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()),
      ...followActivity(env, other, a.account_id, true),
    ]);
    return json({ following: true });
  }
  const count = await env.DB.prepare("SELECT COUNT(*) AS n FROM (SELECT 1 FROM blocks WHERE blocker = ?1 LIMIT ?2)").bind(a.account_id, MAX_BLOCKS).first<{ n: number }>();
  if ((count?.n ?? 0) >= MAX_BLOCKS) throw new HttpError(429, "too_many_blocks");
  await env.DB.batch([
    env.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()),
    // A block ends following both ways.
    env.DB.prepare("DELETE FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)").bind(a.account_id, other),
    ...blockActivity(env, a.account_id, other),
  ]);
  return json({ blocked: true });
}

function relationLimit(env: Env, a: Account, ip: string, now: number): Promise<void> {
  const lim = socialLimits(env);
  return limitAction(env, now, [
    [`rel:${a.account_id}`, lim.followsPerHour, 3600],
    [`rel:ip:${ip}`, lim.followsPerHourPerIp, 3600],
  ]);
}

async function unrelate(env: Env, kind: "follows" | "blocks", a: Account, other: string, ip: string, now: number): Promise<Response> {
  if (!ID.test(other)) throw new HttpError(400, "bad_account");
  await relationLimit(env, a, ip, now);
  if (kind === "follows") {
    await env.DB.batch([
      env.DB.prepare("DELETE FROM follows WHERE follower = ?1 AND followee = ?2").bind(a.account_id, other),
      ...followActivity(env, other, a.account_id, false),
    ]);
    return json({ following: false });
  }
  await env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 AND blocked = ?2").bind(a.account_id, other).run();
  return json({ blocked: false });
}

async function listRelations(env: Env, kind: "follows" | "blocks", a: Account): Promise<Response> {
  // Both lists are capped (MAX_FOLLOWS, MAX_BLOCKS), so one page holds all of either.
  const sql =
    kind === "follows"
      ? "SELECT x.account_id, x.display_name FROM follows f JOIN accounts x ON x.account_id = f.followee WHERE f.follower = ?1 ORDER BY f.created_at DESC LIMIT ?2"
      : "SELECT x.account_id, x.display_name FROM blocks b JOIN accounts x ON x.account_id = b.blocked WHERE b.blocker = ?1 ORDER BY b.created_at DESC LIMIT ?2";
  const rows = await env.DB.prepare(sql).bind(a.account_id, kind === "follows" ? MAX_FOLLOWS : MAX_BLOCKS).all<{ account_id: string; display_name: string }>();
  return json({ accounts: rows.results.map((r) => ({ id: r.account_id, displayName: r.display_name })) });
}

// MARK: Clean-up

/**
 * Called by the cron job: drops uploads never posted, posts a moderator removed long ago, finished or abandoned jobs,
 * removed comments and expired link codes. Every step is a bounded batch (CLEANUP_BATCH, CLEANUP_ROWS) read through an
 * index, so one run stays inside the free plan's 10 ms of CPU and 50 D1 queries however much has piled up; the next
 * run, ten minutes later, takes the next batch.
 */
export async function cleanupSocial(env: Env, now: number): Promise<{ photos: number; posts: number }> {
  const stale = await env.DB.prepare(
    `SELECT photo_id, storage FROM (SELECT photo_id, storage FROM photos WHERE status = 'pending' AND created_at < ?1 ORDER BY created_at LIMIT ?3)
     UNION ALL
     SELECT photo_id, storage FROM (SELECT photo_id, storage FROM photos WHERE status = 'uploaded' AND created_at < ?2 ORDER BY created_at LIMIT ?3)`,
  )
    .bind(now - 3600, now - 86400, CLEANUP_BATCH)
    .all<{ photo_id: string; storage: string }>();
  await deletePhotos(env, stale.results);

  const removed = await env.DB.prepare(
    `SELECT p.post_id, p.photo_id, ph.storage FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id
     WHERE p.status = 'removed' AND p.created_at < ?1 ORDER BY p.created_at LIMIT ?2`,
  )
    .bind((now - 30 * 86400) * 1000, CLEANUP_BATCH)
    .all<{ post_id: string; photo_id: string | null; storage: string | null }>();
  await deletePhotos(env, removed.results.filter((r) => r.photo_id && r.storage).map((r) => ({ photo_id: r.photo_id!, storage: r.storage! })));

  const statements = [
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status = 'done' AND created_at < ?1 LIMIT ?2)").bind(now - 86400, CLEANUP_ROWS),
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status = 'failed' AND created_at < ?1 LIMIT ?2)").bind(now - 7 * 86400, CLEANUP_ROWS),
    // Jobs nobody claimed in time (the helper was away): they can never be claimed now.
    env.DB.prepare("DELETE FROM jobs WHERE rowid IN (SELECT rowid FROM jobs WHERE status IN ('queued', 'leased') AND created_at < ?1 LIMIT ?2)").bind(
      now - 7 * 86400, CLEANUP_ROWS),
    env.DB.prepare("DELETE FROM comments WHERE rowid IN (SELECT rowid FROM comments WHERE status = 'removed' AND created_at < ?1 LIMIT ?2)").bind(
      (now - 30 * 86400) * 1000, CLEANUP_ROWS),
    expiredLinkCodes(env, now, CLEANUP_ROWS),
  ];
  if (removed.results.length) statements.unshift(...removePostsStatements(env, JSON.stringify(removed.results.map((r) => r.post_id))));
  await env.DB.batch(statements);
  return { photos: stale.results.length, posts: removed.results.length };
}

/** SHA-256 of a long random secret given as a bearer token, compared in constant time. */
export async function bearerMatches(req: Request, secret: string | undefined): Promise<boolean> {
  if (!secret || secret.length < 32) return false;
  const m = /^Bearer (\S{32,512})$/.exec(req.headers.get("authorization") ?? "");
  if (!m) return false;
  return sameHex(await sha256Hex(m[1]), await sha256Hex(secret));
}
