// "For you" (src/ranking.ts): the hot_score column, scoring and diversity, paging on snapshot and keyset cursors, what
// a page may show, the query plans and what a page costs, and trending airports and aircraft.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { newId } from "../src/photos";
import {
  AUTHOR_PER_WINDOW,
  AUTHOR_WINDOW,
  type Candidate,
  DECADE_MS,
  NO_AFFINITY,
  RANK_EPOCH_MS,
  type Scored,
  WEIGHTS,
  aircraftFamily,
  arrange,
  candidateQuery,
  decodeCursor,
  encodeCursor,
  engagementScore,
  forYouCacheSeconds,
  hotScore,
  pageAfter,
  rankCandidates,
  readerData,
  refreshTrending,
  refreshTrendingIfDue,
  TRENDING_SLOTS,
  routeKey,
  tailQuery,
  tallyTrending,
  trendingQuery,
} from "../src/ranking";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const CACHED: Env = { ...E, FORYOU_CACHE_SECONDS: "60" } as Env;
/** Paging through a whole feed a post at a time takes more than the default 60 requests a minute. */
const ROOMY: Env = { ...E, RATE_KEY_PER_MINUTE: "100000", RATE_IP_PER_MINUTE: "100000" } as Env;

let counter = 0x9000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

function call(method: string, path: string, opts: { token?: string; body?: unknown; e?: Env } = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": `10.9.${counter % 250}.${Math.floor(Math.random() * 250)}` };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: string | undefined;
  if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(BASE + path, { method, headers, body }), opts.e ?? E);
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name: string): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name } });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

interface Seed {
  author: string;
  hoursAgo: number;
  likes?: number;
  comments?: number;
  dep?: string;
  arr?: string;
  aircraft?: string;
  status?: string;
}

/** Writes posts straight to D1 with the given counts and ages. Returns their ids in the same order. */
async function seed(rows: Seed[], now = Date.now()): Promise<string[]> {
  const ids = rows.map(() => newId());
  await E.DB.batch(
    rows.map((r, i) =>
      E.DB.prepare(
        `INSERT INTO posts (post_id, author, caption, dep, arr, aircraft, flight_number, flight_date, status, like_count, comment_count, created_at)
         VALUES (?1, ?2, 'seeded', ?3, ?4, ?5, ?6, '2026-12-20', ?7, ?8, ?9, ?10)`,
      ).bind(ids[i], r.author, r.dep ?? null, r.arr ?? null, r.aircraft ?? null, r.dep ? "VL 1" : null, r.status ?? "visible", r.likes ?? 0,
        r.comments ?? 0, Math.round(now - r.hoursAgo * 3_600_000)),
    ),
  );
  return ids;
}

async function clearPosts() {
  await E.DB.batch([E.DB.prepare("DELETE FROM posts"), E.DB.prepare("DELETE FROM likes"), E.DB.prepare("DELETE FROM follows"), E.DB.prepare("DELETE FROM blocks")]);
}

/** Every page of "For you", following `next` until it is null. */
async function allForYou(t: string | undefined, limit: number, e: Env = ROOMY, extra = ""): Promise<{ ids: string[]; authors: string[]; pages: number }> {
  const ids: string[] = [];
  const authors: string[] = [];
  let next: string | null = null;
  let pages = 0;
  do {
    const r = await call("GET", `/v1/social/posts?scope=foryou&limit=${limit}${extra}${next ? `&before=${next}` : ""}`, { token: t, e });
    expect(r.status).toBe(200);
    const page = (await r.json()) as any;
    ids.push(...page.posts.map((p: any) => p.id));
    authors.push(...page.posts.map((p: any) => p.author.id));
    next = page.next;
    pages++;
    expect(pages).toBeLessThan(200);
  } while (next);
  return { ids, authors, pages };
}

/** The most posts by one author in any `w` in a row. */
function maxInWindow(list: string[], w: number): number {
  let best = 0;
  for (let i = 0; i < list.length; i++) {
    const counts = new Map<string, number>();
    for (const a of list.slice(i, i + w)) counts.set(a, (counts.get(a) ?? 0) + 1);
    best = Math.max(best, ...counts.values());
  }
  return best;
}

function maxRun(list: string[]): number {
  let best = 0, run = 0;
  for (let i = 0; i < list.length; i++) {
    run = i > 0 && list[i] === list[i - 1] ? run + 1 : 1;
    best = Math.max(best, run);
  }
  return best;
}

