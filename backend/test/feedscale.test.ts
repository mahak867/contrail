// The flight feed under load: index-served keyset pages, caps, rate limits, photo limits, the edge cache, the
// moderation queue's pages, bounded clean-ups and what each action costs in D1 rows (README "Scaling the flight feed").
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { MAX_PHOTO_BYTES, newId, readPath } from "../src/photos";
import { RATE_CLEANUP_ROWS, cleanup } from "../src/poller";
import { envName, limits } from "../src/ratelimit";
import { CLEANUP_BATCH, MAX_BLOCKS, MAX_FOLLOWS, type FeedFilter, cleanupSocial, feedQuery, precheckUpload, socialLimits } from "../src/social";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const CACHED: Env = { ...E, FEED_CACHE_SECONDS: "30" };

let counter = 0x5000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string | null; body?: unknown; raw?: Uint8Array; type?: string; headers?: Record<string, string>; e?: Env; ip?: string; method?: string };
function call(method: string, path: string, opts: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.2.${counter % 250}.${Math.floor(Math.random() * 250)}`, ...opts.headers };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: BodyInit | undefined;
  if (opts.raw) {
    body = opts.raw;
    headers["content-type"] = opts.type ?? "image/jpeg";
  } else if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(path.startsWith("http") ? path : BASE + path, { method, headers, body }), opts.e ?? E);
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name = "Spotter", e: Env = E): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name }, e });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

async function post(t: string, body: Record<string, unknown>, e: Env = E): Promise<any> {
  const r = await call("POST", "/v1/social/posts", { token: t, body, e });
  expect(r.status).toBe(200);
  return ((await r.json()) as any).post;
}

function jpeg(size = 2000): Uint8Array {
  const b = size <= 65536 ? crypto.getRandomValues(new Uint8Array(size)) : new Uint8Array(size);
  b.set([0xff, 0xd8, 0xff, 0xe0]);
  return b;
}

function webp(size = 2000): Uint8Array {
  const b = crypto.getRandomValues(new Uint8Array(size));
  b.set([0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50]);
  return b;
}

/** Writes posts straight to D1, all at the same millisecond, to test cursors on ties. */
async function seedPosts(author: string, count: number, t: number, extra: { dep?: string; arr?: string; status?: string } = {}): Promise<string[]> {
  const ids = Array.from({ length: count }, () => newId());
  await E.DB.batch(
    ids.map((id) =>
      E.DB.prepare("INSERT INTO posts (post_id, author, caption, dep, arr, status, created_at) VALUES (?1, ?2, 'seeded', ?3, ?4, ?5, ?6)").bind(
        id, author, extra.dep ?? null, extra.arr ?? null, extra.status ?? "visible", t),
    ),
  );
  return ids;
}

/** Every page of a listing, following `next` until it is null. */
async function allPages(path: string, t: string, e: Env = E, start: string | null = null): Promise<{ ids: string[]; pages: number }> {
  const ids: string[] = [];
  let next: string | null = start;
  let pages = 0;
  do {
    const sep = path.includes("?") ? "&" : "?";
    const page = await j(call("GET", next ? `${path}${sep}before=${next}` : path, { token: t, e }));
    ids.push(...page.posts.map((p: any) => p.id));
    next = page.next;
    pages++;
    expect(pages).toBeLessThan(100);
  } while (next);
  return { ids, pages };
}

/** Newest first, the same order as the feed: created_at, then id, both descending. */
function feedOrder(rows: Array<{ id: string; t: number }>): string[] {
  return [...rows].sort((a, b) => b.t - a.t || (a.id < b.id ? 1 : a.id > b.id ? -1 : 0)).map((r) => r.id);
}

/** A D1 binding that adds up rows read and written (from D1's own meta) for every statement run through it. */
function metered(db: D1Database) {
  /** queries: statements run; calls: round trips to D1 (a batch is one). */
  const total = { read: 0, written: 0, queries: 0, calls: 0 };
  const add = (meta: { rows_read?: number; rows_written?: number }) => {
    total.read += meta.rows_read ?? 0;
    total.written += meta.rows_written ?? 0;
    total.queries++;
  };
  const targets = new WeakMap<object, D1PreparedStatement>();
  const wrap = (st: D1PreparedStatement): D1PreparedStatement => {
    const proxy = new Proxy(st, {
      get(target, prop) {
        if (prop === "bind") return (...a: unknown[]) => wrap(target.bind(...a));
        if (prop === "all" || prop === "run") {
          return async () => {
            const r = await target.all();
            add(r.meta);
            total.calls++;
            return r;
          };
        }
        if (prop === "first") {
          return async (col?: string) => {
            const r = await target.all<Record<string, unknown>>();
            add(r.meta);
            total.calls++;
            const row = r.results[0] ?? null;
            return col ? (row?.[col] ?? null) : row;
          };
        }
        const v = Reflect.get(target, prop);
        return typeof v === "function" ? v.bind(target) : v;
      },
    });
    targets.set(proxy, st);
    return proxy;
  };
  const wrapped = {
    prepare: (sql: string) => wrap(db.prepare(sql)),
    batch: async (stmts: D1PreparedStatement[]) => {
      const r = await db.batch(stmts.map((s) => targets.get(s) ?? s));
      r.forEach((x) => add(x.meta));
      total.calls++;
      return r;
    },
    exec: (sql: string) => db.exec(sql),
  } as unknown as D1Database;
  return { db: wrapped, total };
}

describe("migration 0004", () => {
  it("applies after 0001-0003 and can be applied again", async () => {
    const applied = await E.DB.prepare("SELECT name FROM d1_migrations ORDER BY id").all<{ name: string }>();
    // Later migrations follow; these four come first, in this order.
    expect(applied.results.map((r) => r.name).slice(0, 4)).toEqual(["0001_init.sql", "0002_shares.sql", "0003_social.sql", "0004_feed_scale.sql"]);
    const indexes = await E.DB.prepare("SELECT name FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'").all<{ name: string }>();
    const names = indexes.results.map((r) => r.name);
    for (const ix of ["posts_feed", "posts_author_feed", "posts_route_feed", "comments_post_feed", "comments_status", "photos_status", "photos_owner_status", "jobs_target", "reports_reporter"]) {
      expect(names).toContain(ix);
    }
    // Additive only: running its statements again (as on a server that already has them) changes nothing.
    const sql = (E as unknown as { TEST_MIGRATIONS: Array<{ name: string; queries: string[] }> }).TEST_MIGRATIONS.find((m) => m.name === "0004_feed_scale.sql")!;
    expect(sql.queries.every((q) => /^CREATE INDEX IF NOT EXISTS/i.test(q.replace(/--.*$/gm, "").trim()))).toBe(true);
    await E.DB.batch(sql.queries.map((q) => E.DB.prepare(q)));
    const again = await E.DB.prepare("SELECT COUNT(*) AS n FROM sqlite_master WHERE type = 'index' AND name NOT LIKE 'sqlite_%'").first<{ n: number }>();
    expect(again?.n).toBe(names.length);
  });
});

describe("query plans", () => {
  async function plan(sql: string, params: unknown[]): Promise<string[]> {
    const r = await E.DB.prepare("EXPLAIN QUERY PLAN " + sql).bind(...params).all<{ detail: string }>();
    return r.results.map((x) => x.detail);
  }
  /** No step reads a whole table of posts, comments or photos. */
  function indexed(steps: string[]) {
    for (const s of steps) expect(s).not.toMatch(/^SCAN (p|q|p2|posts|comments|c|photos)\b/);
  }
  const viewer = "v".repeat(22);
  const cursor = { t: 1_700_000_000_000, id: "c".repeat(22) };
  const base: FeedFilter = { scope: "all", author: null, routes: null, cursor: null, n: 20 };

  it("serves every feed shape from an index, seeking straight to the cursor", async () => {
    const shapes: Array<[string, FeedFilter, RegExp]> = [
      ["everyone", base, /posts_feed/],
      ["everyone, deep", { ...base, cursor }, /posts_feed \(status=\? AND \(created_at,post_id\)<\(\?,\?\)\)/],
      ["mine", { ...base, scope: "mine", cursor }, /posts_author_feed \(author=\? AND status=\? AND \(created_at,post_id\)<\(\?,\?\)\)/],
      ["author", { ...base, author: "a".repeat(22), cursor }, /posts_author_feed \(author=\? AND status=\? AND \(created_at,post_id\)<\(\?,\?\)\)/],
      ["following", { ...base, scope: "following", cursor }, /posts_author_feed \(author=\? AND status=\? AND \(created_at,post_id\)<\(\?,\?\)\)/],
      ["routes", { ...base, routes: ["LHR-DEL", "DEL-LHR"], cursor }, /posts_route_feed \(dep=\? AND arr=\? AND \(created_at,post_id\)<\(\?,\?\)\)/],
    ];
    for (const [, f, expected] of shapes) {
      for (const who of ["", viewer]) {
        if (!who && (f.scope === "mine" || f.scope === "following")) continue;
        const q = feedQuery(who, f);
        const steps = await plan(q.text, q.params);
        indexed(steps);
        expect(steps.join("\n")).toMatch(expected);
        expect(q.params.length).toBeLessThanOrEqual(100); // D1's limit on bound parameters
        expect(q.text).not.toMatch(/OFFSET/i);
      }
    }
  });

  it("serves comments, the moderation queue and the clean-ups from indexes", async () => {
    indexed(await plan("SELECT comment_id FROM comments c WHERE c.post_id = ? AND (c.created_at, c.comment_id) > (?, ?) ORDER BY c.created_at, c.comment_id LIMIT 50", ["p", 0, ""]));
    const held = await plan("SELECT comment_id FROM comments c WHERE c.status = 'held' AND (c.created_at, c.comment_id) > (?, ?) ORDER BY c.created_at, c.comment_id LIMIT 50", [0, ""]);
    expect(held.join()).toMatch(/comments_status/);
    const stale = await plan("SELECT photo_id FROM photos WHERE status = 'pending' AND created_at < ? ORDER BY created_at LIMIT 50", [0]);
    expect(stale.join()).toMatch(/photos_status/);
    const pending = await plan("SELECT COUNT(*) AS n FROM photos WHERE owner = ?1 AND status IN ('pending', 'uploaded')", ["x"]);
    expect(pending.join()).toMatch(/photos_owner_status/);
    const jobs = await plan("DELETE FROM jobs WHERE target IN (SELECT value FROM json_each(?1))", ["[]"]);
    expect(jobs.join()).toMatch(/jobs_target/);
  });
});

describe("keyset pages", () => {
  it("never skips or repeats a post when many share the same millisecond", async () => {
    const a = await person("Tie A");
    const b = await person("Tie B");
    const reader = await person("Tie Reader");
    const t = Date.now() - 60_000;
    const rows: Array<{ id: string; t: number }> = [];
    for (const id of await seedPosts(a.id, 9, t, { dep: "LHR", arr: "DEL" })) rows.push({ id, t });
    for (const id of await seedPosts(b.id, 8, t, { dep: "DEL", arr: "LHR" })) rows.push({ id, t });
    for (const id of await seedPosts(b.id, 3, t - 1, { dep: "JFK", arr: "LAX" })) rows.push({ id, t: t - 1 });
    const expected = feedOrder(rows);

    for (const limit of [1, 3, 7]) {
      const everyone = await allPages(`/v1/social/posts?limit=${limit}`, reader.token);
      const ours = everyone.ids.filter((id) => expected.includes(id));
      expect(ours).toEqual(expected);
      expect(new Set(everyone.ids).size).toBe(everyone.ids.length);
    }
    const route = await allPages("/v1/social/posts?routes=LHR-DEL&limit=4", reader.token);
    expect(route.ids).toEqual(feedOrder(rows.filter((r) => expected.indexOf(r.id) < 17)));
    const byB = await allPages(`/v1/social/posts?author=${b.id}&limit=2`, reader.token);
    expect(byB.ids).toEqual(expected.filter((id) => rows.findIndex((r) => r.id === id) >= 9));
    await call("PUT", `/v1/social/follows/${a.id}`, { token: reader.token });
    const following = await allPages("/v1/social/posts?scope=following&limit=4", reader.token);
    expect(following.ids).toEqual(expected.filter((id) => rows.findIndex((r) => r.id === id) < 9));
    const mine = await allPages("/v1/social/posts?scope=mine&limit=5", b.token);
    expect(mine.ids).toEqual(expected.filter((id) => rows.findIndex((r) => r.id === id) >= 9));
  });

  it("shows your own held posts in place, to you only", async () => {
    const me = await person("Held Self");
    const other = await person("Held Other");
    const t = Date.now() - 50_000;
    const visible = await seedPosts(me.id, 3, t);
    const held = await seedPosts(me.id, 2, t, { status: "held" });
    await seedPosts(me.id, 1, t, { status: "removed" });
    const expected = feedOrder([...visible, ...held].map((id) => ({ id, t })));
    const mine = await allPages("/v1/social/posts?limit=2", me.token);
    expect(mine.ids.filter((id) => expected.includes(id))).toEqual(expected);
    const theirs = await allPages("/v1/social/posts?limit=2", other.token);
    expect(theirs.ids.filter((id) => expected.includes(id))).toEqual(feedOrder(visible.map((id) => ({ id, t }))));
  });

  it("pages comments in order through ties", async () => {
    const a = await person();
    const p = await post(a.token, { caption: "Busy thread" });
    const t = Date.now();
    const ids = Array.from({ length: 120 }, () => newId());
    await E.DB.batch(ids.map((id) => E.DB.prepare("INSERT INTO comments (comment_id, post_id, author, body, created_at) VALUES (?1, ?2, ?3, 'x', ?4)").bind(id, p.id, a.id, t)));
    const seen: string[] = [];
    let after: string | null = null;
    do {
      const page: any = await j(call("GET", `/v1/social/posts/${p.id}/comments${after ? `?after=${after}` : ""}`, { token: a.token }));
      expect(page.comments.length).toBeLessThanOrEqual(50);
      seen.push(...page.comments.map((c: any) => c.id));
      after = page.next;
    } while (after);
    expect(seen).toEqual([...ids].sort());
  });

  it("caps the page size", async () => {
    const a = await person();
    await seedPosts(a.id, 60, Date.now() - 40_000);
    expect((await j(call("GET", "/v1/social/posts?limit=500", { token: a.token }))).posts).toHaveLength(50);
    expect((await j(call("GET", "/v1/social/posts?limit=abc", { token: a.token }))).posts).toHaveLength(20);
    expect((await j(call("GET", "/v1/social/posts?limit=-4", { token: a.token }))).posts).toHaveLength(1);
    const many = Array.from({ length: 41 }, (_, i) => `A${String.fromCharCode(65 + (i % 26))}${String.fromCharCode(65 + Math.floor(i / 26))}-XYZ`);
    expect((await call("GET", `/v1/social/posts?routes=${many.join(",")}`, { token: a.token })).status).toBe(400);
  });
});

describe("counters and caps", () => {
  it("likes and unlikes idempotently, keeping the counter equal to the rows", async () => {
    const a = await person();
    const b = await person();
    const p = await post(a.token, { caption: "Counted" });
    const like = (t: string, on: boolean) => j(call(on ? "PUT" : "DELETE", `/v1/social/posts/${p.id}/like`, { token: t }));
    await Promise.all([like(b.token, true), like(b.token, true), like(b.token, true)]);
    expect(await like(a.token, true)).toEqual({ liked: true, likes: 2 });
    expect(await like(b.token, false)).toEqual({ liked: false, likes: 1 });
    expect(await like(b.token, false)).toEqual({ liked: false, likes: 1 });
    expect(await like(a.token, false)).toEqual({ liked: false, likes: 0 });
    expect(await like(a.token, false)).toEqual({ liked: false, likes: 0 });
    const row = await E.DB.prepare("SELECT like_count, (SELECT COUNT(*) FROM likes WHERE post_id = ?1) AS n FROM posts WHERE post_id = ?1").bind(p.id).first<any>();
    expect(row).toEqual({ like_count: 0, n: 0 });
  });

  it("keeps the comment count equal to the visible comments", async () => {
    const a = await person();
    const b = await person();
    const p = await post(a.token, { caption: "Comment counter" });
    const made = [];
    for (let i = 0; i < 4; i++) made.push((await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: b.token, body: { text: `c${i}` } }))).comment.id);
    await call("DELETE", `/v1/social/comments/${made[0]}`, { token: b.token });
    await call("DELETE", `/v1/social/comments/${made[0]}`, { token: b.token });
    for (let i = 0; i < 3; i++) await call("POST", "/v1/social/reports", { token: (await person()).token, body: { kind: "comment", id: made[1], reason: "spam" } });
    // Deleting a held comment doesn't take it off the count twice.
    await call("DELETE", `/v1/social/comments/${made[1]}`, { token: a.token });
    const row = await E.DB.prepare("SELECT comment_count, (SELECT COUNT(*) FROM comments WHERE post_id = ?1 AND status = 'visible') AS n FROM posts WHERE post_id = ?1").bind(p.id).first<any>();
    expect(row).toEqual({ comment_count: 2, n: 2 });
  });

  it("caps follows and blocks per account", async () => {
    const me = await person();
    const target = await person();
    const others = Array.from({ length: MAX_FOLLOWS }, () => newId());
    for (let i = 0; i < others.length; i += 100) {
      await E.DB.batch(others.slice(i, i + 100).map((o) => E.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, 1)").bind(me.id, o)));
      await E.DB.batch(others.slice(i, i + 100).map((o) => E.DB.prepare("INSERT INTO blocks (blocker, blocked, created_at) VALUES (?1, ?2, 1)").bind(me.id, o)));
    }
    expect(MAX_BLOCKS).toBe(MAX_FOLLOWS);
    const follow = await call("PUT", `/v1/social/follows/${target.id}`, { token: me.token });
    expect(follow.status).toBe(429);
    expect(await follow.json()).toEqual({ error: "too_many_follows" });
    expect(await j(call("PUT", `/v1/social/blocks/${target.id}`, { token: me.token }))).toEqual({ error: "too_many_blocks" });
    // The lists stay one capped page.
    expect((await j(call("GET", "/v1/social/follows", { token: me.token }))).accounts.length).toBeLessThanOrEqual(MAX_FOLLOWS);
  });
});

describe("rate limits", () => {
  it("reads every limit from RATE_* variables, ignoring nonsense", () => {
    expect(envName("postsPerHourPerIp")).toBe("RATE_POSTS_PER_HOUR_PER_IP");
    expect(envName("ipPerMinute")).toBe("RATE_IP_PER_MINUTE");
    const lim = socialLimits({ ...E, RATE_POSTS_PER_HOUR: "3", RATE_LIKES_PER_HOUR: "-1", RATE_COMMENTS_PER_HOUR: "lots" } as Env);
    expect(lim).toMatchObject({ postsPerHour: 3, likesPerHour: 300, commentsPerHour: 60 });
    expect(limits({ RATE_IP_PER_MINUTE: "500" }).ipPerMinute).toBe(500);
  });

  it("answers 429 with Retry-After per account", async () => {
    const e = { ...E, RATE_LIKES_PER_HOUR: "2", RATE_REPORTS_PER_DAY: "1", RATE_FOLLOWS_PER_HOUR: "1" } as Env;
    const a = await person("Limited", e);
    const b = await person("Poster", e);
    const posts = [await post(b.token, { caption: "1" }, e), await post(b.token, { caption: "2" }, e), await post(b.token, { caption: "3" }, e)];
    const codes = [];
    for (const p of posts) codes.push((await call("PUT", `/v1/social/posts/${p.id}/like`, { token: a.token, e })).status);
    expect(codes).toEqual([200, 200, 429]);
    const r = await call("PUT", `/v1/social/posts/${posts[0].id}/like`, { token: a.token, e });
    expect(r.status).toBe(429);
    const wait = Number(r.headers.get("retry-after"));
    expect(wait).toBeGreaterThanOrEqual(1);
    expect(wait).toBeLessThanOrEqual(3600);
    expect((await call("POST", "/v1/social/reports", { token: a.token, e, body: { kind: "post", id: posts[0].id, reason: "spam" } })).status).toBe(200);
    const rep = await call("POST", "/v1/social/reports", { token: a.token, e, body: { kind: "post", id: posts[1].id, reason: "spam" } });
    expect(rep.status).toBe(429);
    expect(Number(rep.headers.get("retry-after"))).toBeLessThanOrEqual(86400);
    expect((await call("PUT", `/v1/social/follows/${b.id}`, { token: a.token, e })).status).toBe(200);
    expect((await call("DELETE", `/v1/social/follows/${b.id}`, { token: a.token, e })).status).toBe(429);
  });

  it("limits each action per IP across accounts", async () => {
    const ip = "10.77.0.1";
    const e = { ...E, RATE_COMMENTS_PER_HOUR_PER_IP: "2", RATE_POSTS_PER_HOUR_PER_IP: "1", RATE_UPLOADS_PER_HOUR_PER_IP: "1" } as Env;
    const host = await person("Host", e);
    const p = await post(host.token, { caption: "open thread" }, e);
    const people = [await person("One", e), await person("Two", e), await person("Three", e)];
    const codes = [];
    for (const who of people) codes.push((await call("POST", `/v1/social/posts/${p.id}/comments`, { token: who.token, e, ip, body: { text: "hi" } })).status);
    expect(codes).toEqual([200, 200, 429]);
    expect((await call("POST", "/v1/social/posts", { token: people[0].token, e, ip, body: { caption: "a" } })).status).toBe(200);
    expect((await call("POST", "/v1/social/posts", { token: people[1].token, e, ip, body: { caption: "b" } })).status).toBe(429);
    const ticket = { type: "image/jpeg", bytes: 500, width: 100, height: 100 };
    expect((await call("POST", "/v1/social/uploads", { token: people[0].token, e, ip, body: ticket })).status).toBe(200);
    expect((await call("POST", "/v1/social/uploads", { token: people[1].token, e, ip, body: ticket })).status).toBe(429);
  });

  it("limits new accounts and requests per IP with Retry-After", async () => {
    const ip = "10.77.0.2";
    const e = { ...E, RATE_ACCOUNTS_PER_HOUR: "1", RATE_IP_PER_MINUTE: "5" } as Env;
    expect((await call("PUT", "/v1/social/me", { token: token(), e, ip, body: { displayName: "First" } })).status).toBe(200);
    const second = await call("PUT", "/v1/social/me", { token: token(), e, ip, body: { displayName: "Second" } });
    expect(second.status).toBe(429);
    expect(Number(second.headers.get("retry-after"))).toBeGreaterThan(0);
    const codes = [];
    for (let i = 0; i < 4; i++) codes.push((await call("GET", "/v1/info", { e, ip })).status);
    expect(codes).toEqual([200, 200, 200, 429]);
  });

  it("uses a Workers Rate Limiting binding instead of D1 when one is bound", async () => {
    let calls = 0;
    const limiter = { limit: async () => ({ success: ++calls <= 2 }) } as unknown as RateLimit;
    const e = { ...E, IP_LIMITER: limiter } as Env;
    const before = await E.DB.prepare("SELECT COUNT(*) AS n FROM rate WHERE bucket = 'ip:10.77.0.3'").first<{ n: number }>();
    const codes = [];
    for (let i = 0; i < 3; i++) codes.push((await call("GET", "/v1/info", { e, ip: "10.77.0.3" })).status);
    expect(codes).toEqual([200, 200, 429]);
    expect(before?.n).toBe(0);
    expect((await E.DB.prepare("SELECT COUNT(*) AS n FROM rate WHERE bucket = 'ip:10.77.0.3'").first<{ n: number }>())?.n).toBe(0);
  });
});

describe("photo limits", () => {
  const ticket = (body: Record<string, unknown>, t: string) => call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: 5000, width: 1600, height: 1200, ...body } });

  it("accepts JPEG and WebP only, within size and dimension caps", async () => {
    const me = await person();
    for (const bad of [{ type: "image/png" }, { type: "image/heic" }, { bytes: MAX_PHOTO_BYTES + 1 }, { bytes: 50 }, { width: 5000 }, { height: 8 }, { width: 4096, height: 4096 }]) {
      expect((await ticket(bad, me.token)).status).toBe(400);
    }
    const w = await j(ticket({ type: "image/webp", bytes: 3000 }, me.token));
    expect((await call("PUT", w.uploadURL, { token: me.token, raw: jpeg(3000), type: "image/webp" })).status).toBe(400);
    expect((await call("PUT", w.uploadURL, { token: me.token, raw: webp(3000), type: "image/webp" })).status).toBe(200);
  });

  it("refuses an oversize upload from Content-Length before touching D1", () => {
    const url = `${BASE}/v1/social/uploads/${"x".repeat(22)}`;
    const big = new Request(url, { method: "PUT", headers: { "content-type": "image/jpeg", "content-length": String(MAX_PHOTO_BYTES + 1) } });
    expect(() => precheckUpload(big)).toThrow(expect.objectContaining({ status: 413 }));
    const gif = new Request(url, { method: "PUT", headers: { "content-type": "image/gif", "content-length": "100" } });
    expect(() => precheckUpload(gif)).toThrow(expect.objectContaining({ status: 415 }));
    expect(() => precheckUpload(new Request(url, { method: "PUT", headers: { "content-type": "image/jpeg", "content-length": "1000" } }))).not.toThrow();
  });

  it("refuses an oversize body through the route, even for an unknown upload", async () => {
    const me = await person();
    const size = MAX_PHOTO_BYTES + 10;
    const r = await call("PUT", `/v1/social/uploads/${"y".repeat(22)}?exp=1&sig=${"0".repeat(64)}`, {
      token: me.token,
      raw: jpeg(size),
      headers: { "content-length": String(size) },
    });
    expect(r.status).toBe(413);
  });
});

describe("edge cache", () => {
  it("caches the first page of Everyone for everyone, then adds each reader's own view", async () => {
    const author = await person("Cache Author", CACHED);
    const reader = await person("Cache Reader", CACHED);
    const blocker = await person("Cache Blocker", CACHED);
    const p = await post(author.token, { caption: "cached" }, CACHED);
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: reader.token, e: CACHED });
    await call("PUT", `/v1/social/blocks/${author.id}`, { token: blocker.token, e: CACHED });

    const first = await call("GET", "/v1/social/posts?limit=7", { token: reader.token, e: CACHED });
    expect(first.headers.get("x-feed-cache")).toBe("miss");
    expect(first.headers.get("cache-control")).toBe("no-store");
    const stored = await caches.default.match(new Request(`${BASE}/feed-cache/v1/everyone?limit=7`));
    expect(stored?.headers.get("cache-control")).toBe("public, max-age=30");
    // The shared copy holds nobody's likes or ownership.
    const shared = (await stored!.json()) as any;
    expect(shared.posts.find((x: any) => x.id === p.id)).toMatchObject({ likedByMe: false, mine: false });

    const forReader = await call("GET", "/v1/social/posts?limit=7", { token: reader.token, e: CACHED });
    expect(forReader.headers.get("x-feed-cache")).toBe("hit");
    expect(((await forReader.json()) as any).posts.find((x: any) => x.id === p.id)).toMatchObject({ likedByMe: true, mine: false, likes: 1 });
    const forAuthor = await j(call("GET", "/v1/social/posts?limit=7", { token: author.token, e: CACHED }));
    expect(forAuthor.posts.find((x: any) => x.id === p.id)).toMatchObject({ likedByMe: false, mine: true });
    const forBlocker = await j(call("GET", "/v1/social/posts?limit=7", { token: blocker.token, e: CACHED }));
    expect(forBlocker.posts.map((x: any) => x.id)).not.toContain(p.id);
    const anonymous = await j(call("GET", "/v1/social/posts?limit=7", { token: token(), e: CACHED }));
    expect(anonymous.posts.find((x: any) => x.id === p.id)).toMatchObject({ likedByMe: false, mine: false });

    // Your own new post shows at once, and your deleted one is gone at once, though the shared copy is older.
    const fresh = await post(author.token, { caption: "just now" }, CACHED);
    const after = await call("GET", "/v1/social/posts?limit=7", { token: author.token, e: CACHED });
    expect(after.headers.get("x-feed-cache")).toBe("hit");
    expect(((await after.json()) as any).posts[0].id).toBe(fresh.id);
    await call("DELETE", `/v1/social/posts/${p.id}`, { token: author.token, e: CACHED });
    expect((await j(call("GET", "/v1/social/posts?limit=7", { token: author.token, e: CACHED }))).posts.map((x: any) => x.id)).not.toContain(p.id);
  });

  it("never caches personal scopes, filters or later pages", async () => {
    const me = await person("Uncached", CACHED);
    const p = await post(me.token, { caption: "x", flight: { number: "VL 1", from: "LHR", to: "DEL", date: "2026-12-20" } }, CACHED);
    for (const q of ["scope=mine", "scope=following", `author=${me.id}`, "routes=LHR-DEL", `before=${p.createdAt}_${p.id}`]) {
      const r = await call("GET", `/v1/social/posts?${q}&limit=9`, { token: me.token, e: CACHED });
      expect(r.status).toBe(200);
      expect(r.headers.get("x-feed-cache")).toBeNull();
    }
    expect((await call("GET", "/v1/social/posts?limit=9", { token: me.token, e: { ...CACHED, FEED_CACHE_SECONDS: "0" } })).headers.get("x-feed-cache")).toBeNull();
  });

  it("keeps a first page whole when blocks or own posts change its length", async () => {
    const reader = await person("Long Reader", CACHED);
    const loud = await person("Loud", CACHED);
    const quiet = await person("Quiet", CACHED);
    const t = Date.now() + 60_000; // newer than anything else in this file
    const rows = [...(await seedPosts(loud.id, 4, t)).map((id) => ({ id, t })), ...(await seedPosts(quiet.id, 4, t - 1)).map((id) => ({ id, t: t - 1 }))];
    await call("PUT", `/v1/social/blocks/${loud.id}`, { token: reader.token, e: CACHED });
    const first = await j(call("GET", "/v1/social/posts?limit=5", { token: reader.token, e: CACHED }));
    const second = await j(call("GET", "/v1/social/posts?limit=5", { token: reader.token, e: CACHED }));
    expect(second).toEqual(first);
    expect(first.next).not.toBeNull();
    const rest = await allPages("/v1/social/posts?limit=5", reader.token, CACHED, first.next);
    const seen = [...first.posts.map((x: any) => x.id), ...rest.ids];
    expect(seen.filter((id) => rows.some((r) => r.id === id))).toEqual(feedOrder(rows.filter((r) => r.t === t - 1)));
  });

  it("serves photos with long immutable headers and from the edge cache", async () => {
    const me = await person("Photo Cache");
    const ticket = await j(call("POST", "/v1/social/uploads", { token: me.token, body: { type: "image/jpeg", bytes: 4000, width: 800, height: 600 } }));
    const bytes = jpeg(4000);
    await call("PUT", ticket.uploadURL, { token: me.token, raw: bytes });
    const p = await post(me.token, { caption: "cache me", photoId: ticket.photoId });
    const first = await call("GET", p.photo.url);
    expect(first.headers.get("x-photo-cache")).toBe("miss");
    const cc = first.headers.get("cache-control")!;
    expect(cc).toMatch(/^private, max-age=\d+, immutable$/);
    const maxAge = Number(/max-age=(\d+)/.exec(cc)![1]);
    const exp = Number(new URL(p.photo.url).searchParams.get("exp"));
    const now = Math.floor(Date.now() / 1000);
    expect(maxAge).toBeGreaterThan(5 * 3600);
    expect(maxAge).toBeLessThanOrEqual(exp - now + 1);
    const second = await call("GET", p.photo.url);
    expect(second.headers.get("x-photo-cache")).toBe("hit");
    expect(new Uint8Array(await second.arrayBuffer())).toEqual(bytes);
    // A URL signed for a different window still hits the same entry; a bad signature never reaches the cache.
    const other = BASE + (await readPath(E.FEED_SECRET!, ticket.photoId, "full", now + 12 * 3600));
    expect((await call("GET", other)).headers.get("x-photo-cache")).toBe("hit");
    expect((await call("GET", p.photo.url.replace(/sig=(.)/, (_: string, c: string) => `sig=${c === "0" ? "1" : "0"}`))).status).toBe(403);
    const head = await call("HEAD", p.photo.url);
    expect(head.status).toBe(200);
    expect((await head.arrayBuffer()).byteLength).toBe(0);
  });
});

describe("moderation queue pages", () => {
  const mod = { headers: { authorization: `Bearer ${(E as any).MOD_TOKEN}` } };

  it("pages held posts and comments oldest first, with their reports in one query", async () => {
    const a = await person("Held Author");
    const t = 1_000; // older than any other held item in this file
    const held = await seedPosts(a.id, 5, t, { status: "held" });
    const p = await post(a.token, { caption: "host" });
    const comments = Array.from({ length: 3 }, () => newId());
    await E.DB.batch(comments.map((id) => E.DB.prepare("INSERT INTO comments (comment_id, post_id, author, body, status, created_at) VALUES (?1, ?2, ?3, 'x', 'held', ?4)").bind(id, p.id, a.id, t)));
    await E.DB.prepare("INSERT INTO reports (kind, target, reporter, reason, created_at) VALUES ('post', ?1, 'r1', 'spam', 1), ('post', ?1, 'r2', 'unsafe', 2)").bind(held[0]).run();

    const ids: string[] = [];
    let cursor: string | null = null;
    let reportsSeen = 0;
    do {
      const page: any = await j(call("GET", `/v1/mod/queue?limit=2${cursor ? `&postsAfter=${cursor}` : ""}`, mod));
      expect(page.posts.length).toBeLessThanOrEqual(2);
      for (const x of page.posts) {
        ids.push(x.id);
        reportsSeen += x.reports.length;
      }
      cursor = page.nextPosts;
    } while (cursor);
    expect(ids.slice(0, 5)).toEqual([...held].sort());
    expect(reportsSeen).toBeGreaterThanOrEqual(2);
    const c1 = await j(call("GET", "/v1/mod/queue?limit=2", mod));
    expect(c1.comments.map((c: any) => c.id)).toEqual([...comments].sort().slice(0, 2));
    const c2 = await j(call("GET", `/v1/mod/queue?limit=2&commentsAfter=${c1.nextComments}`, mod));
    expect(c2.comments.map((c: any) => c.id)[0]).toBe([...comments].sort()[2]);
    expect((await call("GET", "/v1/mod/queue?postsAfter=junk", mod)).status).toBe(400);
  });
});

describe("bounded clean-ups", () => {
  it("removes stale uploads and old removed posts a batch at a time", async () => {
    const a = await person("Cleanup");
    const now = Math.floor(Date.now() / 1000);
    const stale = Array.from({ length: CLEANUP_BATCH + 20 }, () => newId());
    await E.DB.batch(
      stale.flatMap((id) => [
        E.DB.prepare("INSERT INTO photos (photo_id, owner, status, content_type, bytes, width, height, storage, created_at) VALUES (?1, ?2, 'pending', 'image/jpeg', 10, 10, 10, 'd1', ?3)").bind(id, a.id, now - 7200),
        E.DB.prepare("INSERT INTO photo_blobs (photo_id, variant, data) VALUES (?1, 'full', x'ffd8ff')").bind(id),
      ]),
    );
    const removed = await seedPosts(a.id, 3, (now - 40 * 86400) * 1000, { status: "removed" });
    await E.DB.prepare("INSERT INTO likes (post_id, account_id, created_at) VALUES (?1, 'someone', 1)").bind(removed[0]).run();
    const { db, total } = metered(E.DB);
    const first = await cleanupSocial({ ...E, DB: db }, now);
    expect(first).toEqual({ photos: CLEANUP_BATCH, posts: 3 });
    // The free plan allows 50 D1 queries per invocation (a cron run included): this takes a handful of round trips.
    expect(total.calls).toBeLessThanOrEqual(6);
    expect(total.queries).toBeLessThan(20);
    const left = async () => (await E.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(stale)).first<{ n: number }>())?.n;
    expect(await left()).toBe(20);
    await cleanupSocial(E, now);
    expect(await left()).toBe(0);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM photo_blobs WHERE photo_id IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(stale)).first("n")).toBe(0);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM likes WHERE post_id = ?1").bind(removed[0]).first("n")).toBe(0);
  });

  it("drops old rate rows a bounded batch at a time, once an hour", async () => {
    const now = 2_000_000_000;
    await E.DB.prepare("INSERT INTO rate (bucket, win, count) VALUES ('old:a', ?1, 1), ('old:b', ?1, 1), ('new:a', ?2, 1)").bind(now - 3 * 86400, now).run();
    await cleanup(E, now, false);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM rate WHERE bucket LIKE 'old:%'").first("n")).toBe(2);
    await cleanup(E, now, true);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM rate WHERE bucket LIKE 'old:%'").first("n")).toBe(0);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM rate WHERE bucket = 'new:a'").first("n")).toBe(1);
    expect(RATE_CLEANUP_ROWS).toBeGreaterThan(0);
  });
});

describe("D1 rows per action", () => {
  // Upper bounds behind the budget table in README.md ("Scaling the flight feed"). rows_read and rows_written are
  // D1's own counts, including index entries and the rate-limit counters.
  it("keeps everyday actions within a few rows", async () => {
    const { db, total } = metered(E.DB);
    const e = { ...E, DB: db } as Env;
    const a = await person("Budget A");
    const b = await person("Budget B");
    await seedPosts(a.id, 200, Date.now() - 30_000);
    const p = await post(a.token, { caption: "budget" });
    const measure = async (label: string, run: () => Promise<Response>) => {
      total.read = total.written = total.queries = total.calls = 0;
      const r = await run();
      expect(r.status, label).toBe(200);
      return { ...total };
    };
    const feed = await measure("feed", () => call("GET", "/v1/social/posts", { token: b.token, e }));
    const deep = await measure("deep page", async () => {
      const first = await j(call("GET", "/v1/social/posts?limit=50", { token: b.token, e }));
      const second = await j(call("GET", `/v1/social/posts?limit=50&before=${first.next}`, { token: b.token, e }));
      total.read = total.written = total.queries = total.calls = 0;
      return call("GET", `/v1/social/posts?before=${second.next}`, { token: b.token, e });
    });
    const like = await measure("like", () => call("PUT", `/v1/social/posts/${p.id}/like`, { token: b.token, e }));
    const likeAgain = await measure("like again", () => call("PUT", `/v1/social/posts/${p.id}/like`, { token: b.token, e }));
    const comment = await measure("comment", () => call("POST", `/v1/social/posts/${p.id}/comments`, { token: b.token, e, body: { text: "nice" } }));
    const newPost = await measure("post", () => call("POST", "/v1/social/posts", { token: b.token, e, body: { caption: "measured" } }));
    const ticket = await j(call("POST", "/v1/social/uploads", { token: b.token, e, body: { type: "image/jpeg", bytes: 3000, width: 800, height: 600 } }));
    await call("PUT", ticket.uploadURL, { token: b.token, e, raw: jpeg(3000) });
    const withPhoto = await j(call("POST", "/v1/social/posts", { token: b.token, e, body: { caption: "photo", photoId: ticket.photoId } }));
    const photoMiss = await measure("photo, cache miss", () => call("GET", withPhoto.post.photo.url, { e }));
    const photoHit = await measure("photo, cache hit", () => call("GET", withPhoto.post.photo.url, { e }));
    expect(photoHit).toMatchObject({ read: 0, written: 0, calls: 0 });
    const cached = { ...e, FEED_CACHE_SECONDS: "30" } as Env;
    await call("GET", "/v1/social/posts?limit=11", { token: b.token, e: cached });
    const feedHit = await measure("feed from cache", () => call("GET", "/v1/social/posts?limit=11", { token: b.token, e: cached }));
    console.log(JSON.stringify({ feed, deep, feedHit, like, likeAgain, comment, newPost, photoMiss, photoHit }));

    // 20 posts with their authors, photos and the reader's likes, plus auth and two rate counters.
    expect(feed.read).toBeLessThan(200);
    // A page 120 posts deep costs about the same as the first: the cursor seeks, it doesn't scan.
    expect(deep.read).toBeLessThan(feed.read + 40);
    expect(feedHit.read).toBeLessThan(feed.read);
    // Rate counters are most of it: four per action (IP and key per minute, account and IP per hour), two each the
    // first time a bucket is seen. The like itself is one row with its two index entries, plus the counter.
    // The activity row for the post's author adds up to six to a like or comment: the row, its two index entries, the
    // id counter and the author's unread counter (two rows the first time, one after; test/activity.test.ts).
    expect(like.written).toBeLessThanOrEqual(18);
    expect(likeAgain.written).toBeLessThan(like.written);
    expect(comment.written).toBeLessThanOrEqual(22);
  });
});
