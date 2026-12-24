// Flight feed activity: likes, comments, new followers and @mentions, for the app's Activity screen and its unread
// badge (migrations/0006_activity.sql).
//
//   GET  /v1/social/activity          ?before=<id> &limit=   grouped activity, newest first; `next` pages on
//   GET  /v1/social/activity/unread   {unread, more}          the badge: a stored counter, one key read
//   POST /v1/social/activity/seen     {upTo?}                 everything up to upTo (default: all) has been seen
//   PUT  /v1/social/push              {token}                 this device's APNs token (only when push is on)
//   DELETE /v1/social/push            {token}                 forget it
//
// How it scales (README.md, "Activity"):
// - One row per thing that happened, written in the same D1 batch as the like, comment, follow or post, so it can't
//   go missing. A unique index makes repeats cost nothing: like, unlike and like again writes one row and pings once.
//   An unlike or unfollow leaves the row; reads skip it while the like or follow is gone.
// - Grouping ("Ana and 12 others liked your post") is done when the list is read, over one capped keyset window of
//   the reader's own rows (activity_inbox), never by rewriting a summary row on every like of a popular post.
// - The unread badge is a counter kept next to the last-seen id (activity_seen.unread), moved in the same batch as
//   the row: one more for a new row, one less when an unread like or follow is undone, one more again when it is
//   redone. Reading it is one primary-key lookup, never a COUNT(*). Marking read (and a block) sets it again from at
//   most UNREAD_CAP + 1 rows of the inbox index.
// - Blocks: nothing is written between people who block each other, a new block deletes what was there, and every
//   read filters again. Mentions resolve only among people connected to the writer or the post, and are rate limited.
// - The cron deletes rows older than ACTIVITY_RETENTION_DAYS in small batches.

import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { readPath } from "./photos";
import { type PushMessage, type PushSender, pushEnabled, pushSender } from "./push";
import { configured, enforce } from "./ratelimit";

/** Groups per page are built from at most this many rows (the app may ask for fewer). */
export const ACTIVITY_PAGE = 100;
export const MAX_ACTIVITY_PAGE = 200;
/** The unread badge counts up to this, then shows "99+". */
export const UNREAD_CAP = 99;
/** People named in one caption or comment that get told. */
export const MAX_MENTIONS = 5;
/** Activity older than this is deleted by the cron. */
export const ACTIVITY_RETENTION_DAYS = 90;
/** Rows the cron deletes per run. */
export const ACTIVITY_CLEANUP_ROWS = 500;
/** New followers this close together show as one line. */
export const FOLLOW_GROUP_MS = 24 * 3600 * 1000;
/** Faces shown on a grouped line. */
export const GROUP_FACES = 3;
/** Devices per account that can get pushes. */
export const MAX_PUSH_TOKENS = 5;
/** Pushes sent per drain (after a request or in the cron). */
export const PUSH_BATCH = 20;
/** People the mention lookup considers: followers read per mention (the other lists are capped already). */
const MENTION_FOLLOWERS = 500;
const MENTION_COMMENTERS = 200;

/** Mention limits, per account and per IP, overridable with RATE_<NAME> like the feed's other limits. */
export const ACTIVITY_LIMITS = {
  /** Captions or comments per hour whose @mentions notify anyone. Past it, the text still posts but tells nobody. */
  mentionsPerHour: 20,
  mentionsPerHourPerIp: 100,
};

export function activityLimits(env: Env): typeof ACTIVITY_LIMITS {
  return configured(env, ACTIVITY_LIMITS);
}

/** For /v1/info. */
export function activityFeatures(env: Env) {
  const on = Boolean(env.FEED_SECRET);
  return { socialActivity: on, socialPush: on && pushEnabled(env) };
}

export type ActivityKind = "like" | "comment" | "follow" | "mention";

// MARK: Writing (statements for the caller's batch)