function cand(id: string, author: string, hoursAgo: number, likes = 0, extra: Partial<Candidate> = {}, now = RANK_EPOCH_MS + 100 * DECADE_MS): Candidate {
  return { id: id.padEnd(22, "x"), author, createdAt: now - hoursAgo * 3_600_000, likes, comments: 0, dep: null, arr: null, aircraft: null, ...extra };
}

describe("hot_score", () => {
  it("is a generated column that matches hotScore() and follows every counter change", async () => {
    await clearPosts();
    const a = await person("Hot Author");
    const counts = [0, 1, 2, 3, 5, 9, 10, 29, 30, 99, 150, 299, 500, 999, 2500, 9999, 50000, 99999, 250000];
    const now = Date.now();
    const ids = await seed(counts.map((c, i) => ({ author: a.id, hoursAgo: i, likes: c, comments: i % 3 })), now);
    const rows = await E.DB.prepare("SELECT post_id, like_count, comment_count, created_at, hot_score FROM posts WHERE post_id IN (SELECT value FROM json_each(?1))")
      .bind(JSON.stringify(ids))
      .all<{ like_count: number; comment_count: number; created_at: number; hot_score: number }>();
    expect(rows.results.length).toBe(counts.length);
    for (const r of rows.results) expect(r.hot_score).toBeCloseTo(hotScore(r.like_count, r.comment_count, r.created_at), 9);

    // A like through the API moves the score in the same statement as the counter.
    const fan = await person("Hot Fan");
    const before = await E.DB.prepare("SELECT hot_score FROM posts WHERE post_id = ?1").bind(ids[0]).first<{ hot_score: number }>();
    expect((await call("PUT", `/v1/social/posts/${ids[0]}/like`, { token: fan.token })).status).toBe(200);
    const after = await E.DB.prepare("SELECT hot_score, like_count, comment_count, created_at FROM posts WHERE post_id = ?1")
      .bind(ids[0])
      .first<{ hot_score: number; like_count: number; comment_count: number; created_at: number }>();
    expect(after!.hot_score).toBeGreaterThan(before!.hot_score);
    expect(after!.hot_score).toBeCloseTo(hotScore(after!.like_count, after!.comment_count, after!.created_at), 9);
  });

  it("uses a log curve close to log10(1 + likes + 2 × comments)", () => {
    let prev = -1;
    for (let x = 0; x <= 120_000; x += x < 100 ? 1 : 97) {
      const v = engagementScore(x, 0);
      expect(v).toBeGreaterThanOrEqual(prev);
      if (x <= 99_999) expect(Math.abs(v - Math.log10(1 + x))).toBeLessThan(0.08);
      prev = v;
    }
    expect(engagementScore(0, 5)).toBe(engagementScore(10, 0));
    expect(engagementScore(10 ** 9, 0)).toBe(5);
    // Ten times the engagement is worth 12.5 hours.
    expect(hotScore(99, 0, RANK_EPOCH_MS) - hotScore(9, 0, RANK_EPOCH_MS)).toBeCloseTo(1, 9);
    expect(hotScore(9, 0, RANK_EPOCH_MS + DECADE_MS) - hotScore(9, 0, RANK_EPOCH_MS)).toBeCloseTo(1, 9);
  });
});

