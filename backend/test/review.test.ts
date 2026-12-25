// Fixes from the server review (feature/quality-pass): the cron's clean-up and CPU plan, thumbnails and avatars in
// moderation, account reports, what a private profile hides, and idempotency claims.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import { POLL_BYTES_BEFORE_TRENDING, cronSlot, runScheduled } from "../src/cron";
import type { Env } from "../src/env";
import { HttpError } from "../src/http";
import { IDEMPOTENCY_STALE, once } from "../src/idempotency";
import { checkJobTarget, checkTarget } from "../src/jobs";
import { cleanup, cleanupIdempotency } from "../src/poller";
import { TRENDING_MIN_AGE_SECONDS, TRENDING_STALE_SECONDS, trendingDue } from "../src/ranking";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;

let counter = 0x7000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string | null; body?: unknown; raw?: Uint8Array; headers?: Record<string, string>; e?: Env };
function call(method: string, path: string, opts: Opts = {}): Promise<Response> {
  const headers: Record<string, string> = { "cf-connecting-ip": `10.7.${counter % 250}.${Math.floor(Math.random() * 250)}`, ...opts.headers };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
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

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name = "Reviewed"): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name } });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

/** A JPEG-shaped byte string with a frame header of the given size (as in test/media.test.ts). */
function fakeJpeg(width: number, height: number, size = 3000): Uint8Array {
  const head = [
    0xff, 0xd8,
    0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    0xff, 0xc0, 0x00, 0x11, 0x08, height >> 8, height & 0xff, width >> 8, width & 0xff, 0x03, 0x01, 0x22, 0x00, 0x02, 0x11, 0x01, 0x03, 0x11, 0x01,
    0xff, 0xda, 0x00, 0x0c, 0x03, 0x01, 0x00, 0x02, 0x11, 0x03, 0x11, 0x00, 0x3f, 0x00,
  ];
  const b = crypto.getRandomValues(new Uint8Array(size));
  b.set(head);
  b.set([0xff, 0xd9], b.length - 2);
  return b;
}

/** An uploaded photo (not yet attached), with its ticket. */
async function uploaded(t: string): Promise<any> {
  const full = fakeJpeg(2048, 1536, 8000);
  const tk = await j(call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: full.length, width: 2048, height: 1536 } }));
  expect((await call("PUT", tk.uploadURL, { token: t, raw: full })).status).toBe(200);
  return tk;
}

const helper = { headers: { authorization: `Bearer ${(E as any).JOBS_TOKEN}` } };
const mod = { headers: { authorization: `Bearer ${(E as any).MOD_TOKEN}` } };

/** Every queued moderation job for these targets, claimed for the helper. */
async function claimChecks(targets: string[]): Promise<any[]> {
  await E.DB.prepare("UPDATE jobs SET status = 'done' WHERE status = 'queued' AND target NOT IN (SELECT value FROM json_each(?1))").bind(JSON.stringify(targets)).run();
  return (await j(call("POST", "/v1/jobs/claim", { ...helper, body: { kinds: ["moderate"], max: 10 } }))).jobs;
}

/** Moderation job targets about this post or account, sorted by their prefix's name ("" first). */
const targetsOf = async (id: string) =>
  (await E.DB.prepare("SELECT target FROM jobs WHERE kind = 'moderate' AND (target = ?1 OR target LIKE '%:' || ?1)").bind(id).all<{ target: string }>()).results
    .map((r) => r.target)
    .sort((a, b) => a.length - b.length || (a < b ? -1 : 1));

