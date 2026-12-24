// Profiles and the follow graph for the flight feed.
//
//   GET  /v1/social/profiles/<id>              a profile with its counts and how the reader relates to it
//   PUT  /v1/social/me/profile                 {displayName?, bio?, homeAirport?, avatarPhotoId?, isPrivate?}
//   GET  /v1/social/profiles/<id>/posts        ?before= &limit=   the photo grid, newest first
//   GET  /v1/social/profiles/<id>/followers    ?after= &limit=    newest follower first
//   GET  /v1/social/profiles/<id>/following    ?after= &limit=
//   GET  /v1/social/profiles/<id>/places       airports and routes in the account's flight posts (the routes map)
//   GET  /v1/social/profiles/suggested         accounts to follow: active people from your home airport, people
//                                              on your routes, then the most followed
//
// Following and unfollowing are PUT and DELETE /v1/social/follows/<id> (social.ts): idempotent, refused between
// people who blocked each other, capped at MAX_FOLLOWS. The Following feed is GET /v1/social/posts?scope=following.
//
// The counts (posts, followers, following, flights, airports, routes) are columns kept by triggers in
// migrations/0005_profiles.sql, so they move by one in the same statement as the follow, post or delete they count,
// on every code path, and nothing here runs COUNT(*) over a list that grows. Countries are worked out from the
// airports only when the airports changed since the last time (profiles.places_rev).
//
// Privacy: someone who blocked you is "not found" to you, profile and lists alike. Someone you blocked still shows
// their header (so you can unblock them) but no posts. Suspended accounts are not found. A private profile
// (isPrivate) shows its followers and following lists, its routes map, its travel counts (flights, airports,
// routes, countries) and its home airport only to its owner and to people the owner follows, and is never suggested. Its posts stay in
// the public feed, so the grid stays too: hiding it would only pretend.

import { premiumColumn, premiumMark } from "./plans";
import { countCountries } from "./airportCountries";
import { AIRPORT_CODES } from "./airports";
import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { checkText, cleanText } from "./moderation";
import { ID, deletePhoto, readPath } from "./photos";
import { configured, enforce } from "./ratelimit";
import { cleanName } from "./social";
import { enqueueProfileChecks } from "./jobs";

export const MAX_BIO = 160;
/** Lines a bio may have. */
export const MAX_BIO_LINES = 4;
/** Accounts per followers or following page, by default and at most. */
export const PEOPLE_PAGE = 30;
export const MAX_PEOPLE_PAGE = 50;
/** Posts per grid page, by default and at most: whole rows of three. */
export const GRID_PAGE = 24;
export const MAX_GRID_PAGE = 48;
/** Airports and routes returned for the routes map, each. */
export const MAX_PLACES = 300;
/** Suggested accounts returned, routes of yours looked at, and accounts read per route. */
export const SUGGESTIONS = 12;
export const SUGGEST_ROUTES = 8;
export const SUGGEST_PER_ROUTE = 20;
/** Accounts taken from your home airport (each way: people based there, people posting from there). */
export const SUGGEST_HOME = 20;
/** profile_places rows read at your home airport before the activity check, so a busy airport costs the same. */
export const SUGGEST_AIRPORT_ROWS = 100;
/** Someone counts as active when a post of theirs became visible within this many days. */
export const ACTIVE_DAYS = 30;
/** Candidates kept per reader in the edge cache before the fresh follow and block checks. */
export const SUGGEST_CANDIDATES = 30;
/** Seconds the candidates stay in the edge cache (per reader), and the most-followed list (for everyone). */
export const SUGGEST_CACHE_SECONDS = 600;
export const POPULAR_CACHE_SECONDS = 300;

/** Defaults for the profile limits. Each can be changed with RATE_<NAME>, like the feed's (RATE_PROFILE_EDITS_PER_HOUR). */
export const PROFILE_LIMITS = {
  profileEditsPerHour: 20,
  profileEditsPerHourPerIp: 120,
};

export function profileLimits(env: Env): typeof PROFILE_LIMITS {
  return configured(env, PROFILE_LIMITS);
}

function edgeCache(): Cache | null {
  return typeof caches === "undefined" ? null : caches.default;
}

async function later(ctx: ExecutionContext | undefined, work: Promise<unknown>): Promise<void> {
  if (ctx) ctx.waitUntil(work.catch(() => undefined));
  else await work.catch(() => undefined);
}

// MARK: Routing