describe("scoring", () => {
  it("reads aircraft families and undirected routes", () => {
    expect(aircraftFamily("Boeing 787-9")).toBe("787");
    expect(aircraftFamily("B787-10")).toBe("787");
    expect(aircraftFamily("Airbus A350-900")).toBe("A350");
    expect(aircraftFamily("Airbus A321neo")).toBe("A321");
    expect(aircraftFamily("Embraer E190")).toBe("E190");
    expect(aircraftFamily("ATR 72-600")).toBe("ATR72");
    expect(aircraftFamily("De Havilland Dash 8-400")).toBe("DASH8");
    expect(aircraftFamily("Boeing 737 MAX 8")).toBe("737");
    expect(aircraftFamily("Cessna")).toBeNull();
    expect(aircraftFamily(null)).toBeNull();
    expect(routeKey("LHR", "DEL")).toBe("DEL-LHR");
    expect(routeKey("DEL", "LHR")).toBe("DEL-LHR");
    expect(routeKey(null, "LHR")).toBeNull();
  });

  it("decays engagement with age, adds affinity and freshness, and spreads out a prolific author", () => {
    const now = RANK_EPOCH_MS + 100 * DECADE_MS;
    // 10x the likes beats a post 6 hours newer, but not one 20 hours newer.
    let r = rankCandidates([cand("old", "a", 12, 99), cand("new", "b", 6, 9)], NO_AFFINITY, now);
    expect(r.map((s) => s.c.author)).toEqual(["a", "b"]);
    r = rankCandidates([cand("old", "a", 30, 99), cand("new", "b", 10, 9)], NO_AFFINITY, now);
    expect(r.map((s) => s.c.author)).toEqual(["b", "a"]);

    // Following someone lifts their post over a slightly better one.
    const follows = { ...NO_AFFINITY, follows: new Set(["f"]) };
    r = rankCandidates([cand("x", "s", 5, 20), cand("y", "f", 5, 10)], follows, now);
    expect(r[0].c.author).toBe("f");

    // Routes and aircraft you fly count; airports count less than the route itself.
    const flier = { ...NO_AFFINITY, routes: new Map([["DEL-LHR", 1]]), airports: new Map([["LHR", 1], ["DEL", 1]]), aircraft: new Map([["A350", 1]]) };
    const onRoute = cand("r", "p", 8, 5, { dep: "LHR", arr: "DEL" });
    const atAirport = cand("q", "o", 8, 5, { dep: "LHR", arr: "JFK" });
    const sameType = cand("t", "n", 8, 5, { aircraft: "Airbus A350-1000" });
    const plain = cand("u", "m", 8, 5);
    r = rankCandidates([plain, sameType, atAirport, onRoute], flier, now);
    expect(r.map((s) => s.c.author)).toEqual(["p", "n", "o", "m"]);
    expect(r[0].score - r[3].score).toBeCloseTo(WEIGHTS.route, 9);

    // Something you only liked counts half.
    const liker = { ...NO_AFFINITY, airports: new Map([["HND", 0.5]]), aircraft: new Map([["787", 0.5]]) };
    const liked = rankCandidates([cand("v", "l", 8, 5, { dep: "SFO", arr: "HND", aircraft: "Boeing 787-9" }), cand("w", "k", 8, 5)], liker, now);
    expect(liked[0].score - liked[1].score).toBeCloseTo(0.5 * (WEIGHTS.airport + WEIGHTS.aircraft), 9);

    // A brand-new post gets the freshness bonus.
    const fresh = rankCandidates([cand("z", "z", 0)], NO_AFFINITY, now)[0].score;
    const stale = rankCandidates([cand("z", "z", 5)], NO_AFFINITY, now)[0].score;
    expect(fresh - stale).toBeCloseTo(WEIGHTS.fresh + 5 / 12.5, 9);

    // Ten equally good posts by one author don't hold the top ten.
    const flood = Array.from({ length: 10 }, (_, i) => cand(`a${i}`, "loud", 1, 50));
    const others = Array.from({ length: 5 }, (_, i) => cand(`b${i}`, `quiet${i}`, 2, 20));
    r = rankCandidates([...flood, ...others], NO_AFFINITY, now);
    expect(r.slice(0, 10).filter((s) => s.c.author === "loud").length).toBeLessThan(6);
  });

  it("never lets one author fill a page, across page breaks too", () => {
    const now = RANK_EPOCH_MS + 100 * DECADE_MS;
    const posts = [
      ...Array.from({ length: 8 }, (_, i) => cand(`a${i}`, "a", 0.1 * i, 200)),
      ...Array.from({ length: 4 }, (_, i) => cand(`b${i}`, "b", 3 + i, 10)),
      ...Array.from({ length: 4 }, (_, i) => cand(`c${i}`, "c", 3 + i, 10)),
      ...Array.from({ length: 4 }, (_, i) => cand(`d${i}`, `d${i}`, 9 + i, 3)),
    ];
    // Without fatigue and arranging, "a" would fill the top eight.
    const plain = posts.map((c) => ({ c, score: hotScore(c.likes, c.comments, c.createdAt) })).sort((x, y) => y.score - x.score);
    expect(plain.slice(0, 8).every((s) => s.c.author === "a")).toBe(true);
    const arranged = arrange(rankCandidates(posts, NO_AFFINITY, now));
    for (const size of [1, 3, 4, 7]) {
      const out: string[] = [];
      let cursor: { score: number; id: string } | null = null;
      for (let i = 0; i < 40; i++) {
        const p = pageAfter(arranged, cursor, size);
        out.push(...p.posts.map((s) => s.c.author));
        const last = p.posts[p.posts.length - 1];
        if (!p.more || !last) break;
        cursor = { score: last.score, id: last.c.id };
      }
      expect(out.length).toBe(posts.length);
      expect(maxRun(out)).toBeLessThanOrEqual(2);
      // Every ten posts in a row hold at most three by "a", as long as others are left to fill in.
      expect(maxInWindow(out.slice(0, 14), AUTHOR_WINDOW)).toBeLessThanOrEqual(AUTHOR_PER_WINDOW);
    }
    // Arranging alone, from plain score order with "a" on top.
    const fromPlain = arrange(plain).map((s) => s.c.author);
    expect(maxRun(fromPlain)).toBeLessThanOrEqual(2);
    expect(fromPlain.slice(0, 10).filter((a) => a === "a").length).toBeLessThanOrEqual(AUTHOR_PER_WINDOW);
  });

  it("keeps the best post first and only moves what the rules need", () => {
    const s = (id: string, author: string, score: number): Scored => ({ c: cand(id, author, 1), score });
    const out = arrange([s("1", "a", 9), s("2", "b", 8), s("3", "c", 7)]).map((x) => x.c.id.slice(0, 1));
    expect(out).toEqual(["1", "2", "3"]);
    // A cursor whose post is gone falls back to the scores.
    const list = arrange([s("1", "a", 9), s("2", "b", 8), s("3", "c", 7), s("4", "d", 6)]);
    const p = pageAfter(list, { score: 7.5, id: "z".repeat(22) }, 10);
    expect(p.posts.map((x) => x.c.id.slice(0, 1))).toEqual(["3", "4"]);
  });

  it("mixes routes when it can", () => {
    const s = (id: string, author: string, score: number, dep: string, arr: string) => ({ c: cand(id, author, 1, 0, { dep, arr }), score });
    const page = [s("1", "a", 9, "LHR", "DEL"), s("2", "b", 8, "DEL", "LHR"), s("3", "c", 7, "JFK", "LAX"), s("4", "d", 6, "SFO", "HND")];
    const out = arrange(page).map((x) => routeKey(x.c.dep, x.c.arr));
    for (let i = 1; i < out.length; i++) expect(out[i]).not.toBe(out[i - 1]);
  });

  it("round-trips cursors and refuses anything else", () => {
    const snap = { mode: "c" as const, at: 1_766_000_000_123, bucket: 29_433_333, score: -1.234567890123, id: "a".repeat(22) };
    const t = encodeCursor(snap);
    expect(t).toMatch(/^[A-Za-z0-9_-]+$/);
    expect(decodeCursor(t)).toEqual(snap);
    const hot = { mode: "h" as const, hot: 31.987654321012345, id: "b".repeat(22) };
    expect(decodeCursor(encodeCursor(hot))).toEqual(hot);
    for (const bad of ["", "abc", "1766000000123_" + "a".repeat(22), t + "!", "eyJ2IjoyfQ", btoa(JSON.stringify({ v: 2, m: "c", s: 1, b: 1, sc: "x", id: "a".repeat(22) })),
      btoa(JSON.stringify({ v: 2, m: "h", hs: 1, id: "short" })), btoa(JSON.stringify({ v: 2, m: "x", id: "a".repeat(22) }))]) {
      expect(decodeCursor(bad)).toBeNull();
    }
  });

  it("follows FEED_CACHE_SECONDS = 0 unless set itself", () => {
    expect(forYouCacheSeconds({ ...E, FEED_CACHE_SECONDS: "0" } as Env)).toBe(0);
    expect(forYouCacheSeconds({ ...E, FEED_CACHE_SECONDS: "30" } as Env)).toBe(60);
    expect(forYouCacheSeconds({ ...E, FORYOU_CACHE_SECONDS: "90" } as Env)).toBe(90);
    expect(forYouCacheSeconds({ ...E, FORYOU_CACHE_SECONDS: "9000" } as Env)).toBe(300);
  });
});