/** The bounded recount behind mark-read and blocks: unread rows after seen_id, at most UNREAD_CAP + 1. */
const RECOUNT = `(SELECT COUNT(*) FROM (SELECT 1 FROM activity a2 WHERE a2.recipient = activity_seen.account_id
    AND a2.activity_id > activity_seen.seen_id LIMIT ${UNREAD_CAP + 1}))`;

/** The same thing done again matches one row: the columns of activity_once. */
const SAME_ROW = "actor = ?3 AND recipient = ?1 AND kind = ?2 AND post_id = ?4 AND comment_id = ?5";

/**
 * One activity row, skipped when it is about yourself or between people who block each other, and ignored when the
 * same thing is already there. Then, only when the row was new (changes() is the row count of the statement just
 * before it in the batch): one more on the recipient's unread counter and, with push on, a row in push_outbox.
 */
function insert(env: Env, recipient: string, kind: ActivityKind, actor: string, postId: string, commentId: string, at: number): D1PreparedStatement[] {
  const out = [
    env.DB.prepare(
      `INSERT OR IGNORE INTO activity (recipient, kind, actor, post_id, comment_id, created_at)
       SELECT ?1, ?2, ?3, ?4, ?5, ?6
       WHERE ?1 <> ?3
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = ?3)
         AND NOT EXISTS (SELECT 1 FROM blocks WHERE blocker = ?3 AND blocked = ?1)`,
    ).bind(recipient, kind, actor, postId, commentId, at),
    // An upsert changes one row either way, so the outbox below can chain on it in turn.
    env.DB.prepare(
      `INSERT INTO activity_seen (account_id, seen_id, unread) SELECT ?1, 0, 1 WHERE changes() = 1
       ON CONFLICT (account_id) DO UPDATE SET unread = activity_seen.unread + 1`,
    ).bind(recipient),
  ];
  if (pushEnabled(env)) {
    out.push(
      env.DB.prepare(`INSERT INTO push_outbox (activity_id, created_at) SELECT activity_id, ?6 FROM activity WHERE ${SAME_ROW} AND changes() = 1`).bind(
        recipient, kind, actor, postId, commentId, at),
    );
  }
  return out;
}

/**
 * For a like or follow that was undone or redone: moves the counter by one when that row is still unread. Must come
 * first in the caller's batch after the statement that changed the like or follow, whose changes() says whether
 * anything happened (a repeated like or unlike moves nothing).
 */
function recount(env: Env, recipient: string, kind: ActivityKind, actor: string, postId: string, delta: 1 | -1): D1PreparedStatement {
  return env.DB.prepare(
    `UPDATE activity_seen SET unread = MAX(0, unread + ?6)
     WHERE account_id = ?1 AND changes() = 1
       AND EXISTS (SELECT 1 FROM activity WHERE ${SAME_ROW} AND activity_id > activity_seen.seen_id)`,
  ).bind(recipient, kind, actor, postId, "", delta);
}

/**
 * A like tells the post's author. An unlike keeps the row, hidden while the like is gone, so liking again shows it
 * again without a second ping; the badge drops by one meanwhile if it was unread. Goes right after the statement that
 * moved like_count (social.ts like()), whose changes() says whether the like really changed.
 */
export function likeActivity(env: Env, postAuthor: string, actor: string, postId: string, on: boolean): D1PreparedStatement[] {
  const again = recount(env, postAuthor, "like", actor, postId, on ? 1 : -1);
  return on ? [again, ...insert(env, postAuthor, "like", actor, postId, "", Date.now())] : [again];
}

/** A follow tells the person followed; unfollowing works like an unlike. Goes right after the follow's own write. */
export function followActivity(env: Env, followee: string, actor: string, on: boolean): D1PreparedStatement[] {
  const again = recount(env, followee, "follow", actor, "", on ? 1 : -1);
  return on ? [again, ...insert(env, followee, "follow", actor, "", "", Date.now())] : [again];
}

