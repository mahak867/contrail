// Flight feed activity: rows written with likes, comments, follows and mentions, grouping at read time, the unread
// badge, blocks, mention limits, retention, paging and the switchable push sender.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import {
  ACTIVITY_CLEANUP_ROWS,
  ACTIVITY_RETENTION_DAYS,
  type ActivityRow,
  PAGE_SQL,
  UNREAD_CAP,
  UNREAD_SQL,
  cleanupActivity,
  coalesce,
  drainPush,
  mentionKey,
  mentionTokens,
  pushMessage,
} from "../src/activity";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { newId } from "../src/photos";
import { type PushMessage, type PushSender, apnsPayload, noPush, providerToken, pushEnabled, pushSender } from "../src/push";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;

let counter = 0x9000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string | null; body?: unknown; e?: Env; ip?: string };
function call(method: string, path: string, opts: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.9.${counter % 250}.${Math.floor(Math.random() * 250)}` };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: string | undefined;
  if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(path.startsWith("http") ? path : BASE + path, { method, headers, body }), opts.e ?? E);
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name: string, e: Env = E): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name }, e });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

async function post(t: string, caption: string, e: Env = E): Promise<any> {
  const r = await call("POST", "/v1/social/posts", { token: t, body: { caption }, e });
  expect(r.status).toBe(200);
  return ((await r.json()) as any).post;
}

async function activity(t: string, query = "", e: Env = E): Promise<any> {
  const r = await call("GET", `/v1/social/activity${query}`, { token: t, e });
  expect(r.status).toBe(200);
  return r.json();
}

async function unread(t: string): Promise<{ unread: number; more: boolean }> {
  return j(call("GET", "/v1/social/activity/unread", { token: t }));
}

async function rows(recipient: string): Promise<Array<{ kind: string; actor: string; post_id: string; comment_id: string }>> {
  const r = await E.DB.prepare("SELECT kind, actor, post_id, comment_id FROM activity WHERE recipient = ?1 ORDER BY activity_id").bind(recipient).all<any>();
  return r.results;
}

/** Accounts written straight to D1, for tests that need many people. */
async function seedPeople(n: number, prefix: string): Promise<string[]> {
  const ids = Array.from({ length: n }, () => newId());
  for (let i = 0; i < ids.length; i += 50) {
    await E.DB.batch(
      ids.slice(i, i + 50).map((id, k) =>
        E.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, ?2, ?3, 'active')").bind(id, `${prefix} ${i + k}`, Date.now()),
      ),
    );
  }
  return ids;
}

/** Follow rows behind seeded follow activity (reads skip a follow that isn't there). */
async function seedFollows(followers: string[], followee: string): Promise<void> {
  for (let i = 0; i < followers.length; i += 50) {
    await E.DB.batch(
      followers.slice(i, i + 50).map((f) => E.DB.prepare("INSERT OR IGNORE INTO follows (follower, followee, created_at) VALUES (?1, ?2, ?3)").bind(f, followee, Date.now())),
    );
  }
}

/** Rows written by hand, with the unread counter moved the way the app's own writes move it. */
async function seedActivity(recipient: string, list: Array<{ kind: string; actor: string; post?: string; comment?: string; at: number }>): Promise<void> {
  for (let i = 0; i < list.length; i += 50) {
    const chunk = list.slice(i, i + 50);
    await E.DB.batch([
      ...chunk.map((a) =>
        E.DB.prepare("INSERT INTO activity (recipient, kind, actor, post_id, comment_id, created_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6)").bind(
          recipient, a.kind, a.actor, a.post ?? "", a.comment ?? "", a.at),
      ),
      E.DB.prepare("INSERT INTO activity_seen (account_id, unread) VALUES (?1, ?2) ON CONFLICT (account_id) DO UPDATE SET unread = unread + ?2").bind(
        recipient, chunk.length),
    ]);
  }
}

describe("writing activity", () => {
  it("tells a post's author about a like once, and hides it while unliked", async () => {
    const ana = await person("Ana Lima");
    const kenji = await person("Kenji");
    const p = await post(ana.token, "Sunrise over the Alps");
    expect((await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token })).status).toBe(200);
    expect((await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token })).status).toBe(200);
    expect(await rows(ana.id)).toEqual([{ kind: "like", actor: kenji.id, post_id: p.id, comment_id: "" }]);
    expect(await unread(ana.token)).toEqual({ unread: 1, more: false });
    await call("DELETE", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    expect((await activity(ana.token)).groups).toEqual([]);
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    // Unliking twice moves the badge once.
    await call("DELETE", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    // Liking again shows the same line again: no second row, no second ping, the badge back at one.
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    expect(await rows(ana.id)).toHaveLength(1);
    expect((await activity(ana.token)).groups).toHaveLength(1);
    expect(await unread(ana.token)).toEqual({ unread: 1, more: false });
    // Once seen, an unlike and a like again leave the badge alone.
    await call("POST", "/v1/social/activity/seen", { token: ana.token, body: {} });
    await call("DELETE", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    // Liking your own post tells nobody.
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: ana.token });
    expect(await rows(ana.id)).toHaveLength(1);
  });

  it("records comments, follows and unfollows", async () => {
    const ana = await person("Ana Lima");
    const sam = await person("Sam Rivera");
    const p = await post(ana.token, "Night arrival");
    const c = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: sam.token, body: { text: "Haneda at night never gets old." } }));
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token });
    expect(await rows(ana.id)).toEqual([
      { kind: "comment", actor: sam.id, post_id: p.id, comment_id: c.comment.id },
      { kind: "follow", actor: sam.id, post_id: "", comment_id: "" },
    ]);
    expect(await unread(ana.token)).toEqual({ unread: 2, more: false });
    await call("DELETE", `/v1/social/follows/${ana.id}`, { token: sam.token });
    expect((await activity(ana.token)).groups.map((g: any) => g.kind)).toEqual(["comment"]);
    expect(await unread(ana.token)).toEqual({ unread: 1, more: false });
  });

  it("resolves @mentions among connected people only, once each, and never a shared name", async () => {
    const writer = await person("Priya S");
    const friend = await person("Ana Lima");
    const stranger = await person("Kenji");
    const twinA = await person("Sam R");
    const twinB = await person("Sam  R");
    for (const who of [friend, twinA, twinB]) await call("PUT", `/v1/social/follows/${who.id}`, { token: writer.token });
    const p = await post(writer.token, "With @AnaLima and @analima again, hi @Kenji and @samr. Mail me at x@ana.lima");
    const mentions = async (id: string) => (await rows(id)).filter((r) => r.kind === "mention");
    expect(await mentions(friend.id)).toEqual([{ kind: "mention", actor: writer.id, post_id: p.id, comment_id: "" }]);
    // Not connected to the writer or the post: not found.
    expect(await mentions(stranger.id)).toEqual([]);
    // Two people go by "Sam R": nobody is pinged.
    expect(await mentions(twinA.id)).toEqual([]);
    expect(await mentions(twinB.id)).toEqual([]);

    // In a comment: the post's author gets the comment, not a second line for the mention; commenters are found.
    const c1 = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: stranger.token, body: { text: "Lovely @PriyaS" } }));
    expect((await rows(writer.id)).filter((r) => r.comment_id === c1.comment.id).map((r) => r.kind)).toEqual(["comment"]);
    const c2 = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: friend.token, body: { text: "@kenji which seat?" } }));
    expect(await mentions(stranger.id)).toEqual([{ kind: "mention", actor: friend.id, post_id: p.id, comment_id: c2.comment.id }]);
  });

  it("limits mentions per hour without refusing the text", async () => {
    const e = { ...E, RATE_MENTIONS_PER_HOUR: "2" } as Env;
    const writer = await person("Mateo", e);
    const target = await person("Lena", e);
    await call("PUT", `/v1/social/follows/${target.id}`, { token: writer.token, e });
    const other = await person("Noor", e);
    await call("PUT", `/v1/social/follows/${other.id}`, { token: writer.token, e });
    const p = await post(target.token, "Gate view", e);
    // Naming the post's author costs nothing: they hear about the comment anyway.
    for (let i = 0; i < 3; i++) {
      expect((await call("POST", `/v1/social/posts/${p.id}/comments`, { token: writer.token, e, body: { text: `@lena look ${i}` } })).status).toBe(200);
    }
    for (let i = 0; i < 4; i++) {
      expect((await call("POST", `/v1/social/posts/${p.id}/comments`, { token: writer.token, e, body: { text: `@noor see ${i}` } })).status).toBe(200);
    }
    expect((await rows(target.id)).filter((r) => r.kind === "comment")).toHaveLength(7);
    expect((await rows(other.id)).filter((r) => r.kind === "mention")).toHaveLength(2);
  });

  it("writes nothing between people who block each other, and a block clears what was there", async () => {
    const ana = await person("Ana Lima");
    const kenji = await person("Kenji");
    const p = await post(ana.token, "Clear skies");
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: kenji.token });
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: kenji.token });
    const kp = await post(kenji.token, "Wingview");
    await call("PUT", `/v1/social/posts/${kp.id}/like`, { token: ana.token });
    expect((await rows(ana.id)).length).toBe(2);
    expect((await rows(kenji.id)).length).toBe(1);
    expect(await unread(ana.token)).toEqual({ unread: 2, more: false });
    await call("PUT", `/v1/social/blocks/${kenji.id}`, { token: ana.token });
    expect(await rows(ana.id)).toEqual([]);
    expect(await rows(kenji.id)).toEqual([]);
    // Both badges drop with the rows.
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    expect(await unread(kenji.token)).toEqual({ unread: 0, more: false });
    // Even written by hand, a blocked person's row never shows.
    await seedActivity(ana.id, [{ kind: "follow", actor: kenji.id, at: Date.now() }]);
    expect((await activity(ana.token)).groups).toEqual([]);
  });

  it("deletes an account's activity both ways with the account", async () => {
    const ana = await person("Ana Lima");
    const sam = await person("Sam Rivera");
    const p = await post(ana.token, "Delete me later");
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: sam.token });
    await call("PUT", `/v1/social/follows/${sam.id}`, { token: ana.token });
    await call("POST", "/v1/social/activity/seen", { token: ana.token, body: {} });
    await call("DELETE", "/v1/social/me", { token: ana.token });
    expect(await rows(ana.id)).toEqual([]);
    expect(await rows(sam.id)).toEqual([]);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM activity_seen WHERE account_id = ?1").bind(ana.id).first("n")).toBe(0);
  });
});

describe("reading activity", () => {
  it("groups likes by post, with the post's thumbnail and the like count", async () => {
    const ana = await person("Ana Lima");
    const p = await post(ana.token, "Sunrise");
    const likers: Array<{ token: string; id: string }> = [];
    for (let i = 0; i < 13; i++) likers.push(await person(`Liker ${i}`));
    for (const l of likers) await call("PUT", `/v1/social/posts/${p.id}/like`, { token: l.token });
    const page = await activity(ana.token);
    expect(page.groups).toHaveLength(1);
    const g = page.groups[0];
    expect(g).toMatchObject({ key: `like:${p.id}`, kind: "like", count: 13, unread: true, post: { id: p.id, thumbURL: null } });
    // Newest first, three faces.
    expect(g.actors.map((a: any) => a.displayName)).toEqual(["Liker 12", "Liker 11", "Liker 10"]);
    expect(page.next).toBeNull();
  });

  it("shows comments with their text, groups new followers, and says who you follow back", async () => {
    const ana = await person("Ana Lima");
    const p = await post(ana.token, "Night arrival");
    const sam = await person("Sam Rivera");
    const lena = await person("Lena");
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token });
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: lena.token });
    await call("PUT", `/v1/social/follows/${sam.id}`, { token: ana.token });
    await call("POST", `/v1/social/posts/${p.id}/comments`, { token: lena.token, body: { text: "So   good\nthe lights" } });
    const page = await activity(ana.token);
    expect(page.groups.map((g: any) => g.kind)).toEqual(["comment", "follow"]);
    expect(page.groups[0].text).toBe("So good the lights");
    expect(page.groups[1].count).toBe(2);
    expect(page.groups[1].actors).toEqual([
      { id: lena.id, displayName: "Lena", following: false },
      { id: sam.id, displayName: "Sam Rivera", following: true },
    ]);
  });

  it("hides activity on deleted posts and removed comments", async () => {
    const ana = await person("Ana Lima");
    const sam = await person("Sam Rivera");
    const p = await post(ana.token, "Short-lived");
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: sam.token });
    const c = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: sam.token, body: { text: "nice" } }));
    expect((await activity(ana.token)).groups).toHaveLength(2);
    await E.DB.prepare("UPDATE comments SET status = 'removed' WHERE comment_id = ?1").bind(c.comment.id).run();
    expect((await activity(ana.token)).groups.map((g: any) => g.kind)).toEqual(["like"]);
    await call("DELETE", `/v1/social/posts/${p.id}`, { token: ana.token });
    expect((await activity(ana.token)).groups).toEqual([]);
  });

  it("counts unread up to the cap and marks it seen", async () => {
    const ana = await person("Ana Lima");
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    const people = await seedPeople(120, "Fan");
    const t = Date.now();
    await seedActivity(ana.id, people.map((id, i) => ({ kind: "follow", actor: id, at: t - i })));
    await seedFollows(people, ana.id);
    expect(await unread(ana.token)).toEqual({ unread: UNREAD_CAP, more: true });
    const page = await activity(ana.token, "?limit=10");
    const seen = await j(call("POST", "/v1/social/activity/seen", { token: ana.token, body: { upTo: page.groups[0].newestId - 5 } }));
    expect(seen).toMatchObject({ unread: 5, more: false });
    expect(await unread(ana.token)).toEqual({ unread: 5, more: false });
    // Never backwards, and never past the newest row.
    await call("POST", "/v1/social/activity/seen", { token: ana.token, body: { upTo: 1 } });
    expect(await unread(ana.token)).toEqual({ unread: 5, more: false });
    const all = await j(call("POST", "/v1/social/activity/seen", { token: ana.token, body: {} }));
    expect(all.seenId).toBeGreaterThan(seen.seenId);
    expect(all).toMatchObject({ unread: 0, more: false });
    expect(await unread(ana.token)).toEqual({ unread: 0, more: false });
    expect((await activity(ana.token, "?limit=10")).groups[0].unread).toBe(false);
    expect((await call("POST", "/v1/social/activity/seen", { token: ana.token, body: { upTo: "all" } })).status).toBe(400);
  });

  it("pages with a keyset cursor through every row, none twice", async () => {
    const ana = await person("Ana Lima");
    const people = await seedPeople(250, "Follower");
    const t = Date.now();
    // A day and an hour apart, so each follow is its own line.
    await seedActivity(ana.id, people.map((id, i) => ({ kind: "follow", actor: id, at: t - (people.length - i) * 25 * 3600 * 1000 })));
    await seedFollows(people, ana.id);
    const seen: string[] = [];
    let next: string | null = null;
    let pages = 0;
    do {
      const page: any = await activity(ana.token, next ? `?limit=100&before=${next}` : "?limit=100");
      seen.push(...page.groups.map((g: any) => g.actors[0].id));
      next = page.next;
      pages++;
    } while (next && pages < 10);
    expect(pages).toBe(3);
    expect(seen).toEqual([...people].reverse());
    expect((await call("GET", "/v1/social/activity?before=abc", { token: ana.token })).status).toBe(400);
  });

  it("needs an account", async () => {
    expect((await call("GET", "/v1/social/activity", { token: token() })).status).toBe(403);
    expect((await call("GET", "/v1/social/activity/unread", { token: token() })).status).toBe(403);
  });
});

describe("grouping", () => {
  const row = (id: number, kind: ActivityRow["kind"], actor: string, extra: Partial<ActivityRow> = {}): ActivityRow => ({
    activity_id: id,
    kind,
    actor,
    actor_name: actor.toUpperCase(),
    post_id: "",
    comment_id: "",
    created_at: id * 1000,
    photo_id: null,
    has_thumb: null,
    width: null,
    height: null,
    like_count: null,
    caption: null,
    comment_body: null,
    following: 0,
    ...extra,
  });

  it("joins likes by post anywhere in the page and keeps group order by newest row", () => {
    const groups = coalesce(
      [
        row(10, "like", "a", { post_id: "P1", like_count: 40 }),
        row(9, "comment", "b", { post_id: "P1", comment_id: "C1", comment_body: "Nice" }),
        row(8, "like", "c", { post_id: "P2", like_count: 1 }),
        row(7, "like", "d", { post_id: "P1", like_count: 40 }),
        row(6, "like", "a", { post_id: "P1", like_count: 40 }),
      ],
      7,
    );
    expect(groups.map((g) => g.key)).toEqual(["like:P1", "comment:C1", "like:P2"]);
    expect(groups[0]).toMatchObject({ count: 40, newestId: 10, oldestId: 6, unread: true });
    expect(groups[0].actors.map((a) => a.id)).toEqual(["a", "d"]);
    expect(groups[2].unread).toBe(true);
    expect(coalesce([row(5, "like", "a", { post_id: "P" })], 5)[0].unread).toBe(false);
  });

  it("joins follows that came within a day of the newest one", () => {
    const day = 24 * 3600 * 1000;
    const groups = coalesce(
      [
        row(4, "follow", "a", { created_at: 3 * day }),
        row(3, "follow", "b", { created_at: 3 * day - 1000 }),
        row(2, "follow", "c", { created_at: 2 * day + 1 }),
        row(1, "follow", "d", { created_at: day }),
      ],
      0,
    );
    expect(groups.map((g) => g.actors.map((a) => a.id))).toEqual([["a", "b", "c"], ["d"]]);
    expect(groups[0].count).toBe(3);
  });

  it("keeps mentions apart and says where they are", () => {
    const groups = coalesce(
      [
        row(2, "mention", "a", { post_id: "P", comment_id: "C", comment_body: "@you look" }),
        row(1, "mention", "a", { post_id: "P", caption: "x".repeat(300) }),
      ],
      0,
    );
    expect(groups.map((g) => g.mentionIn)).toEqual(["comment", "post"]);
    expect([...(groups[1].text ?? "")].length).toBe(140);
  });

  it("reads @names the way they're typed", () => {
    expect(mentionKey("Ana Lima")).toBe("analima");
    expect(mentionKey("Émile_K.")).toBe("émile_k");
    // Email addresses, doubled @, one-letter names and repeats don't count; five names at most.
    expect(mentionTokens("@AnaLima, (@kenji) mail a@b.co @@x @é @Ana.Lima. @a @bb @cc @dd @ee @ff")).toEqual(["analima", "kenji", "bb", "cc", "dd"]);
    expect(mentionTokens("no names here")).toEqual([]);
  });
});

describe("query plans and costs", () => {
  async function plan(sql: string, params: unknown[]): Promise<string> {
    const r = await E.DB.prepare("EXPLAIN QUERY PLAN " + sql).bind(...params).all<{ detail: string }>();
    return r.results.map((x) => x.detail).join("\n");
  }

  it("reads a page through the inbox index and the badge by key", async () => {
    const page = await plan(PAGE_SQL, ["r".repeat(22), Number.MAX_SAFE_INTEGER, 100]);
    expect(page).toMatch(/activity USING COVERING INDEX activity_inbox \(recipient=\? AND rowid<\?\)/);
    expect(page).not.toMatch(/SCAN (act|activity|ac|p|c|ph)\b/);
    const badge = await plan(UNREAD_SQL, ["k".repeat(64)]);
    expect(badge).not.toMatch(/SCAN/);
    expect(badge).toMatch(/activity_seen/);
  });

  it("reads the badge with a few key lookups however much happened, and never a COUNT", async () => {
    const ana = await person("Ana Lima");
    const people = await seedPeople(400, "Crowd");
    await seedActivity(ana.id, people.map((id, i) => ({ kind: "follow", actor: id, at: Date.now() - i })));
    await seedFollows(people, ana.id);
    expect(UNREAD_SQL).not.toMatch(/COUNT\(/i);
    const keyId = await E.DB.prepare("SELECT key_id FROM account_keys WHERE account_id = ?1").bind(ana.id).first<string>("key_id");
    const r = await E.DB.prepare(UNREAD_SQL).bind(keyId).all<{ unread: number }>();
    expect(r.results[0].unread).toBe(400);
    expect(r.meta.rows_read).toBeLessThanOrEqual(4);
    expect(await unread(ana.token)).toEqual({ unread: UNREAD_CAP, more: true });
    // Marking everything read sets it again to nothing.
    const seen = await j(call("POST", "/v1/social/activity/seen", { token: ana.token, body: {} }));
    expect(seen).toMatchObject({ unread: 0, more: false });
  });

  it("cleans up old activity in bounded batches, oldest first, and never reuses an id", async () => {
    // Ids grow with time on a real server; seeded rows only keep that order on an empty table.
    await E.DB.prepare("DELETE FROM activity").run();
    const before = await E.DB.prepare("SELECT seq FROM sqlite_sequence WHERE name = 'activity'").first<number>("seq");
    const ana = await person("Ana Lima");
    const people = await seedPeople(ACTIVITY_CLEANUP_ROWS + 50, "Old");
    const now = Math.floor(Date.now() / 1000);
    const old = (now - (ACTIVITY_RETENTION_DAYS + 1) * 86400) * 1000;
    await seedActivity(ana.id, people.map((id) => ({ kind: "follow", actor: id, at: old })));
    const fresh = await person("Fresh");
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: fresh.token });
    expect(await cleanupActivity(E, now)).toBe(ACTIVITY_CLEANUP_ROWS);
    expect(await cleanupActivity(E, now)).toBe(50);
    expect(await cleanupActivity(E, now)).toBe(0);
    expect((await rows(ana.id)).map((r) => r.actor)).toEqual([fresh.id]);
    const id = await E.DB.prepare("SELECT activity_id FROM activity WHERE recipient = ?1").bind(ana.id).first<number>("activity_id");
    expect(id).toBeGreaterThan(before ?? 0);
  });
});

describe("push notifications", () => {
  async function apnsKey(): Promise<{ pem: string; publicKey: CryptoKey }> {
    const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const der = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
    const b64 = btoa(String.fromCharCode(...der)).replace(/(.{64})/g, "$1\n");
    return { pem: `-----BEGIN PRIVATE KEY-----\n${b64}\n-----END PRIVATE KEY-----\n`, publicKey: pair.publicKey };
  }

  it("is off unless switched on with every APNs secret, and then stores and queues nothing", async () => {
    expect(pushEnabled(E)).toBe(false);
    const all = { APNS_KEY_ID: "K", APNS_TEAM_ID: "T", APNS_PRIVATE_KEY: "pem", APNS_TOPIC: "app" };
    expect(pushEnabled({ PUSH_ENABLED: "1", APNS_KEY_ID: "K", APNS_TEAM_ID: "T", APNS_TOPIC: "app" })).toBe(false);
    // Every secret set but the switch off (or anything but "1"): still off.
    expect(pushEnabled(all)).toBe(false);
    expect(pushEnabled({ ...all, PUSH_ENABLED: "true" })).toBe(false);
    expect(pushEnabled({ ...all, PUSH_ENABLED: "1" })).toBe(true);
    expect(pushSender(all)).toBe(noPush);
    expect(pushSender(E)).toBe(noPush);
    const ana = await person("Ana Lima");
    const r = await call("PUT", "/v1/social/push", { token: ana.token, body: { token: "ab".repeat(32) } });
    expect(r.status).toBe(501);
    const sam = await person("Sam Rivera");
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token });
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM push_outbox").first("n")).toBe(0);
    expect(await drainPush(E)).toBe(0);
    expect((await j(call("GET", "/v1/info"))).features).toMatchObject({ socialActivity: true, socialPush: false });
  });

  it("signs a provider token Apple can check", async () => {
    const { pem, publicKey } = await apnsKey();
    const jwt = await providerToken("KEY1234567", "TEAM123456", pem, 1_800_000_000);
    const [h, c, s] = jwt.split(".");
    const dec = (x: string) => JSON.parse(atob(x.replace(/-/g, "+").replace(/_/g, "/")));
    expect(dec(h)).toEqual({ alg: "ES256", kid: "KEY1234567" });
    expect(dec(c)).toEqual({ iss: "TEAM123456", iat: 1_800_000_000 });
    const sig = Uint8Array.from(atob(s.replace(/-/g, "+").replace(/_/g, "/")), (ch) => ch.charCodeAt(0));
    expect(sig.length).toBe(64);
    const ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, publicKey, sig, new TextEncoder().encode(`${h}.${c}`));
    expect(ok).toBe(true);
    // Reused within the hour.
    expect(await providerToken("KEY1234567", "TEAM123456", pem, 1_800_000_600)).toBe(jwt);
  });

  it("sends through APNs, drops tokens Apple says are gone, and builds localisable messages", async () => {
    const { pem } = await apnsKey();
    const sent: Array<{ url: string; headers: Record<string, string>; body: any }> = [];
    const fakeFetch = (async (url: string, init: RequestInit) => {
      sent.push({ url, headers: init.headers as Record<string, string>, body: JSON.parse(init.body as string) });
      return url.endsWith("/dead") ? new Response(JSON.stringify({ reason: "Unregistered" }), { status: 410 }) : new Response(null, { status: 200 });
    }) as unknown as typeof fetch;
    const sender = pushSender({ PUSH_ENABLED: "1", APNS_KEY_ID: "KEY7654321", APNS_TEAM_ID: "TEAM654321", APNS_PRIVATE_KEY: pem, APNS_TOPIC: "app.contrail", APNS_SANDBOX: "1" }, fakeFetch);
    const msg = pushMessage("comment", "Sam", "P".repeat(22), "Lovely light");
    const result = await sender.send(["live", "dead"], msg);
    expect(result).toEqual({ deadTokens: ["dead"], retry: false });
    expect(sent[0].url).toBe("https://api.sandbox.push.apple.com/3/device/live");
    expect(sent[0].headers).toMatchObject({ "apns-topic": "app.contrail", "apns-push-type": "alert" });
    expect(sent[0].body).toEqual(apnsPayload(msg));
    expect(sent[0].body.aps.alert).toEqual({ "loc-key": "push.activity.comment", "loc-args": ["Sam", "Lovely light"], body: "Sam commented: Lovely light" });
  });

  it("queues activity in the same batch and drains it once", async () => {
    const { pem } = await apnsKey();
    const e = { ...E, PUSH_ENABLED: "1", APNS_KEY_ID: "KEY0000001", APNS_TEAM_ID: "TEAM000001", APNS_PRIVATE_KEY: pem, APNS_TOPIC: "app.contrail" } as Env;
    const ana = await person("Ana Lima", e);
    const sam = await person("Sam Rivera", e);
    expect((await call("PUT", "/v1/social/push", { token: ana.token, e, body: { token: "AB".repeat(32) } })).status).toBe(200);
    await call("PUT", "/v1/social/push", { token: ana.token, e, body: { token: "cd".repeat(32) } });
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token, e });
    // A repeat follow writes no second row and queues nothing more.
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token, e });
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM push_outbox").first("n")).toBe(1);
    const got: Array<{ tokens: string[]; m: PushMessage }> = [];
    const fake: PushSender = {
      enabled: true,
      async send(tokens, m) {
        got.push({ tokens, m });
        return { deadTokens: ["cd".repeat(32)], retry: false };
      },
    };
    expect(await drainPush(e, fake)).toBe(1);
    expect(got).toHaveLength(1);
    expect(got[0].tokens.sort()).toEqual(["ab".repeat(32), "cd".repeat(32)]);
    expect(got[0].m).toMatchObject({ locKey: "push.activity.follow", locArgs: ["Sam Rivera"] });
    expect(await drainPush(e, fake)).toBe(0);
    expect(await E.DB.prepare("SELECT token FROM push_tokens WHERE account_id = ?1").bind(ana.id).all().then((r) => r.results)).toEqual([{ token: "ab".repeat(32) }]);
  });

  it("puts a send that reached no device back, up to three tries", async () => {
    const { pem } = await apnsKey();
    const e = { ...E, PUSH_ENABLED: "1", APNS_KEY_ID: "KEY0000002", APNS_TEAM_ID: "TEAM000002", APNS_PRIVATE_KEY: pem, APNS_TOPIC: "app.contrail" } as Env;
    await E.DB.prepare("DELETE FROM push_outbox").run();
    const ana = await person("Ana Lima", e);
    const sam = await person("Sam Rivera", e);
    await call("PUT", "/v1/social/push", { token: ana.token, e, body: { token: "ef".repeat(32) } });
    await call("PUT", `/v1/social/follows/${ana.id}`, { token: sam.token, e });
    let tries = 0;
    const flaky: PushSender = { enabled: true, send: async () => (tries++, { deadTokens: [], retry: true }) };
    for (let i = 0; i < 5; i++) await drainPush(e, flaky);
    expect(tries).toBe(3);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM push_outbox").first("n")).toBe(0);
  });
});