export async function handleProfiles(
  req: Request,
  env: Env,
  url: URL,
  path: string,
  keyId: string,
  ip: string,
  now: number,
  ctx?: ExecutionContext,
): Promise<Response> {
  const m = req.method;
  const signer: Signer = { secret: env.FEED_SECRET ?? "", origin: url.origin, now };
  if (path === "/me/profile") {
    if (m !== "PUT") throw new HttpError(405, "method_not_allowed");
    const me = await viewerOf(env, keyId);
    if (!me) throw new HttpError(403, "no_account");
    if (me.status !== "active") throw new HttpError(403, "account_suspended");
    return editProfile(env, signer, me.account_id, await readJSON(req, 16_384), ip, now);
  }
  if (m !== "GET") throw new HttpError(405, "method_not_allowed");
  const viewer = await activeViewer(env, keyId);
  if (path === "/profiles/suggested") return json({ accounts: await suggestions(env, signer, url, viewer, ctx) });
  const r = /^\/profiles\/([^/]+)(?:\/(posts|followers|following|places))?$/.exec(path);
  if (!r || !ID.test(r[1])) throw new HttpError(404, "not_found");
  const owner = r[1];
  switch (r[2]) {
    case undefined:
      return json({ profile: await getProfile(env, signer, owner, viewer) });
    case "posts":
      return json(await grid(env, signer, url, owner, viewer));
    case "followers":
    case "following":
      return json(await people(env, signer, url, owner, viewer, r[2]));
    default:
      return json(await places(env, owner, viewer));
  }
}

/** What signing a photo URL needs: the feed secret, the Worker's origin and the time in seconds. */
interface Signer {
  secret: string;
  origin: string;
  now: number;
}

async function viewerOf(env: Env, keyId: string): Promise<{ account_id: string; status: string } | null> {
  return env.DB.prepare("SELECT a.account_id, a.status FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1 AND a.status <> 'unnamed'")
    .bind(keyId)
    .first<{ account_id: string; status: string }>();
}

/** The reader's account id, or "" without an active account (profiles can be read without one). */
async function activeViewer(env: Env, keyId: string): Promise<string> {
  const a = await viewerOf(env, keyId);
  return a && a.status === "active" ? a.account_id : "";
}

// MARK: Profile

interface ProfileRow {
  account_id: string;
  display_name: string;
  status: string;
  created_at: number;
  bio: string | null;
  home_airport: string | null;
  avatar_photo_id: string | null;
  avatar_has_thumb: number | null;
  is_private: number | null;
  posts_count: number | null;
  flights_count: number | null;
  followers_count: number | null;
  following_count: number | null;
  airports_count: number | null;
  routes_count: number | null;
  places_rev: number | null;
  countries_count: number | null;
  countries_rev: number | null;
  premium_mark: number;
}

interface Relation {
  following: number;
  follows_me: number;
  blocked_by_me: number;
  blocks_me: number;
}

const PROFILE_SELECT = `SELECT a.account_id, a.display_name, a.status, a.created_at, p.bio, p.home_airport, p.avatar_photo_id,
  ph.has_thumb AS avatar_has_thumb, p.is_private, p.posts_count, p.flights_count, p.followers_count, p.following_count,
  p.airports_count, p.routes_count, p.places_rev, p.countries_count, p.countries_rev, ${premiumColumn("a")} AS premium_mark
  FROM accounts a LEFT JOIN profiles p ON p.account_id = a.account_id LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
  WHERE a.account_id = ?1`;

const RELATION_SELECT = `SELECT
  EXISTS (SELECT 1 FROM follows WHERE follower = ?1 AND followee = ?2) AS following,
  EXISTS (SELECT 1 FROM follows WHERE follower = ?2 AND followee = ?1) AS follows_me,
  EXISTS (SELECT 1 FROM blocks WHERE blocker = ?1 AND blocked = ?2) AS blocked_by_me,
  EXISTS (SELECT 1 FROM blocks WHERE blocker = ?2 AND blocked = ?1) AS blocks_me`;

/** The avatar photo's signed URLs, or null for the initial on a colour (drawn by the app). */
async function avatarJSON(s: Signer, photoId: string | null, hasThumb: number | null) {
  if (!photoId) return null;
  return {
    url: s.origin + (await readPath(s.secret, photoId, "full", s.now)),
    thumbURL: hasThumb ? s.origin + (await readPath(s.secret, photoId, "thumb", s.now)) : null,
  };
}

/**
 * True when `viewer` may see a private profile's lists, routes map and travel counts: its owner, and the people the
 * owner follows. Every profile that isn't private shows them to everyone.
 */