/** A block removes the activity between the two, both ways, and sets both badges again. */
export function blockActivity(env: Env, a: string, b: string): D1PreparedStatement[] {
  return [
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1 AND recipient = ?2").bind(a, b),
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1 AND recipient = ?2").bind(b, a),
    env.DB.prepare(`UPDATE activity_seen SET unread = ${RECOUNT} WHERE account_id IN (?1, ?2)`).bind(a, b),
  ];
}

/** Everything an account received or caused, for deleting the account. */
export function accountActivityDeletes(env: Env, accountId: string): D1PreparedStatement[] {
  return [
    env.DB.prepare("DELETE FROM activity WHERE recipient = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM activity WHERE actor = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM activity_seen WHERE account_id = ?1").bind(accountId),
    env.DB.prepare("DELETE FROM push_tokens WHERE account_id = ?1").bind(accountId),
  ];
}

/** A new comment tells the post's author, and the people it @mentions (the author only once). */
export async function commentActivity(
  env: Env,
  postAuthor: string,
  actor: string,
  postId: string,
  commentId: string,
  text: string,
  ip: string,
  now: number,
): Promise<D1PreparedStatement[]> {
  const at = Date.now();
  const out = insert(env, postAuthor, "comment", actor, postId, commentId, at);
  const named = await mentionedAccounts(env, actor, postId, text, ip, now, postAuthor);
  for (const id of named) out.push(...insert(env, id, "mention", actor, postId, commentId, at));
  return out;
}

/** A new post tells the people its caption @mentions. */
export async function captionActivity(env: Env, actor: string, postId: string, caption: string, ip: string, now: number): Promise<D1PreparedStatement[]> {
  const named = await mentionedAccounts(env, actor, null, caption, ip, now);
  const at = Date.now();
  return named.flatMap((id) => insert(env, id, "mention", actor, postId, "", at));
}

// MARK: Mentions

const MENTION = /(^|[^\p{L}\p{N}_@.])@([\p{L}\p{N}_.]{2,40})/gu;

/** How a display name is written after an @: no spaces or punctuation, any case. "Ana Lima" → "analima". */
export function mentionKey(name: string): string {
  return name.normalize("NFKC").toLocaleLowerCase("en").replace(/[^\p{L}\p{N}_]/gu, "");
}

/** The @names in a text, as mention keys, each once, at most MAX_MENTIONS. An email address is not a mention. */
export function mentionTokens(text: string): string[] {
  const out: string[] = [];
  for (const m of text.matchAll(MENTION)) {
    const key = mentionKey(m[2]);
    if (key.length >= 2 && !out.includes(key)) out.push(key);
    if (out.length === MAX_MENTIONS) break;
  }
  return out;
}

/**
 * Which accounts a text's @names point to. Display names aren't unique, so a name is looked up only among people
 * connected to the writer or the post (people they follow, their followers, the post's author and its recent
 * commenters), and a name two of them share mentions nobody. That also keeps strangers from being pinged at will.
 * A writer over the mention limit is told nothing; their text still posts. `skip` (the post's author, who hears
 * about the comment anyway) is left out and not counted against the limit.
 */
export async function mentionedAccounts(
  env: Env,
  actor: string,
  postId: string | null,
  text: string,
  ip: string,
  now: number,
  skip: string | null = null,
): Promise<string[]> {
  const tokens = mentionTokens(text);
  if (tokens.length === 0) return [];
  const rows = await env.DB.prepare(
    `SELECT a.account_id, a.display_name FROM accounts a
     WHERE a.status = 'active' AND a.account_id <> ?1 AND a.account_id IN (
       SELECT followee FROM follows WHERE follower = ?1
       UNION SELECT follower FROM (SELECT follower FROM follows WHERE followee = ?1 LIMIT ?3)
       UNION SELECT author FROM posts WHERE post_id = ?2
       UNION SELECT author FROM (SELECT author FROM comments WHERE post_id = ?2 ORDER BY created_at DESC LIMIT ?4)
     )`,
  )
    .bind(actor, postId ?? "", MENTION_FOLLOWERS, MENTION_COMMENTERS)
    .all<{ account_id: string; display_name: string }>();
  const byKey = new Map<string, string[]>();
  for (const r of rows.results) {
    const k = mentionKey(r.display_name);
    if (tokens.includes(k)) byKey.set(k, [...(byKey.get(k) ?? []), r.account_id]);
  }
  const found = tokens.flatMap((t) => {
    const ids = byKey.get(t) ?? [];
    return ids.length === 1 && ids[0] !== skip ? ids : [];
  });
  if (found.length === 0) return [];
  const lim = activityLimits(env);
  try {
    await enforce(env.DB, now, [
      [`mention:${actor}`, lim.mentionsPerHour, 3600],
      [`mention:ip:${ip}`, lim.mentionsPerHourPerIp, 3600],
    ]);
  } catch (e) {
    if (e instanceof HttpError && e.status === 429) return [];
    throw e;
  }
  return [...new Set(found)];
}

