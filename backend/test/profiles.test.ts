// Profiles and the follow graph: counters kept by triggers on every path, privacy, editing, keyset lists, the grid,
// the routes map, suggestions and what they cost (src/profiles.ts, migrations/0005_profiles.sql).
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { countCountries } from "../src/airportCountries";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { newId } from "../src/photos";
import {
  MAX_BIO,
  MAX_PEOPLE_PAGE,
  canSeeDetails,
  cleanAvatarPhotoId,
  cleanHomeAirport,
  cleanPrivate,
  gridQuery,
  mergeCandidates,
  parsePeopleCursor,
  peopleQuery,
  rankSuggestions,
} from "../src/profiles";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const MOD = { authorization: `Bearer ${(E as unknown as { MOD_TOKEN: string }).MOD_TOKEN}` };

let counter = 0x9000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string | null; body?: unknown; raw?: Uint8Array; headers?: Record<string, string>; e?: Env; ip?: string };
function call(method: string, path: string, opts: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.9.${counter % 250}.${Math.floor(Math.random() * 250)}`, ...opts.headers };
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

/** Uploads a made-up JPEG and returns its photo id (status "uploaded", not in a post). */
async function upload(t: string): Promise<string> {
  const bytes = crypto.getRandomValues(new Uint8Array(1500));
  bytes.set([0xff, 0xd8, 0xff, 0xe0]);
  const ticket = await j(call("POST", "/v1/social/uploads", { token: t, body: { type: "image/jpeg", bytes: bytes.length, width: 800, height: 800 } }));
  expect((await call("PUT", ticket.uploadURL, { token: t, raw: bytes })).status).toBe(200);
  return ticket.photoId;
}

async function j(r: Response | Promise<Response>): Promise<any> {
  return (await r).json();
}

async function person(name = "Flyer"): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await call("PUT", "/v1/social/me", { token: t, body: { displayName: name } });
  expect(r.status).toBe(200);
  return { token: t, id: ((await r.json()) as any).account.id };
}

async function post(t: string, flight?: { from: string; to: string; number?: string }): Promise<any> {
  const body: Record<string, unknown> = { caption: "view from the window" };
  if (flight) body.flight = { number: flight.number ?? "VL 12", from: flight.from, to: flight.to, date: "2026-12-01" };
  const r = await call("POST", "/v1/social/posts", { token: t, body });
  expect(r.status).toBe(200);
  return ((await r.json()) as any).post;
}

async function profile(id: string, t?: string): Promise<any> {
  const r = await call("GET", `/v1/social/profiles/${id}`, { token: t ?? token() });
  expect(r.status).toBe(200);
  return ((await r.json()) as any).profile;
}

function follow(t: string, id: string, on = true) {
  return call(on ? "PUT" : "DELETE", `/v1/social/follows/${id}`, { token: t });
}

/** Every page of a list, following `next` until it is null. */
async function allPages(path: string, t: string, param: "after" | "before", limit: number): Promise<{ ids: string[]; pages: number }> {
  const ids: string[] = [];
  let next: string | null = null;
  let pages = 0;
  do {
    const sep = path.includes("?") ? "&" : "?";
    const r = await call("GET", `${path}${sep}limit=${limit}${next ? `&${param}=${next}` : ""}`, { token: t });
    expect(r.status).toBe(200);
    const page = (await r.json()) as any;
    ids.push(...(page.accounts ?? page.posts).map((x: any) => x.id));
    next = page.next;
    pages++;
  } while (next && pages < 100);
  return { ids, pages };
}

/** A D1 binding that adds up rows read and written (D1's own meta) for every statement run through it. */
function metered(db: D1Database) {
  const total = { read: 0, written: 0 };
  const add = (meta: { rows_read?: number; rows_written?: number }) => {
    total.read += meta.rows_read ?? 0;
    total.written += meta.rows_written ?? 0;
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
            return r;
          };
        }
        if (prop === "first") {
          return async (col?: string) => {
            const r = await target.all<Record<string, unknown>>();
            add(r.meta);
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
      return r;
    },
    exec: (sql: string) => db.exec(sql),
  } as unknown as D1Database;
  return { db: wrapped, total };
}

describe("profile counters", () => {
  it("counts follows once, and takes them off on unfollow and block", async () => {
    const a = await person("Ana");
    const b = await person("Ben");
    expect((await follow(b.token, a.id)).status).toBe(200);
    expect((await follow(b.token, a.id)).status).toBe(200); // a repeat counts nothing more
    expect((await profile(a.id)).stats).toMatchObject({ followers: 1, following: 0 });
    expect((await profile(b.id)).stats).toMatchObject({ followers: 0, following: 1 });

    await follow(a.token, b.id);
    expect((await profile(a.id)).stats).toMatchObject({ followers: 1, following: 1 });
    // A block ends following both ways, and both counts follow.
    expect((await call("PUT", `/v1/social/blocks/${b.id}`, { token: a.token })).status).toBe(200);
    expect((await profile(a.id)).stats).toMatchObject({ followers: 0, following: 0 });
    expect((await profile(b.id)).stats).toMatchObject({ followers: 0, following: 0 });

    await call("DELETE", `/v1/social/blocks/${b.id}`, { token: a.token });
    await follow(b.token, a.id);
    await follow(b.token, a.id, false);
    await follow(b.token, a.id, false);
    expect((await profile(a.id)).stats.followers).toBe(0);
  });

  it("counts visible posts, flights, airports, routes and countries", async () => {
    const a = await person("Counter");
    await post(a.token, { from: "LHR", to: "DEL" });
    const back = await post(a.token, { from: "DEL", to: "LHR", number: "VL 13" });
    await post(a.token, { from: "DEL", to: "BOM" });
    await post(a.token); // no flight
    let s = (await profile(a.id)).stats;
    // LHR (United Kingdom), DEL and BOM (India); LHR-DEL counted once whichever way it was flown.
    expect(s).toEqual({ posts: 4, followers: 0, following: 0, flights: 3, airports: 3, routes: 2, countries: 2 });

    await call("DELETE", `/v1/social/posts/${back.id}`, { token: a.token });
    s = (await profile(a.id)).stats;
    expect(s).toMatchObject({ posts: 3, flights: 2, airports: 3, routes: 2 });

    const places = await j(call("GET", `/v1/social/profiles/${a.id}/places`, { token: a.token }));
    expect(places.routes).toEqual([
      { code: "BOM-DEL", posts: 1 },
      { code: "DEL-LHR", posts: 1 },
    ]);
    expect(places.airports[0]).toEqual({ code: "DEL", posts: 2 });
  });

  it("takes held posts off and puts approved ones back, through moderation", async () => {
    const a = await person("Held");
    const p = await post(a.token, { from: "SFO", to: "HND" });
    expect((await profile(a.id)).stats).toMatchObject({ posts: 1, airports: 2, countries: 2 });
    // Three reports hide it.
    for (let i = 0; i < 3; i++) {
      const r = await person(`Reporter ${i}`);
      await call("POST", "/v1/social/reports", { token: r.token, body: { kind: "post", id: p.id, reason: "spam" } });
    }
    expect((await profile(a.id)).stats).toMatchObject({ posts: 0, flights: 0, airports: 0, routes: 0, countries: 0 });
    await call("POST", "/v1/mod/review", { token: null, headers: MOD, body: { kind: "post", id: p.id, action: "approve" } });
    expect((await profile(a.id)).stats).toMatchObject({ posts: 1, flights: 1, airports: 2, routes: 1, countries: 2 });
    await call("POST", "/v1/mod/review", { token: null, headers: MOD, body: { kind: "post", id: p.id, action: "remove" } });
    expect((await profile(a.id)).stats).toMatchObject({ posts: 0, airports: 0 });
  });

  it("deleting an account takes it off other people's counts and drops its profile", async () => {
    const a = await person("Leaving");
    const b = await person("Staying");
    await follow(a.token, b.id);
    await follow(b.token, a.id);
    await post(a.token, { from: "JFK", to: "LAX" });
    expect((await call("DELETE", "/v1/social/me", { token: a.token })).status).toBe(200);
    expect((await profile(b.id)).stats).toMatchObject({ followers: 0, following: 0 });
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM profiles WHERE account_id = ?1").bind(a.id).first("n")).toBe(0);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM profile_places WHERE account_id = ?1").bind(a.id).first("n")).toBe(0);
    expect((await call("GET", `/v1/social/profiles/${a.id}`, { token: b.token })).status).toBe(404);
  });

  it("matches a full recount after a burst of mixed actions", async () => {
    const people = await Promise.all(Array.from({ length: 6 }, (_, i) => person(`Mixed ${i}`)));
    for (const x of people) for (const y of people) if (x !== y && (x.id < y.id) === (x.token < y.token)) await follow(x.token, y.id);
    const routes: Array<[string, string]> = [["LHR", "JFK"], ["JFK", "LHR"], ["CDG", "NRT"], ["SYD", "AKL"]];
    const posts = [];
    for (const [i, x] of people.entries()) posts.push(await post(x.token, { from: routes[i % 4][0], to: routes[i % 4][1] }));
    await call("DELETE", `/v1/social/posts/${posts[1].id}`, { token: people[1].token });
    await follow(people[2].token, people[3].id, false);
    await call("PUT", `/v1/social/blocks/${people[4].id}`, { token: people[5].token });
    for (const x of people) {
      const s = (await profile(x.id)).stats;
      const real = await E.DB.prepare(
        `SELECT (SELECT COUNT(*) FROM follows WHERE followee = ?1) AS followers, (SELECT COUNT(*) FROM follows WHERE follower = ?1) AS following,
           (SELECT COUNT(*) FROM posts WHERE author = ?1 AND status = 'visible') AS posts`,
      ).bind(x.id).first<{ followers: number; following: number; posts: number }>();
      expect(s).toMatchObject(real!);
    }
  });
});

describe("profile view", () => {
  it("says how the reader relates to the account", async () => {
    const a = await person("Viewer A");
    const b = await person("Viewer B");
    await follow(b.token, a.id);
    const plain = { isMe: false, following: false, followsMe: false, blockedByMe: false, canSeeDetails: true };
    expect((await profile(a.id, b.token)).viewer).toEqual({ ...plain, following: true });
    expect((await profile(b.id, a.token)).viewer).toEqual({ ...plain, followsMe: true });
    expect((await profile(a.id, a.token)).viewer.isMe).toBe(true);
    // Without an account, profiles can still be read.
    expect((await profile(a.id)).viewer).toEqual(plain);
  });

  it("hides everything from someone the owner blocked, and shows only the header to the blocker", async () => {
    const owner = await person("Private");
    const pest = await person("Pest");
    await follow(pest.token, owner.id);
    await post(owner.token, { from: "MAA", to: "BOM" });
    await call("PUT", `/v1/social/blocks/${pest.id}`, { token: owner.token });
    for (const suffix of ["", "/posts", "/followers", "/following", "/places"]) {
      const r = await call("GET", `/v1/social/profiles/${owner.id}${suffix}`, { token: pest.token });
      expect(r.status, suffix).toBe(404);
      expect(await r.json()).toEqual({ error: "profile_not_found" });
    }
    // The owner still sees the person they blocked, to unblock them, but none of their posts or lists.
    const seen = await profile(pest.id, owner.token);
    expect(seen.viewer.blockedByMe).toBe(true);
    expect(await j(call("GET", `/v1/social/profiles/${pest.id}/posts`, { token: owner.token }))).toEqual({ posts: [], next: null });
    // Blocked people are left out of other people's lists, for the blocker.
    const third = await person("Third");
    await follow(pest.token, third.id);
    await follow(owner.token, third.id);
    const followers = await j(call("GET", `/v1/social/profiles/${third.id}/followers`, { token: owner.token }));
    expect(followers.accounts.map((x: any) => x.id)).toEqual([owner.id]);
  });

  it("is not found for suspended, missing or malformed accounts", async () => {
    const a = await person("Suspended");
    await call("POST", "/v1/mod/suspend", { token: null, headers: MOD, body: { accountId: a.id, suspended: true } });
    expect((await call("GET", `/v1/social/profiles/${a.id}`, { token: token() })).status).toBe(404);
    expect((await call("GET", `/v1/social/profiles/${newId()}`, { token: token() })).status).toBe(404);
    expect((await call("GET", "/v1/social/profiles/not-an-id", { token: token() })).status).toBe(404);
    expect((await call("POST", `/v1/social/profiles/${a.id}`, { token: token() })).status).toBe(405);
  });
});

describe("editing", () => {
  it("changes only the fields sent and clears with null", async () => {
    const a = await person("Editor");
    let r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { bio: "  Window seat,\n\n\n always. ", homeAirport: "maa", isPrivate: true } }));
    expect(r.profile).toMatchObject({ bio: "Window seat,\n\nalways.", homeAirport: "MAA", avatar: null, isPrivate: true });
    r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { homeAirport: null, displayName: "Editor Two" } }));
    expect(r.profile).toMatchObject({ displayName: "Editor Two", bio: "Window seat,\n\nalways.", homeAirport: null, isPrivate: true });
    r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { isPrivate: false } }));
    expect(r.profile.isPrivate).toBe(false);
    expect((await profile(a.id)).bio).toBe("Window seat,\n\nalways.");
    // The new name shows on posts too: it is the account's one display name.
    const p = await post(a.token);
    expect(p.author.displayName).toBe("Editor Two");
  });

  it("takes an uploaded photo as the avatar, keeps it from the clean-up and deletes the one it replaces", async () => {
    const a = await person("Avatar");
    const first = await upload(a.token);
    let r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: first } }));
    expect(r.profile.avatar.url).toMatch(new RegExp(`^${BASE}/ph/${first}/full\\?exp=\\d+&sig=[0-9a-f]{64}$`));
    expect(r.profile.avatar.thumbURL).toBeNull();
    const got = await call("GET", r.profile.avatar.url, { token: null });
    expect(got.status).toBe(200);
    expect(await E.DB.prepare("SELECT status FROM photos WHERE photo_id = ?1").bind(first).first("status")).toBe("attached");
    // Setting the same photo again changes nothing; a photo already used can't be posted.
    expect((await call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: first } })).status).toBe(200);
    expect((await call("POST", "/v1/social/posts", { token: a.token, body: { caption: "x", photoId: first } })).status).toBe(400);

    const second = await upload(a.token);
    r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: second } }));
    expect(r.profile.avatar.url).toContain(`/ph/${second}/full`);
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE photo_id = ?1").bind(first).first("n")).toBe(0);

    // Lists show it too.
    const fan = await person("Avatar fan");
    await follow(fan.token, a.id);
    const followers = await j(call("GET", `/v1/social/profiles/${fan.id}/following`, { token: fan.token }));
    expect(followers.accounts[0].avatar.url).toContain(`/ph/${second}/full`);

    r = await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: null } }));
    expect(r.profile.avatar).toBeNull();
    expect(await E.DB.prepare("SELECT COUNT(*) AS n FROM photos WHERE photo_id = ?1").bind(second).first("n")).toBe(0);
  });

  it("puts the author's profile photo on their posts, in the feed, For You and one post", async () => {
    const a = await person("Face");
    const plain = await person("No face");
    expect((await post(plain.token)).author.avatar).toBeNull();
    const photo = await upload(a.token);
    await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: photo } }));
    const made = await post(a.token);
    expect(made.author.avatar.url).toMatch(new RegExp(`^${BASE}/ph/${photo}/full\\?exp=\\d+&sig=[0-9a-f]{64}$`));
    expect(made.author.avatar.thumbURL).toBeNull();

    const reader = await person("Reader");
    const everyone = await j(call("GET", "/v1/social/posts?scope=all", { token: reader.token }));
    const shown = everyone.posts.find((p: any) => p.id === made.id);
    expect(shown.author).toMatchObject({ id: a.id, displayName: "Face" });
    expect(shown.author.avatar.url).toContain(`/ph/${photo}/full`);
    expect(everyone.posts.find((p: any) => p.author.id === plain.id).author.avatar).toBeNull();
    const forYou = await j(call("GET", "/v1/social/posts?scope=foryou", { token: reader.token }));
    expect(forYou.posts.find((p: any) => p.id === made.id)?.author.avatar.url).toContain(`/ph/${photo}/full`);
    const one = await j(call("GET", `/v1/social/posts/${made.id}`, { token: reader.token }));
    expect(one.post.author.avatar.url).toContain(`/ph/${photo}/full`);
    // The signed link opens the photo.
    expect((await call("GET", one.post.author.avatar.url, { token: null })).status).toBe(200);

    // Taking the photo off shows the initial again.
    await j(call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: null } }));
    const again = await j(call("GET", `/v1/social/posts/${made.id}`, { token: reader.token }));
    expect(again.post.author.avatar).toBeNull();
  });

  it("refuses someone else's photo, a posted photo and a missing one as the avatar", async () => {
    const a = await person("Picky");
    const b = await person("Other");
    const theirs = await upload(b.token);
    const posted = await upload(a.token);
    await call("POST", "/v1/social/posts", { token: a.token, body: { caption: "x", photoId: posted } });
    for (const id of [theirs, posted, newId()]) {
      const r = await call("PUT", "/v1/social/me/profile", { token: a.token, body: { avatarPhotoId: id } });
      expect(r.status).toBe(400);
      expect(await r.json()).toEqual({ error: "bad_avatar" });
    }
    expect((await profile(a.id)).avatar).toBeNull();
  });

  it("refuses bad fields without changing anything", async () => {
    const a = await person("Strict");
    const cases: Array<[Record<string, unknown>, string]> = [
      [{ bio: "x".repeat(MAX_BIO + 1) }, "bad_bio"],
      [{ bio: "a\nb\nc\nd\ne" }, "bad_bio"],
      [{ bio: "deals at example.com" }, "links_not_allowed"],
      [{ homeAirport: "ZZZ" }, "bad_airport"],
      [{ homeAirport: "LONDON" }, "bad_airport"],
      [{ avatarPhotoId: "short" }, "bad_avatar"],
      [{ avatarPhotoId: 12 }, "bad_avatar"],
      [{ isPrivate: "yes" }, "bad_private"],
      [{ displayName: "x" }, "bad_name"],
      [{}, "nothing_to_change"],
      [{ bio: "fine", isPrivate: 1 }, "bad_private"],
    ];
    for (const [body, code] of cases) {
      const r = await call("PUT", "/v1/social/me/profile", { token: a.token, body });
      expect(r.status, JSON.stringify(body)).toBe(400);
      expect(await r.json()).toEqual({ error: code });
    }
    expect((await profile(a.id)).bio).toBe("");
    expect((await profile(a.id)).displayName).toBe("Strict");
    expect((await call("PUT", "/v1/social/me/profile", { token: token(), body: { bio: "no account" } })).status).toBe(403);
    expect((await call("GET", "/v1/social/me/profile", { token: a.token })).status).toBe(405);
  });

  it("rate-limits edits, with RATE_ overrides", async () => {
    const a = await person("Busy");
    const e = { ...E, RATE_PROFILE_EDITS_PER_HOUR: "2" } as Env;
    const edit = (bio: string) => handleFetch(new Request(`${BASE}/v1/social/me/profile`, {
      method: "PUT",
      headers: { authorization: `Bearer ${a.token}`, "content-type": "application/json", "cf-connecting-ip": "10.77.0.1" },
      body: JSON.stringify({ bio }),
    }), e);
    expect((await edit("one")).status).toBe(200);
    expect((await edit("two")).status).toBe(200);
    const third = await edit("three");
    expect(third.status).toBe(429);
    expect(Number(third.headers.get("retry-after"))).toBeGreaterThan(0);
  });

  it("checks fields as pure functions", () => {
    expect(cleanHomeAirport(" lhr ")).toBe("LHR");
    expect(cleanHomeAirport("")).toBeNull();
    expect(() => cleanHomeAirport(42)).toThrow();
    expect(cleanAvatarPhotoId("")).toBeNull();
    expect(cleanAvatarPhotoId(null)).toBeNull();
    const id = newId();
    expect(cleanAvatarPhotoId(id)).toBe(id);
    expect(() => cleanAvatarPhotoId("../x")).toThrow();
    expect(cleanPrivate(true)).toBe(true);
    expect(() => cleanPrivate(null)).toThrow();
  });
});

describe("followers and following", () => {
  it("pages every follower once, newest first, through same-millisecond ties", async () => {
    const star = await person("Star");
    const fans = Array.from({ length: 75 }, () => newId());
    const t = Date.now() - 60_000;
    await E.DB.batch([
      ...fans.map((id, i) => E.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, ?2, ?3, 'active')").bind(id, `Fan ${i}`, t)),
      // 40 at one millisecond, the rest a second apart.
      ...fans.map((id, i) => E.DB.prepare("INSERT INTO follows (follower, followee, created_at) VALUES (?1, ?2, ?3)").bind(id, star.id, i < 40 ? t : t + i * 1000)),
    ]);
    expect((await profile(star.id)).stats.followers).toBe(75);
    const { ids, pages } = await allPages(`/v1/social/profiles/${star.id}/followers`, star.token, "after", 30);
    expect(ids.length).toBe(75);
    expect(new Set(ids).size).toBe(75);
    expect(pages).toBe(3);
    expect(ids[0]).toBe(fans[74]);
    // A page never holds more than MAX_PEOPLE_PAGE, whatever is asked.
    const big = await j(call("GET", `/v1/social/profiles/${star.id}/followers?limit=500`, { token: star.token }));
    expect(big.accounts.length).toBe(MAX_PEOPLE_PAGE);
    expect((await call("GET", `/v1/social/profiles/${star.id}/followers?after=nope`, { token: star.token })).status).toBe(400);
  });

  it("marks who the reader follows and leaves out suspended accounts", async () => {
    const a = await person("Lister");
    const b = await person("Followed");
    const c = await person("Also followed");
    const reader = await person("Reader");
    await follow(a.token, b.id);
    await follow(a.token, c.id);
    await follow(reader.token, c.id);
    const list = await j(call("GET", `/v1/social/profiles/${a.id}/following`, { token: reader.token }));
    expect(list.accounts.map((x: any) => [x.displayName, x.followedByMe])).toEqual([["Also followed", true], ["Followed", false]]);
    expect(list.accounts[0]).toMatchObject({ avatar: null, bio: "", followers: 2, isMe: false });
    await call("POST", "/v1/mod/suspend", { token: null, headers: MOD, body: { accountId: b.id, suspended: true } });
    const after = await j(call("GET", `/v1/social/profiles/${a.id}/following`, { token: reader.token }));
    expect(after.accounts.map((x: any) => x.displayName)).toEqual(["Also followed"]);
  });
});

describe("post grid", () => {
  it("pages an account's posts newest first, with held ones for the owner only", async () => {
    const a = await person("Gridder");
    const t = Date.now() - 100_000;
    const ids = Array.from({ length: 30 }, () => newId());
    await E.DB.batch(ids.map((id, i) => E.DB.prepare(
      "INSERT INTO posts (post_id, author, caption, flight_number, dep, arr, status, created_at) VALUES (?1, ?2, 'grid', 'VL 1', 'LHR', 'DEL', ?3, ?4)",
    ).bind(id, a.id, i === 29 ? "held" : "visible", i < 20 ? t : t + i)));
    expect((await profile(a.id)).stats).toMatchObject({ posts: 29, flights: 29, routes: 1 });
    const other = await person("Grid reader");
    const seen = await allPages(`/v1/social/profiles/${a.id}/posts`, other.token, "before", 12);
    expect(seen.ids.length).toBe(29);
    expect(new Set(seen.ids).size).toBe(29);
    expect(seen.ids).not.toContain(ids[29]);
    const own = await allPages(`/v1/social/profiles/${a.id}/posts`, a.token, "before", 12);
    expect(own.ids[0]).toBe(ids[29]);
    expect(own.ids.length).toBe(30);
    const first = await j(call("GET", `/v1/social/profiles/${a.id}/posts?limit=3`, { token: other.token }));
    expect(first.posts[0]).toMatchObject({ flight: { number: "VL 1", from: "LHR", to: "DEL" }, photo: null, likes: 0, comments: 0, status: "visible" });
  });
});

describe("suggested accounts", () => {
  it("puts people on your routes first, then the most followed, never you or anyone you follow or blocked", async () => {
    const me = await person("Suggest me");
    const mate = await person("Route mate");
    const famous = await person("Famous");
    const blocked = await person("Blocked mate");
    const fans = await Promise.all(Array.from({ length: 3 }, (_, i) => person(`Fan ${i}`)));
    await post(me.token, { from: "ZRH", to: "SIN" });
    await post(mate.token, { from: "SIN", to: "ZRH" });
    await post(blocked.token, { from: "ZRH", to: "SIN" });
    await post(famous.token, { from: "OSL", to: "BGO" });
    for (const f of fans) await follow(f.token, famous.id);
    await call("PUT", `/v1/social/blocks/${blocked.id}`, { token: me.token });

    const list = (await j(call("GET", "/v1/social/profiles/suggested", { token: me.token }))).accounts;
    const ids = list.map((x: any) => x.id);
    expect(ids[0]).toBe(mate.id);
    expect(list[0]).toMatchObject({ reason: "route", reasonCode: "SIN-ZRH" });
    expect(ids).toContain(famous.id);
    expect(ids.indexOf(famous.id)).toBeGreaterThan(0);
    expect(ids).not.toContain(me.id);
    expect(ids).not.toContain(blocked.id);
    expect(list.length).toBeLessThanOrEqual(12);

    // Followed just now: gone at once, even from cached candidates.
    await follow(me.token, mate.id);
    const again = (await j(call("GET", "/v1/social/profiles/suggested", { token: me.token }))).accounts.map((x: any) => x.id);
    expect(again).not.toContain(mate.id);

    // Without an account: the most followed.
    const anyone = (await j(call("GET", "/v1/social/profiles/suggested", { token: token() }))).accounts;
    expect(anyone[0].followers).toBeGreaterThanOrEqual(anyone[anyone.length - 1].followers);
  });

  it("ranks by reason, then followers, then id", () => {
    const rows = [
      { account_id: "b", followers_count: 5 },
      { account_id: "a", followers_count: 5 },
      { account_id: "c", followers_count: 50 },
      { account_id: "d", followers_count: 1 },
      { account_id: "e", followers_count: 0 },
    ];
    const ranked = rankSuggestions(rows, new Map([["d", "route"], ["c", "popular"], ["e", "home"]] as const));
    expect(ranked.map((r) => r.account_id)).toEqual(["e", "d", "c", "a", "b"]);
  });

  it("merges candidates under their best reason, without the reader", () => {
    const merged = mergeCandidates(
      [
        [{ id: "x", reason: "home", code: "MAA" }, { id: "y", reason: "airport", code: "MAA" }],
        [{ id: "y", reason: "route", code: "BOM-MAA" }, { id: "me", reason: "route", code: "BOM-MAA" }],
        [{ id: "z", reason: "popular", code: null }, { id: "x", reason: "popular", code: null }],
      ],
      "me",
      10,
    );
    expect(merged.map((c) => `${c.id}:${c.reason}`)).toEqual(["x:home", "y:airport", "z:popular"]);
    expect(mergeCandidates([[{ id: "a", reason: "popular", code: null }, { id: "b", reason: "popular", code: null }]], "", 1).length).toBe(1);
  });

  it("puts active people from your home airport first, and never private profiles", async () => {
    const me = await person("Home me");
    await call("PUT", "/v1/social/me/profile", { token: me.token, body: { homeAirport: "CCU" } });
    const local = await person("Local");
    await call("PUT", "/v1/social/me/profile", { token: local.token, body: { homeAirport: "CCU" } });
    await post(local.token);
    const quietLocal = await person("Quiet local");
    await call("PUT", "/v1/social/me/profile", { token: quietLocal.token, body: { homeAirport: "CCU" } });
    const visitor = await person("Visitor");
    await post(visitor.token, { from: "CCU", to: "BKK" });
    const hidden = await person("Hidden local");
    await call("PUT", "/v1/social/me/profile", { token: hidden.token, body: { homeAirport: "CCU", isPrivate: true } });
    await post(hidden.token);

    const list = (await j(call("GET", "/v1/social/profiles/suggested", { token: me.token }))).accounts;
    expect(list[0]).toMatchObject({ id: local.id, reason: "home", reasonCode: "CCU", homeAirport: "CCU" });
    expect(list[1]).toMatchObject({ id: visitor.id, reason: "airport", reasonCode: "CCU" });
    const ids = list.map((x: any) => x.id);
    // Never posted: not active, so not suggested for the airport.
    expect(ids).not.toContain(quietLocal.id);
    expect(ids).not.toContain(hidden.id);
  });
});

describe("private profiles", () => {
  it("show lists, the routes map and travel counts only to the owner and the people they follow", async () => {
    const owner = await person("Private owner");
    const friend = await person("Friend");
    const stranger = await person("Stranger");
    await post(owner.token, { from: "GOI", to: "BLR" });
    await follow(owner.token, friend.id);
    await follow(stranger.token, owner.id);
    await call("PUT", "/v1/social/me/profile", { token: owner.token, body: { isPrivate: true } });

    const outside = await profile(owner.id, stranger.token);
    expect(outside.isPrivate).toBe(true);
    expect(outside.stats).toEqual({ posts: 1, followers: 1, following: 1, flights: null, airports: null, routes: null, countries: null });
    expect(outside.viewer.canSeeDetails).toBe(false);
    for (const suffix of ["/followers", "/following"]) {
      expect(await j(call("GET", `/v1/social/profiles/${owner.id}${suffix}`, { token: stranger.token }))).toEqual({ accounts: [], next: null, hidden: true });
    }
    expect(await j(call("GET", `/v1/social/profiles/${owner.id}/places`, { token: stranger.token }))).toEqual({ airports: [], routes: [], hidden: true });
    // Posts are public in the feed, so the grid stays.
    expect((await j(call("GET", `/v1/social/profiles/${owner.id}/posts`, { token: stranger.token }))).posts.length).toBe(1);

    for (const t of [friend.token, owner.token]) {
      const inside = await profile(owner.id, t);
      expect(inside.stats).toMatchObject({ flights: 1, airports: 2, routes: 1, countries: 1 });
      expect((await j(call("GET", `/v1/social/profiles/${owner.id}/followers`, { token: t }))).accounts.map((x: any) => x.id)).toEqual([stranger.id]);
    }
  });

  it("decides who sees details as a pure function", () => {
    expect(canSeeDetails(false, false, false)).toBe(true);
    expect(canSeeDetails(true, false, false)).toBe(false);
    expect(canSeeDetails(true, true, false)).toBe(true);
    expect(canSeeDetails(true, false, true)).toBe(true);
  });
});

describe("follow graph", () => {
  it("refuses a follow between people who blocked each other, and pages the Following feed", async () => {
    const a = await person("Graph A");
    const b = await person("Graph B");
    const c = await person("Graph C");
    await call("PUT", `/v1/social/blocks/${a.id}`, { token: b.token });
    expect((await follow(a.token, b.id)).status).toBe(403);
    expect((await follow(b.token, a.id)).status).toBe(403);
    expect((await profile(a.id)).stats.following).toBe(0);

    await follow(a.token, c.id);
    for (let i = 0; i < 7; i++) await post(c.token, { from: "LHR", to: "DEL" });
    await post(b.token); // not followed
    const { ids, pages } = await allPages("/v1/social/posts?scope=following", a.token, "before", 3);
    expect(ids.length).toBe(7);
    expect(new Set(ids).size).toBe(7);
    expect(pages).toBe(3);
  });
});

describe("query plans and costs", () => {
  async function plan(sql: string, params: unknown[]): Promise<string> {
    const r = await E.DB.prepare("EXPLAIN QUERY PLAN " + sql).bind(...params).all<{ detail: string }>();
    return r.results.map((x) => x.detail).join("\n");
  }
  const id = "a".repeat(22);
  const cursor = { t: 1_700_000_000_000, id: "c".repeat(22) };

  it("serves lists and the grid from indexes, seeking straight to the cursor", async () => {
    const followers = await plan(peopleQuery("followers", id, "v".repeat(22), cursor, 30).text, peopleQuery("followers", id, "v".repeat(22), cursor, 30).params);
    expect(followers).toMatch(/follows_followee_time \(followee=\? AND \(created_at,follower\)<\(\?,\?\)\)/);
    const following = await plan(peopleQuery("following", id, "", cursor, 30).text, peopleQuery("following", id, "", cursor, 30).params);
    expect(following).toMatch(/follows_follower_time \(follower=\? AND \(created_at,followee\)<\(\?,\?\)\)/);
    const g = gridQuery(id, true, cursor, 24);
    const grid = await plan(g.text, g.params);
    expect(grid).toMatch(/posts_author_feed \(author=\? AND status=\? AND \(created_at,post_id\)<\(\?,\?\)\)/);
    for (const steps of [followers, following, grid]) expect(steps).not.toMatch(/^SCAN (f|q|p|posts|follows)\b/m);
    expect(await plan("SELECT account_id FROM profiles ORDER BY followers_count DESC, account_id DESC LIMIT 30", [])).toMatch(/profiles_popular/);
    expect(await plan("SELECT account_id FROM profiles WHERE home_airport = ?1 AND last_post_at > ?2 ORDER BY last_post_at DESC LIMIT 20", ["MAA", 0]))
      .toMatch(/profiles_home \(home_airport=\? AND last_post_at>\?\)/);
  });

  it("parses cursors strictly", () => {
    expect(parsePeopleCursor(`12_${"x".repeat(22)}`)).toEqual({ t: 12, id: "x".repeat(22) });
    expect(parsePeopleCursor("12_short")).toBeNull();
    expect(parsePeopleCursor(null)).toBeNull();
  });

  it("counts countries from airport codes", () => {
    expect(countCountries(["LHR", "LGW", "DEL", "BOM", "JFK", "XXX"])).toBe(3);
    expect(countCountries([])).toBe(0);
  });

  it("keeps a profile view and a follow within a few rows", async () => {
    const a = await person("Cost A");
    const b = await person("Cost B");
    for (let i = 0; i < 5; i++) await post(a.token, { from: "LHR", to: i % 2 ? "JFK" : "DEL" });
    const { db, total } = metered(E.DB);
    const e = { ...E, DB: db } as Env;
    await call("GET", `/v1/social/profiles/${a.id}`, { token: b.token, e }); // works out countries once
    total.read = total.written = 0;
    expect((await call("GET", `/v1/social/profiles/${a.id}`, { token: b.token, e })).status).toBe(200);
    const view = { ...total };
    total.read = total.written = 0;
    expect((await call("PUT", `/v1/social/follows/${a.id}`, { token: b.token, e })).status).toBe(200);
    const followCost = { ...total };
    console.log(JSON.stringify({ view, followCost }));
    expect(view.read).toBeLessThan(40);
    expect(view.written).toBeLessThanOrEqual(4); // rate counters only
    expect(followCost.written).toBeLessThanOrEqual(24);
  });
});