export function canSeeDetails(isPrivate: boolean, isMe: boolean, ownerFollowsViewer: boolean): boolean {
  return !isPrivate || isMe || ownerFollowsViewer;
}

/**
 * The profile row and how `viewer` relates to it, in one round trip. Throws 404 for a missing or suspended account
 * and for one that blocked the reader.
 */
async function loadProfile(env: Env, owner: string, viewer: string): Promise<{ row: ProfileRow; rel: Relation; details: boolean }> {
  const none: Relation = { following: 0, follows_me: 0, blocked_by_me: 0, blocks_me: 0 };
  let row: ProfileRow | null;
  let rel = none;
  if (viewer && viewer !== owner) {
    const [p, r] = await env.DB.batch([env.DB.prepare(PROFILE_SELECT).bind(owner), env.DB.prepare(RELATION_SELECT).bind(viewer, owner)]);
    row = (p.results as ProfileRow[])[0] ?? null;
    rel = (r.results as Relation[])[0] ?? none;
  } else {
    row = await env.DB.prepare(PROFILE_SELECT).bind(owner).first<ProfileRow>();
  }
  if (!row || row.status !== "active" || rel.blocks_me) throw new HttpError(404, "profile_not_found");
  const details = canSeeDetails(row.is_private === 1, viewer !== "" && viewer === owner, rel.follows_me === 1);
  return { row, rel, details };
}

/** Countries from the account's airports, worked out again only when the airports changed (places_rev moved). */
async function countries(env: Env, row: ProfileRow): Promise<number> {
  const rev = row.places_rev ?? 0;
  if (row.countries_rev === rev) return row.countries_count ?? 0;
  const codes = await env.DB.prepare("SELECT code FROM profile_places WHERE account_id = ?1 AND kind = 'a' LIMIT 2000").bind(row.account_id).all<{ code: string }>();
  const n = countCountries(codes.results.map((c) => c.code));
  // Written only if nothing changed meanwhile; otherwise the next read works it out again.
  await env.DB.prepare("UPDATE profiles SET countries_count = ?2, countries_rev = ?3 WHERE account_id = ?1 AND places_rev = ?3").bind(row.account_id, n, rev).run();
  return n;
}

async function profileJSON(env: Env, s: Signer, row: ProfileRow, rel: Relation, details: boolean, viewer: string) {
  return {
    id: row.account_id,
    displayName: row.display_name,
    ...premiumMark(row.premium_mark, s.now),
    bio: row.bio ?? "",
    // Where someone is based is kept with the travel counts on a private profile.
    homeAirport: details ? (row.home_airport ?? null) : null,
    avatar: await avatarJSON(s, row.avatar_photo_id, row.avatar_has_thumb),
    isPrivate: row.is_private === 1,
    createdAt: row.created_at,
    stats: {
      posts: row.posts_count ?? 0,
      followers: row.followers_count ?? 0,
      following: row.following_count ?? 0,
      // Travel counts are null where a private profile keeps them to the people it follows.
      flights: details ? (row.flights_count ?? 0) : null,
      airports: details ? (row.airports_count ?? 0) : null,
      routes: details ? (row.routes_count ?? 0) : null,
      countries: details ? await countries(env, row) : null,
    },
    viewer: {
      isMe: viewer !== "" && viewer === row.account_id,
      following: rel.following === 1,
      followsMe: rel.follows_me === 1,
      blockedByMe: rel.blocked_by_me === 1,
      canSeeDetails: details,
    },
  };
}

export async function getProfile(env: Env, s: Signer, owner: string, viewer: string) {
  const { row, rel, details } = await loadProfile(env, owner, viewer);
  return profileJSON(env, s, row, rel, details, viewer);
}

// MARK: Editing

/** A bio the feed will show: at most MAX_BIO characters and MAX_BIO_LINES lines, no links, words filtered. */
export async function cleanBio(raw: unknown): Promise<string> {
  const t = cleanText(raw ?? "", MAX_BIO, true);
  if (t === null) throw new HttpError(400, "bad_bio");
  if (t.split("\n").length > MAX_BIO_LINES) throw new HttpError(400, "bad_bio");
  const check = await checkText(t);
  if (check.blocked) throw new HttpError(400, "text_not_allowed");
  if (check.hasLink) throw new HttpError(400, "links_not_allowed");
  return check.text;
}

