// "For you": the flight feed ranked for each reader, and what is trending in the last day.
//
//   GET /v1/social/posts?scope=foryou &airport=DEL | &aircraft=A350 &before=<token> &limit=
//   GET /v1/social/trending
//
// How a page is made, cheaply enough for the free plans (README.md, "Scaling the flight feed"):
//
// 1. A stored score. posts.hot_score (migrations/0007_ranking.sql) mixes engagement (likes and comments on a log
//    scale) with the post's age. It is a generated column, so the statement that moves a like or comment counter
//    also moves the score and its index entry: no trigger, no cron pass, no backfill. Time enters as the post's own
//    creation time, so the order between two posts only changes when one of them gets a like or a comment, and
//    recency decay needs no refresh at all.
// 2. Candidates. The top FORYOU_CANDIDATES visible posts by hot_score: one read of posts_hot that stops after that
//    many rows. The set is the same for every reader, so it is kept in the edge cache for FORYOU_CACHE_SECONDS.
// 3. One D1 batch for the reader (only with an account): their blocks both ways, who they follow, the routes,
//    airports and aircraft of their own recent posts and of their recent likes. Nothing about the reader is cached.
// 4. Scoring in the Worker (rankCandidates): hot_score's curve at the snapshot's time, plus a light boost for
//    people you follow or like and for airports, routes and aircraft you post or like, plus a little for the last
//    three hours, minus fatigue for an author's or a route's later posts.
// 5. Diversity (arrange): the whole ranked set is laid out once so no author shows three times in a row or more
//    than three times in any ten posts, and the same route doesn't repeat back to back, whenever another post can
//    go there. Pages are slices of that order, so the rules hold across page breaks too.
// 6. Paging. The cursor is a snapshot token: the time the scores were taken at, the candidate set's cache bucket,
//    and the score and id of the last post shown. Later pages score at the same time against the same cached set,
//    so nothing repeats or is skipped while the set is cached (SNAPSHOT_SECONDS). When the candidates run out the
//    feed carries on down posts_hot with a plain (hot_score, id) keyset cursor, a window at a time, so it never
//    ends early and never reads more than a page's worth of rows.
//
// Held and removed posts, suspended people's posts, your own posts (they are under "Yours") and anyone you blocked
// or who blocked you are never shown.
//
// Trending: every TRENDING_EVERY_SECONDS the cron counts the last day's visible posts (at most TRENDING_POSTS_READ,
// newest first) per airport and per aircraft family, ranked by how many different people posted them, and writes
// the top few into the small `trending` table. The endpoint reads that table (a dozen rows), edge-cached.

import type { Env } from "./env";
import { HttpError, json } from "./http";
import { ID } from "./photos";
import { MAX_FOLLOWS, MAX_PAGE_SIZE, PAGE_SIZE, type PostOut, type PostRow, edgeCache, later, postJSON, postSelect, viewerId } from "./social";

// MARK: Tunables

/** Candidates read per snapshot: FORYOU_CANDIDATES, default 200, 50 to 500. */
export const DEFAULT_CANDIDATES = 200;
/** How long a candidate set stays usable for later pages of the same snapshot, in seconds. */
export const SNAPSHOT_SECONDS = 300;
/** Recent posts of the reader's own, and recent likes, read for affinity. */
export const OWN_POSTS_READ = 50;
export const LIKES_READ = 100;
/** Past the candidates: windows of a page's size tried when a whole window is hidden from the reader. */
export const TAIL_ROUNDS = 3;
/** Diversity: never more than this many posts by one author in any AUTHOR_WINDOW in a row. */
export const AUTHOR_WINDOW = 10;
export const AUTHOR_PER_WINDOW = 3;
/** Trending: posts of the last TRENDING_HOURS counted (newest first, at most TRENDING_POSTS_READ), top TRENDING_TOP kept. */
export const TRENDING_POSTS_READ = 2000;
export const TRENDING_TOP = 8;
export const TRENDING_HOURS = 24;
/** How often the cron recounts trending (it runs every ten minutes). */
export const TRENDING_EVERY_SECONDS = 1800;
/**
 * The cron runs that recount trending, by ten-minute slot of the hour (src/cron.ts): xx:10 and xx:40. Neither is the
 * hourly clean-up's slot (0), and those runs skip the feed clean-ups, so the recount never shares a run's CPU with them.
 */