describe("cron clean-up (review item 1)", () => {
  it("keeps cleaning when the idempotency table is missing", async () => {
    const now = Math.floor(Date.now() / 1000);
    await E.DB.batch([
      E.DB.prepare("INSERT INTO rate (bucket, win, count) VALUES ('old-bucket', ?1, 1)").bind(now - 3 * 86400),
      E.DB.prepare("INSERT INTO inbox_items (item_id, id, received_at, box) VALUES ('old-item', 'x', ?1, 'b')").bind((now - 40 * 86400) * 1000),
      E.DB.prepare("DROP TABLE idempotency"),
    ]);
    try {
      await expect(cleanup(E, now, true)).resolves.toBeUndefined();
      expect(await E.DB.prepare("SELECT 1 FROM rate WHERE bucket = 'old-bucket'").first()).toBeNull();
      expect(await E.DB.prepare("SELECT 1 FROM inbox_items WHERE item_id = 'old-item'").first()).toBeNull();
      expect(await cleanupIdempotency(E, now)).toBe(false);
    } finally {
      await E.DB.prepare(
        `CREATE TABLE IF NOT EXISTS idempotency (account_id TEXT NOT NULL, idem_key TEXT NOT NULL, route TEXT NOT NULL,
          state TEXT NOT NULL DEFAULT 'pending', result TEXT, created_at INTEGER NOT NULL, PRIMARY KEY (account_id, idem_key)) WITHOUT ROWID`,
      ).run();
    }
    expect(await cleanupIdempotency(E, now)).toBe(true);
  });
});

describe("cron CPU plan (review item 2)", () => {
  it("names the ten-minute slot of the hour", () => {
    expect(cronSlot(0)).toBe(0);
    expect(cronSlot(599)).toBe(0);
    expect(cronSlot(600)).toBe(1);
    expect(cronSlot(3599)).toBe(5);
    expect(cronSlot(7200 + 2400)).toBe(4);
  });

  it("recounts trending in its own slots, and makes up a skipped one later", () => {
    const now = 10_000 * 3600 + 600; // slot 1
    const ms = (ago: number) => (now - ago) * 1000;
    expect(trendingDue(now, 1, null, true)).toBe(true);
    expect(trendingDue(now, 1, ms(30 * 60), false)).toBe(true);
    expect(trendingDue(now, 1, ms(TRENDING_MIN_AGE_SECONDS - 60), false)).toBe(false);
    expect(trendingDue(now, 1, ms(30 * 60), true)).toBe(false);
    // Not a trending slot: only once the count is stale, and never in the hourly clean-up's slot.
    expect(trendingDue(now, 2, ms(30 * 60), false)).toBe(false);
    expect(trendingDue(now, 2, ms(TRENDING_STALE_SECONDS), false)).toBe(true);
    expect(trendingDue(now, 0, ms(TRENDING_STALE_SECONDS * 2), false)).toBe(false);
  });

  it("does the recount or the feed clean-ups in a run, never both", async () => {
    const e: Env = { ...E, AERODATABOX_KEY: undefined, KEY_WRAP_SECRET: undefined };
    const hour = Math.floor(Date.now() / 1000 / 3600) * 3600;
    const setCount = (at: number) =>
      E.DB.batch([
        E.DB.prepare("DELETE FROM trending"),
        E.DB.prepare("INSERT INTO trending (kind, rank, key, posts, authors, likes, computed_at) VALUES ('airport', 1, 'LHR', 1, 1, 0, ?1)").bind(at * 1000),
      ]);
    // Something to count, so a recount leaves rows behind (an empty count reads as "never counted").
    const poster = await person("Trend Poster");
    await call("POST", "/v1/social/posts", { token: poster.token, body: { caption: "Counted", flight: { number: "VL 9", from: "LHR", to: "DEL", date: "2026-12-20" } } });
    await setCount(hour - 30 * 60);
    const atTen = await runScheduled(e, hour + 600);
    expect(atTen).toMatchObject({ slot: 1, hourly: false, trending: true, cleanups: false });
    const atTwenty = await runScheduled(e, hour + 1200);
    expect(atTwenty).toMatchObject({ slot: 2, trending: false, cleanups: true });
    const atNoon = await runScheduled(e, hour);
    expect(atNoon).toMatchObject({ slot: 0, hourly: true, cleanups: true });
    // A trending slot whose count is fresh does neither heavy step.
    await setCount(hour + 3600 + 600 - 60);
    expect(await runScheduled(e, hour + 3600 + 600)).toMatchObject({ slot: 1, trending: false, cleanups: false });
    expect(POLL_BYTES_BEFORE_TRENDING).toBeGreaterThan(50_000);
  });

  it("still runs the clean-ups on a quiet server where nothing is trending", async () => {
    const e: Env = { ...E, AERODATABOX_KEY: undefined, KEY_WRAP_SECRET: undefined };
    const hour = Math.floor(Date.now() / 1000 / 3600) * 3600 + 7 * 86_400;
    // A week ahead, so no post falls inside the last day.
    await E.DB.prepare("DELETE FROM trending").run();
    // The first count finds nothing, but leaves its time behind.
    expect(await runScheduled(e, hour + 600)).toMatchObject({ slot: 1, trending: true });
    const reader = await person("Quiet Reader");
    const body = await j(call("GET", "/v1/social/trending", { token: reader.token }));
    expect(body.airports).toEqual([]);
    expect(body.aircraft).toEqual([]);
    expect(await runScheduled(e, hour + 1200)).toMatchObject({ slot: 2, trending: false, cleanups: true });
    expect(await runScheduled(e, hour + 3600)).toMatchObject({ slot: 0, hourly: true, trending: false, cleanups: true });
  });
});

