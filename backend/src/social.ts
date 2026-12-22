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
//   POST   /v1/social/uploads             {type, bytes, width, height}  → signed upload URL
//   PUT    /v1/social/uploads/<id>?exp&sig  the photo's bytes (image/jpeg or image/png)
//   GET    /v1/social/posts               ?scope=all|following|mine &author= &routes=LHR-DEL,… &before= &limit=
//   POST   /v1/social/posts               {caption, photoId?, flight?}
//   GET    /v1/social/posts/<id>          one post
//   DELETE /v1/social/posts/<id>          your own post
//   PUT    /v1/social/posts/<id>/like     like; DELETE to unlike
//   GET    /v1/social/posts/<id>/comments ?after=
//   POST   /v1/social/posts/<id>/comments {text}
//   DELETE /v1/social/comments/<id>       your own comment, or one on your post
//   POST   /v1/social/reports             {kind: post|comment, id, reason, note?}
//   PUT    /v1/social/follows/<account>   follow; DELETE to stop; GET /v1/social/follows lists them
//   PUT    /v1/social/blocks/<account>    block; DELETE to unblock; GET /v1/social/blocks lists them
//   GET    /ph/<photo>/<full|thumb>?exp&sig  a photo, no auth (signed URLs from the posts above)

import { sha256Hex } from "./crypto";
import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { enqueue } from "./jobs";
import { checkText, cleanText, reportThreshold } from "./moderation";
import {
  ID,
  MAX_PHOTO_BYTES,
  PHOTO_TYPES,
  UPLOAD_TTL,
  deletePhoto,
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
import { allow } from "./ratelimit";

const SMALL_BODY = 16_384;
export const MAX_CAPTION = 500;
export const MAX_COMMENT = 300;
export const MAX_NAME = 30;
export const PAGE_SIZE = 20;
export const MAX_FOLLOWS = 1000;

export const SOCIAL_LIMITS = {
  /** New accounts per hour from one IP. */
  accountsPerHour: 5,
  postsPerHour: 10,
  postsPerDay: 30,
  uploadsPerHour: 20,
  commentsPerHour: 60,
  likesPerHour: 300,
  reportsPerDay: 20,
  followsPerHour: 60,
  /** Photo reads per minute from one IP (a feed page shows up to 20 photos). */
  photoReadsPerMinute: 600,
};

export function socialFeatures(env: Env) {
  const on = Boolean(env.FEED_SECRET);
  return { social: on, socialPhotos: on ? storageKind(env) : null, socialJobs: on && Boolean(env.JOBS_TOKEN) };
}

interface Account {
  account_id: string;
  display_name: string;
  status: string;
  created_at: number;
}

async function accountFor(env: Env, keyId: string): Promise<Account | null> {
  return env.DB.prepare(
    "SELECT a.account_id, a.display_name, a.status, a.created_at FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1",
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

async function limit(env: Env, bucket: string, max: number, window: number, now: number): Promise<void> {
  if (!(await allow(env.DB, bucket, max, window, now))) throw new HttpError(429, "rate_limited");
}

function accountJSON(a: Account) {
  return { id: a.account_id, displayName: a.display_name, createdAt: a.created_at, signIn: ["device"] };
}

// MARK: Routing

export async function handleSocial(req: Request, env: Env, url: URL, keyId: string, ip: string, now: number): Promise<Response> {
  if (!env.FEED_SECRET) throw new HttpError(501, "social_disabled");
  const secret = env.FEED_SECRET;
  const origin = url.origin;
  const path = url.pathname.slice("/v1/social".length);
  const m = req.method;
  let r: RegExpExecArray | null;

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
  if (path === "/uploads" && m === "POST") return newUpload(env, secret, origin, await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), now);
  if ((r = /^\/uploads\/([^/]+)$/.exec(path)) && m === "PUT") return putUpload(req, env, secret, url, r[1], await requireAccount(env, keyId), now);

  if (path === "/posts") {
    if (m === "GET") return listPosts(env, secret, origin, url, await viewerId(env, keyId), now);
    if (m === "POST") return createPost(env, secret, origin, await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), now);
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)$/.exec(path))) {
    if (m === "GET") return getPost(env, secret, origin, r[1], await viewerId(env, keyId), now);
    if (m === "DELETE") return deletePost(env, r[1], await requireAccount(env, keyId));
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)\/like$/.exec(path))) {
    if (m === "PUT" || m === "DELETE") return like(env, r[1], await requireAccount(env, keyId), m === "PUT", now);
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/posts\/([^/]+)\/comments$/.exec(path))) {
    if (m === "GET") return listComments(env, r[1], url, await viewerId(env, keyId));
    if (m === "POST") return addComment(env, r[1], await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), now);
    throw new HttpError(405, "method_not_allowed");
  }
  if ((r = /^\/comments\/([^/]+)$/.exec(path)) && m === "DELETE") return deleteComment(env, r[1], await requireAccount(env, keyId));
  if (path === "/reports" && m === "POST") return report(env, await requireAccount(env, keyId), await readJSON(req, SMALL_BODY), now);

  if (path === "/follows" && m === "GET") return listRelations(env, "follows", await requireAccount(env, keyId));
  if (path === "/blocks" && m === "GET") return listRelations(env, "blocks", await requireAccount(env, keyId));
  if ((r = /^\/(follows|blocks)\/([^/]+)$/.exec(path))) {
    const kind = r[1] as "follows" | "blocks";
    if (m === "PUT") return relate(env, kind, await requireAccount(env, keyId), r[2], now);
    if (m === "DELETE") return unrelate(env, kind, await requireAccount(env, keyId), r[2]);
    throw new HttpError(405, "method_not_allowed");
  }
  throw new HttpError(404, "not_found");
}