describe("GET /v1/social/posts?scope=foryou", () => {
  it("ranks by engagement, recency and the reader's ties, and shows only what the reader may see", async () => {
    await clearPosts();
    const reader = await person("Reader");
    const star = await person("Star");
    const friend = await person("Friend");
    const stranger = await person("Stranger");
    const blocker = await person("Blocker");
    const banned = await person("Banned");
    const [hit, , friendPost, , , heldPost, removedPost, blockedPost, bannedPost, ownPost] = await seed([
      { author: star.id, hoursAgo: 3, likes: 300 },
      { author: stranger.id, hoursAgo: 3, likes: 2 },
      { author: friend.id, hoursAgo: 3, likes: 2 },
      { author: stranger.id, hoursAgo: 40, likes: 5 },
      { author: star.id, hoursAgo: 60, likes: 0 },
      { author: star.id, hoursAgo: 1, likes: 999, status: "held" },
      { author: star.id, hoursAgo: 1, likes: 999, status: "removed" },
      { author: blocker.id, hoursAgo: 1, likes: 999 },
      { author: banned.id, hoursAgo: 1, likes: 999 },
      { author: reader.id, hoursAgo: 1, likes: 999 },
    ]);
    await E.DB.batch([
      E.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, 0)").bind(reader.id, friend.id),
      E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 0)").bind(blocker.id, reader.id),
      E.DB.prepare("UPDATE accounts SET status = 'banned' WHERE account_id = ?1").bind(banned.id),
      E.DB.prepare("INSERT INTO likes (post_id, account_id, created_at) VALUES (?1, ?2, 0)").bind(hit, reader.id),
    ]);
    const page = await j(call("GET", "/v1/social/posts?scope=foryou", { token: reader.token }));
    const ids = page.posts.map((p: any) => p.id);
    expect(ids[0]).toBe(hit);
    expect(page.posts[0].likedByMe).toBe(true);
    // The followed friend's post outranks the stranger's equal one.
    expect(ids[1]).toBe(friendPost);
    for (const hidden of [heldPost, removedPost, blockedPost, bannedPost, ownPost]) expect(ids).not.toContain(hidden);
    expect(ids.length).toBe(5);
    expect(page.next).toBeNull();

    // Without an account: no ties, but the same rules on what shows (blocks aside).
    const anon = await j(call("GET", "/v1/social/posts?scope=foryou", { token: token() }));
    const anonIds = anon.posts.map((p: any) => p.id);
    expect(anonIds.slice(0, 2).sort()).toEqual([blockedPost, ownPost].sort());
    expect(anonIds[2]).toBe(hit);
    expect(anonIds).toContain(blockedPost);
    expect(anonIds).toContain(ownPost);
    for (const hidden of [heldPost, removedPost, bannedPost]) expect(anonIds).not.toContain(hidden);
    expect(anon.posts.every((p: any) => p.likedByMe === false && p.mine === false)).toBe(true);
  });

  it("pages through every candidate exactly once, with no author three times in a row", async () => {
    await clearPosts();
    const reader = await person("Pager");
    const authors = await Promise.all(["P1", "P2", "P3", "P4", "P5"].map((n) => person(n)));
    const rows: Seed[] = [];
    // One loud author with many strong posts, others with a few; same timestamps for ties.
    for (let i = 0; i < 12; i++) rows.push({ author: authors[0].id, hoursAgo: 1, likes: 100 });
    for (let i = 0; i < 28; i++) rows.push({ author: authors[1 + (i % 4)].id, hoursAgo: (i % 7) * 2, likes: i % 5, dep: i % 2 ? "LHR" : "JFK", arr: i % 2 ? "DEL" : "LAX" });
    const ids = await seed(rows);
    for (const limit of [1, 3, 7, 50]) {
      const all = await allForYou(reader.token, limit);
      expect(new Set(all.ids).size).toBe(all.ids.length);
      expect([...all.ids].sort()).toEqual([...ids].sort());
      // The loud author's posts are spread out: some of the first ten are someone else's.
      expect(all.authors.slice(0, 10).filter((a) => a !== authors[0].id).length).toBeGreaterThan(3);
      expect(maxRun(all.authors.slice(0, 30))).toBeLessThanOrEqual(2);
      expect(maxInWindow(all.authors.slice(0, 30), AUTHOR_WINDOW)).toBeLessThanOrEqual(AUTHOR_PER_WINDOW);
    }
  });

  it("carries on past the candidates down posts_hot, every post once", async () => {
    await clearPosts();
    const reader = await person("Scroller");
    const authors = await Promise.all(["T1", "T2", "T3", "T4", "T5", "T6"].map((n) => person(n)));
    const blocked = await person("Tail Blocked");
    const rows: Seed[] = Array.from({ length: 130 }, (_, i) => ({ author: authors[i % 6].id, hoursAgo: i * 0.7, likes: (i * 7) % 23 }));
    const ids = await seed(rows);
    const hidden = await seed([{ author: blocked.id, hoursAgo: 80 }, { author: blocked.id, hoursAgo: 90 }, { author: reader.id, hoursAgo: 85 }]);
    await E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 0)").bind(reader.id, blocked.id).run();
    const small = { ...ROOMY, FORYOU_CANDIDATES: "50" } as Env;
    for (const limit of [20, 7]) {
      const all = await allForYou(reader.token, limit, small);
      expect(all.ids.length).toBe(ids.length);
      expect([...all.ids].sort()).toEqual([...ids].sort());
      for (const h of hidden) expect(all.ids).not.toContain(h);
      expect(all.pages).toBeGreaterThan(130 / limit);
    }
    // A topic stays inside the candidate set.
    const r = await call("GET", "/v1/social/posts?scope=foryou&limit=50&airport=LHR", { token: reader.token, e: small });
    expect(((await r.json()) as any).next).toBeNull();
  });

  it("keeps later pages on the first page's snapshot while it is cached", async () => {
    await clearPosts();
    const reader = await person("Snapshot");
    const others = await Promise.all(["S1", "S2", "S3"].map((n) => person(n)));
    const ids = await seed(Array.from({ length: 15 }, (_, i) => ({ author: others[i % 3].id, hoursAgo: i, likes: 15 - i })));
    const first = await call("GET", "/v1/social/posts?scope=foryou&limit=5", { token: reader.token, e: CACHED });
    const p1 = (await first.json()) as any;
    expect(p1.posts.length).toBe(5);
    // Meanwhile the last post becomes the most liked and a new post appears.
    const last = ids[14];
    await E.DB.prepare("UPDATE posts SET like_count = 5000 WHERE post_id = ?1").bind(last).run();
    await seed([{ author: others[0].id, hoursAgo: 0, likes: 50 }]);
    const seen: string[] = p1.posts.map((p: any) => p.id);
    let next = p1.next;
    while (next) {
      const r = await call("GET", `/v1/social/posts?scope=foryou&limit=5&before=${next}`, { token: reader.token, e: CACHED });
      expect(r.headers.get("x-foryou-cache")).toBe("hit");
      const page = (await r.json()) as any;
      seen.push(...page.posts.map((p: any) => p.id));
      next = page.next;
    }
    expect(seen.length).toBe(15);
    expect(new Set(seen).size).toBe(15);
    expect([...seen].sort()).toEqual([...ids].sort());
  });

  it("narrows to an airport or an aircraft family and refuses bad input", async () => {
    await clearPosts();
    const reader = await person("Narrow");
    const a = await person("Topical");
    const [x, y, z] = await seed([
      { author: a.id, hoursAgo: 1, dep: "LHR", arr: "DEL", aircraft: "Airbus A350-900" },
      { author: a.id, hoursAgo: 2, dep: "DEL", arr: "BOM", aircraft: "Boeing 787-9" },
      { author: a.id, hoursAgo: 1, dep: "JFK", arr: "LAX", aircraft: "Airbus A350-1000", likes: 500 },
    ]);
    const ids = async (qs: string) => (await j(call("GET", `/v1/social/posts?scope=foryou${qs}`, { token: reader.token }))).posts.map((p: any) => p.id).sort();
    expect(await ids("&airport=del")).toEqual([x, y].sort());
    expect(await ids("&aircraft=a350")).toEqual([x, z].sort());
    expect(await ids("&aircraft=787")).toEqual([y]);
    for (const bad of ["&airport=DE", "&airport=DEL&aircraft=787", "&aircraft=A3-50", "&before=1766000000000_aaaaaaaaaaaaaaaaaaaaaa"]) {
      expect((await call("GET", `/v1/social/posts?scope=foryou${bad}`, { token: reader.token })).status).toBe(400);
    }
    // Other scopes are untouched.
    expect((await call("GET", "/v1/social/posts?scope=all", { token: reader.token })).status).toBe(200);
  });
});