describe("thumbnails in moderation (review item 3)", () => {
  it("takes the app's thumbnail only before the photo is posted, and checks it with the post", async () => {
    const me = await person();
    const tk = await uploaded(me.token);
    const thumb = fakeJpeg(480, 360);
    expect((await call("PUT", tk.thumbUploadURL, { token: me.token, raw: thumb })).status).toBe(200);
    const p = (await j(call("POST", "/v1/social/posts", { token: me.token, body: { caption: "With thumb", photoId: tk.photoId } }))).post;
    expect(await targetsOf(p.id)).toEqual([p.id, `thumb:${p.id}`]);

    const jobs = await claimChecks([p.id, `thumb:${p.id}`]);
    const thumbJob = jobs.find((x) => x.input.postId === p.id && x.input.check === "thumbnail");
    const fullJob = jobs.find((x) => x.input.postId === p.id && x.input.check === undefined);
    expect(thumbJob.input).toEqual({ postId: p.id, check: "thumbnail", caption: null, hasPhoto: true, flight: null });
    expect(fullJob.input).toMatchObject({ caption: "With thumb", hasPhoto: true });
    // The helper gets the thumbnail itself for that job, and the full photo for the other.
    const got = await call("GET", `/v1/jobs/${thumbJob.id}/photo`, helper);
    expect(got.headers.get("content-type")).toBe("image/jpeg");
    expect(new Uint8Array(await got.arrayBuffer())).toEqual(thumb);
    expect((await (await call("GET", `/v1/jobs/${fullJob.id}/photo`, helper)).arrayBuffer()).byteLength).toBe(8000);
    // A flag on the thumbnail holds the post.
    await call("POST", `/v1/jobs/${fullJob.id}/result`, { ...helper, body: { verdict: "ok" } });
    await call("POST", `/v1/jobs/${thumbJob.id}/result`, { ...helper, body: { verdict: "flag", labels: ["unreadable_image"] } });
    expect((await call("GET", `/v1/social/posts/${p.id}`, { token: token() })).status).toBe(404);
    // Deleting the post drops both checks.
    await call("DELETE", `/v1/social/posts/${p.id}`, { token: me.token });
    expect(await targetsOf(p.id)).toEqual([]);
  });

  it("refuses a thumbnail once the photo is on a post or an avatar", async () => {
    const me = await person();
    const forPost = await uploaded(me.token);
    const p = (await j(call("POST", "/v1/social/posts", { token: me.token, body: { photoId: forPost.photoId } }))).post;
    const late = await call("PUT", forPost.thumbUploadURL, { token: me.token, raw: fakeJpeg(480, 360) });
    expect(late.status).toBe(409);
    expect((await late.json()) as any).toMatchObject({ error: "photo_attached" });
    expect((await j(call("GET", `/v1/social/posts/${p.id}`, { token: me.token }))).post.photo.thumbURL).toBeNull();
    // Without a thumbnail, only the post's own check is queued.
    expect(await targetsOf(p.id)).toEqual([p.id]);

    const forAvatar = await uploaded(me.token);
    expect((await call("PUT", "/v1/social/me/profile", { token: me.token, body: { avatarPhotoId: forAvatar.photoId } })).status).toBe(200);
    expect((await call("PUT", forAvatar.thumbUploadURL, { token: me.token, raw: fakeJpeg(480, 360) })).status).toBe(409);
  });
});