// MARK: Grouping

/** One activity row as the page query returns it. */
export interface ActivityRow {
  activity_id: number;
  kind: ActivityKind;
  actor: string;
  actor_name: string;
  post_id: string;
  comment_id: string;
  created_at: number;
  photo_id: string | null;
  has_thumb: number | null;
  width: number | null;
  height: number | null;
  like_count: number | null;
  caption: string | null;
  comment_body: string | null;
  following: number;
}

export interface ActivityActor {
  id: string;
  displayName: string;
  /** Whether the reader follows them (for a follow-back button). */
  following: boolean;
}

export interface ActivityGroup {
  /** Stable for a like group ("like:<post>"), so the app can join the same group across pages. */
  key: string;
  kind: ActivityKind;
  /** Newest first, at most GROUP_FACES. */
  actors: ActivityActor[];
  /** Everyone behind the line: distinct people in the group, or for likes the post's like count when larger. */
  count: number;
  postId: string | null;
  photoId: string | null;
  hasThumb: boolean;
  /** The comment, or the caption a mention is in, shortened. */
  text: string | null;
  /** Where a mention is: "comment" or "post". */
  mentionIn: "comment" | "post" | null;
  createdAt: number;
  newestId: number;
  oldestId: number;
  unread: boolean;
}

const SNIPPET = 140;

function snippet(s: string | null): string | null {
  if (!s) return null;
  const one = s.replace(/\s+/g, " ").trim();
  const chars = [...one];
  return chars.length > SNIPPET ? chars.slice(0, SNIPPET - 1).join("") + "…" : one;
}

/**
 * Groups rows (newest first) into lines: likes by post, new followers that came within FOLLOW_GROUP_MS of each
 * other, and each comment and mention on its own. Groups keep the order of their newest row. Pure; tested.
 */
export function coalesce(rows: readonly ActivityRow[], seenId: number): ActivityGroup[] {
  const groups: ActivityGroup[] = [];
  const likeGroups = new Map<string, ActivityGroup>();
  const people = new Map<ActivityGroup, Set<string>>();
  let openFollow: ActivityGroup | null = null;

  const start = (r: ActivityRow, key: string): ActivityGroup => {
    const g: ActivityGroup = {
      key,
      kind: r.kind,
      actors: [],
      count: 0,
      postId: r.post_id || null,
      photoId: r.photo_id,
      hasThumb: Boolean(r.has_thumb),
      text: r.kind === "comment" || (r.kind === "mention" && r.comment_id) ? snippet(r.comment_body) : r.kind === "mention" ? snippet(r.caption) : null,
      mentionIn: r.kind === "mention" ? (r.comment_id ? "comment" : "post") : null,
      createdAt: r.created_at,
      newestId: r.activity_id,
      oldestId: r.activity_id,
      unread: false,
    };
    groups.push(g);
    people.set(g, new Set());
    return g;
  };
  const add = (g: ActivityGroup, r: ActivityRow) => {
    const seen = people.get(g)!;
    if (!seen.has(r.actor)) {
      seen.add(r.actor);
      if (g.actors.length < GROUP_FACES) g.actors.push({ id: r.actor, displayName: r.actor_name, following: r.following === 1 });
    }
    g.count = Math.max(seen.size, g.kind === "like" ? (r.like_count ?? 0) : 0);
    g.oldestId = Math.min(g.oldestId, r.activity_id);
    if (r.activity_id > seenId) g.unread = true;
  };

  for (const r of rows) {
    let g: ActivityGroup;
    if (r.kind === "like") {
      g = likeGroups.get(r.post_id) ?? start(r, `like:${r.post_id}`);
      likeGroups.set(r.post_id, g);
    } else if (r.kind === "follow") {
      if (openFollow && openFollow.createdAt - r.created_at < FOLLOW_GROUP_MS) {
        g = openFollow;
      } else {
        g = start(r, `follow:${r.activity_id}`);
        openFollow = g;
      }
    } else if (r.kind === "comment") {
      g = start(r, `comment:${r.comment_id}`);
    } else {
      g = start(r, `mention:${r.post_id}:${r.comment_id}`);
    }
    add(g, r);
  }
  return groups;
}