describe("trending", () => {
  it("ranks airports and aircraft by how many people posted them", () => {
    const row = (author: string, dep: string | null, arr: string | null, aircraft: string | null, like_count = 0) => ({ author, dep, arr, aircraft, like_count });
    const t = tallyTrending([
      row("a", "LHR", "DEL", "Airbus A350-900", 3),
      row("b", "DEL", "BOM", "A350-1000", 4),
      row("c", "DEL", "LHR", "Boeing 787-9"),
      // One busy account posting the same airport many times doesn't beat three people.
      ...Array.from({ length: 6 }, () => row("spam", "XYZ", "QQQ", "Cessna 172", 50)),
    ]);
    expect(t.airport[0]).toEqual({ key: "DEL", posts: 3, authors: 3, likes: 7 });
    // People first, then posts: the busy account's airports come after DEL and LHR, though before BOM's single post.
    expect(t.airport.map((x) => x.key)).toEqual(["DEL", "LHR", "QQQ", "XYZ", "BOM"]);
    expect(t.airport.find((x) => x.key === "XYZ")).toEqual({ key: "XYZ", posts: 6, authors: 1, likes: 300 });
    expect(t.aircraft.map((x) => x.key)).toEqual(["A350", "CESSNA172", "787"]);
    expect(tallyTrending([], 8)).toEqual({ airport: [], aircraft: [] });
  });

  it("is counted by the cron into the trending table and served from it", async () => {
    await clearPosts();
    const reader = await person("Trends");
    const a = await person("Trender A");
    const b = await person("Trender B");
    const banned = await person("Trender Banned");
    await E.DB.prepare("UPDATE accounts SET status = 'banned' WHERE account_id = ?1").bind(banned.id).run();
    await seed([
      { author: a.id, hoursAgo: 1, dep: "LHR", arr: "DEL", aircraft: "Airbus A350-900", likes: 3 },
      { author: b.id, hoursAgo: 2, dep: "DEL", arr: "LHR", aircraft: "Airbus A350-900", likes: 4 },
      { author: a.id, hoursAgo: 3, dep: "SFO", arr: "HND", aircraft: "Boeing 787-9", likes: 40 },
      { author: a.id, hoursAgo: 30, dep: "JFK", arr: "LAX" },
      { author: a.id, hoursAgo: 1, dep: "MAA", arr: "BOM", status: "held" },
      { author: banned.id, hoursAgo: 1, dep: "CDG", arr: "AMS", aircraft: "Embraer E190" },
    ]);
    // Never counted: empty lists.
    let body = await j(call("GET", "/v1/social/trending", { token: reader.token }));
    expect(body).toEqual({ airports: [], aircraft: [], hours: 24, computedAt: null });

    const now = Math.floor(Date.now() / 1000);
    // xx:20 or xx:50, a slot that isn't one of TRENDING_SLOTS (src/cron.ts).
    const notDue = now - (now % 1800) + 1200;
    // On a server that has never counted, the first cron run counts even when it isn't due.
    expect(await refreshTrendingIfDue(E, notDue)).toBe(true);
    expect(await refreshTrendingIfDue(E, notDue)).toBe(false);
    // The next trending slot (xx:10 or xx:40) is due, 20 minutes on.
    const due = notDue + 1200;
    expect(TRENDING_SLOTS).toContain(Math.floor((due % 3600) / 600));
    expect(await refreshTrendingIfDue(E, due)).toBe(true);

    body = await j(call("GET", "/v1/social/trending", { token: reader.token }));
    expect(body.hours).toBe(24);
    expect(body.computedAt).toBe(due * 1000);
    expect(body.airports).toEqual([
      { key: "DEL", posts: 2, authors: 2, likes: 7 },
      { key: "LHR", posts: 2, authors: 2, likes: 7 },
      { key: "HND", posts: 1, authors: 1, likes: 40 },
      { key: "SFO", posts: 1, authors: 1, likes: 40 },
    ]);
    expect(body.aircraft).toEqual([
      { key: "A350", posts: 2, authors: 2, likes: 7 },
      { key: "787", posts: 1, authors: 1, likes: 40 },
    ]);
    // A recount replaces the table rather than adding to it.
    await refreshTrending(E, Date.now());
    const n = await E.DB.prepare("SELECT COUNT(*) AS n FROM trending WHERE kind != 'counted'").first<{ n: number }>();
    expect(n!.n).toBe(6);
    expect((await call("POST", "/v1/social/trending", { token: reader.token, body: {} })).status).toBe(405);
  });
});