/** An IATA code the app knows, or null to clear it. */
export function cleanHomeAirport(raw: unknown): string | null {
  if (raw == null || raw === "") return null;
  if (typeof raw !== "string") throw new HttpError(400, "bad_airport");
  const code = raw.trim().toUpperCase();
  if (!/^[A-Z]{3}$/.test(code) || !AIRPORT_CODES.has(code)) throw new HttpError(400, "bad_airport");
  return code;
}

/** A photo id in the server's shape, or null to go back to the initial. Whose photo it is is checked in D1. */
export function cleanAvatarPhotoId(raw: unknown): string | null {
  if (raw == null || raw === "") return null;
  if (typeof raw !== "string" || !ID.test(raw)) throw new HttpError(400, "bad_avatar");
  return raw;
}

export function cleanPrivate(raw: unknown): boolean {
  if (typeof raw !== "boolean") throw new HttpError(400, "bad_private");
  return raw;
}

/**
 * PUT /me/profile. Only the fields sent change; null or "" clears one. The avatar is a photo uploaded through
 * POST /uploads and not posted (status "uploaded"); it becomes "attached" so the clean-up keeps it, and the one it
 * replaces is deleted with its bytes.
 */
async function editProfile(env: Env, s: Signer, accountId: string, body: Record<string, unknown>, ip: string, now: number): Promise<Response> {
  const has = (k: string) => Object.prototype.hasOwnProperty.call(body, k);
  // Check everything first, so a bad field changes nothing and costs no rate-limit hit.
  const name = has("displayName") ? await cleanName(body.displayName) : undefined;
  const bio = has("bio") ? await cleanBio(body.bio) : undefined;
  const home = has("homeAirport") ? cleanHomeAirport(body.homeAirport) : undefined;
  const avatar = has("avatarPhotoId") ? cleanAvatarPhotoId(body.avatarPhotoId) : undefined;
  const priv = has("isPrivate") ? cleanPrivate(body.isPrivate) : undefined;
  if (name === undefined && bio === undefined && home === undefined && avatar === undefined && priv === undefined) {
    throw new HttpError(400, "nothing_to_change");
  }
  let replaced: string | null = null;
  let newAvatar = false;
  if (avatar !== undefined) {
    const [cur, photo] = await env.DB.batch([
      env.DB.prepare("SELECT avatar_photo_id AS id FROM profiles WHERE account_id = ?1").bind(accountId),
      env.DB.prepare("SELECT owner, status FROM photos WHERE photo_id = ?1").bind(avatar ?? ""),
    ]);
    const current = (cur.results as Array<{ id: string | null }>)[0]?.id ?? null;
    const p = (photo.results as Array<{ owner: string; status: string }>)[0];
    if (avatar !== null && avatar !== current && (!p || p.owner !== accountId || p.status !== "uploaded")) throw new HttpError(400, "bad_avatar");
    if (current && current !== avatar) replaced = current;
    newAvatar = avatar !== null && avatar !== current;
  }
  const lim = profileLimits(env);
  await enforce(env.DB, now, [
    [`prof:${accountId}`, lim.profileEditsPerHour, 3600],
    [`prof:ip:${ip}`, lim.profileEditsPerHourPerIp, 3600],
  ]);
  // A column is set only when its field was sent (its flag is 1); the row is made if an older account has none yet.
  const stmts = [
    env.DB.prepare(
      `INSERT INTO profiles (account_id, bio, home_airport, avatar_photo_id, is_private, updated_at)
       VALUES (?1, COALESCE(?2, ''), ?4, ?6, COALESCE(?8, 0), ?10)
       ON CONFLICT (account_id) DO UPDATE SET
         bio = CASE WHEN ?3 = 1 THEN ?2 ELSE bio END,
         home_airport = CASE WHEN ?5 = 1 THEN ?4 ELSE home_airport END,
         avatar_photo_id = CASE WHEN ?7 = 1 THEN ?6 ELSE avatar_photo_id END,
         is_private = CASE WHEN ?9 = 1 THEN ?8 ELSE is_private END,
         updated_at = ?10`,
    ).bind(
      accountId,
      bio ?? null, bio === undefined ? 0 : 1,
      home ?? null, home === undefined ? 0 : 1,
      avatar ?? null, avatar === undefined ? 0 : 1,
      priv === undefined ? null : priv ? 1 : 0, priv === undefined ? 0 : 1,
      Date.now(),
    ),
  ];
  if (name !== undefined) stmts.push(env.DB.prepare("UPDATE accounts SET display_name = ?2 WHERE account_id = ?1").bind(accountId, name));
  // From here the photo takes no thumbnail from the app (src/media.ts), so has_thumb read here is the one to check.
  const attachAt = stmts.length;
  if (newAvatar) stmts.push(env.DB.prepare("UPDATE photos SET status = 'attached' WHERE photo_id = ?1 AND owner = ?2 RETURNING has_thumb").bind(avatar, accountId));
  const results = await env.DB.batch(stmts);
  if (replaced) await deletePhoto(env, replaced);
  // A new avatar is checked as a post's photo is (and its thumbnail, when the app sent one); so is a new bio.
  if (newAvatar || (bio !== undefined && bio !== "")) {
    const attached = newAvatar ? (results[attachAt].results as Array<{ has_thumb: number }>)[0] : undefined;
    await enqueueProfileChecks(env, accountId, Boolean(attached?.has_thumb), now);
  }
  return json({ profile: await getProfile(env, s, accountId, accountId) });
}