export const TRENDING_SLOTS: readonly number[] = [1, 4];
/** A count at least this old is due in a trending slot (a little under 30 minutes, for the cron's own jitter). */
export const TRENDING_MIN_AGE_SECONDS = 20 * 60;
/** A recount skipped for a busy run, or missed, is made up in the next run (other than slot 0) once this old. */
export const TRENDING_STALE_SECONDS = 45 * 60;
/** Seconds the trending list is kept in the edge cache. */
export const TRENDING_CACHE_SECONDS = 300;

/** 2026-01-01T00:00:00Z, the zero of hot_score's time term. */
export const RANK_EPOCH_MS = 1_767_225_600_000;
/** 12.5 hours: a post this much newer ranks with one that has ten times its engagement. */
export const DECADE_MS = 45_000_000;

/**
 * Affinity and diversity weights, in hot_score units (1.0 = ten times the engagement = 12.5 hours of age).
 * The app's FeedRanking (Contrail/Services/FeedRanking.swift) uses the same numbers for its made-up feed.
 */
export const WEIGHTS = {
  /** You follow the author. */
  follow: 0.9,
  /** Per recent like of yours on the author's posts, up to likedAuthorMax. */
  likedAuthor: 0.15,
  likedAuthorMax: 0.45,
  /** A route you posted (full) or liked (half), either direction. */
  route: 0.5,
  /** One end of the route is an airport you posted (full) or liked (half), when the route itself didn't match. */
  airport: 0.2,
  /** The same aircraft family as one you posted (full) or liked (half): 787, A350, E190 … */
  aircraft: 0.25,
  /** Up to this much for a brand-new post, falling to nothing at freshHours. */
  fresh: 0.3,
  freshHours: 3,
  /** Taken off an author's second, third … post in the candidate set (in hot order), per post before it. */
  authorFatigue: 0.4,
  /** The same for a route's posts. */
  routeFatigue: 0.15,
};

/** log10(1 + x) through 1, 2, 4, 10, 30, 100, … as [x at the knot, value there, rise to the next knot]. Mirrors the migration. */
export const ENGAGEMENT_KNOTS: ReadonlyArray<readonly [number, number, number]> = [
  [0, 0, 0.30103],
  [1, 0.30103, 0.30103],
  [3, 0.60206, 0.39794],
  [9, 1, 0.47712],
  [29, 1.47712, 0.52288],
  [99, 2, 0.47712],
  [299, 2.47712, 0.52288],
  [999, 3, 0.47712],
  [2999, 3.47712, 0.52288],
  [9999, 4, 0.47712],
  [29999, 4.47712, 0.52288],
  [99999, 5, 0],
];

/** Engagement on a log scale, x = likes + 2 × comments, exactly as hot_score's CASE computes it. */
export function engagementScore(likes: number, comments: number): number {
  const x = likes + 2 * comments;
  if (x <= 0) return 0;
  for (let i = 1; i < ENGAGEMENT_KNOTS.length; i++) {
    const [x1] = ENGAGEMENT_KNOTS[i];
    if (x <= x1) {
      const [x0, y0, dy] = ENGAGEMENT_KNOTS[i - 1];
      return y0 + ((x - x0) * dy) / (x1 - x0);
    }
  }
  return 5;
}

/** The hot_score column for these counts and creation time (ms). */
export function hotScore(likes: number, comments: number, createdAt: number): number {
  return engagementScore(likes, comments) + (createdAt - RANK_EPOCH_MS) / DECADE_MS;
}

// MARK: Pure ranking

export interface Candidate {
  id: string;
  author: string;
  createdAt: number;
  likes: number;
  comments: number;
  dep: string | null;
  arr: string | null;
  aircraft: string | null;
}

export interface Affinity {
  follows: ReadonlySet<string>;
  /** Author → how many of the reader's recent likes went to them. */
  likedAuthors: ReadonlyMap<string, number>;
  /** Undirected route ("DEL-LHR") → 1 for a route the reader posted, 0.5 for one they liked. */
  routes: ReadonlyMap<string, number>;
  /** Airport → 1 posted, 0.5 liked. */
  airports: ReadonlyMap<string, number>;
  /** Aircraft family (aircraftFamily) → 1 posted, 0.5 liked. */
  aircraft: ReadonlyMap<string, number>;
}

export const NO_AFFINITY: Affinity = { follows: new Set(), likedAuthors: new Map(), routes: new Map(), airports: new Map(), aircraft: new Map() };

/** "DEL-LHR" for either direction, or null without a route. */
export function routeKey(dep: string | null, arr: string | null): string | null {
  if (!dep || !arr) return null;
  return dep < arr ? `${dep}-${arr}` : `${arr}-${dep}`;
}

