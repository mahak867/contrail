// Idempotency-Key on new posts, comments and upload tickets (src/idempotency.ts), and what a refused request writes
// (src/ratelimit.ts).
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { IDEMPOTENCY_STALE, IDEMPOTENCY_TTL } from "../src/idempotency";
import { cleanup } from "../src/poller";
import { allow, enforce } from "../src/ratelimit";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;

let counter = 0;
function token(): string {
  counter++;
  return (0x5000 + counter).toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string; body?: unknown; raw?: Uint8Array; key?: string; e?: Env; ip?: string };
function call(method: string, path: string, opts: Opts = {}): Promise<Response> {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.6.${counter % 250}.${Math.floor(Math.random() * 250)}` };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  if (opts.key !== undefined) headers["idempotency-key"] = opts.key;
  let body: BodyInit | undefined;
  if (opts.raw) {
    body = opts.raw;
    headers["content-type"] = "image/jpeg";
  } else if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(path.startsWith("http") ? path : BASE + path, { method, headers, body }), opts.e ?? E);
}

async function person(): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: "Keyed" } });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

function jpeg(size = 2000): Uint8Array {
  const b = crypto.getRandomValues(new Uint8Array(size));
  b.set([0xff, 0xd8, 0xff, 0xe0]);
  return b;
}

const uuid = () => crypto.randomUUID();
const count = (sql: string, ...p: unknown[]) => E.DB.prepare(sql).bind(...p).first<number>("n");

describe("Idempotency-Key", () => {
  it("answers a repeated post with the first post instead of posting twice", async () => {
    const me = await person();
    const key = uuid();
    const first = await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Once only" } });
    expect(first.status).toBe(200);
    const a = ((await first.json()) as any).post;
    const again = await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Once only" } });
    expect(again.status).toBe(200);
    expect(again.headers.get("idempotent-replayed")).toBe("true");
    expect(((await again.json()) as any).post.id).toBe(a.id);
    expect(await count("SELECT count(*) AS n FROM posts WHERE author = ?1", me.id)).toBe(1);
    // A new key is a new post; no key is a new post every time.
    expect((await call("POST", "/v1/social/posts", { token: me.token, key: uuid(), body: { caption: "Twice" } })).status).toBe(200);
    expect((await call("POST", "/v1/social/posts", { token: me.token, body: { caption: "Thrice" } })).status).toBe(200);
    expect(await count("SELECT count(*) AS n FROM posts WHERE author = ?1", me.id)).toBe(3);
  });

  it("answers a repeated comment with the first comment, and counts it once", async () => {
    const me = await person();
    const them = await person();
    const p = ((await (await call("POST", "/v1/social/posts", { token: them.token, body: { caption: "Talk to me" } })).json()) as any).post;
    const key = uuid();
    const send = () => call("POST", `/v1/social/posts/${p.id}/comments`, { token: me.token, key, body: { text: "Lovely wing view" } });
    const first = (await (await send()).json()) as any;
    const second = (await (await send()).json()) as any;
    expect(second.comment).toEqual(first.comment);
    expect(await count("SELECT count(*) AS n FROM comments WHERE post_id = ?1", p.id)).toBe(1);
    expect(await count("SELECT comment_count AS n FROM posts WHERE post_id = ?1", p.id)).toBe(1);
  });

  it("keeps keys per account, refuses a key reused for something else, and refuses malformed keys", async () => {
    const a = await person();
    const b = await person();
    const key = uuid();
    const pa = ((await (await call("POST", "/v1/social/posts", { token: a.token, key, body: { caption: "Mine" } })).json()) as any).post;
    const pb = ((await (await call("POST", "/v1/social/posts", { token: b.token, key, body: { caption: "Theirs" } })).json()) as any).post;
    expect(pb.id).not.toBe(pa.id);
    const reused = await call("POST", `/v1/social/posts/${pa.id}/comments`, { token: a.token, key, body: { text: "Hello" } });
    expect(reused.status).toBe(422);
    expect(((await reused.json()) as any).error).toBe("idempotency_key_reused");
    for (const bad of ["", "has space", "x".repeat(65), "under_score"]) {
      expect((await call("POST", "/v1/social/posts", { token: a.token, key: bad, body: { caption: "Bad key" } })).status).toBe(400);
    }
  });

  it("lets a request that failed before writing run again with the same key", async () => {
    const me = await person();
    const key = uuid();
    expect((await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "" } })).status).toBe(400);
    expect(await count("SELECT count(*) AS n FROM idempotency WHERE account_id = ?1", me.id)).toBe(0);
    expect((await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Now with words" } })).status).toBe(200);
  });

  it("says a first request is still running, and takes over one that died", async () => {
    const me = await person();
    const key = uuid();
    const now = Math.floor(Date.now() / 1000);
    await E.DB.prepare("INSERT INTO idempotency (account_id, idem_key, route, state, created_at) VALUES (?1, ?2, 'post', 'pending', ?3)").bind(me.id, key, now).run();
    const busy = await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Still going" } });
    expect(busy.status).toBe(409);
    await E.DB.prepare("UPDATE idempotency SET created_at = ?3 WHERE account_id = ?1 AND idem_key = ?2").bind(me.id, key, now - IDEMPOTENCY_STALE - 1).run();
    expect((await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Taken over" } })).status).toBe(200);
    expect(await count("SELECT count(*) AS n FROM posts WHERE author = ?1", me.id)).toBe(1);
  });

  it("forgets a key after 24 hours, and the hourly clean-up deletes it", async () => {
    const me = await person();
    const key = uuid();
    await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Yesterday" } });
    const now = Math.floor(Date.now() / 1000);
    await E.DB.prepare("UPDATE idempotency SET created_at = ?2 WHERE account_id = ?1").bind(me.id, now - IDEMPOTENCY_TTL - 5).run();
    // Expired but not yet cleaned: the key works as a new one.
    expect((await call("POST", "/v1/social/posts", { token: me.token, key, body: { caption: "Today" } })).status).toBe(200);
    expect(await count("SELECT count(*) AS n FROM posts WHERE author = ?1", me.id)).toBe(2);
    await E.DB.prepare("UPDATE idempotency SET created_at = ?2 WHERE account_id = ?1").bind(me.id, now - IDEMPOTENCY_TTL - 5).run();
    await cleanup(E, now);
    expect(await count("SELECT count(*) AS n FROM idempotency WHERE account_id = ?1", me.id)).toBe(0);
  });

  it("hands back the same upload ticket while the photo waits for its bytes, and a new one after", async () => {
    const me = await person();
    const key = uuid() + "-photo";
    const ask = async () => (await (await call("POST", "/v1/social/uploads", { token: me.token, key, body: { type: "image/jpeg", bytes: 2000, width: 1600, height: 1200 } })).json()) as any;
    const t1 = await ask();
    const t2 = await ask();
    expect(t2.photoId).toBe(t1.photoId);
    expect(await count("SELECT count(*) AS n FROM photos WHERE owner = ?1", me.id)).toBe(1);
    // The repeated ticket's URL works.
    expect((await call("PUT", t2.uploadURL, { token: me.token, raw: jpeg() })).status).toBe(200);
    // Bytes are in: an old ticket can't be used again, so a repeat makes a fresh photo.
    const t3 = await ask();
    expect(t3.photoId).not.toBe(t1.photoId);
    expect((await call("PUT", t3.uploadURL, { token: me.token, raw: jpeg() })).status).toBe(200);
    const t4 = await ask();
    expect(t4.photoId).not.toBe(t3.photoId);
  });

  it("costs a repeat no write beyond the request counters, and the first request two more", async () => {
    const me = await person();
    const key = uuid();
    const ip = "10.6.7.7";
    // The first post fills this hour's counters; after it, each post updates the same rows.
    await call("POST", "/v1/social/posts", { token: me.token, ip, body: { caption: "Warm up" } });
    const keyed = metered(E.DB);
    await call("POST", "/v1/social/posts", { token: me.token, ip, key, body: { caption: "Counted" }, e: { ...E, DB: keyed.db } });
    const plain = metered(E.DB);
    await call("POST", "/v1/social/posts", { token: me.token, ip, body: { caption: "Counted too" }, e: { ...E, DB: plain.db } });
    // The claim and marking it done (the clean-up's delete comes a day later).
    expect(keyed.written() - plain.written()).toBe(2);
    const repeat = metered(E.DB);
    const r = await call("POST", "/v1/social/posts", { token: me.token, ip, key, body: { caption: "Counted" }, e: { ...E, DB: repeat.db } });
    expect(r.headers.get("idempotent-replayed")).toBe("true");
    // Only the two per-minute counters (IP and key).
    expect(repeat.written()).toBeLessThanOrEqual(2);
  });
});

/** Rows written by every statement run through it (D1's own meta). */
function metered(db: D1Database): { db: D1Database; written: () => number } {
  let written = 0;
  const wrap = (st: D1PreparedStatement): D1PreparedStatement =>
    new Proxy(st, {
      get(target, prop) {
        if (prop === "bind") return (...a: unknown[]) => wrap(target.bind(...a));
        if (prop === "all" || prop === "run" || prop === "first") {
          return async (col?: string) => {
            const r = await target.all<Record<string, unknown>>();
            written += r.meta.rows_written ?? 0;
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
      for (const x of r) written += x.meta.rows_written ?? 0;
      return r;
    },
    exec: (sql: string) => db.exec(sql),
  } as unknown as D1Database;
  return { db: wrapped, written: () => written };
}

describe("refused requests", () => {
  it("write no counter row once a limit is reached", async () => {
    const now = 1_900_000_000;
    for (let i = 0; i < 3; i++) expect(await allow(E.DB, "t:refuse", 3, 60, now)).toBe(true);
    const r = await E.DB.batch([E.DB.prepare("SELECT count FROM rate WHERE bucket = 't:refuse'")]);
    expect((r[0].results[0] as any).count).toBe(3);
    for (let i = 0; i < 5; i++) expect(await allow(E.DB, "t:refuse", 3, 60, now)).toBe(false);
    expect(await E.DB.prepare("SELECT count FROM rate WHERE bucket = 't:refuse'").first<number>("count")).toBe(3);
    // A new window starts over.
    expect(await allow(E.DB, "t:refuse", 3, 60, now + 60)).toBe(true);
  });

  it("count every bucket of a request or none, and give the longest wait that applies", async () => {
    const now = 1_900_000_000;
    await enforce(E.DB, now, [["t:hour", 2, 3600], ["t:day", 100, 86400]]);
    await enforce(E.DB, now, [["t:hour", 2, 3600], ["t:day", 100, 86400]]);
    const refused = await enforce(E.DB, now, [["t:hour", 2, 3600], ["t:day", 100, 86400]]).catch((e) => e);
    expect(refused.status).toBe(429);
    // Only the hourly bucket is full, so the wait is the rest of the hour, not of the day.
    expect(refused.retryAfter).toBeLessThanOrEqual(3600);
    const day = await E.DB.prepare("SELECT count FROM rate WHERE bucket = 't:day'").first<number>("count");
    expect(day).toBe(2);
    // The same with the full bucket second: the first is not counted either.
    const rules = [["t:day2", 100, 86400], ["t:hour2", 2, 3600]] as const;
    await enforce(E.DB, now, rules);
    await enforce(E.DB, now, rules);
    expect((await enforce(E.DB, now, rules).catch((e) => e)).status).toBe(429);
    expect(await E.DB.prepare("SELECT count FROM rate WHERE bucket = 't:day2'").first<number>("count")).toBe(2);
    expect(await E.DB.prepare("SELECT count FROM rate WHERE bucket = 't:hour2'").first<number>("count")).toBe(2);
  });

  it("cost no write through the API: a flood of likes past the limit adds nothing", async () => {
    const me = await person();
    const them = await person();
    const p = ((await (await call("POST", "/v1/social/posts", { token: them.token, body: { caption: "Flooded" } })).json()) as any).post;
    const tight = { ...E, RATE_KEY_PER_MINUTE: "5" } as Env;
    // The counters are per minute: a run that crosses a minute starts fresh counters, so try again in the next one.
    for (let attempt = 0; attempt < 3; attempt++) {
      const ipAddr = `10.6.9.${10 + attempt}`;
      const minute = Math.floor(Date.now() / 60_000);
      const statuses: number[] = [];
      for (let i = 0; i < 9; i++) statuses.push((await call("PUT", `/v1/social/posts/${p.id}/like`, { token: me.token, ip: ipAddr, e: tight })).status);
      if (Math.floor(Date.now() / 60_000) !== minute) continue;
      expect(statuses.filter((s) => s === 429).length).toBeGreaterThan(0);
      const ip = await E.DB.prepare("SELECT count FROM rate WHERE bucket = ?").bind(`ip:${ipAddr}`).first<number>("count");
      // The IP was counted only for the requests let through, not for the refused ones.
      expect(ip).toBe(statuses.filter((s) => s !== 429).length);
      return;
    }
    throw new Error("every attempt crossed a minute");
  });

  it("refuses a request without a valid token before touching D1", async () => {
    const before = await E.DB.prepare("SELECT count(*) AS n FROM rate WHERE bucket = 'ip:10.6.8.8'").first<number>("n");
    expect((await call("GET", "/v1/social/posts", { ip: "10.6.8.8" })).status).toBe(401);
    expect(await E.DB.prepare("SELECT count(*) AS n FROM rate WHERE bucket = 'ip:10.6.8.8'").first<number>("n")).toBe(before);
  });
});
