import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { cleanupSocial } from "../src/social";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const D1_ONLY: Env = { ...E, PHOTOS: undefined };

let counter = 0;
/** A fresh device token (64 hex) for each simulated person. */
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string | null; body?: unknown; raw?: Uint8Array; type?: string; headers?: Record<string, string>; e?: Env; ip?: string };
function call(method: string, path: string, opts: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.1.${counter % 250}.${Math.floor(Math.random() * 250)}`, ...opts.headers };
  if (opts.token !== null && opts.token !== undefined) headers.authorization = `Bearer ${opts.token}`;
  let body: BodyInit | undefined;
  if (opts.raw) {
    body = opts.raw;
    headers["content-type"] = opts.type ?? "image/jpeg";
  } else if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  const url = path.startsWith("http") ? path : BASE + path;
  return handleFetch(new Request(url, { method, headers, body }), opts.e ?? E);
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name = "Sky Watcher", e: Env = E): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name }, e });
  expect(r.status).toBe(200);
  return { token: t, id: (await r.json() as any).account.id };
}

function jpeg(size = 2000): Uint8Array {
  const b = crypto.getRandomValues(new Uint8Array(size));
  b.set([0xff, 0xd8, 0xff, 0xe0]);
  return b;
}

async function upload(t: string, bytes = jpeg(), e: Env = E): Promise<string> {
  const ticket = await j(call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: bytes.length, width: 1600, height: 1200 }, e }));
  const put = await call("PUT", ticket.uploadURL, { token: t, raw: bytes, e });
  expect(put.status).toBe(200);
  return ticket.photoId;
}

const FLIGHT = { number: "vl 12", airline: "Vela Airlines", from: "lhr", to: "DEL", date: "2026-12-20", aircraft: "Airbus A350-900", registration: "g-vlaa" };

async function post(t: string, body: Record<string, unknown>, e: Env = E): Promise<any> {
  const r = await call("POST", "/v1/social/posts", { token: t, body, e });
  expect(r.status).toBe(200);
  return ((await r.json()) as any).post;
}

describe("accounts", () => {
  it("reports the feed as on, with photos in R2 and background jobs", async () => {
    const info = await j(call("GET", "/v1/info"));
    expect(info.features).toMatchObject({ social: true, socialPhotos: "r2", socialJobs: true });
    const off = await j(call("GET", "/v1/info", { e: { ...E, FEED_SECRET: undefined } }));
    expect(off.features).toMatchObject({ social: false, socialPhotos: null, socialJobs: false });
    expect((await call("GET", "/v1/social/posts", { token: token(), e: { ...E, FEED_SECRET: undefined } })).status).toBe(501);
  });

  it("makes an account for a device key and renames it", async () => {
    const t = token();
    expect((await call("GET", "/v1/social/me", { token: t })).status).toBe(404);
    const made = await j(call("PUT", "/v1/social/me", { token: t, body: { displayName: "  Roshini  " } }));
    expect(made.account).toMatchObject({ displayName: "Roshini", signIn: ["device"] });
    expect(made.account.id).toMatch(/^[A-Za-z0-9_-]{22}$/);
    const renamed = await j(call("PUT", "/v1/social/me", { token: t, body: { displayName: "Roshini K" } }));
    expect(renamed.account.id).toBe(made.account.id);
    expect((await j(call("GET", "/v1/social/me", { token: t }))).account.displayName).toBe("Roshini K");
    // Only the token's hash is stored.
    const keys = await E.DB.prepare("SELECT key_id FROM account_keys").all<{ key_id: string }>();
    expect(keys.results.map((k) => k.key_id)).not.toContain(t);
  });

  it("files a feed key under the same id the app expects", async () => {
    // ContrailTests/FlightFeedTests.swift checks the same key and id.
    const t = "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f";
    const made = await j(call("PUT", "/v1/social/me", { token: t, body: { displayName: "Vector" } }));
    const row = await E.DB.prepare("SELECT account_id FROM account_keys WHERE key_id = ?1")
      .bind("630dcd2966c4336691125448bbb25b4ff412a49c732db2c8abc1b8581bd710dd")
      .first<{ account_id: string }>();
    expect(row?.account_id).toBe(made.account.id);
  });

  it("refuses names with swear words, slurs, links or nothing in them", async () => {
    for (const displayName of ["Fuuuck", "x", "", "visit spam.com", "a\nb", "n1gger", "a".repeat(31)]) {
      expect((await call("PUT", "/v1/social/me", { token: token(), body: { displayName } })).status).toBe(400);
    }
  });

  it("limits new accounts per IP", async () => {
    const ip = "10.9.9.9";
    const codes = [];
    for (let i = 0; i < 6; i++) codes.push((await call("PUT", "/v1/social/me", { token: token(), body: { displayName: `Plane ${i}` }, ip })).status);
    expect(codes.slice(0, 5)).toEqual([200, 200, 200, 200, 200]);
    expect(codes[5]).toBe(429);
  });

  it("lets anyone read but only accounts write", async () => {
    const t = token();
    expect((await call("GET", "/v1/social/posts", { token: t })).status).toBe(200);
    const r = await call("POST", "/v1/social/posts", { token: t, body: { caption: "hi" } });
    expect(r.status).toBe(403);
    expect(await r.json()).toEqual({ error: "no_account" });
    expect((await call("GET", "/v1/social/posts", { token: null })).status).toBe(401);
  });
});

describe("photos", () => {
  it("uploads through a signed URL and serves full photos by signed URL", async () => {
    const me = await person();
    const bytes = jpeg(5000);
    const photoId = await upload(me.token, bytes);
    const p = await post(me.token, { caption: "Wing view", photoId, flight: FLIGHT });
    expect(p.photo).toMatchObject({ width: 1600, height: 1200, thumbURL: null });
    const got = await call("GET", p.photo.url);
    expect(got.status).toBe(200);
    expect(got.headers.get("content-type")).toBe("image/jpeg");
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(bytes);
    // Tampered or expired signatures fail.
    expect((await call("GET", p.photo.url.replace(/sig=(.)/, (_: string, c: string) => `sig=${c === "0" ? "1" : "0"}`))).status).toBe(403);
    expect((await call("GET", p.photo.url.replace(/exp=\d+/, "exp=1"))).status).toBe(403);
    // No thumbnail yet.
    expect((await call("GET", p.photo.url.replace("/full?", "/thumb?"))).status).toBe(403);
  });

  it("stores photos in D1 when there is no R2 bucket", async () => {
    const me = await person("D1 Person", D1_ONLY);
    const bytes = jpeg(3000);
    const photoId = await upload(me.token, bytes, D1_ONLY);
    const row = await E.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(photoId).first<{ storage: string }>();
    expect(row?.storage).toBe("d1");
    const p = await post(me.token, { caption: "", photoId }, D1_ONLY);
    const got = await call("GET", p.photo.url, { e: D1_ONLY });
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(bytes);
  });

  it("refuses bad uploads", async () => {
    const me = await person();
    const other = await person("Other");
    expect((await call("POST", "/v1/social/uploads", { token: me.token, body: { type: "image/gif", bytes: 500, width: 100, height: 100 } })).status).toBe(400);
    expect((await call("POST", "/v1/social/uploads", { token: me.token, body: { type: "image/jpeg", bytes: 9_000_000, width: 100, height: 100 } })).status).toBe(400);
    const ticket = await j(call("POST", "/v1/social/uploads", { token: me.token, body: { type: "image/jpeg", bytes: 500, width: 100, height: 100 } }));
    // Someone else's token, the wrong type and bytes that aren't a JPEG are all refused.
    expect((await call("PUT", ticket.uploadURL, { token: other.token, raw: jpeg() })).status).toBe(403);
    expect((await call("PUT", ticket.uploadURL, { token: me.token, raw: jpeg(), type: "image/png" })).status).toBe(415);
    expect((await call("PUT", ticket.uploadURL, { token: me.token, raw: new Uint8Array(600) })).status).toBe(400);
    expect((await call("PUT", ticket.uploadURL, { token: me.token, raw: jpeg() })).status).toBe(200);
    expect((await call("PUT", ticket.uploadURL, { token: me.token, raw: jpeg() })).status).toBe(409);
    // Another person can't post my photo, and a photo can only be posted once.
    expect((await call("POST", "/v1/social/posts", { token: other.token, body: { photoId: ticket.photoId } })).status).toBe(400);
    await post(me.token, { photoId: ticket.photoId });
    expect((await call("POST", "/v1/social/posts", { token: me.token, body: { photoId: ticket.photoId } })).status).toBe(400);
  });

  it("drops uploads that were never posted", async () => {
    const me = await person();
    const ticket = await j(call("POST", "/v1/social/uploads", { token: me.token, body: { type: "image/jpeg", bytes: 500, width: 100, height: 100 } }));
    await cleanupSocial(E, Math.floor(Date.now() / 1000) + 2 * 3600);
    expect(await E.DB.prepare("SELECT 1 FROM photos WHERE photo_id = ?1").bind(ticket.photoId).first()).toBeNull();
  });
});

describe("posts", () => {
  it("tags a post with its flight and masks swear words", async () => {
    const me = await person("Mahak");
    const p = await post(me.token, { caption: "Holy shit, what a sunrise", flight: FLIGHT });
    expect(p).toMatchObject({
      caption: "Holy s***, what a sunrise",
      author: { id: me.id, displayName: "Mahak" },
      flight: { number: "VL 12", airline: "Vela Airlines", from: "LHR", to: "DEL", date: "2026-12-20", aircraft: "Airbus A350-900", registration: "G-VLAA" },
      photo: null,
      likes: 0,
      comments: 0,
      likedByMe: false,
      mine: true,
      status: "visible",
    });
  });

  it("refuses slurs, links, empty posts and made-up flights", async () => {
    const me = await person();
    const bad = [
      { caption: "you n1gg3r" },
      { caption: "cheap flights at https://spam.example" },
      { caption: "" },
      { caption: "ok", flight: { ...FLIGHT, from: "LHR", to: "LHR" } },
      { caption: "ok", flight: { ...FLIGHT, number: "<script>" } },
      { caption: "ok", flight: { ...FLIGHT, date: "yesterday" } },
      { caption: "x".repeat(501) },
    ];
    for (const body of bad) expect((await call("POST", "/v1/social/posts", { token: me.token, body })).status).toBe(400);
  });

  it("pages newest first and filters by route, author and following", async () => {
    const a = await person("Alpha");
    const b = await person("Bravo");
    const reader = await person("Reader");
    for (let i = 0; i < 3; i++) await post(a.token, { caption: `A${i}`, flight: { ...FLIGHT, from: "SFO", to: "NRT" } });
    await post(b.token, { caption: "B0", flight: { ...FLIGHT, from: "NRT", to: "SFO" } });
    await post(b.token, { caption: "B1", flight: { ...FLIGHT, from: "JFK", to: "LAX" } });

    const first = await j(call("GET", "/v1/social/posts?limit=2", { token: reader.token }));
    expect(first.posts.map((p: any) => p.caption)).toEqual(["B1", "B0"]);
    const second = await j(call("GET", `/v1/social/posts?limit=2&before=${first.next}`, { token: reader.token }));
    expect(second.posts.map((p: any) => p.caption)).toEqual(["A2", "A1"]);

    // Either direction of a route counts.
    const route = await j(call("GET", "/v1/social/posts?routes=SFO-NRT", { token: reader.token }));
    expect(route.posts.map((p: any) => p.caption)).toEqual(["B0", "A2", "A1", "A0"]);
    const byB = await j(call("GET", `/v1/social/posts?author=${b.id}`, { token: reader.token }));
    expect(byB.posts.map((p: any) => p.caption)).toEqual(["B1", "B0"]);

    expect((await j(call("GET", "/v1/social/posts?scope=following", { token: reader.token }))).posts).toEqual([]);
    await call("PUT", `/v1/social/follows/${a.id}`, { token: reader.token });
    const following = await j(call("GET", "/v1/social/posts?scope=following", { token: reader.token }));
    expect(following.posts.map((p: any) => p.caption)).toEqual(["A2", "A1", "A0"]);
    expect((await j(call("GET", "/v1/social/follows", { token: reader.token }))).accounts).toEqual([{ id: a.id, displayName: "Alpha" }]);
    expect((await call("GET", "/v1/social/posts?routes=nope", { token: reader.token })).status).toBe(400);
    expect((await call("GET", "/v1/social/posts?before=junk", { token: reader.token })).status).toBe(400);
  });

  it("counts likes once per person", async () => {
    const a = await person();
    const b = await person();
    const p = await post(a.token, { caption: "Likes" });
    expect(await j(call("PUT", `/v1/social/posts/${p.id}/like`, { token: b.token }))).toEqual({ liked: true, likes: 1 });
    expect(await j(call("PUT", `/v1/social/posts/${p.id}/like`, { token: b.token }))).toEqual({ liked: true, likes: 1 });
    await call("PUT", `/v1/social/posts/${p.id}/like`, { token: a.token });
    const seen = await j(call("GET", `/v1/social/posts/${p.id}`, { token: b.token }));
    expect(seen.post).toMatchObject({ likes: 2, likedByMe: true, mine: false });
    expect(await j(call("DELETE", `/v1/social/posts/${p.id}/like`, { token: b.token }))).toEqual({ liked: false, likes: 1 });
  });

  it("adds, lists and deletes comments", async () => {
    const a = await person("Author");
    const b = await person("Commenter");
    const c = await person("Third");
    const p = await post(a.token, { caption: "Comments" });
    const made = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: b.token, body: { text: "Great shot, crap seat" } }));
    expect(made.comment).toMatchObject({ text: "Great shot, c*** seat", author: { displayName: "Commenter" }, mine: true, canDelete: true });
    await call("POST", `/v1/social/posts/${p.id}/comments`, { token: c.token, body: { text: "Which seat?" } });
    const list = await j(call("GET", `/v1/social/posts/${p.id}/comments`, { token: c.token }));
    expect(list.comments.map((x: any) => x.text)).toEqual(["Great shot, c*** seat", "Which seat?"]);
    expect(list.comments[0]).toMatchObject({ mine: false, canDelete: false });
    expect((await j(call("GET", `/v1/social/posts/${p.id}`, { token: a.token }))).post.comments).toBe(2);
    // The third person can't delete the commenter's words; the post's author can.
    expect((await call("DELETE", `/v1/social/comments/${made.comment.id}`, { token: c.token })).status).toBe(403);
    expect(await j(call("DELETE", `/v1/social/comments/${made.comment.id}`, { token: a.token }))).toEqual({ deleted: true });
    expect((await j(call("GET", `/v1/social/posts/${p.id}`, { token: a.token }))).post.comments).toBe(1);
    expect((await call("POST", `/v1/social/posts/${p.id}/comments`, { token: b.token, body: { text: "" } })).status).toBe(400);
  });

  it("deletes only your own posts", async () => {
    const a = await person();
    const b = await person();
    const photoId = await upload(a.token);
    const p = await post(a.token, { caption: "Mine", photoId });
    expect((await call("DELETE", `/v1/social/posts/${p.id}`, { token: b.token })).status).toBe(403);
    expect(await j(call("DELETE", `/v1/social/posts/${p.id}`, { token: a.token }))).toEqual({ deleted: true });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: a.token })).status).toBe(404);
    expect(await E.DB.prepare("SELECT 1 FROM photos WHERE photo_id = ?1").bind(photoId).first()).toBeNull();
  });

  it("limits posts per hour", async () => {
    const a = await person();
    const codes = [];
    for (let i = 0; i < 11; i++) codes.push((await call("POST", "/v1/social/posts", { token: a.token, body: { caption: `n${i}` } })).status);
    expect(codes.filter((c) => c === 200)).toHaveLength(10);
    expect(codes[10]).toBe(429);
  });
});

describe("blocks, reports and the moderation queue", () => {
  it("hides blocked people both ways and ends following", async () => {
    const a = await person("Blocker");
    const b = await person("Blocked");
    await call("PUT", `/v1/social/follows/${b.id}`, { token: a.token });
    const pb = await post(b.token, { caption: "from b" });
    const pa = await post(a.token, { caption: "from a" });
    expect(await j(call("PUT", `/v1/social/blocks/${b.id}`, { token: a.token }))).toEqual({ blocked: true });
    const seenByA = await j(call("GET", "/v1/social/posts?limit=50", { token: a.token }));
    expect(seenByA.posts.map((p: any) => p.id)).not.toContain(pb.id);
    const seenByB = await j(call("GET", "/v1/social/posts?limit=50", { token: b.token }));
    expect(seenByB.posts.map((p: any) => p.id)).not.toContain(pa.id);
    expect((await call("GET", `/v1/social/posts/${pa.id}`, { token: b.token })).status).toBe(404);
    expect((await j(call("GET", "/v1/social/follows", { token: a.token }))).accounts).toEqual([]);
    expect((await call("PUT", `/v1/social/follows/${b.id}`, { token: a.token })).status).toBe(403);
    expect((await j(call("GET", "/v1/social/blocks", { token: a.token }))).accounts).toEqual([{ id: b.id, displayName: "Blocked" }]);
    await call("DELETE", `/v1/social/blocks/${b.id}`, { token: a.token });
    expect((await call("GET", `/v1/social/posts/${pb.id}`, { token: a.token })).status).toBe(200);
  });

  it("holds a post after three reports until a moderator approves it", async () => {
    const author = await person("Poster");
    const p = await post(author.token, { caption: "Reported" });
    const reporters = [await person(), await person(), await person()];
    expect((await call("POST", "/v1/social/reports", { token: author.token, body: { kind: "post", id: p.id, reason: "spam" } })).status).toBe(400);
    const r1 = await j(call("POST", "/v1/social/reports", { token: reporters[0].token, body: { kind: "post", id: p.id, reason: "spam" } }));
    expect(r1).toEqual({ reported: true, hidden: false });
    // The same person reporting twice counts once.
    await call("POST", "/v1/social/reports", { token: reporters[0].token, body: { kind: "post", id: p.id, reason: "spam" } });
    await call("POST", "/v1/social/reports", { token: reporters[1].token, body: { kind: "post", id: p.id, reason: "offensive", note: "rude" } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: reporters[2].token })).status).toBe(200);
    const r3 = await j(call("POST", "/v1/social/reports", { token: reporters[2].token, body: { kind: "post", id: p.id, reason: "unsafe" } }));
    expect(r3).toEqual({ reported: true, hidden: true });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: reporters[2].token })).status).toBe(404);
    // The author still sees it, marked as held.
    expect((await j(call("GET", `/v1/social/posts/${p.id}`, { token: author.token }))).post.status).toBe("held");

    const mod = { token: null, headers: { authorization: `Bearer ${(E as any).MOD_TOKEN}` } };
    expect((await call("GET", "/v1/mod/queue", { token: token() })).status).toBe(401);
    const q = await j(call("GET", "/v1/mod/queue", mod));
    const item = q.posts.find((x: any) => x.id === p.id);
    expect(item).toMatchObject({ caption: "Reported", heldBecause: "reports", author: { displayName: "Poster" } });
    expect(item.reports.map((r: any) => r.reason)).toEqual(["spam", "offensive", "unsafe"]);
    await call("POST", "/v1/mod/review", { ...mod, body: { kind: "post", id: p.id, action: "approve" } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: reporters[2].token })).status).toBe(200);
  });

  it("removes a post and its photo when a moderator says so", async () => {
    const author = await person();
    const photoId = await upload(author.token);
    const p = await post(author.token, { caption: "Bad", photoId });
    const mod = { token: null, headers: { authorization: `Bearer ${(E as any).MOD_TOKEN}` } };
    expect(await j(call("POST", "/v1/mod/review", { ...mod, body: { kind: "post", id: p.id, action: "remove" } }))).toEqual({ reviewed: true, action: "remove" });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: author.token })).status).toBe(404);
    expect((await call("GET", p.photo.url)).status).toBe(404);
  });

  it("holds a comment after three reports", async () => {
    const author = await person();
    const p = await post(author.token, { caption: "Thread" });
    const troll = await person("Troll");
    const c = await j(call("POST", `/v1/social/posts/${p.id}/comments`, { token: troll.token, body: { text: "meh" } }));
    for (let i = 0; i < 3; i++) {
      const r = await person();
      await call("POST", "/v1/social/reports", { token: r.token, body: { kind: "comment", id: c.comment.id, reason: "offensive" } });
    }
    const list = await j(call("GET", `/v1/social/posts/${p.id}/comments`, { token: author.token }));
    expect(list.comments).toEqual([]);
    expect((await j(call("GET", `/v1/social/posts/${p.id}`, { token: author.token }))).post.comments).toBe(0);
  });

  it("suspends an account and hides everything it posted", async () => {
    const a = await person();
    const p = await post(a.token, { caption: "Suspended soon" });
    const mod = { token: null, headers: { authorization: `Bearer ${(E as any).MOD_TOKEN}` } };
    await call("POST", "/v1/mod/suspend", { ...mod, body: { accountId: a.id, suspended: true } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: token() })).status).toBe(404);
    expect((await call("POST", "/v1/social/posts", { token: a.token, body: { caption: "again" } })).status).toBe(403);
    await call("POST", "/v1/mod/suspend", { ...mod, body: { accountId: a.id, suspended: false } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: token() })).status).toBe(200);
  });

  it("deletes an account with everything it made", async () => {
    const a = await person("Leaving");
    const b = await person();
    const photoId = await upload(a.token);
    const mine = await post(a.token, { caption: "bye", photoId });
    const theirs = await post(b.token, { caption: "stay" });
    await call("PUT", `/v1/social/posts/${theirs.id}/like`, { token: a.token });
    await call("POST", `/v1/social/posts/${theirs.id}/comments`, { token: a.token, body: { text: "nice" } });
    expect(await j(call("DELETE", "/v1/social/me", { token: a.token }))).toEqual({ deleted: true });
    expect((await call("GET", "/v1/social/me", { token: a.token })).status).toBe(404);
    expect((await call("GET", `/v1/social/posts/${mine.id}`, { token: b.token })).status).toBe(404);
    expect((await j(call("GET", `/v1/social/posts/${theirs.id}`, { token: b.token }))).post).toMatchObject({ likes: 0, comments: 0 });
    expect(await E.DB.prepare("SELECT 1 FROM photos WHERE photo_id = ?1").bind(photoId).first()).toBeNull();
  });
});

describe("background jobs for the helper", () => {
  const helper = { token: null, headers: { authorization: `Bearer ${(E as any).JOBS_TOKEN}` } };

  it("needs the helper's token", async () => {
    expect((await call("POST", "/v1/jobs/claim", { token: token(), body: {} })).status).toBe(401);
    expect((await call("POST", "/v1/jobs/claim", { token: null, headers: { authorization: "Bearer wrong-but-long-enough-0123456789abcdef" }, body: {} })).status).toBe(401);
    expect((await call("POST", "/v1/jobs/claim", { ...helper, body: {}, e: { ...E, JOBS_TOKEN: undefined } })).status).toBe(404);
  });

  it("makes a thumbnail and the feed starts using it", async () => {
    const me = await person();
    const photoId = await upload(me.token);
    const p = await post(me.token, { caption: "Thumb", photoId });
    await E.DB.prepare("UPDATE jobs SET status = 'done' WHERE target <> ?1").bind(photoId).run();
    const claim = await j(call("POST", "/v1/jobs/claim", { ...helper, body: { kinds: ["thumbnail"], max: 10 } }));
    const job = claim.jobs.find((x: any) => x.input.photoId === photoId);
    expect(job).toMatchObject({ kind: "thumbnail", attempt: 1, input: { contentType: "image/jpeg", width: 1600, height: 1200 } });
    // Claimed jobs aren't handed out twice while leased.
    const again = await j(call("POST", "/v1/jobs/claim", { ...helper, body: { kinds: ["thumbnail"], max: 10 } }));
    expect(again.jobs.map((x: any) => x.id)).not.toContain(job.id);

    const original = await call("GET", `/v1/jobs/${job.id}/photo`, helper);
    expect(original.status).toBe(200);
    const thumb = jpeg(800);
    expect((await call("PUT", `/v1/jobs/${job.id}/thumb`, { ...helper, raw: thumb })).status).toBe(200);
    const seen = (await j(call("GET", `/v1/social/posts/${p.id}`, { token: me.token }))).post;
    expect(seen.photo.thumbURL).toContain("/thumb?");
    expect(new Uint8Array(await (await call("GET", seen.photo.thumbURL)).arrayBuffer())).toEqual(thumb);
    // A finished job can't be written to again.
    expect((await call("PUT", `/v1/jobs/${job.id}/thumb`, { ...helper, raw: thumb })).status).toBe(404);
  });

  it("holds a post the helper's check flags, and requeues failed jobs", async () => {
    const me = await person();
    const p = await post(me.token, { caption: "Check me" });
    await E.DB.prepare("UPDATE jobs SET status = 'done' WHERE target <> ?1").bind(p.id).run();
    const claim = await j(call("POST", "/v1/jobs/claim", { ...helper, body: { kinds: ["moderate"], max: 10 } }));
    const job = claim.jobs.find((x: any) => x.input.postId === p.id);
    expect(job.input).toMatchObject({ caption: "Check me", hasPhoto: false });
    expect(await j(call("POST", `/v1/jobs/${job.id}/fail`, { ...helper, body: { error: "timeout" } }))).toEqual({ requeued: true });
    const retry = (await j(call("POST", "/v1/jobs/claim", { ...helper, body: { kinds: ["moderate"], max: 10 } }))).jobs.find((x: any) => x.id === job.id);
    expect(retry.attempt).toBe(2);
    expect((await call("POST", `/v1/jobs/${job.id}/result`, { ...helper, body: { verdict: "maybe" } })).status).toBe(400);
    await call("POST", `/v1/jobs/${job.id}/result`, { ...helper, body: { verdict: "flag", labels: ["spam"] } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: token() })).status).toBe(404);
    const stats = await j(call("GET", "/v1/jobs/stats", helper));
    expect(stats.jobs.some((s: any) => s.kind === "moderate" && s.status === "done")).toBe(true);
  });

  it("queues nothing when no helper is set up", async () => {
    const noHelper: Env = { ...E, JOBS_TOKEN: undefined };
    const me = await person("No Helper", noHelper);
    const p = await post(me.token, { caption: "plain" }, noHelper);
    expect(await E.DB.prepare("SELECT 1 FROM jobs WHERE target = ?1").bind(p.id).first()).toBeNull();
  });
});