/**
 * The aircraft family a type belongs to, so "Boeing 787-9" and "B787-10" match: the first word with digits, its
 * variant and trailing letters dropped ("A321neo" → "A321", "Embraer E190" → "E190"), a leading B before a 7x7
 * dropped, and a maker's name kept in front of bare digits ("ATR 72-600" → "ATR72", "Dash 8-400" → "DASH8").
 * Null when there is no such word.
 */
export function aircraftFamily(raw: string | null): string | null {
  if (!raw) return null;
  const words = raw.toUpperCase().split(/[\s/-]+/).filter((w) => w.length > 0);
  for (let i = 0; i < words.length; i++) {
    const m = /^([A-Z]*\d+)/.exec(words[i]);
    if (!m) continue;
    const b7 = /^B(7\d7)$/.exec(m[1]);
    if (b7) return b7[1];
    if (/^\d+$/.test(m[1]) && !/^7\d7$/.test(m[1]) && i > 0 && /^[A-Z]{2,8}$/.test(words[i - 1]) && words[i - 1] !== "BOEING" && words[i - 1] !== "AIRBUS") {
      return (words[i - 1] + m[1]).slice(0, 12);
    }
    return m[1].slice(0, 12);
  }
  return null;
}

export interface Scored {
  c: Candidate;
  score: number;
}

/** Best first, the id descending on a tie, so every order here is total and the same everywhere. */
function byScore(a: Scored, b: Scored): number {
  return b.score - a.score || (a.c.id < b.c.id ? 1 : a.c.id > b.c.id ? -1 : 0);
}

/** One post's affinity for the reader, before fatigue. */
export function affinityScore(c: Candidate, a: Affinity): number {
  let s = 0;
  if (a.follows.has(c.author)) s += WEIGHTS.follow;
  const liked = a.likedAuthors.get(c.author) ?? 0;
  if (liked > 0) s += Math.min(WEIGHTS.likedAuthorMax, WEIGHTS.likedAuthor * liked);
  const route = routeKey(c.dep, c.arr);
  const routeWeight = route ? (a.routes.get(route) ?? 0) : 0;
  if (routeWeight > 0) s += WEIGHTS.route * routeWeight;
  else {
    const airport = Math.max(c.dep ? (a.airports.get(c.dep) ?? 0) : 0, c.arr ? (a.airports.get(c.arr) ?? 0) : 0);
    s += WEIGHTS.airport * airport;
  }
  const family = aircraftFamily(c.aircraft);
  if (family) s += WEIGHTS.aircraft * (a.aircraft.get(family) ?? 0);
  return s;
}

/**
 * Every candidate's score for one reader at time `now` (ms), best first. Engagement decays with age exactly as
 * hot_score does; affinity and freshness are added; then each author's and route's later posts (in hot order) lose
 * a little per earlier one, so a prolific author or a busy route spreads out instead of filling the top.
 */
export function rankCandidates(cands: readonly Candidate[], a: Affinity, now: number): Scored[] {
  const hot = cands.map((c) => ({ c, score: engagementScore(c.likes, c.comments) - (now - c.createdAt) / DECADE_MS }));
  hot.sort(byScore);
  const authorSeen = new Map<string, number>();
  const routeSeen = new Map<string, number>();
  const out: Scored[] = [];
  for (const h of hot) {
    const c = h.c;
    const ageHours = Math.max(0, (now - c.createdAt) / 3_600_000);
    const fresh = WEIGHTS.fresh * Math.max(0, 1 - ageHours / WEIGHTS.freshHours);
    const k = authorSeen.get(c.author) ?? 0;
    authorSeen.set(c.author, k + 1);
    const route = routeKey(c.dep, c.arr);
    const r = route ? (routeSeen.get(route) ?? 0) : 0;
    if (route) routeSeen.set(route, r + 1);
    const score = h.score + affinityScore(c, a) + fresh - WEIGHTS.authorFatigue * k - WEIGHTS.routeFatigue * r;
    out.push({ c, score });
  }
  return out.sort(byScore);
}

/**
 * Lays a ranked list out for reading: at each place, the best post left that doesn't make three in a row by one
 * author, doesn't give an author a fourth place in the last ten, and doesn't repeat the previous post's route. When
 * none qualifies the route rule goes first, then the ten-post rule, then the three-in-a-row rule.
 */
