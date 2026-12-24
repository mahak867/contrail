// Feed reads once D1 has table statistics (ANALYZE), as on a server that has been running a while: the "Everyone"
// page must not read the whole accounts table, and "Following" walks the newest posts before it reads per followed
// account (src/social.ts visibleIds). Found by scripts/loadtest.mjs; see LOADTEST.md.
import { env } from "cloudflare:test";
import { beforeAll, describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { newId } from "../src/photos";
import { FOLLOWING_WALK_MIN, FOLLOWING_WINDOW, type FeedFilter, feedQuery, postSelect } from "../src/social";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const ACCOUNTS = 2000;
const POSTS = 10000;
const AIRPORTS = ["LHR", "JFK", "DXB", "DEL", "BOM", "SIN", "HND", "LAX", "CDG", "FRA", "AMS", "SFO", "ORD", "ATL", "DFW", "HKG"];
const ROUTES = AIRPORTS.flatMap((a) => AIRPORTS.filter((b) => b !== a).map((b) => `${a}-${b}`));

let ipCounter = 0;
function call(method: string, path: string, token: string, e: Env = E): Promise<Response> {
  ipCounter++;
  const headers = { "cf-connecting-ip": `10.9.${(ipCounter >> 8) & 255}.${ipCounter & 255}`, authorization: `Bearer ${token}`, "content-type": "application/json" };
  const body = method === "PUT" && path === "/v1/social/me" ? JSON.stringify({ displayName: "Walker" }) : undefined;
  return handleFetch(new Request(BASE + path, { method, headers, body }), e);
}

async function person(token: string): Promise<string> {
  const r = await call("PUT", "/v1/social/me", token);
  expect(r.status).toBe(200);
  return ((await r.json()) as any).account.id;
}

/** Rows read by every statement run through it (D1's own meta). */
function metered(db: D1Database): { db: D1Database; read: () => number } {
  let read = 0;
  const wrap = (st: D1PreparedStatement): D1PreparedStatement =>
    new Proxy(st, {
      get(target, prop) {
        if (prop === "bind") return (...a: unknown[]) => wrap(target.bind(...a));
        if (prop === "all" || prop === "run" || prop === "first") {
          return async (col?: string) => {
            const r = await target.all<Record<string, unknown>>();
            read += r.meta.rows_read ?? 0;
            if (prop !== "first") return r;
            const row = r.results[0] ?? null;
            return col ? (row?.[col] ?? null) : row;
          };
        }
        const v = Reflect.get(target, prop);
        return typeof v === "function" ? v.bind(target) : v;
      },
    });
  const wrapped = {
    prepare: (sql: string) => wrap(db.prepare(sql)),
    batch: async (stmts: D1PreparedStatement[]) => {
      const r = await db.batch(stmts);
      for (const x of r) read += x.meta.rows_read ?? 0;
      return r;
    },
    exec: (sql: string) => db.exec(sql),
  } as unknown as D1Database;
  return { db: wrapped, read: () => read };
}

async function bulk(sql: string, rows: unknown[][]): Promise<void> {
  for (let i = 0; i < rows.length; i += 1000) await E.DB.prepare(sql).bind(JSON.stringify(rows.slice(i, i + 1000))).run();
}

const now = Date.now();
const authors: string[] = [];
let reader = { token: "", id: "" };
let quiet = { token: "", id: "" };
let quietPosts: string[] = [];

beforeAll(async () => {
  for (let i = 0; i < ACCOUNTS; i++) authors.push(newId());
  await bulk(
    "INSERT INTO accounts (account_id, display_name, created_at, status) SELECT json_extract(value, '$[0]'), 'Seeded', 0, json_extract(value, '$[1]') FROM json_each(?1)",
    authors.map((id, i) => [id, i % 50 === 7 ? "banned" : "active"]),
  );
  // Most posts come from the first 300 accounts, newest first by index. Routes are skewed like real ones: a few busy
  // routes carry most posts, the rest a handful each.
  await bulk(
    "INSERT INTO posts (post_id, author, caption, status, created_at, dep, arr) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), 'seeded', 'visible', json_extract(value, '$[2]'), json_extract(value, '$[3]'), json_extract(value, '$[4]') FROM json_each(?1)",
    Array.from({ length: POSTS }, (_, i) => {
      const [dep, arr] = ROUTES[Math.floor(ROUTES.length * Math.pow((i * 0.6180339887) % 1, 2.5))].split("-");
      return [newId(), authors[(i * 7) % 300], now - 60_000 - i * 1000, dep, arr];
    }),
  );
  reader = { token: "ab".repeat(32), id: "" };
  reader.id = await person(reader.token);
  await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
    .bind(JSON.stringify(authors.slice(0, 200)), reader.id)
    .run();
  // An account whose posts are all older than the newest FOLLOWING_WINDOW posts.
  quiet = { token: "cd".repeat(32), id: "" };
  quiet.id = await person(quiet.token);
  quietPosts = Array.from({ length: 5 }, () => newId());
  await bulk(
    "INSERT INTO posts (post_id, author, caption, status, created_at) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), 'quiet', 'visible', json_extract(value, '$[2]') FROM json_each(?1)",
    quietPosts.map((id, i) => [id, quiet.id, now - 60_000 - (FOLLOWING_WINDOW + 200) * 1000 - i]),
  );
  await E.DB.prepare("ANALYZE").run();
});

const base: FeedFilter = { scope: "all", author: null, routes: null, cursor: null, n: 20 };

async function ids(viewer: string, f: FeedFilter): Promise<{ ids: string[]; read: number }> {
  const q = feedQuery(viewer, f);
  const r = await E.DB.prepare(q.text).bind(...q.params).all<{ post_id: string }>();
  return { ids: r.results.map((x) => x.post_id), read: r.meta.rows_read };
}

describe("feed reads with table statistics", () => {
  it("reads about one page of rows for Everyone, not the accounts table", async () => {
    for (const who of ["", reader.id]) {
      const first = await ids(who, base);
      expect(first.ids.length).toBe(20);
      expect(first.read).toBeLessThan(ACCOUNTS / 5);
    }
  });

  it("walks the newest posts for Following and gives the same pages as reading per followed account", async () => {
    let cursor: FeedFilter["cursor"] = null;
    for (let page = 0; page < 4; page++) {
      const f: FeedFilter = { ...base, scope: "following", cursor };
      const walked = await ids(reader.id, { ...f, window: FOLLOWING_WINDOW });
      const perFollowee = await ids(reader.id, { ...f, window: 0 });
      expect(walked.ids.length).toBe(20);
      expect(walked.ids).toEqual(perFollowee.ids);
      expect(walked.read).toBeLessThan(perFollowee.read);
      const last = await E.DB.prepare("SELECT created_at, post_id FROM posts WHERE post_id = ?").bind(walked.ids[19]).first<{ created_at: number; post_id: string }>();
      cursor = { t: last!.created_at, id: last!.post_id };
    }
  });

  it("falls back to reading per followed account when the newest posts hold too few of theirs", async () => {
    // Followed accounts that never posted (past the first 300) plus one whose posts are all older than the window.
    for (const [t, others] of [["ef".repeat(32), 0], ["12".repeat(32), FOLLOWING_WALK_MIN]] as const) {
      const id = await person(t);
      await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
        .bind(JSON.stringify([quiet.id, ...authors.slice(1000, 1000 + others)]), id)
        .run();
      const page = (await (await call("GET", "/v1/social/posts?scope=following", t)).json()) as any;
      expect(page.posts.map((p: any) => p.id)).toEqual(quietPosts);
      expect(page.next).toBeNull();
    }
  });

  it("keeps a Following page for someone who follows 200 accounts to a few hundred rows", async () => {
    const m = metered(E.DB);
    const r = await call("GET", "/v1/social/posts?scope=following", reader.token, { ...E, DB: m.db } as Env);
    expect(r.status).toBe(200);
    expect(((await r.json()) as any).posts.length).toBe(20);
    expect(m.read()).toBeLessThan(600);
  });
});

// MARK: Before and after

/** The previous "Your routes" query: up to n posts from every route and direction, then the newest n of those. */
function oldRoutesQuery(viewer: string, f: FeedFilter): { text: string; params: unknown[] } {
  const p: unknown[] = viewer ? [viewer] : [];
  let inner = "SELECT p2.rowid FROM json_each(?) r JOIN posts p2 ON p2.rowid IN (SELECT q.rowid FROM posts q WHERE q.dep = substr(r.value, 1, 3) AND q.arr = substr(r.value, 5, 3) AND +q.status = 'visible'";
  p.push(JSON.stringify(f.routes));
  inner += " AND (SELECT x.status FROM accounts x WHERE x.account_id = q.author) = 'active'";
  if (viewer) {
    inner += " AND q.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND q.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)";
    p.push(viewer, viewer);
  }
  if (f.cursor) {
    inner += " AND (q.created_at, q.post_id) < (?, ?)";
    p.push(f.cursor.t, f.cursor.id);
  }
  inner += " ORDER BY q.created_at DESC, q.post_id DESC LIMIT ?)";
  p.push(f.n, f.n);
  return { text: `${postSelect(Boolean(viewer))} WHERE p.rowid IN (${inner}) ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?`, params: p };
}

/** The previous per-followee read: up to n posts from every followed account, then the newest n of those. */
function oldFollowingQuery(viewer: string, f: FeedFilter): { text: string; params: unknown[] } {
  const p: unknown[] = [viewer];
  let inner = "SELECT rid FROM (SELECT p2.rowid AS rid FROM follows fo JOIN accounts fa ON fa.account_id = fo.followee AND fa.status = 'active'";
  inner += " JOIN posts p2 ON p2.rowid IN (SELECT q.rowid FROM posts q WHERE q.author = fo.followee AND q.status = 'visible'";
  inner += " AND q.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND q.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)";
  p.push(viewer, viewer);
  if (f.cursor) {
    inner += " AND (q.created_at, q.post_id) < (?, ?)";
    p.push(f.cursor.t, f.cursor.id);
  }
  inner += " ORDER BY q.created_at DESC, q.post_id DESC LIMIT ?) WHERE fo.follower = ? ORDER BY p2.created_at DESC, p2.post_id DESC LIMIT ?)";
  p.push(f.n, viewer, f.n, f.n);
  return { text: `${postSelect(true)} WHERE p.rowid IN (${inner}) ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?`, params: p };
}

/** What a page must hold, by definition, read the slow way. */
async function oracle(viewer: string, f: FeedFilter): Promise<string[]> {
  const p: unknown[] = [];
  let sql = "SELECT p.post_id FROM posts p JOIN accounts a ON a.account_id = p.author WHERE a.status = 'active' AND p.status = 'visible'";
  if (f.routes) {
    sql += " AND (p.dep || '-' || p.arr) IN (SELECT value FROM json_each(?))";
    p.push(JSON.stringify(f.routes));
  }
  if (f.scope === "following") {
    sql += " AND p.author IN (SELECT followee FROM follows WHERE follower = ?)";
    p.push(viewer);
  }
  if (viewer) {
    sql += " AND p.author NOT IN (SELECT blocked FROM blocks WHERE blocker = ?) AND p.author NOT IN (SELECT blocker FROM blocks WHERE blocked = ?)";
    p.push(viewer, viewer);
  }
  if (f.cursor) {
    sql += " AND (p.created_at, p.post_id) < (?, ?)";
    p.push(f.cursor.t, f.cursor.id);
  }
  sql += " ORDER BY p.created_at DESC, p.post_id DESC LIMIT ?";
  p.push(f.n);
  return (await E.DB.prepare(sql).bind(...p).all<{ post_id: string }>()).results.map((r) => r.post_id);
}

async function run(q: { text: string; params: unknown[] }): Promise<{ ids: string[]; read: number; last: FeedFilter["cursor"] }> {
  const r = await E.DB.prepare(q.text).bind(...q.params).all<{ post_id: string; created_at: number }>();
  const last = r.results[r.results.length - 1];
  return { ids: r.results.map((x) => x.post_id), read: r.meta.rows_read, last: last ? { t: last.created_at, id: last.post_id } : null };
}

/** Pages through with both queries; every page must be the same, and match the definition. */
async function compare(viewer: string, f: FeedFilter, before: typeof oldRoutesQuery, pages = 4): Promise<{ before: number; after: number; pages: number }> {
  let cursor: FeedFilter["cursor"] = null;
  const total = { before: 0, after: 0, pages: 0 };
  for (let i = 0; i < pages; i++) {
    const g: FeedFilter = { ...f, cursor };
    const old = await run(before(viewer, g));
    const now = await run(feedQuery(viewer, g));
    expect(now.ids).toEqual(old.ids);
    expect(now.ids).toEqual(await oracle(viewer, g));
    total.before += old.read;
    total.after += now.read;
    total.pages++;
    if (now.ids.length < g.n) break;
    cursor = now.last;
  }
  return total;
}

describe("Your routes, merged", () => {
  it("gives the same pages as reading every route, for a fraction of the rows", async () => {
    // Readers with 1, 3, 8 and 40 routes (busy and quiet ones), one of them blocking a busy author.
    const blocker = await person("ef01".repeat(16));
    await E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 0)").bind(blocker, authors[0]).run();
    const cases: Array<[string, string, string[]]> = [
      ["no account, 1 busy route", "", [ROUTES[0]]],
      ["3 routes", reader.id, [ROUTES[0], ROUTES[57], ROUTES[140]]],
      ["8 routes, blocks someone", blocker, ROUTES.filter((_, i) => i % 30 === 3).slice(0, 8)],
      ["40 routes", reader.id, ROUTES.filter((_, i) => i % 6 === 1).slice(0, 40)],
    ];
    const lines: string[] = [];
    for (const [label, who, list] of cases) {
      const routes = [...new Set(list.flatMap((r) => [r, r.slice(4) + "-" + r.slice(0, 3)]))];
      const t = await compare(who, { ...base, routes }, oldRoutesQuery);
      lines.push(`${label}: ${Math.round(t.before / t.pages)} rows a page before, ${Math.round(t.after / t.pages)} after`);
      expect(t.after).toBeLessThan(t.before);
      // About a page of rows plus one per route and direction, with the per-post checks.
      expect(t.after / t.pages).toBeLessThan(10 * (20 + routes.length) + 50);
    }
    console.log("Your routes:\n  " + lines.join("\n  "));
  });

  it("stays under D1's 100 bound parameters with 40 routes and a cursor", async () => {
    const routes = ROUTES.slice(0, 40).flatMap((r) => [r, r.slice(4) + "-" + r.slice(0, 3)]);
    const q = feedQuery(reader.id, { ...base, routes, cursor: { t: now, id: "a".repeat(22) } });
    expect(q.params.length).toBeLessThanOrEqual(10);
    expect((await E.DB.prepare(q.text).bind(...q.params).all()).success).toBe(true);
  });
});