/** The reader's account id, or "" when this device has no account yet (reading the feed needs none). */
async function viewerId(env: Env, keyId: string): Promise<string> {
  const a = await accountFor(env, keyId);
  return a && a.status === "active" ? a.account_id : "";
}

// MARK: Account

async function cleanName(raw: unknown): Promise<string> {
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
  await limit(env, `acct:${ip}`, SOCIAL_LIMITS.accountsPerHour, 3600, now);
  const a: Account = { account_id: newId(), display_name: name, status: "active", created_at: Date.now() };
  await env.DB.batch([
    env.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, ?2, ?3, 'active')").bind(a.account_id, name, a.created_at),
    env.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'device', ?3)").bind(keyId, a.account_id, a.created_at),
  ]);
  return json({ account: accountJSON(a) });
}

/** Deletes the account with its posts, photos, comments, likes, follows, blocks and reports. */
export async function deleteAccount(env: Env, accountId: string): Promise<void> {
  const photos = await env.DB.prepare("SELECT photo_id FROM photos WHERE owner = ?1").bind(accountId).all<{ photo_id: string }>();
  for (const p of photos.results) await deletePhoto(env, p.photo_id);
  const posts = "SELECT post_id FROM posts WHERE author = ?1";
  await env.DB.batch([
    // Counts on other people's posts first, while the likes and comments are still there.
    env.DB.prepare("UPDATE posts SET like_count = MAX(0, like_count - 1) WHERE post_id IN (SELECT post_id FROM likes WHERE account_id = ?1)").bind(accountId),
    env.DB.prepare("DELETE FROM likes WHERE account_id = ?1 OR post_id IN (" + posts + ")").bind(accountId),
    env.DB.prepare("DELETE FROM comments WHERE author = ?1 OR post_id IN (" + posts + ")").bind(accountId),
    env.DB.prepare("DELETE FROM reports WHERE reporter = ?1 OR target IN (" + posts + ")").bind(accountId),
    env.DB.prepare("DELETE FROM jobs WHERE target IN (" + posts + ")").bind(accountId),
    env.DB.prepare("DELETE FROM posts WHERE author = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM follows WHERE follower = ?1 OR followee = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 OR blocked = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM account_keys WHERE account_id = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM accounts WHERE account_id = ?1").bind(accountId),
    // Comment counts on other people's posts, after the comments went.
    env.DB.prepare("UPDATE posts SET comment_count = (SELECT COUNT(*) FROM comments c WHERE c.post_id = posts.post_id AND c.status = 'visible')"),
  ]);
}

async function deleteMe(env: Env, keyId: string): Promise<Response> {
  const a = await accountFor(env, keyId);
  if (a) await deleteAccount(env, a.account_id);
  return json({ deleted: Boolean(a) });
}

// MARK: Photos