// MARK: Lists

/** "<ms>_<22-character id>", the feed's cursor shape. */
export function parsePeopleCursor(raw: string | null): { t: number; id: string } | null {
  if (!raw) return null;
  const m = /^(\d{1,15})_([A-Za-z0-9_-]{22})$/.exec(raw);
  return m ? { t: Number(m[1]), id: m[2] } : null;
}

function pageSize(raw: string | null, normal: number, max: number): number {
  const n = Math.floor(Number(raw ?? normal));
  return Number.isFinite(n) && n >= 1 ? Math.min(max, n) : normal;
}

interface PersonRow {
  t: number;
  account_id: string;
  display_name: string;
  bio: string | null;
  home_airport: string | null;
  avatar_photo_id: string | null;
  avatar_has_thumb: number | null;
  followers_count: number | null;
  posts_count: number | null;
  is_private: number | null;
  followed_by_me: number;
}

/** Columns of one account in a list, for accounts `x` with profiles `p` and avatar photos `ph`. */
const PERSON_COLUMNS = `x.account_id, x.display_name, p.bio, p.home_airport, p.avatar_photo_id, ph.has_thumb AS avatar_has_thumb,
  p.followers_count, p.posts_count, p.is_private`;

/** One account in a list: enough for a row with an avatar, a name, a line of bio and a Follow button. */
async function personJSON(s: Signer, r: PersonRow, viewer: string) {
  const firstLine = (r.bio ?? "").split("\n")[0];
  return {
    id: r.account_id,
    displayName: r.display_name,
    avatar: await avatarJSON(s, r.avatar_photo_id, r.avatar_has_thumb),
    bio: [...firstLine].length > 80 ? [...firstLine].slice(0, 79).join("") + "…" : firstLine,
    // A private account's home airport shows on its own profile to the people it follows; a list row doesn't know
    // who that is, so it leaves it out for everyone but the account itself.
    homeAirport: r.is_private === 1 && r.account_id !== viewer ? null : (r.home_airport ?? null),
    followers: r.followers_count ?? 0,
    posts: r.posts_count ?? 0,
    followedByMe: r.followed_by_me === 1,
    isMe: viewer !== "" && viewer === r.account_id,
  };
}

/**
 * The SQL for one followers or following page. Reads follows_followee_time or follows_follower_time from the cursor
 * on, newest first, and stops after n rows. Exported for the query-plan tests.
 */
export function peopleQuery(kind: "followers" | "following", owner: string, viewer: string, cursor: { t: number; id: string } | null, n: number) {
  const side = kind === "followers" ? "followee" : "follower";
  const other = kind === "followers" ? "follower" : "followee";
  const params: unknown[] = [];
  const followed = viewer ? "EXISTS (SELECT 1 FROM follows v WHERE v.follower = ? AND v.followee = x.account_id)" : "0";
  if (viewer) params.push(viewer);
  let text = `SELECT f.created_at AS t, ${PERSON_COLUMNS}, ${followed} AS followed_by_me
    FROM follows f JOIN accounts x ON x.account_id = f.${other} LEFT JOIN profiles p ON p.account_id = x.account_id
    LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
    WHERE f.${side} = ? AND x.status = 'active'`;
  params.push(owner);
  if (cursor) {
    text += ` AND (f.created_at, f.${other}) < (?, ?)`;
    params.push(cursor.t, cursor.id);
  }
  if (viewer) {
    text += ` AND f.${other} NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND f.${other} NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)`;
    params.push(viewer, viewer);
  }
  text += ` ORDER BY f.created_at DESC, f.${other} DESC LIMIT ?`;
  params.push(n);
  return { text, params };
}