describe("Following, per followed account", () => {
  it("gives the same pages as reading up to a page from every followed account, for far fewer rows", async () => {
    const lines: string[] = [];
    // 200 busy follows; 1,000 follows that are mostly accounts that never post; a few follows.
    const wide = await person("ab01".repeat(16));
    await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
      .bind(JSON.stringify([...authors.slice(0, 40), ...authors.slice(1000, 1960)]), wide)
      .run();
    const few = await person("ab02".repeat(16));
    await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
      .bind(JSON.stringify([authors[3], authors[10], quiet.id]), few)
      .run();
    // Follows busy accounts, blocks two of them and is blocked by a third (rows put in directly: through the API a
    // block also ends the follow).
    const blocky = await person("ab05".repeat(16));
    await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
      .bind(JSON.stringify(authors.slice(0, 60)), blocky)
      .run();
    await E.DB.batch([
      E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 0), (?1, ?3, 0)").bind(blocky, authors[0], authors[1]),
      E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 0)").bind(authors[2], blocky),
    ]);
    const cases = [["200 busy follows", reader.id], ["1,000 follows, 960 never post", wide], ["3 follows", few], ["60 follows, blocks and is blocked", blocky]] as const;
    for (const [label, who] of cases) {
      const t = await compare(who, { ...base, scope: "following", window: 0 }, oldFollowingQuery);
      lines.push(`${label}: ${Math.round(t.before / t.pages)} rows a page before, ${Math.round(t.after / t.pages)} after`);
      expect(t.after).toBeLessThanOrEqual(t.before * 1.2);
    }
    console.log("Following, per followed account:\n  " + lines.join("\n  "));
  });

  it("is exact when several followed accounts post in the same millisecond as the floor", async () => {
    const t0 = now - 5_000_000;
    const follower = await person("ab03".repeat(16));
    const posters = authors.slice(1500, 1530);
    await bulk(
      "INSERT INTO posts (post_id, author, caption, status, created_at) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), 'tie', 'visible', json_extract(value, '$[2]') FROM json_each(?1)",
      posters.flatMap((a, i) => [[newId(), a, t0 - (i % 3)], [newId(), a, t0 - 10 - (i % 4)]]),
    );
    await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)").bind(JSON.stringify(posters), follower).run();
    await compare(follower, { ...base, scope: "following", window: 0, n: 7 }, oldFollowingQuery, 10);
  });
});