describe("account reports and avatar checks (review item 4)", () => {
  async function withAvatar(name: string, bio = "Spotter"): Promise<{ token: string; id: string; avatar: any }> {
    const a = await person(name);
    const tk = await uploaded(a.token);
    expect((await call("PUT", tk.thumbUploadURL, { token: a.token, raw: fakeJpeg(480, 360) })).status).toBe(200);
    const r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: tk.photoId, bio } }));
    return { ...a, avatar: r.profile.avatar };
  }

  it("names what each check looks at", () => {
    for (const t of [
      { kind: "post", id: "p".repeat(22), variant: "full" },
      { kind: "post", id: "p".repeat(22), variant: "thumb" },
      { kind: "profile", id: "a".repeat(22), variant: "full" },
      { kind: "profile", id: "a".repeat(22), variant: "thumb" },
    ] as const) {
      expect(checkTarget(checkJobTarget(t))).toEqual(t);
    }
    expect(checkJobTarget({ kind: "post", id: "x", variant: "full" })).toBe("x");
  });

  it("holds an avatar after three reports, and a moderator approves or clears it", async () => {
    const target = await withAvatar("Avatar Owner", "Bad bio");
    expect((await call("GET", target.avatar.url)).status).toBe(200);
    const body = { kind: "account", id: target.id, reason: "offensive" };
    expect((await call("POST", "/v1/social/reports", { token: target.token, body })).status).toBe(400);
    expect((await call("POST", "/v1/social/reports", { token: (await person()).token, body: { ...body, id: "z".repeat(22) } })).status).toBe(404);
    const reporters = [await person(), await person(), await person()];
    expect(await j(call("POST", "/v1/social/reports", { token: reporters[0].token, body: { ...body, note: "rude picture" } }))).toEqual({ reported: true, hidden: false });

    // One report puts the account in the queue, with the avatar still showing.
    let q = await j(call("GET", "/v1/mod/queue", mod));
    expect(q.accounts.find((x: any) => x.id === target.id)).toMatchObject({ displayName: "Avatar Owner", bio: "Bad bio", hasAvatar: true, avatarHeld: false });
    await call("POST", "/v1/social/reports", { token: reporters[1].token, body });
    expect(await j(call("POST", "/v1/social/reports", { token: reporters[2].token, body }))).toEqual({ reported: true, hidden: true });
    expect((await call("GET", target.avatar.url)).status).toBe(404);
    expect((await call("GET", target.avatar.thumbURL)).status).toBe(404);

    q = await j(call("GET", "/v1/mod/queue", mod));
    const item = q.accounts.find((x: any) => x.id === target.id);
    expect(item).toMatchObject({ avatarHeld: true, suspended: false });
    expect(item.reports.map((r: any) => r.note)).toEqual(["rude picture", null, null]);

    expect((await call("POST", "/v1/mod/review", { ...mod, body: { kind: "account", id: target.id, action: "remove" } })).status).toBe(400);
    expect(await j(call("POST", "/v1/mod/review", { ...mod, body: { kind: "account", id: target.id, action: "approve" } }))).toEqual({
      reviewed: true,
      action: "approve",
      cleared: [],
    });
    expect((await call("GET", target.avatar.url)).status).toBe(200);
    expect((await j(call("GET", "/v1/mod/queue", mod))).accounts.find((x: any) => x.id === target.id)).toBeUndefined();

    // Reported again, then cleared: the avatar and its bytes go and the bio is emptied.
    await call("POST", "/v1/social/reports", { token: (await person()).token, body });
    expect((await j(call("POST", "/v1/mod/review", { ...mod, body: { kind: "account", id: target.id, action: "clear" } }))).cleared).toEqual(["avatar", "bio"]);
    const profile = (await j(call("GET", `/v1/social/profiles/${target.id}`, { token: reporters[0].token }))).profile;
    expect(profile).toMatchObject({ avatar: null, bio: "" });
    expect((await call("GET", target.avatar.url)).status).toBe(404);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM reports WHERE kind = 'account' AND target = ?1 AND resolved = 0").bind(target.id).first("n")).toBe(0);
  });

  it("checks a new avatar, its thumbnail and the bio, and a flag holds the avatar for a moderator", async () => {
    const a = await withAvatar("Checked Avatar", "Call 0123456789");
    const targets = [`profile:${a.id}`, `profile-thumb:${a.id}`];
    expect(await targetsOf(a.id)).toEqual(targets);
    const jobs = (await claimChecks(targets)).filter((x) => x.input.accountId === a.id);
    const full = jobs.find((x) => x.input.check === "profile");
    const thumb = jobs.find((x) => x.input.check === "avatar_thumbnail");
    expect(full.input).toEqual({ accountId: a.id, check: "profile", caption: "Call 0123456789", hasPhoto: true, flight: null });
    expect(thumb.input).toMatchObject({ caption: null, hasPhoto: true });
    expect((await (await call("GET", `/v1/jobs/${full.id}/photo`, helper)).arrayBuffer()).byteLength).toBe(8000);
    expect((await (await call("GET", `/v1/jobs/${thumb.id}/photo`, helper)).arrayBuffer()).byteLength).toBe(3000);

    await call("POST", `/v1/jobs/${thumb.id}/result`, { ...helper, body: { verdict: "ok" } });
    expect((await call("GET", a.avatar.url)).status).toBe(200);
    await call("POST", `/v1/jobs/${full.id}/result`, { ...helper, body: { verdict: "flag", labels: ["contact"] } });
    expect((await call("GET", a.avatar.url)).status).toBe(404);
    const item = (await j(call("GET", "/v1/mod/queue", mod))).accounts.find((x: any) => x.id === a.id);
    expect(item).toMatchObject({ avatarHeld: true });
    expect(item.reports).toEqual([{ reason: "other", note: "check: contact", createdAt: expect.any(Number) }]);

    // A bio edit alone queues a check of the profile again (the avatar has no new thumbnail).
    await E.DB.prepare("DELETE FROM jobs WHERE target LIKE '%' || ?1").bind(a.id).run();
    await call("PUT", "/v1/social/me/profile", { token: a.token, body: { bio: "Window seat" } });
    expect(await targetsOf(a.id)).toEqual([`profile:${a.id}`]);
    await call("PUT", "/v1/social/me/profile", { token: a.token, body: { homeAirport: "LHR" } });
    expect(await targetsOf(a.id)).toEqual([`profile:${a.id}`]);
  });

  it("deletes the account's reports, checks and stored replies with it (review item 6)", async () => {
    const a = await withAvatar("Leaving Soon");
    await call("POST", "/v1/social/reports", { token: (await person()).token, body: { kind: "account", id: a.id, reason: "spam" } });
    const keyed = await call("POST", "/v1/social/posts", { token: a.token, body: { caption: "keyed" }, headers: { "idempotency-key": crypto.randomUUID() } });
    expect(keyed.status).toBe(200);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM idempotency WHERE account_id = ?1").bind(a.id).first("n")).toBe(1);
    expect((await call("DELETE", "/v1/social/me", { token: a.token })).status).toBe(200);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM idempotency WHERE account_id = ?1").bind(a.id).first("n")).toBe(0);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM reports WHERE kind = 'account' AND target = ?1").bind(a.id).first("n")).toBe(0);
    expect(await targetsOf(a.id)).toEqual([]);
  });
});