async function people(env: Env, s: Signer, url: URL, owner: string, viewer: string, kind: "followers" | "following") {
  const { rel, details } = await loadProfile(env, owner, viewer);
  const after = url.searchParams.get("after");
  const cursor = parsePeopleCursor(after);
  if (after && !cursor) throw new HttpError(400, "bad_cursor");
  const n = pageSize(url.searchParams.get("limit"), PEOPLE_PAGE, MAX_PEOPLE_PAGE);
  if (rel.blocked_by_me) return { accounts: [], next: null, hidden: false };
  if (!details) return { accounts: [], next: null, hidden: true };
  const q = peopleQuery(kind, owner, viewer, cursor, n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all<PersonRow>();
  const last = rows.results[rows.results.length - 1];
  return {
    accounts: await Promise.all(rows.results.map((r) => personJSON(s, r, viewer))),
    next: rows.results.length === n && last ? `${last.t}_${last.account_id}` : null,
    hidden: false,
  };
}

// MARK: Grid

interface GridRow {
  post_id: string;
  photo_id: string | null;
  flight_number: string | null;
  dep: string | null;
  arr: string | null;
  like_count: number;
  comment_count: number;
  status: string;
  created_at: number;
  width: number | null;
  height: number | null;
  has_thumb: number | null;
}

/** One page of an account's posts for the grid, through posts_author_feed. Exported for the query-plan tests. */
export function gridQuery(owner: string, withHeld: boolean, cursor: { t: number; id: string } | null, n: number) {
  const params: unknown[] = [];
  const arm = (status: string) => {
    let s = `SELECT rid FROM (SELECT q.rowid AS rid FROM posts q WHERE q.author = ? AND q.status = '${status}'`;
    params.push(owner);
    if (cursor) {
      s += " AND (q.created_at, q.post_id) < (?, ?)";
      params.push(cursor.t, cursor.id);
    }
    s += " ORDER BY q.created_at DESC, q.post_id DESC LIMIT ?)";
    params.push(n);
    return s;
  };
  let ids = arm("visible");
  // Held posts are shown to their author only (and say so), as in the feed.
  if (withHeld) ids += " UNION ALL " + arm("held");
  const text = `SELECT p.post_id, p.photo_id, p.flight_number, p.dep, p.arr, p.like_count, p.comment_count, p.status, p.created_at,
    ph.width, ph.height, ph.has_thumb
    FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id
    WHERE p.rowid IN (${ids}) ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?`;
  params.push(n);
  return { text, params };
}

async function grid(env: Env, s: Signer, url: URL, owner: string, viewer: string) {
  const { rel } = await loadProfile(env, owner, viewer);
  const before = url.searchParams.get("before");
  const cursor = parsePeopleCursor(before);
  if (before && !cursor) throw new HttpError(400, "bad_cursor");
  const n = pageSize(url.searchParams.get("limit"), GRID_PAGE, MAX_GRID_PAGE);
  if (rel.blocked_by_me) return { posts: [], next: null };
  const q = gridQuery(owner, viewer === owner, cursor, n);
  const rows = await env.DB.prepare(q.text).bind(...q.params).all<GridRow>();
  const posts = await Promise.all(
    rows.results.map(async (r) => ({
      id: r.post_id,
      photo:
        r.photo_id && r.width && r.height
          ? {
              url: s.origin + (await readPath(s.secret, r.photo_id, "full", s.now)),
              thumbURL: r.has_thumb ? s.origin + (await readPath(s.secret, r.photo_id, "thumb", s.now)) : null,
              width: r.width,
              height: r.height,
            }
          : null,
      flight: r.flight_number && r.dep && r.arr ? { number: r.flight_number, from: r.dep, to: r.arr } : null,
      likes: r.like_count,
      comments: r.comment_count,
      status: r.status,
      createdAt: r.created_at,
    })),
  );
  const last = rows.results[rows.results.length - 1];
  return { posts, next: rows.results.length === n && last ? `${last.created_at}_${last.post_id}` : null };
}

// MARK: Places

async function places(env: Env, owner: string, viewer: string) {
  const { rel, details } = await loadProfile(env, owner, viewer);
  if (rel.blocked_by_me) return { airports: [], routes: [], hidden: false };
  if (!details) return { airports: [], routes: [], hidden: true };
  const [a, r] = await env.DB.batch([
    env.DB.prepare("SELECT code, n FROM profile_places WHERE account_id = ?1 AND kind = 'a' ORDER BY n DESC, code LIMIT ?2").bind(owner, MAX_PLACES),
    env.DB.prepare("SELECT code, n FROM profile_places WHERE account_id = ?1 AND kind = 'r' ORDER BY n DESC, code LIMIT ?2").bind(owner, MAX_PLACES),
  ]);
  const list = (x: D1Result) => (x.results as Array<{ code: string; n: number }>).map((p) => ({ code: p.code, posts: p.n }));
  return { airports: list(a), routes: list(r), hidden: false };
}

// MARK: Suggestions

/** Why an account is suggested, best first: based at your home airport, posts from it, flies your routes, popular. */
export const REASONS = ["home", "airport", "route", "popular"] as const;
export type Reason = (typeof REASONS)[number];

interface Candidate {
  id: string;
  reason: Reason;
  /** The airport ("MAA") or route ("DEL-LHR") behind the reason, or null for "popular". */
  code: string | null;
}

/** The most-followed active accounts with at least one post or follower. Edge-cached for everyone. */
async function popular(env: Env, url: URL, ctx?: ExecutionContext): Promise<string[]> {
  const cache = edgeCache();
  const key = new Request(`${url.origin}/profile-cache/v1/popular`);
  const hit = cache ? await cache.match(key) : undefined;
  if (hit) return (await hit.json()) as string[];
  const rows = await env.DB.prepare(
    `SELECT p.account_id FROM profiles p
     WHERE (p.followers_count > 0 OR p.posts_count > 0) AND p.is_private = 0
       AND EXISTS (SELECT 1 FROM accounts a WHERE a.account_id = p.account_id AND a.status = 'active')
     ORDER BY p.followers_count DESC, p.account_id DESC LIMIT ?1`,
  )
    .bind(SUGGEST_CANDIDATES)
    .all<{ account_id: string }>();
  const ids = rows.results.map((r) => r.account_id);
  if (cache) {
    const copy = new Response(JSON.stringify(ids), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${POPULAR_CACHE_SECONDS}` } });
    await later(ctx, cache.put(key, copy));
  }
  return ids;
}

/**
 * Active people from the reader's home airport: those based there (one seek on profiles_home, newest poster first),
 * then those whose flight posts start or end there (a fixed number of profile_places rows, then the activity check).
 */
async function homeCandidates(env: Env, viewer: string, home: string, now: number): Promise<Candidate[]> {
  const since = (now - ACTIVE_DAYS * 86400) * 1000;
  const [based, posting] = await env.DB.batch([
    env.DB.prepare(
      `SELECT account_id FROM profiles WHERE home_airport = ?1 AND last_post_at > ?2 AND account_id <> ?3
       ORDER BY last_post_at DESC LIMIT ?4`,
    ).bind(home, since, viewer, SUGGEST_HOME),
    env.DB.prepare(
      `SELECT x.account_id FROM (SELECT account_id FROM profile_places WHERE kind = 'a' AND code = ?1 LIMIT ?5) x
       JOIN profiles p ON p.account_id = x.account_id
       WHERE x.account_id <> ?3 AND p.last_post_at > ?2 ORDER BY p.last_post_at DESC LIMIT ?4`,
    ).bind(home, since, viewer, SUGGEST_HOME, SUGGEST_AIRPORT_ROWS),
  ]);
  const ids = (r: D1Result) => (r.results as Array<{ account_id: string }>).map((x) => x.account_id);
  return [
    ...ids(based).map((id): Candidate => ({ id, reason: "home", code: home })),
    ...ids(posting).map((id): Candidate => ({ id, reason: "airport", code: home })),
  ];
}

/** Accounts that post from the reader's most-posted routes (a few per route, through profile_places_code). */
async function routeCandidates(env: Env, viewer: string): Promise<Candidate[]> {
  const mine = await env.DB.prepare("SELECT code FROM profile_places WHERE account_id = ?1 AND kind = 'r' ORDER BY n DESC, code LIMIT ?2")
    .bind(viewer, SUGGEST_ROUTES)
    .all<{ code: string }>();
  if (mine.results.length === 0) return [];
  const rows = await env.DB.prepare(
    `SELECT pp.account_id, MIN(pp.code) AS route FROM json_each(?1) r
     JOIN profile_places pp ON pp.rowid IN (
       SELECT q.rowid FROM profile_places q WHERE q.kind = 'r' AND q.code = r.value AND q.account_id <> ?2 LIMIT ?3)
     GROUP BY pp.account_id`,
  )
    .bind(JSON.stringify(mine.results.map((m) => m.code)), viewer, SUGGEST_PER_ROUTE)
    .all<{ account_id: string; route: string }>();
  return rows.results.map((r) => ({ id: r.account_id, reason: "route", code: r.route }));
}

/** Candidates in reason order, each account once under its best reason, without the reader. */
export function mergeCandidates(lists: Candidate[][], viewer: string, max: number): Candidate[] {
  const seen = new Set<string>([viewer]);
  const out: Candidate[] = [];
  for (const list of lists) {
    for (const c of list) {
      if (seen.has(c.id)) continue;
      seen.add(c.id);
      out.push(c);
    }
  }
  return out.slice(0, max);
}

/**
 * Up to SUGGESTIONS accounts to follow. The candidates are kept in the edge cache for a while, per reader and home
 * airport; who you follow, who is blocked and who went private are checked fresh on every call, so an account you
 * just followed is gone from the list at once.
 */
async function suggestions(env: Env, s: Signer, url: URL, viewer: string, ctx?: ExecutionContext) {
  const home = viewer
    ? ((await env.DB.prepare("SELECT home_airport FROM profiles WHERE account_id = ?1").bind(viewer).first<{ home_airport: string | null }>())?.home_airport ?? null)
    : null;
  const cache = edgeCache();
  const key = new Request(`${url.origin}/profile-cache/v1/suggest/${viewer || "anyone"}/${home ?? "none"}`);
  let candidates: Candidate[] | null = null;
  const hit = cache ? await cache.match(key) : undefined;
  if (hit) candidates = (await hit.json()) as Candidate[];
  if (!candidates) {
    const byHome = viewer && home ? await homeCandidates(env, viewer, home, s.now) : [];
    const byRoute = viewer ? await routeCandidates(env, viewer) : [];
    const byFollowers = (await popular(env, url, ctx)).map((id): Candidate => ({ id, reason: "popular", code: null }));
    candidates = mergeCandidates([byHome, byRoute, byFollowers], viewer, SUGGEST_CANDIDATES * 2);
    if (cache) {
      const copy = new Response(JSON.stringify(candidates), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${SUGGEST_CACHE_SECONDS}` } });
      await later(ctx, cache.put(key, copy));
    }
  }
  if (candidates.length === 0) return [];
  const byId = new Map(candidates.map((c) => [c.id, c]));
  const params: unknown[] = [JSON.stringify(candidates.map((c) => c.id))];
  let text = `SELECT 0 AS t, ${PERSON_COLUMNS}, 0 AS followed_by_me
    FROM json_each(?1) c JOIN accounts x ON x.account_id = c.value JOIN profiles p ON p.account_id = x.account_id
    LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id
    WHERE x.status = 'active' AND p.is_private = 0`;
  if (viewer) {
    text += ` AND x.account_id <> ?2
      AND NOT EXISTS (SELECT 1 FROM follows f WHERE f.follower = ?2 AND f.followee = x.account_id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.blocker = ?2 AND b.blocked = x.account_id)
      AND NOT EXISTS (SELECT 1 FROM blocks b WHERE b.blocker = x.account_id AND b.blocked = ?2)`;
    params.push(viewer);
  }
  const rows = await env.DB.prepare(text).bind(...params).all<PersonRow>();
  const ranked = rankSuggestions(rows.results, new Map(candidates.map((c) => [c.id, c.reason]))).slice(0, SUGGESTIONS);
  return Promise.all(
    ranked.map(async (r) => {
      const c = byId.get(r.account_id);
      return { ...(await personJSON(s, r, viewer)), reason: c?.reason ?? "popular", reasonCode: c?.code ?? null };
    }),
  );
}

/** Best reason first (REASONS order), then most followed, then by id for a stable order. */
export function rankSuggestions<T extends { account_id: string; followers_count: number | null }>(rows: T[], reasonOf: Map<string, Reason>): T[] {
  const rank = (id: string) => REASONS.indexOf(reasonOf.get(id) ?? "popular");
  return [...rows].sort((a, b) => {
    const ra = rank(a.account_id);
    const rb = rank(b.account_id);
    if (ra !== rb) return ra - rb;
    const fa = a.followers_count ?? 0;
    const fb = b.followers_count ?? 0;
    if (fa !== fb) return fb - fa;
    return a.account_id < b.account_id ? -1 : a.account_id > b.account_id ? 1 : 0;
  });
}
