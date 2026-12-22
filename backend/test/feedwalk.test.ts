// Feed reads once D1 has table statistics (ANALYZE), as on a server that has been running a while: the "Everyone"
// page must not read the whole accounts table, and "Following" walks the newest posts before it reads per followed
// account (src/social.ts visibleIds). Found by scripts/loadtest.mjs; see LOADTEST.md.
import { env } from "cloudflare:test";
import { beforeAll, describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { newId } from "../src/photos";
import { FOLLOWING_WALK_MIN, FOLLOWING_WINDOW, type FeedFilter, feedQuery } from "../src/social";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const ACCOUNTS = 2000;
const POSTS = 10000;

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
  // Most posts come from the first 300 accounts, newest first by index.
  await bulk(
    "INSERT INTO posts (post_id, author, caption, status, created_at) SELECT json_extract(value, '$[0]'), json_extract(value, '$[1]'), 'seeded', 'visible', json_extract(value, '$[2]') FROM json_each(?1)",
    Array.from({ length: POSTS }, (_, i) => [newId(), authors[(i * 7) % 300], now - 60_000 - i * 1000]),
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