async function newUpload(env: Env, secret: string, origin: string, a: Account, body: Record<string, unknown>, now: number): Promise<Response> {
  const { type, bytes, width, height } = body;
  if (typeof type !== "string" || !(PHOTO_TYPES as readonly string[]).includes(type)) throw new HttpError(400, "bad_type");
  if (typeof bytes !== "number" || !Number.isInteger(bytes) || bytes < 100 || bytes > MAX_PHOTO_BYTES) throw new HttpError(400, "bad_size");
  for (const d of [width, height]) {
    if (typeof d !== "number" || !Number.isInteger(d) || d < 16 || d > 8000) throw new HttpError(400, "bad_dimensions");
  }
  await limit(env, `upl:${a.account_id}`, SOCIAL_LIMITS.uploadsPerHour, 3600, now);
  const pending = await env.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE owner = ?1 AND status <> 'attached'").bind(a.account_id).first<{ n: number }>();
  if ((pending?.n ?? 0) >= 10) throw new HttpError(429, "too_many_uploads");
  const id = newId();
  await env.DB.prepare(
    "INSERT INTO photos (photo_id, owner, status, content_type, bytes, width, height, storage, created_at) VALUES (?1, ?2, 'pending', ?3, ?4, ?5, ?6, ?7, ?8)",
  )
    .bind(id, a.account_id, type, bytes, width, height, storageKind(env), now)
    .run();
  const exp = now + UPLOAD_TTL;
  const sig = await signUpload(secret, id, a.account_id, exp);
  return json({ photoId: id, uploadURL: `${origin}/v1/social/uploads/${id}?exp=${exp}&sig=${sig}`, expiresAt: exp * 1000 });
}

async function putUpload(req: Request, env: Env, secret: string, url: URL, id: string, a: Account, now: number): Promise<Response> {
  if (!ID.test(id)) throw new HttpError(404, "not_found");
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signUpload(secret, id, a.account_id, exp))) throw new HttpError(403, "bad_signature");
  const row = await env.DB.prepare("SELECT owner, status, content_type, storage FROM photos WHERE photo_id = ?1")
    .bind(id)
    .first<{ owner: string; status: string; content_type: string; storage: string }>();
  if (!row || row.owner !== a.account_id) throw new HttpError(404, "not_found");
  if (row.status !== "pending") throw new HttpError(409, "already_uploaded");
  const type = (req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim();
  if (type !== row.content_type) throw new HttpError(415, "wrong_type");
  const bytes = await readBody(req, MAX_PHOTO_BYTES);
  if (!looksLike(type, bytes)) throw new HttpError(400, "not_an_image");
  await putBytes(env, row.storage, id, "full", type, bytes);
  await env.DB.prepare("UPDATE photos SET status = 'uploaded', bytes = ?2 WHERE photo_id = ?1").bind(id, bytes.byteLength).run();
  await enqueue(env, "thumbnail", id, now);
  return json({ photoId: id, bytes: bytes.byteLength });
}