// MARK: Reading

interface Viewer {
  account_id: string;
}

async function requireViewer(env: Env, keyId: string): Promise<Viewer> {
  const a = await env.DB.prepare("SELECT a.account_id, a.status FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1 AND a.status <> 'unnamed'")
    .bind(keyId)
    .first<{ account_id: string; status: string }>();
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active") throw new HttpError(403, "account_suspended");
  return a;
}

/** The newest `n` activity ids of one person before a cursor: the window a page is built from. Index only. */
const WINDOW = "SELECT activity_id FROM activity WHERE recipient = ?1 AND activity_id < ?2 ORDER BY activity_id DESC LIMIT ?3";

/** A like or follow that was undone since: its row stays (see likeActivity) but isn't shown or counted. */
const STILL_TRUE = `(act.kind <> 'like' OR EXISTS (SELECT 1 FROM likes l WHERE l.post_id = act.post_id AND l.account_id = act.actor))
    AND (act.kind <> 'follow' OR EXISTS (SELECT 1 FROM follows fo WHERE fo.follower = act.actor AND fo.followee = act.recipient))`;

/** The page query, exported for the query-plan tests: the window's rows with what the screen shows. */
export const PAGE_SQL = `WITH win AS (${WINDOW})
  SELECT act.activity_id, act.kind, act.actor, ac.display_name AS actor_name, act.post_id, act.comment_id, act.created_at,
    p.photo_id, ph.has_thumb, ph.width, ph.height, p.like_count, p.caption, c.body AS comment_body,
    EXISTS (SELECT 1 FROM follows f WHERE f.follower = ?1 AND f.followee = act.actor) AS following
  FROM win
  JOIN activity act ON act.activity_id = win.activity_id
  JOIN accounts ac ON ac.account_id = act.actor
  LEFT JOIN posts p ON act.post_id <> '' AND p.post_id = act.post_id
  LEFT JOIN photos ph ON ph.photo_id = p.photo_id
  LEFT JOIN comments c ON act.comment_id <> '' AND c.comment_id = act.comment_id
  WHERE ac.status = 'active'
    AND ${STILL_TRUE}
    AND (act.post_id = '' OR p.status = 'visible' OR (p.status = 'held' AND p.author = ?1))
    AND (act.comment_id = '' OR c.status = 'visible')
    AND act.actor NOT IN (SELECT blocked FROM blocks WHERE blocker = ?1)
    AND act.actor NOT IN (SELECT blocker FROM blocks WHERE blocked = ?1)
  ORDER BY act.activity_id DESC`;

/** The badge: the account behind the key and its stored counter, in one indexed read. */
export const UNREAD_SQL = `SELECT a.status, COALESCE(s.unread, 0) AS unread
  FROM account_keys k JOIN accounts a ON a.account_id = k.account_id
  LEFT JOIN activity_seen s ON s.account_id = a.account_id
  WHERE k.key_id = ?1`;