describe("the moderator's pictures", () => {
  const picture = (q: string, opts: Opts = mod) => call("GET", `/v1/mod/photo?${q}`, opts);
  const bytes = async (r: Response) => [...new Uint8Array(await r.arrayBuffer())];

  it("shows a held post's photo and its small copy to the moderator only, and never lets them be cached", async () => {
    const author = await person("Held Poster");
    const full = fakeJpeg(2048, 1536, 8000), small = fakeJpeg(480, 360);
    const tk = await j(call("POST", "/v1/social/uploads", { token: author.token, body: { type: "image/jpeg", bytes: full.length, width: 2048, height: 1536 } }));
    await call("PUT", tk.uploadURL, { token: author.token, raw: full });
    await call("PUT", tk.thumbUploadURL, { token: author.token, raw: small });
    const post = (await j(call("POST", "/v1/social/posts", { token: author.token, body: { caption: "Look", photoId: tk.photoId } }))).post;

    // Nothing to judge yet: the moderator's key is not a way to browse photos.
    expect((await picture(`post=${post.id}`)).status).toBe(404);
    for (let i = 0; i < 3; i++) await call("POST", "/v1/social/reports", { token: (await person()).token, body: { kind: "post", id: post.id, reason: "unsafe" } });

    const r = await picture(`post=${post.id}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe("image/jpeg");
    expect(r.headers.get("cache-control")).toBe("private, no-store");
    expect(r.headers.get("x-content-type-options")).toBe("nosniff");
    expect(await bytes(r)).toEqual([...full]);
    expect(await bytes(await picture(`post=${post.id}&size=thumb`))).toEqual([...small]);

    for (const opts of [{}, { token: author.token }, helper]) expect((await picture(`post=${post.id}`, opts)).status).toBe(401);
    expect((await picture(`post=${post.id}`, { ...mod, e: { ...E, MOD_TOKEN: undefined } })).status).toBe(404);
    for (const q of ["", "post=x", `post=${post.id}&avatar=${author.id}`, "avatar=../x"]) expect((await picture(q)).status, q).toBe(400);

    const item = (await j(call("GET", "/v1/mod/queue?limit=100", mod))).posts.find((x: any) => x.id === post.id);
    expect(item).toMatchObject({ hasPhoto: true, author: { id: author.id, displayName: "Held Poster", suspended: false } });
    await call("POST", "/v1/mod/review", { ...mod, body: { kind: "post", id: post.id, action: "remove" } });
    expect((await picture(`post=${post.id}`)).status).toBe(404);
  });

  it("shows a reported account's avatar, held or not, until its reports are settled", async () => {
    const a = await person("Reported Face"), tk = await uploaded(a.token);
    await call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: tk.photoId, bio: "Hi" } });
    expect((await picture(`avatar=${a.id}`)).status).toBe(404);
    const report = async () => call("POST", "/v1/social/reports", { token: (await person()).token, body: { kind: "account", id: a.id, reason: "offensive" } });
    await report();
    expect((await picture(`avatar=${a.id}`)).status).toBe(200);
    expect((await picture(`avatar=${a.id}&size=thumb`)).status).toBe(404);
    await report(); await report();
    expect((await picture(`avatar=${a.id}`)).status).toBe(200);
    await call("POST", "/v1/mod/review", { ...mod, body: { kind: "account", id: a.id, action: "approve" } });
    expect((await picture(`avatar=${a.id}`)).status).toBe(404);
  });
});

describe("private profiles (review item 5)", () => {
  it("keeps the home airport with the travel counts, and shows posts' flights as the feed does", async () => {
    const owner = await person("Private Flyer");
    const friend = await person("Friend");
    const stranger = await person("Stranger");
    await call("PUT", "/v1/social/me/profile", { token: owner.token, body: { homeAirport: "MAA", isPrivate: true } });
    await call("PUT", `/v1/social/follows/${friend.id}`, { token: owner.token });
    await call("PUT", `/v1/social/follows/${owner.id}`, { token: stranger.token });
    const flight = { number: "VL 12", from: "MAA", to: "LHR", date: "2026-12-20" };
    const p = (await j(call("POST", "/v1/social/posts", { token: owner.token, body: { caption: "Off again", flight } }))).post;

    const seen = async (viewer: string) => (await j(call("GET", `/v1/social/profiles/${owner.id}`, { token: viewer }))).profile;
    expect((await seen(stranger.token)).homeAirport).toBeNull();
    expect((await seen(stranger.token)).stats.routes).toBeNull();
    expect((await seen(friend.token)).homeAirport).toBe("MAA");
    expect((await seen(owner.token)).homeAirport).toBe("MAA");
    // A list row leaves a private account's home airport out for everyone but the account itself.
    const followers = (await j(call("GET", `/v1/social/profiles/${stranger.id}/following`, { token: stranger.token }))).accounts;
    expect(followers.find((x: any) => x.id === owner.id).homeAirport).toBeNull();

    // Posts are public: the grid shows no more of a post's flight than the main feed does.
    const grid = (await j(call("GET", `/v1/social/profiles/${owner.id}/posts`, { token: stranger.token }))).posts;
    const inFeed = (await j(call("GET", "/v1/social/posts?scope=all", { token: stranger.token }))).posts.find((x: any) => x.id === p.id);
    expect(grid[0].flight).toEqual({ number: inFeed.flight.number, from: inFeed.flight.from, to: inFeed.flight.to });
  });
});

describe("idempotency claims (review item 11)", () => {
  it("fails a slow request's write once a repeat has taken its claim over", async () => {
    const me = await person();
    const key = crypto.randomUUID();
    const now = Math.floor(Date.now() / 1000);
    const write = (owner: string) => E.DB.prepare("INSERT INTO budgets (owner, day, used) VALUES (?1, 'test', 1)").bind(owner);
    const slow = once(E, me.id, key, "post", now, async (claim) => {
      // While this request was slow, a repeat took the claim over (it was pending past IDEMPOTENCY_STALE).
      await E.DB.prepare("UPDATE idempotency SET created_at = ?3 WHERE account_id = ?1 AND idem_key = ?2").bind(me.id, key, now + IDEMPOTENCY_STALE + 1).run();
      await E.DB.batch([write(`slow-${key}`), ...claim!.done({ postId: "slow" })]);
      return new Response("posted");
    }, async () => null);
    const err = await slow.then(() => null, (e) => e);
    expect(err).toBeInstanceOf(HttpError);
    expect(err.status).toBe(409);
    expect(await E.DB.prepare("SELECT 1 FROM budgets WHERE owner = ?1").bind(`slow-${key}`).first()).toBeNull();
    // The repeat's claim is still there for it to finish.
    expect(await E.DB.prepare("SELECT state FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(me.id, key).first("state")).toBe("pending");

    // An ordinary request marks its own claim done.
    const key2 = crypto.randomUUID();
    const ok = await once(E, me.id, key2, "post", now, async (claim) => {
      await E.DB.batch([write(`ok-${key2}`), ...claim!.done({ postId: "ok" })]);
      return new Response("posted");
    }, async () => null);
    expect(ok.status).toBe(200);
    expect(await E.DB.prepare("SELECT state FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(me.id, key2).first("state")).toBe("done");
  });
});