describe("Following budget", () => {
  it("counts the rows of per-followee pages and answers 429 past the day's budget", async () => {
    const t = "ab04".repeat(16);
    const id = await person(t);
    await E.DB.prepare("INSERT INTO follows (follower, followee, created_at) SELECT ?2, value, 0 FROM json_each(?1)")
      .bind(JSON.stringify([quiet.id, ...authors.slice(1000, 1000 + FOLLOWING_WALK_MIN)]), id)
      .run();
    const tight = { ...E, RATE_FEED_ROWS_PER_DAY: "1500" } as Env;
    const first = await call("GET", "/v1/social/posts?scope=following", t, tight);
    expect(first.status).toBe(200);
    const spent = await E.DB.prepare("SELECT count FROM rate WHERE bucket = ?1").bind(`feedrows:${id}`).first<number>("count");
    expect(spent).toBeGreaterThan(0);
    let status = 200;
    for (let i = 0; i < 20 && status === 200; i++) status = (await call("GET", "/v1/social/posts?scope=following", t, tight)).status;
    expect(status).toBe(429);
    const refused = await call("GET", "/v1/social/posts?scope=following", t, tight);
    expect(refused.status).toBe(429);
    expect(((await refused.json()) as any).error).toBe("feed_budget");
    expect(Number(refused.headers.get("retry-after"))).toBeGreaterThan(0);
    // Other scopes still work.
    expect((await call("GET", "/v1/social/posts?scope=all", t, tight)).status).toBe(200);
  });

  it("never counts readers who follow only a few accounts, or pages the walk answers", async () => {
    const page = await call("GET", "/v1/social/posts?scope=following", reader.token);
    expect(page.status).toBe(200);
    expect(await E.DB.prepare("SELECT count(*) AS n FROM rate WHERE bucket = ?1").bind(`feedrows:${reader.id}`).first<number>("n")).toBe(0);
  });
});