export async function handleActivity(req: Request, env: Env, url: URL, path: string, keyId: string): Promise<Response> {
  const m = req.method;
  if (path === "/activity" && m === "GET") return listActivity(env, url, await requireViewer(env, keyId));
  if (path === "/activity/unread" && m === "GET") return unread(env, keyId);
  if (path === "/activity/seen" && m === "POST") return markSeen(env, await requireViewer(env, keyId), await readJSON(req, 1024));
  if (path === "/push" && (m === "PUT" || m === "DELETE")) return pushToken(env, await requireViewer(env, keyId), await readJSON(req, 1024), m === "PUT");
  throw new HttpError(404, "not_found");
}

async function listActivity(env: Env, url: URL, v: Viewer): Promise<Response> {
  const q = url.searchParams;
  const n = Math.min(MAX_ACTIVITY_PAGE, Math.max(1, Math.floor(Number(q.get("limit") ?? ACTIVITY_PAGE)) || ACTIVITY_PAGE));
  const before = q.get("before");
  if (before !== null && !/^\d{1,15}$/.test(before)) throw new HttpError(400, "bad_cursor");
  const cursor = before === null ? Number.MAX_SAFE_INTEGER : Number(before);
  const [rows, win, seen] = await env.DB.batch([
    env.DB.prepare(PAGE_SQL).bind(v.account_id, cursor, n),
    env.DB.prepare(`SELECT MIN(activity_id) AS lo, COUNT(*) AS n FROM (${WINDOW})`).bind(v.account_id, cursor, n),
    env.DB.prepare("SELECT seen_id FROM activity_seen WHERE account_id = ?1").bind(v.account_id),
  ]);
  const seenId = (seen.results as Array<{ seen_id: number }>)[0]?.seen_id ?? 0;
  const w = (win.results as Array<{ lo: number | null; n: number }>)[0];
  const groups = coalesce(rows.results as ActivityRow[], seenId);
  const secret = env.FEED_SECRET!;
  const now = Math.floor(Date.now() / 1000);
  const out = await Promise.all(
    groups.map(async (g) => ({
      key: g.key,
      kind: g.kind,
      actors: g.actors,
      count: g.count,
      post: g.postId
        ? {
            id: g.postId,
            thumbURL: g.photoId ? url.origin + (await readPath(secret, g.photoId, g.hasThumb ? "thumb" : "full", now)) : null,
          }
        : null,
      text: g.text,
      mentionIn: g.mentionIn,
      createdAt: g.createdAt,
      unread: g.unread,
      newestId: g.newestId,
      oldestId: g.oldestId,
    })),
  );
  // A full window means there may be more; the next page starts below its oldest row, shown or filtered out.
  const next = w && w.n === n && w.lo !== null ? String(w.lo) : null;
  return json({ groups: out, next, seenId });
}

/** Polled by the app's badge, so it costs one read: no account lookup of its own, no count. */
async function unread(env: Env, keyId: string): Promise<Response> {
  const row = await env.DB.prepare(UNREAD_SQL).bind(keyId).first<{ status: string; unread: number }>();
  if (!row) throw new HttpError(403, "no_account");
  if (row.status !== "active") throw new HttpError(403, "account_suspended");
  const n = Math.max(0, row.unread);
  return json({ unread: Math.min(n, UNREAD_CAP), more: n > UNREAD_CAP });
}