export function arrange(ranked: readonly Scored[]): Scored[] {
  const pool = [...ranked];
  const out: Scored[] = [];
  while (pool.length) {
    const prev = out[out.length - 1];
    const prev2 = out[out.length - 2];
    const recent = out.slice(-(AUTHOR_WINDOW - 1));
    const prevRoute = prev ? routeKey(prev.c.dep, prev.c.arr) : null;
    const noTriple = (s: Scored) => !(prev && prev2 && prev.c.author === s.c.author && prev2.c.author === s.c.author);
    const notCrowded = (s: Scored) => recent.filter((x) => x.c.author === s.c.author).length < AUTHOR_PER_WINDOW;
    const newRoute = (s: Scored) => {
      const r = routeKey(s.c.dep, s.c.arr);
      return !r || r !== prevRoute;
    };
    let i = pool.findIndex((s) => noTriple(s) && notCrowded(s) && newRoute(s));
    if (i < 0) i = pool.findIndex((s) => noTriple(s) && notCrowded(s));
    if (i < 0) i = pool.findIndex(noTriple);
    if (i < 0) i = 0;
    out.push(pool.splice(i, 1)[0]);
  }
  return out;
}

/**
 * One page of an arranged list: the `n` after the post with `cursor.id`. When that post is no longer in the list (the
 * set was read again after the cache let it go), the posts that scored below the cursor, in arranged order.
 */
export function pageAfter(arranged: readonly Scored[], cursor: { score: number; id: string } | null, n: number): { posts: Scored[]; more: boolean } {
  let rest: readonly Scored[] = arranged;
  if (cursor) {
    const at = arranged.findIndex((s) => s.c.id === cursor.id);
    rest = at >= 0 ? arranged.slice(at + 1) : arranged.filter((s) => s.score < cursor.score || (s.score === cursor.score && s.c.id < cursor.id));
  }
  return { posts: rest.slice(0, n), more: rest.length > n };
}

// MARK: Topics

/** A narrowed "For you": posts at one airport (either end) or on one aircraft family. */
export type Topic = { kind: "airport"; key: string } | { kind: "aircraft"; key: string };

/** The topic in `airport=` or `aircraft=`, null without one; 400 for a bad one or both. */
export function parseTopic(q: URLSearchParams): Topic | null {
  const airport = q.get("airport");
  const aircraft = q.get("aircraft");
  if (airport !== null && aircraft !== null) throw new HttpError(400, "bad_topic");
  if (airport !== null) {
    const key = airport.trim().toUpperCase();
    if (!/^[A-Z]{3}$/.test(key)) throw new HttpError(400, "bad_topic");
    return { kind: "airport", key };
  }
  if (aircraft !== null) {
    const key = aircraft.trim().toUpperCase();
    if (!/^[A-Z0-9]{1,12}$/.test(key)) throw new HttpError(400, "bad_topic");
    return { kind: "aircraft", key };
  }
  return null;
}

export function matchesTopic(c: Candidate, t: Topic | null): boolean {
  if (!t) return true;
  if (t.kind === "airport") return c.dep === t.key || c.arr === t.key;
  return aircraftFamily(c.aircraft) === t.key;
}

// MARK: Cursor

/** Page two on: from the cached candidate set ("c"), or past it down posts_hot ("h"). */
export type ForYouCursor =
  | { mode: "c"; at: number; bucket: number; score: number; id: string }
  | { mode: "h"; hot: number; id: string };