/** GET /ph/<id>/<full|thumb>?exp&sig. No auth: the signature is the permission. */
export async function handlePhotoRead(req: Request, env: Env, url: URL, now: number): Promise<Response> {
  if (req.method !== "GET" && req.method !== "HEAD") throw new HttpError(405, "method_not_allowed");
  if (!env.FEED_SECRET) throw new HttpError(404, "not_found");
  const m = /^\/ph\/([^/]+)\/(full|thumb)$/.exec(url.pathname);
  if (!m || !ID.test(m[1])) throw new HttpError(404, "not_found");
  const [, id, variant] = m;
  const exp = Number(url.searchParams.get("exp") ?? "");
  const sig = url.searchParams.get("sig") ?? "";
  if (!Number.isInteger(exp) || exp < now || !/^[0-9a-f]{64}$/.test(sig)) throw new HttpError(403, "bad_signature");
  if (!sameHex(sig, await signRead(env.FEED_SECRET, id, variant, exp))) throw new HttpError(403, "bad_signature");
  const row = await env.DB.prepare("SELECT status, content_type, storage, has_thumb FROM photos WHERE photo_id = ?1")
    .bind(id)
    .first<{ status: string; content_type: string; storage: string; has_thumb: number }>();
  if (!row || row.status === "pending" || (variant === "thumb" && !row.has_thumb)) throw new HttpError(404, "not_found");
  const bytes = await getBytes(env, row.storage, id, variant as "full" | "thumb");
  if (!bytes) throw new HttpError(404, "not_found");
  return new Response(req.method === "HEAD" ? null : bytes, {
    headers: {
      "content-type": variant === "thumb" ? "image/jpeg" : row.content_type,
      "cache-control": "private, max-age=3600",
      "x-content-type-options": "nosniff",
      "content-security-policy": "default-src 'none'",
      "cross-origin-resource-policy": "same-origin",
      "referrer-policy": "no-referrer",
    },
  });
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

interface PostRow {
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
  liked: number;
}

async function postJSON(row: PostRow, viewer: string, secret: string, origin: string, now: number) {
  return {
    id: row.post_id,
    author: { id: row.author, displayName: row.author_name },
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

const POST_SELECT = `SELECT p.post_id, p.author, a.display_name AS author_name, p.caption, p.photo_id, p.flight_number, p.airline, p.dep, p.arr,
  p.flight_date, p.aircraft, p.registration, p.status, p.like_count, p.comment_count, p.created_at,
  ph.width, ph.height, ph.has_thumb,
  EXISTS (SELECT 1 FROM likes l WHERE l.post_id = p.post_id AND l.account_id = ?) AS liked
FROM posts p JOIN accounts a ON a.account_id = p.author LEFT JOIN photos ph ON ph.photo_id = p.photo_id`;

/** Posts this reader may see: visible ones (and their own unless removed), none from people blocked either way. */
const POST_VISIBLE = `a.status = 'active'
  AND (p.status = 'visible' OR (p.author = ? AND p.status <> 'removed'))
  AND p.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?)
  AND p.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)`;

export function parseCursor(raw: string | null): { t: number; id: string } | null {
  if (!raw) return null;
  const m = /^(\d{1,15})_([A-Za-z0-9_-]{22})$/.exec(raw);
  return m ? { t: Number(m[1]), id: m[2] } : null;
}

async function listPosts(env: Env, secret: string, origin: string, url: URL, viewer: string, now: number): Promise<Response> {
  const q = url.searchParams;
  const n = Math.min(50, Math.max(1, Number(q.get("limit") ?? PAGE_SIZE) || PAGE_SIZE));
  const where = [POST_VISIBLE];
  const params: unknown[] = [viewer, viewer, viewer, viewer];
  const scope = q.get("scope") ?? "all";
  if (scope === "following") {
    where.push("p.author IN (SELECT followee FROM follows WHERE follower = ?)");
    params.push(viewer);
  } else if (scope === "mine") {
    where.push("p.author = ?");
    params.push(viewer);
  } else if (scope !== "all") {
    throw new HttpError(400, "bad_scope");
  }
  const author = q.get("author");
  if (author) {
    if (!ID.test(author)) throw new HttpError(400, "bad_author");
    where.push("p.author = ?");
    params.push(author);
  }
  const routes = q.get("routes");
  if (routes) {
    const list = [...new Set(routes.toUpperCase().split(","))];
    if (list.length > 40 || !list.every((r) => /^[A-Z]{3}-[A-Z]{3}$/.test(r))) throw new HttpError(400, "bad_routes");
    // Either direction counts as the same route.
    const pairs = list.flatMap((r) => {
      const [x, y] = r.split("-");
      return [`${x}-${y}`, `${y}-${x}`];
    });
    where.push(`(p.dep || '-' || p.arr) IN (${pairs.map(() => "?").join(", ")})`);
    params.push(...pairs);
  }
  const before = q.get("before");
  if (before) {
    const c = parseCursor(before);
    if (!c) throw new HttpError(400, "bad_cursor");
    where.push("(p.created_at < ? OR (p.created_at = ? AND p.post_id < ?))");
    params.push(c.t, c.t, c.id);
  }
  params.push(n);
  const rows = await env.DB.prepare(`${POST_SELECT} WHERE ${where.join(" AND ")} ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?`)
    .bind(...params)
    .all<PostRow>();
  const posts = await Promise.all(rows.results.map((r) => postJSON(r, viewer, secret, origin, now)));
  const last = rows.results[rows.results.length - 1];
  return json({ posts, next: rows.results.length === n && last ? `${last.created_at}_${last.post_id}` : null });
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

async function createPost(env: Env, secret: string, origin: string, a: Account, body: Record<string, unknown>, now: number): Promise<Response> {
  const caption = await postText(body.caption ?? "", MAX_CAPTION, true);
  const flight = parseFlight(body.flight);
  const photoId = body.photoId == null ? null : body.photoId;
  if (photoId !== null && (typeof photoId !== "string" || !ID.test(photoId))) throw new HttpError(400, "bad_photo");
  if (!photoId && !caption) throw new HttpError(400, "empty_post");
  if (photoId) {
    const p = await env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(photoId).first<{ owner: string; status: string }>();
    if (!p || p.owner !== a.account_id || p.status !== "uploaded") throw new HttpError(400, "bad_photo");
  }
  await limit(env, `post:h:${a.account_id}`, SOCIAL_LIMITS.postsPerHour, 3600, now);
  await limit(env, `post:d:${a.account_id}`, SOCIAL_LIMITS.postsPerDay, 86400, now);
  const id = newId();
  const stmts = [
    env.DB.prepare(
      `INSERT INTO posts (post_id, author, caption, photo_id, flight_number, airline, dep, arr, flight_date, aircraft, registration, status, created_at)
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, 'visible', ?12)`,
    ).bind(id, a.account_id, caption, photoId, flight?.number ?? null, flight?.airline ?? null, flight?.from ?? null, flight?.to ?? null,
      flight?.date ?? null, flight?.aircraft ?? null, flight?.registration ?? null, Date.now()),
  ];
  if (photoId) stmts.push(env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1").bind(photoId));
  await env.DB.batch(stmts);
  await enqueue(env, "moderate", id, now);
  const row = await visiblePost(env, id, a.account_id);
  return json({ post: await postJSON(row!, a.account_id, secret, origin, now) });
}

/** Deletes a post with its photo, likes, comments, reports and jobs. */
export async function removePostCompletely(env: Env, postId: string): Promise<void> {
  const p = await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(postId).first<{ photo_id: string | null }>();
  if (p?.photo_id) await deletePhoto(env, p.photo_id);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM likes WHERE post_id = ?1").bind(postId),
    env.DB.prepare("DELETE FROM reports WHERE target IN (SELECT comment_id FROM comments WHERE post_id = ?1)").bind(postId),
    env.DB.prepare("DELETE FROM comments WHERE post_id = ?1").bind(postId),
    env.DB.prepare("DELETE FROM reports WHERE kind = 'post' AND target = ?1").bind(postId),
    env.DB.prepare("DELETE FROM jobs WHERE target = ?1").bind(postId),
    env.DB.prepare("DELETE FROM posts WHERE post_id = ?1").bind(postId),
  ]);
}

async function deletePost(env: Env, postId: string, a: Account): Promise<Response> {
  if (!ID.test(postId)) throw new HttpError(404, "post_not_found");
  const p = await env.DB.prepare("SELECT author FROM posts WHERE post_id = ?1").bind(postId).first<{ author: string }>();
  if (!p) return json({ deleted: false });
  if (p.author !== a.account_id) throw new HttpError(403, "not_yours");
  await removePostCompletely(env, postId);
  return json({ deleted: true });
}

async function like(env: Env, postId: string, a: Account, on: boolean, now: number): Promise<Response> {
  const row = await visiblePost(env, postId, a.account_id);
  if (!row) throw new HttpError(404, "post_not_found");
  if (on) await limit(env, `like:${a.account_id}`, SOCIAL_LIMITS.likesPerHour, 3600, now);
  const change = on
    ? env.DB.prepare("INSERT INTO likes (post_id, account_id, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(postId, a.account_id, Date.now())
    : env.DB.prepare("DELETE FROM likes WHERE post_id = ?1 AND account_id = ?2").bind(postId, a.account_id);
  const [, counted] = await env.DB.batch([
    change,
    env.DB.prepare("UPDATE posts SET like_count = (SELECT COUNT(*) FROM likes WHERE post_id = ?1) WHERE post_id = ?1 RETURNING like_count").bind(postId),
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
  body: string;
  status: string;
  created_at: number;
}

function commentJSON(c: CommentRow, viewer: string, postAuthor: string) {
  return {
    id: c.comment_id,
    author: { id: c.author, displayName: c.author_name },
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
  const n = 50;
  const params: unknown[] = [postId, viewer, viewer, viewer];
  let extra = "";
  if (after) {
    extra = " AND (c.created_at > ? OR (c.created_at = ? AND c.comment_id > ?))";
    params.push(after.t, after.t, after.id);
  }
  params.push(n);
  const rows = await env.DB.prepare(
    `SELECT c.comment_id, c.post_id, c.author, a.display_name AS author_name, c.body, c.status, c.created_at
     FROM comments c JOIN accounts a ON a.account_id = c.author
     WHERE c.post_id = ? AND a.status = 'active'
       AND (c.status = 'visible' OR (c.author = ? AND c.status <> 'removed'))
       AND c.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?)
       AND c.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)${extra}
     ORDER BY c.created_at ASC, c.comment_id ASC LIMIT ?`,
  )
    .bind(...params)
    .all<CommentRow>();
  const last = rows.results[rows.results.length - 1];
  return json({
    comments: rows.results.map((c) => commentJSON(c, viewer, post.author)),
    next: rows.results.length === n && last ? `${last.created_at}_${last.comment_id}` : null,
  });
}

async function addComment(env: Env, postId: string, a: Account, body: Record<string, unknown>, now: number): Promise<Response> {
  const post = await visiblePost(env, postId, a.account_id);
  if (!post || post.status !== "visible") throw new HttpError(404, "post_not_found");
  const text = await postText(body.text, MAX_COMMENT, false);
  await limit(env, `cmt:${a.account_id}`, SOCIAL_LIMITS.commentsPerHour, 3600, now);
  const c: CommentRow = { comment_id: newId(), post_id: postId, author: a.account_id, author_name: a.display_name, body: text, status: "visible", created_at: Date.now() };
  await env.DB.batch([
    env.DB.prepare("INSERT INTO comments (comment_id, post_id, author, body, status, created_at) VALUES (?1, ?2, ?3, ?4, 'visible', ?5)").bind(
      c.comment_id, postId, a.account_id, text, c.created_at),
    recountComments(env, postId),
  ]);
  return json({ comment: commentJSON(c, a.account_id, post.author) });
}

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
    env.DB.prepare("DELETE FROM comments WHERE comment_id = ?1").bind(commentId),
    env.DB.prepare("DELETE FROM reports WHERE kind = 'comment' AND target = ?1").bind(commentId),
    recountComments(env, c.post_id),
  ]);
  return json({ deleted: true });
}

// MARK: Reports

export const REPORT_REASONS = ["spam", "offensive", "unsafe", "other"] as const;

async function report(env: Env, a: Account, body: Record<string, unknown>, now: number): Promise<Response> {
  const { kind, id, reason } = body;
  if (kind !== "post" && kind !== "comment") throw new HttpError(400, "bad_kind");
  if (typeof id !== "string" || !ID.test(id)) throw new HttpError(400, "bad_id");
  if (typeof reason !== "string" || !(REPORT_REASONS as readonly string[]).includes(reason)) throw new HttpError(400, "bad_reason");
  const note = body.note == null || body.note === "" ? null : cleanText(body.note, 200);
  if (note === null && body.note != null && body.note !== "") throw new HttpError(400, "bad_note");
  const target =
    kind === "post"
      ? await env.DB.prepare("SELECT author, status, post_id FROM posts WHERE post_id = ?1").bind(id).first<{ author: string; status: string; post_id: string }>()
      : await env.DB.prepare("SELECT author, status, post_id FROM comments WHERE comment_id = ?1").bind(id).first<{ author: string; status: string; post_id: string }>();
  if (!target || target.status === "removed") throw new HttpError(404, "not_found");
  if (target.author === a.account_id) throw new HttpError(400, "own_content");
  await limit(env, `rep:${a.account_id}`, SOCIAL_LIMITS.reportsPerDay, 86400, now);
  await env.DB.prepare("INSERT INTO reports (kind, target, reporter, reason, note, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6) ON CONFLICT DO NOTHING")
    .bind(kind, id, a.account_id, reason, note, Date.now())
    .run();
  const open = await env.DB.prepare("SELECT COUNT(*) AS n FROM reports WHERE kind = ?1 AND target = ?2 AND resolved = 0").bind(kind, id).first<{ n: number }>();
  let hidden = target.status === "held";
  if (!hidden && (open?.n ?? 0) >= reportThreshold(env.REPORT_HIDE_THRESHOLD)) {
    hidden = true;
    if (kind === "post") {
      await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'reports' WHERE post_id = ?1 AND status = 'visible'").bind(id).run();
    } else {
      await env.DB.batch([
        env.DB.prepare("UPDATE comments SET status = 'held' WHERE comment_id = ?1 AND status = 'visible'").bind(id),
        recountComments(env, target.post_id),
      ]);
    }
  }
  return json({ reported: true, hidden });
}

// MARK: Follows and blocks

async function relate(env: Env, kind: "follows" | "blocks", a: Account, other: string, now: number): Promise<Response> {
  if (!ID.test(other) || other === a.account_id) throw new HttpError(400, "bad_account");
  const exists = await env.DB.prepare("SELECT status FROM accounts WHERE account_id = ?1").bind(other).first<{ status: string }>();
  if (!exists) throw new HttpError(404, "account_not_found");
  await limit(env, `rel:${a.account_id}`, SOCIAL_LIMITS.followsPerHour, 3600, now);
  if (kind === "follows") {
    const blocked = await env.DB.prepare("SELECT 1 AS x FROM blocks WHERE (blocker = ?1 AND blocked = ?2) OR (blocker = ?2 AND blocked = ?1)").bind(a.account_id, other).first();
    if (blocked) throw new HttpError(403, "blocked");
    const n = await env.DB.prepare("SELECT COUNT(*) AS n FROM follows WHERE follower = ?1").bind(a.account_id).first<{ n: number }>();
    if ((n?.n ?? 0) >= MAX_FOLLOWS) throw new HttpError(429, "too_many_follows");
    await env.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()).run();
    return json({ following: true });
  }
  await env.DB.batch([
    env.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, ?3) ON CONFLICT DO NOTHING").bind(a.account_id, other, Date.now()),
    // A block ends following both ways.
    env.DB.prepare("DELETE FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)").bind(a.account_id, other),
  ]);
  return json({ blocked: true });
}

async function unrelate(env: Env, kind: "follows" | "blocks", a: Account, other: string): Promise<Response> {
  if (!ID.test(other)) throw new HttpError(400, "bad_account");
  if (kind === "follows") {
    await env.DB.prepare("DELETE FROM follows WHERE follower = ?1 AND followee = ?2").bind(a.account_id, other).run();
    return json({ following: false });
  }
  await env.DB.prepare("DELETE FROM blocks WHERE blocker = ?1 AND blocked = ?2").bind(a.account_id, other).run();
  return json({ blocked: false });
}

async function listRelations(env: Env, kind: "follows" | "blocks", a: Account): Promise<Response> {
  const sql =
    kind === "follows"
      ? "SELECT x.account_id, x.display_name FROM follows f JOIN accounts x ON x.account_id = f.followee WHERE f.follower = ?1 ORDER BY f.created_at DESC LIMIT 1000"
      : "SELECT x.account_id, x.display_name FROM blocks b JOIN accounts x ON x.account_id = b.blocked WHERE b.blocker = ?1 ORDER BY b.created_at DESC LIMIT 1000";
  const rows = await env.DB.prepare(sql).bind(a.account_id).all<{ account_id: string; display_name: string }>();
  return json({ accounts: rows.results.map((r) => ({ id: r.account_id, displayName: r.display_name })) });
}

// MARK: Clean-up

/** Called by the cron job: drops uploads never posted, finished jobs and posts a moderator removed long ago. */
export async function cleanupSocial(env: Env, now: number): Promise<void> {
  const stale = await env.DB.prepare(
    "SELECT photo_id FROM photos WHERE (status = 'pending' AND created_at < ?1) OR (status = 'uploaded' AND created_at < ?2) LIMIT 50",
  )
    .bind(now - 3600, now - 86400)
    .all<{ photo_id: string }>();
  for (const p of stale.results) await deletePhoto(env, p.photo_id);
  const removed = await env.DB.prepare("SELECT post_id FROM posts WHERE status = 'removed' AND created_at < ?1 LIMIT 50")
    .bind((now - 30 * 86400) * 1000)
    .all<{ post_id: string }>();
  for (const p of removed.results) await removePostCompletely(env, p.post_id);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM jobs WHERE (status = 'done' AND created_at < ?1) OR (status = 'failed' AND created_at < ?2)").bind(now - 86400, now - 7 * 86400),
    env.DB.prepare("DELETE FROM comments WHERE status = 'removed' AND created_at < ?1").bind((now - 30 * 86400) * 1000),
  ]);
}

/** SHA-256 of a long random secret given as a bearer token, compared in constant time. */
export async function bearerMatches(req: Request, secret: string | undefined): Promise<boolean> {
  if (!secret || secret.length < 32) return false;
  const m = /^Bearer (\S{32,512})$/.exec(req.headers.get("authorization") ?? "");
  if (!m) return false;
  return sameHex(await sha256Hex(m[1]), await sha256Hex(secret));
}