async function markSeen(env: Env, v: Viewer, body: Record<string, unknown>): Promise<Response> {
  const upTo = body.upTo == null ? Number.MAX_SAFE_INTEGER : body.upTo;
  if (typeof upTo !== "number" || !Number.isSafeInteger(upTo) || upTo < 0) throw new HttpError(400, "bad_seen");
  // Never past the newest row there is, and never backwards (another device may have seen more). Then the badge is
  // set from what is left after the mark: nothing (no rows read) in the usual case of marking everything.
  const [, counted] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO activity_seen (account_id, seen_id)
       VALUES (?1, MIN(?2, COALESCE((SELECT activity_id FROM activity WHERE recipient = ?1 ORDER BY activity_id DESC LIMIT 1), 0)))
       ON CONFLICT (account_id) DO UPDATE SET seen_id = MAX(activity_seen.seen_id, excluded.seen_id)`,
    ).bind(v.account_id, upTo),
    env.DB.prepare(`UPDATE activity_seen SET unread = ${RECOUNT} WHERE account_id = ?1 RETURNING seen_id, unread`).bind(v.account_id),
  ]);
  const row = (counted.results as Array<{ seen_id: number; unread: number }>)[0];
  const n = row?.unread ?? 0;
  return json({ seenId: row?.seen_id ?? 0, unread: Math.min(n, UNREAD_CAP), more: n > UNREAD_CAP });
}

async function pushToken(env: Env, v: Viewer, body: Record<string, unknown>, on: boolean): Promise<Response> {
  if (!pushEnabled(env)) throw new HttpError(501, "push_disabled");
  const token = typeof body.token === "string" ? body.token.toLowerCase() : "";
  if (!/^[0-9a-f]{64,200}$/.test(token)) throw new HttpError(400, "bad_token");
  if (!on) {
    await env.DB.prepare("DELETE FROM push_tokens WHERE account_id = ?1 AND token = ?2").bind(v.account_id, token).run();
    return json({ push: false });
  }
  // A token belongs to one device, so it leaves any other account first; the oldest devices past the cap go.
  await env.DB.batch([
    env.DB.prepare("DELETE FROM push_tokens WHERE token = ?1 AND account_id <> ?2").bind(token, v.account_id),
    env.DB.prepare("INSERT INTO push_tokens (account_id, token, created_at) VALUES (?1, ?2, ?3) ON CONFLICT (account_id, token) DO UPDATE SET created_at = excluded.created_at").bind(
      v.account_id, token, Date.now()),
    env.DB.prepare(
      `DELETE FROM push_tokens WHERE account_id = ?1 AND token NOT IN
         (SELECT token FROM push_tokens WHERE account_id = ?1 ORDER BY created_at DESC LIMIT ?2)`,
    ).bind(v.account_id, MAX_PUSH_TOKENS),
  ]);
  return json({ push: true });
}

// MARK: Push

/** The notification for one activity row, with a fallback in English for the lock screen. */
export function pushMessage(kind: ActivityKind, actorName: string, postId: string, text: string | null): PushMessage {
  const short = snippet(text) ?? "";
  switch (kind) {
    case "like":
      return { locKey: "push.activity.like", locArgs: [actorName], body: `${actorName} liked your post.`, postId, threadId: `post:${postId}` };
    case "comment":
      return { locKey: "push.activity.comment", locArgs: [actorName, short], body: `${actorName} commented: ${short}`, postId, threadId: `post:${postId}` };
    case "mention":
      return { locKey: "push.activity.mention", locArgs: [actorName], body: `${actorName} mentioned you.`, postId, threadId: `post:${postId}` };
    default:
      return { locKey: "push.activity.follow", locArgs: [actorName], body: `${actorName} started following you.`, threadId: "follows" };
  }
}

/**
 * Sends what's waiting in push_outbox, PUSH_BATCH at a time. Rows are claimed by deleting them first, so two drains
 * at once never send the same one; a send that reached no device goes back with one more attempt, up to three.
 * Does nothing at all while push is off.
 */
export async function drainPush(env: Env, sender: PushSender = pushSender(env)): Promise<number> {
  if (!sender.enabled) return 0;
  const claimed = await env.DB.prepare(
    "DELETE FROM push_outbox WHERE outbox_id IN (SELECT outbox_id FROM push_outbox ORDER BY outbox_id LIMIT ?1) RETURNING outbox_id, activity_id, attempts, created_at",
  )
    .bind(PUSH_BATCH)
    .all<{ outbox_id: number; activity_id: number; attempts: number; created_at: number }>();
  if (claimed.results.length === 0) return 0;
  const ids = JSON.stringify(claimed.results.map((r) => r.activity_id));
  const [acts, tokens] = await env.DB.batch([
    env.DB.prepare(
      `SELECT act.activity_id, act.recipient, act.kind, act.post_id, ac.display_name AS actor_name, c.body AS comment_body
       FROM activity act JOIN accounts ac ON ac.account_id = act.actor AND ac.status = 'active'
       LEFT JOIN comments c ON act.comment_id <> '' AND c.comment_id = act.comment_id
       WHERE act.activity_id IN (SELECT value FROM json_each(?1))`,
    ).bind(ids),
    env.DB.prepare(
      "SELECT account_id, token FROM push_tokens WHERE account_id IN (SELECT recipient FROM activity WHERE activity_id IN (SELECT value FROM json_each(?1)))",
    ).bind(ids),
  ]);
  const byRecipient = new Map<string, string[]>();
  for (const t of tokens.results as Array<{ account_id: string; token: string }>) byRecipient.set(t.account_id, [...(byRecipient.get(t.account_id) ?? []), t.token]);
  const rows = new Map((acts.results as Array<{ activity_id: number; recipient: string; kind: ActivityKind; post_id: string; actor_name: string; comment_body: string | null }>).map((r) => [r.activity_id, r]));
  const dead = new Set<string>();
  const again: D1PreparedStatement[] = [];
  let sent = 0;
  for (const c of claimed.results) {
    const r = rows.get(c.activity_id);
    const to = r ? byRecipient.get(r.recipient) ?? [] : [];
    if (!r || to.length === 0) continue;
    const result = await sender.send(to, pushMessage(r.kind, r.actor_name, r.post_id, r.comment_body));
    result.deadTokens.forEach((t) => dead.add(t));
    if (result.retry && c.attempts < 2) {
      again.push(env.DB.prepare("INSERT INTO push_outbox (activity_id, attempts, created_at) VALUES (?1, ?2, ?3)").bind(c.activity_id, c.attempts + 1, c.created_at));
    } else if (!result.retry) {
      sent++;
    }
  }
  if (dead.size) again.push(env.DB.prepare("DELETE FROM push_tokens WHERE token IN (SELECT value FROM json_each(?1))").bind(JSON.stringify([...dead])));
  if (again.length) await env.DB.batch(again);
  return sent;
}

/** After a feed request that may have written activity: sends its pushes once the response is out. Returns `res`. */
export function afterSocialRequest(env: Env, req: Request, ctx: ExecutionContext | undefined, res: Response): Response {
  if (req.method !== "GET" && ctx && res.ok && pushEnabled(env)) ctx.waitUntil(drainPush(env).catch(() => 0));
  return res;
}

// MARK: Clean-up

/**
 * Called by the cron: deletes activity older than ACTIVITY_RETENTION_DAYS, at most ACTIVITY_CLEANUP_ROWS a run, and
 * pushes nobody sent within a day. Ids grow with time, so the oldest rows are the first ids: the delete reads the
 * first rows in id order and stops, instead of scanning for old ones.
 */
export async function cleanupActivity(env: Env, now: number): Promise<number> {
  const cutoff = (now - ACTIVITY_RETENTION_DAYS * 86400) * 1000;
  const [old] = await env.DB.batch([
    env.DB.prepare(
      `DELETE FROM activity WHERE activity_id IN
         (SELECT activity_id FROM (SELECT activity_id, created_at FROM activity ORDER BY activity_id LIMIT ?2) WHERE created_at < ?1)`,
    ).bind(cutoff, ACTIVITY_CLEANUP_ROWS),
    env.DB.prepare(
      `DELETE FROM push_outbox WHERE outbox_id IN
         (SELECT outbox_id FROM (SELECT outbox_id, created_at FROM push_outbox ORDER BY outbox_id LIMIT ?2) WHERE created_at < ?1)`,
    ).bind((now - 86400) * 1000, ACTIVITY_CLEANUP_ROWS),
  ]);
  if (pushEnabled(env)) await drainPush(env);
  return old.meta.changes ?? 0;
}