function b64url(s: string): string {
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

export function encodeCursor(c: ForYouCursor): string {
  const o = c.mode === "c" ? { v: 2, m: "c", s: c.at, b: c.bucket, sc: c.score, id: c.id } : { v: 2, m: "h", hs: c.hot, id: c.id };
  return b64url(JSON.stringify(o));
}

/** The cursor in a token, or null when it isn't one of ours. */
export function decodeCursor(raw: string | null): ForYouCursor | null {
  if (!raw || raw.length > 300 || !/^[A-Za-z0-9_-]+$/.test(raw)) return null;
  let o: Record<string, unknown>;
  try {
    const padded = raw.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((raw.length + 3) % 4);
    o = JSON.parse(atob(padded));
  } catch {
    return null;
  }
  if (!o || typeof o !== "object" || o.v !== 2 || typeof o.id !== "string" || !ID.test(o.id)) return null;
  if (o.m === "c") {
    const { s, b, sc } = o;
    if (typeof s !== "number" || !Number.isInteger(s) || s < 0 || s > 1e15) return null;
    if (typeof b !== "number" || !Number.isInteger(b) || b < 0) return null;
    if (typeof sc !== "number" || !Number.isFinite(sc)) return null;
    return { mode: "c", at: s, bucket: b, score: sc, id: o.id };
  }
  if (o.m === "h") {
    if (typeof o.hs !== "number" || !Number.isFinite(o.hs)) return null;
    return { mode: "h", hot: o.hs, id: o.id };
  }
  return null;
}

// MARK: Settings

function setting(env: Env, name: string): string | undefined {
  const v = (env as unknown as Record<string, unknown>)[name];
  return typeof v === "string" ? v.trim() : undefined;
}

/**
 * Seconds a candidate set is fresh for page one: FORYOU_CACHE_SECONDS, default 60, "0" turns the cache off, at most
 * 300. Unset, it also turns off when FEED_CACHE_SECONDS is "0", so one switch turns every feed cache off.
 */
export function forYouCacheSeconds(env: Env): number {
  const raw = setting(env, "FORYOU_CACHE_SECONDS");
  if (!raw) return setting(env, "FEED_CACHE_SECONDS") === "0" ? 0 : 60;
  const n = Number(raw);
  return Number.isInteger(n) && n >= 0 ? Math.min(n, 300) : 60;
}

/** FORYOU_CANDIDATES, default 200, kept between 50 and 500. */
export function candidateCount(env: Env): number {
  const n = Number(setting(env, "FORYOU_CANDIDATES") ?? "");
  return Number.isInteger(n) && n > 0 ? Math.min(500, Math.max(50, n)) : DEFAULT_CANDIDATES;
}

// MARK: Routing

/** The ranked feed's routes, or null for any other request. Called by handleSocial before its own routes. */
export async function handleRanking(
  env: Env,
  url: URL,
  path: string,
  method: string,
  keyId: string,
  ctx?: ExecutionContext,
): Promise<Response | null> {
  if (path === "/posts" && method === "GET" && url.searchParams.get("scope") === "foryou") {
    return forYou(env, env.FEED_SECRET!, url, await viewerId(env, keyId), ctx);
  }
  if (path === "/trending") {
    if (method !== "GET") throw new HttpError(405, "method_not_allowed");
    return trending(env, url, ctx);
  }
  return null;
}

// MARK: Candidates

/** A post row with its hot_score and its author's account status. */
export interface RankedRow extends PostRow {
  hot_score: number;
  author_status: string;
}

/** The post columns with hot_score and the author's status, and no `liked` (it is read for the page alone). */
function rankedSelect(): string {
  return postSelect(false).replace(/^SELECT /, "SELECT p.hot_score, a.status AS author_status, ");
}

/** The top visible posts by hot_score. Exported for the plan test. */
export function candidateQuery(n: number): { text: string; params: unknown[] } {
  return {
    text: `${rankedSelect()} WHERE p.rowid IN (SELECT q.rowid FROM posts q WHERE q.status = 'visible' ORDER BY q.hot_score DESC, q.post_id DESC LIMIT ?)`,
    params: [n],
  };
}

/** The next `n` visible posts by hot_score after (hot, id). Exported for the plan test. */
export function tailQuery(hot: number, id: string, n: number): { text: string; params: unknown[] } {
  return {
    text: `${rankedSelect()} WHERE p.rowid IN (SELECT q.rowid FROM posts q WHERE q.status = 'visible' AND (q.hot_score, q.post_id) < (?, ?)
      ORDER BY q.hot_score DESC, q.post_id DESC LIMIT ?)`,
    params: [hot, id, n],
  };
}

function toCandidate(r: PostRow): Candidate {
  return { id: r.post_id, author: r.author, createdAt: r.created_at, likes: r.like_count, comments: r.comment_count, dep: r.dep, arr: r.arr, aircraft: r.aircraft };
}

/** The last row in hot_score order (the lowest), where the next window starts. */
export function lowest(rows: readonly RankedRow[]): RankedRow | null {
  let low: RankedRow | null = null;
  for (const r of rows) {
    if (!low || r.hot_score < low.hot_score || (r.hot_score === low.hot_score && r.post_id < low.post_id)) low = r;
  }
  return low;
}

/** The candidate rows for a snapshot bucket, from the edge cache when it has them. */
async function candidates(env: Env, url: URL, bucket: number, ttl: number, ctx?: ExecutionContext): Promise<{ rows: RankedRow[]; full: boolean; state: string }> {
  const n = candidateCount(env);
  const cache = ttl > 0 ? edgeCache() : null;
  const key = new Request(`${url.origin}/feed-cache/v2/foryou?b=${bucket}&s=${ttl}&n=${n}`);
  const hit = cache ? await cache.match(key) : undefined;
  if (hit) {
    const rows = (await hit.json()) as RankedRow[];
    return { rows, full: rows.length >= n, state: "hit" };
  }
  const q = candidateQuery(n);
  const res = await env.DB.prepare(q.text).bind(...q.params).all<RankedRow>();
  if (cache) {
    // Kept long enough for later pages of a snapshot taken near the end of the bucket.
    const keep = Math.max(ttl, SNAPSHOT_SECONDS) + ttl;
    const copy = new Response(JSON.stringify(res.results), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${keep}` } });
    await later(ctx, cache.put(key, copy));
  }
  return { rows: res.results, full: res.results.length >= n, state: cache ? "miss" : "off" };
}

// MARK: Reader

export interface Personal {
  affinity: Affinity;
  blocked: Set<string>;
}

/** Everything about one reader the ranking needs, in one D1 batch. Exported for the cost test. */
export async function readerData(env: Env, viewer: string): Promise<Personal> {
  const [blocks, follows, own, likes] = await env.DB.batch([
    env.DB.prepare("SELECT blocked AS id FROM blocks WHERE blocker = ?1 UNION SELECT blocker FROM blocks WHERE blocked = ?1").bind(viewer),
    env.DB.prepare("SELECT followee AS id FROM follows WHERE follower = ?1 LIMIT ?2").bind(viewer, MAX_FOLLOWS),
    env.DB.prepare("SELECT dep, arr, aircraft FROM posts WHERE author = ?1 AND status = 'visible' ORDER BY created_at DESC, post_id DESC LIMIT ?2").bind(
      viewer, OWN_POSTS_READ),
    env.DB.prepare(
      "SELECT p.author, p.dep, p.arr, p.aircraft FROM likes l JOIN posts p ON p.post_id = l.post_id WHERE l.account_id = ?1 ORDER BY l.rowid DESC LIMIT ?2",
    ).bind(viewer, LIKES_READ),
  ]);
  type Trip = { dep: string | null; arr: string | null; aircraft: string | null };
  const routes = new Map<string, number>();
  const airports = new Map<string, number>();
  const aircraft = new Map<string, number>();
  const note = (r: Trip, weight: number) => {
    const k = routeKey(r.dep, r.arr);
    if (k) routes.set(k, Math.max(routes.get(k) ?? 0, weight));
    for (const ap of [r.dep, r.arr]) if (ap) airports.set(ap, Math.max(airports.get(ap) ?? 0, weight));
    const f = aircraftFamily(r.aircraft);
    if (f) aircraft.set(f, Math.max(aircraft.get(f) ?? 0, weight));
  };
  for (const r of own.results as Trip[]) note(r, 1);
  const likedAuthors = new Map<string, number>();
  for (const r of likes.results as Array<Trip & { author: string }>) {
    if (r.author === viewer) continue;
    likedAuthors.set(r.author, (likedAuthors.get(r.author) ?? 0) + 1);
    note(r, 0.5);
  }
  return {
    affinity: { follows: new Set((follows.results as Array<{ id: string }>).map((r) => r.id)), likedAuthors, routes, airports, aircraft },
    blocked: new Set((blocks.results as Array<{ id: string }>).map((r) => r.id)),
  };
}

/** Which of these posts the reader liked: one primary-key probe per post on the page. */
async function likedAmong(env: Env, viewer: string, ids: string[]): Promise<Set<string>> {
  if (!viewer || !ids.length) return new Set();
  const res = await env.DB.prepare("SELECT post_id FROM likes WHERE account_id = ?1 AND post_id IN (SELECT value FROM json_each(?2))")
    .bind(viewer, JSON.stringify(ids))
    .all<{ post_id: string }>();
  return new Set(res.results.map((r) => r.post_id));
}

// MARK: For you

async function forYou(env: Env, secret: string, url: URL, viewer: string, ctx?: ExecutionContext): Promise<Response> {
  const q = url.searchParams;
  const n = Math.min(MAX_PAGE_SIZE, Math.max(1, Math.floor(Number(q.get("limit") ?? PAGE_SIZE)) || PAGE_SIZE));
  const topic = parseTopic(q);
  const before = q.get("before");
  const cursor = before ? decodeCursor(before) : null;
  if (before && !cursor) throw new HttpError(400, "bad_cursor");

  const nowMs = Date.now();
  const personal: Personal = viewer ? await readerData(env, viewer) : { affinity: NO_AFFINITY, blocked: new Set() };
  const shows = (r: RankedRow) => r.author_status === "active" && r.author !== viewer && !personal.blocked.has(r.author);

  let page: Scored[];
  let next: ForYouCursor | null = null;
  let state = "off";
  let rows: RankedRow[];

  if (cursor?.mode === "h") {
    if (topic) throw new HttpError(400, "bad_cursor");
    // Past the candidates: one window of posts_hot at a time, reordered for the reader within the window.
    const window = n;
    let from = { hot: cursor.hot, id: cursor.id };
    rows = [];
    let shown: RankedRow[] = [];
    for (let round = 0; round < TAIL_ROUNDS && shown.length === 0; round++) {
      const tq = tailQuery(from.hot, from.id, window);
      const res = await env.DB.prepare(tq.text).bind(...tq.params).all<RankedRow>();
      const low = lowest(res.results);
      rows = rows.concat(res.results);
      shown = res.results.filter(shows);
      next = low && res.results.length >= window ? { mode: "h", hot: low.hot_score, id: low.post_id } : null;
      if (!next) break;
      from = { hot: next.hot, id: next.id };
    }
    page = arrange(rankCandidates(shown.map(toCandidate), personal.affinity, nowMs));
  } else {
    const ttl = forYouCacheSeconds(env);
    // Page one takes the scores now; later pages at the snapshot's own time, against its own candidate set.
    const at = cursor ? cursor.at : nowMs;
    const bucket = cursor ? cursor.bucket : ttl > 0 ? Math.floor(nowMs / (ttl * 1000)) : 0;
    const set = await candidates(env, url, bucket, ttl, ctx);
    rows = set.rows;
    state = set.state;
    const allowed = rows.filter(shows).map(toCandidate).filter((c) => matchesTopic(c, topic));
    const arranged = arrange(rankCandidates(allowed, personal.affinity, at));
    const slice = pageAfter(arranged, cursor, n);
    page = slice.posts;
    const last = page[page.length - 1];
    if (slice.more && last) next = { mode: "c", at, bucket, score: last.score, id: last.c.id };
    else if (set.full && !topic) {
      // Every candidate has been shown: carry on below the lowest one.
      const low = lowest(rows);
      if (low) next = { mode: "h", hot: low.hot_score, id: low.post_id };
    }
  }

  const byId = new Map(rows.map((r) => [r.post_id, r]));
  const liked = await likedAmong(env, viewer, page.map((s) => s.c.id));
  const nowSec = Math.floor(nowMs / 1000);
  const posts: PostOut[] = await Promise.all(
    page.map((s) => {
      const row = byId.get(s.c.id)!;
      return postJSON({ ...row, liked: liked.has(row.post_id) ? 1 : 0 }, viewer, secret, url.origin, nowSec);
    }),
  );
  return json({ posts, next: next ? encodeCursor(next) : null }, 200, { "x-foryou-cache": state });
}

// MARK: Trending

export type TrendKind = "airport" | "aircraft";

export interface Trend {
  key: string;
  posts: number;
  /** Different people who posted it: the ranking's first key, so one busy account can't make something trend. */
  authors: number;
  likes: number;
}

export interface TrendingRow {
  dep: string | null;
  arr: string | null;
  aircraft: string | null;
  author: string;
  like_count: number;
}

/** The top airports (either end of a post's route) and aircraft families in these posts. */
export function tallyTrending(rows: readonly TrendingRow[], top = TRENDING_TOP): { airport: Trend[]; aircraft: Trend[] } {
  type Acc = { posts: number; authors: Set<string>; likes: number };
  const tallies: Record<TrendKind, Map<string, Acc>> = { airport: new Map(), aircraft: new Map() };
  const add = (kind: TrendKind, key: string, r: TrendingRow) => {
    let t = tallies[kind].get(key);
    if (!t) tallies[kind].set(key, (t = { posts: 0, authors: new Set(), likes: 0 }));
    t.posts++;
    t.authors.add(r.author);
    t.likes += r.like_count;
  };
  for (const r of rows) {
    const ends = new Set([r.dep, r.arr].filter((x): x is string => !!x && /^[A-Z]{3}$/.test(x)));
    for (const ap of ends) add("airport", ap, r);
    const f = aircraftFamily(r.aircraft);
    if (f) add("aircraft", f, r);
  }
  const ranked = (m: Map<string, Acc>): Trend[] =>
    [...m.entries()]
      .map(([key, t]) => ({ key, posts: t.posts, authors: t.authors.size, likes: t.likes }))
      .sort((a, b) => b.authors - a.authors || b.posts - a.posts || b.likes - a.likes || (a.key < b.key ? -1 : a.key > b.key ? 1 : 0))
      .slice(0, top);
  return { airport: ranked(tallies.airport), aircraft: ranked(tallies.aircraft) };
}

/** The last day's visible posts by active people, newest first, through posts_feed. Exported for the plan test. */
export function trendingQuery(since: number): { text: string; params: unknown[] } {
  return {
    text: `SELECT q.dep, q.arr, q.aircraft, q.author, q.like_count FROM posts q
      WHERE q.status = 'visible' AND q.created_at > ?
        AND EXISTS (SELECT 1 FROM accounts x WHERE x.account_id = q.author AND x.status = 'active')
      ORDER BY q.created_at DESC LIMIT ?`,
    params: [since, TRENDING_POSTS_READ],
  };
}

/** Recounts trending and replaces the table in one batch. A few thousand rows read, a couple of dozen written. */
export async function refreshTrending(env: Env, nowMs: number): Promise<{ airport: Trend[]; aircraft: Trend[] }> {
  const q = trendingQuery(nowMs - TRENDING_HOURS * 3_600_000);
  const res = await env.DB.prepare(q.text).bind(...q.params).all<TrendingRow>();
  const t = tallyTrending(res.results);
  const insert = "INSERT INTO trending (kind, rank, key, posts, authors, likes, computed_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)";
  // A 'counted' row (rank 0, never shown) records the count's time even when nothing is trending, so a quiet server
  // doesn't read as never counted and recount on every cron run.
  const stmts = [env.DB.prepare("DELETE FROM trending"), env.DB.prepare(insert).bind("counted", 0, "", 0, 0, 0, nowMs)];
  for (const kind of ["airport", "aircraft"] as const) {
    t[kind].forEach((x, i) => stmts.push(env.DB.prepare(insert).bind(kind, i + 1, x.key, x.posts, x.authors, x.likes, nowMs)));
  }
  await env.DB.batch(stmts);
  return t;
}

/** True when a recount is due in this cron run. `lastMs` is the last count's time (null when never counted). */
export function trendingDue(now: number, slot: number, lastMs: number | null, busy: boolean): boolean {
  // A server that has never counted counts at once, whatever the run.
  if (lastMs === null) return true;
  if (busy) return false;
  const age = now - Math.floor(lastMs / 1000);
  if (TRENDING_SLOTS.includes(slot) && age >= TRENDING_MIN_AGE_SECONDS) return true;
  return slot !== 0 && age >= TRENDING_STALE_SECONDS;
}

/**
 * The cron's hook: recounts every TRENDING_EVERY_SECONDS, in the TRENDING_SLOTS runs, and at once on a server that
 * has never counted. `now` in seconds, as the cron passes it; `slot` is the run's ten-minute slot of the hour
 * (src/cron.ts); `busy` skips the recount for a run that already spent its CPU on large flight answers.
 */
export async function refreshTrendingIfDue(env: Env, now: number, opts: { slot?: number; busy?: boolean } = {}): Promise<boolean> {
  const slot = opts.slot ?? Math.floor((now % 3600) / 600);
  const last = await env.DB.prepare("SELECT MAX(computed_at) AS at FROM trending").first<{ at: number | null }>();
  if (!trendingDue(now, slot, last?.at ?? null, opts.busy ?? false)) return false;
  await refreshTrending(env, now * 1000);
  return true;
}

/** What the cron last counted: the same for everyone, so kept in the edge cache. */
async function trending(env: Env, url: URL, ctx?: ExecutionContext): Promise<Response> {
  const ttl = forYouCacheSeconds(env) > 0 ? TRENDING_CACHE_SECONDS : 0;
  const cache = ttl > 0 ? edgeCache() : null;
  const key = new Request(`${url.origin}/feed-cache/v1/trending`);
  const hit = cache ? await cache.match(key) : undefined;
  if (hit) return json(await hit.json(), 200, { "x-foryou-cache": "hit" });
  const res = await env.DB.prepare("SELECT kind, rank, key, posts, authors, likes, computed_at FROM trending ORDER BY kind, rank LIMIT 40").all<
    Trend & { kind: string; rank: number; computed_at: number }
  >();
  const pick = (kind: TrendKind): Trend[] =>
    res.results.filter((r) => r.kind === kind).map((r) => ({ key: r.key, posts: r.posts, authors: r.authors, likes: r.likes }));
  const computedAt = res.results.length ? Math.max(...res.results.map((r) => r.computed_at)) : null;
  const body = { airports: pick("airport"), aircraft: pick("aircraft"), hours: TRENDING_HOURS, computedAt };
  if (cache) {
    const copy = new Response(JSON.stringify(body), { headers: { "content-type": "application/json", "cache-control": `public, max-age=${ttl}` } });
    await later(ctx, cache.put(key, copy));
  }
  return json(body, 200, { "x-foryou-cache": cache ? "miss" : "off" });
}