describe("cost", () => {
  async function plan(sql: string, params: unknown[]): Promise<string> {
    const r = await E.DB.prepare("EXPLAIN QUERY PLAN " + sql).bind(...params).all<{ detail: string }>();
    return r.results.map((x) => x.detail).join("\n");
  }

  it("reads candidates, the tail, the reader's data and trending through indexes", async () => {
    const top = await plan(candidateQuery(200).text, candidateQuery(200).params);
    expect(top).toMatch(/posts_hot \(status=\?\)/);
    expect(top).not.toMatch(/^SCAN (p|q|posts)\b/m);
    expect(top).not.toMatch(/TEMP B-TREE FOR ORDER BY/);
    const tail = tailQuery(30.5, "a".repeat(22), 20);
    const tp0 = await plan(tail.text, tail.params);
    expect(tp0).toMatch(/posts_hot \(status=\? AND \(hot_score,post_id\)<\(\?,\?\)\)/);
    expect(tp0).not.toMatch(/^SCAN (p|q|posts)\b/m);
    expect(tp0).not.toMatch(/TEMP B-TREE FOR ORDER BY/);
    const t = trendingQuery(0);
    const tp = await plan(t.text, t.params);
    expect(tp).toMatch(/posts_(feed|time) \(status=\? AND created_at>\?\)/);
    expect(tp).not.toMatch(/^SCAN (q|posts)\b/m);
    expect(tp).not.toMatch(/TEMP B-TREE FOR ORDER BY/);
    const likes = await plan("SELECT p.author, p.dep, p.arr, p.aircraft FROM likes l JOIN posts p ON p.post_id = l.post_id WHERE l.account_id = ?1 ORDER BY l.rowid DESC LIMIT ?2", ["x", 100]);
    expect(likes).toMatch(/likes_account/);
    expect(likes).not.toMatch(/TEMP B-TREE/);
  });

  it("costs a few hundred rows on a cache miss and only the reader's own rows on a hit", async () => {
    await clearPosts();
    const reader = await person("Meter");
    const a = await person("Metered");
    await seed(Array.from({ length: 300 }, (_, i) => ({ author: a.id, hoursAgo: i / 10, likes: i % 13, dep: "LHR", arr: "DEL" })));
    const total = { read: 0, written: 0 };
    const db = new Proxy(E.DB, {
      get(target, prop) {
        if (prop === "batch") {
          return async (stmts: D1PreparedStatement[]) => {
            const r = await target.batch(stmts);
            for (const x of r) {
              total.read += x.meta.rows_read ?? 0;
              total.written += x.meta.rows_written ?? 0;
            }
            return r;
          };
        }
        if (prop === "prepare") {
          return (sql: string) => {
            const st = target.prepare(sql);
            return new Proxy(st, {
              get(s, p) {
                if (p === "bind") {
                  return (...args: unknown[]) => {
                    const bound = s.bind(...args);
                    return new Proxy(bound, {
                      get(b, q) {
                        if (q === "all" || q === "run" || q === "first") {
                          return async (...x: unknown[]) => {
                            const res = await b.all();
                            total.read += res.meta.rows_read ?? 0;
                            total.written += res.meta.rows_written ?? 0;
                            return q === "first" ? (res.results[0] ?? null) : res;
                          };
                        }
                        const v = Reflect.get(b, q);
                        return typeof v === "function" ? v.bind(b) : v;
                      },
                    });
                  };
                }
                const v = Reflect.get(s, p);
                return typeof v === "function" ? v.bind(s) : v;
              },
            });
          };
        }
        const v = Reflect.get(target, prop);
        return typeof v === "function" ? v.bind(target) : v;
      },
    });
    // Its own cache settings, so no candidate set cached by another test is reused.
    const metered = { ...E, FORYOU_CACHE_SECONDS: "59", DB: db } as Env;
    // Warm-up through a different bucket isn't possible, so measure the miss first, then the hit.
    const r1 = await call("GET", "/v1/social/posts?scope=foryou&limit=20", { token: reader.token, e: metered });
    const p1 = (await r1.json()) as any;
    expect(p1.posts.length).toBe(20);
    const miss = { ...total };
    expect(miss.read).toBeLessThan(1500);
    total.read = 0;
    total.written = 0;
    const r2 = await call("GET", `/v1/social/posts?scope=foryou&limit=20&before=${p1.next}`, { token: reader.token, e: metered });
    expect(r2.headers.get("x-foryou-cache")).toBe("hit");
    expect(total.read).toBeLessThan(miss.read);
    expect(total.read).toBeLessThan(400);
    expect(total.read).toBeLessThan(100);
    // The reader's batch alone.
    const personal = await readerData(E, reader.id);
    expect(personal.blocked.size).toBe(0);
  });
});
