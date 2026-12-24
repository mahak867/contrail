// Linking a second device to a feed account with a short code (src/links.ts, migrations/0011_links.sql).
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import { idForToken } from "../src/crypto";
import type { Env } from "../src/env";
import { LINK_ALPHABET, LINK_TTL_MS, MAX_DEVICES, cleanDeviceName, deviceId, linkCodeHash, linkNetwork, newLinkCode, normalizeLinkCode } from "../src/links";
import { windowStart } from "../src/ratelimit";
import { cleanupSocial } from "../src/social";

const BASE = "https://contrail.example.workers.dev";
const E = env as unknown as Env;
const SECRET = E.FEED_SECRET!;

let counter = 0x7000;
function token(): string {
  counter++;
  return counter.toString(16).padStart(8, "0").repeat(8);
}

type Opts = { token?: string; body?: unknown; e?: Env; ip?: string; headers?: Record<string, string> };
/** Every call comes from its own address unless `ip` says otherwise, so only the tests about limits meet the per-network ones. */
let address = 0;
function call(method: string, path: string, opts: Opts = {}): Promise<Response> {
  address++;
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.7.${address >> 8}.${address & 255}`, ...opts.headers };
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  let body: string | undefined;
  if (opts.body !== undefined) {
    body = JSON.stringify(opts.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(BASE + path, { method, headers, body }), opts.e ?? E);
}

async function answer(r: Promise<Response>): Promise<{ status: number; body: any; headers: Headers }> {
  const res = await r;
  return { status: res.status, body: await res.json(), headers: res.headers };
}

async function person(name = "Sky Watcher"): Promise<{ token: string; id: string }> {
  const t = token();
  const r = await answer(call("PUT", "/v1/social/me", { token: t, body: { displayName: name } }));
  expect(r.status).toBe(200);
  return { token: t, id: r.body.account.id };
}

async function makeCode(t: string, opts: Opts = {}): Promise<string> {
  const r = await answer(call("POST", "/v1/social/links", { token: t, ...opts }));
  expect(r.status).toBe(200);
  return r.body.code;
}

const claim = (t: string, code: unknown, name?: unknown, opts: Opts = {}) =>
  answer(call("POST", "/v1/social/links/claim", { token: t, body: name === undefined ? { code } : { code, name }, ...opts }));

async function devices(t: string): Promise<any[]> {
  const r = await answer(call("GET", "/v1/social/links", { token: t }));
  expect(r.status).toBe(200);
  return r.body.devices;
}

const signOut = (t: string, id: string) => answer(call("DELETE", `/v1/social/links/${id}`, { token: t }));

/** Links one more device to `owner` and returns its key. */
async function link(owner: string, name?: string): Promise<string> {
  const t = token();
  expect((await claim(t, await makeCode(owner), name)).status).toBe(200);
  return t;
}

const count = (sql: string, ...p: unknown[]) => E.DB.prepare(sql).bind(...p).first<number>("n");
const keysOf = (accountId: string) => count("SELECT COUNT(*) AS n FROM account_keys WHERE account_id = ?1", accountId);
const codesOf = (accountId: string) => count("SELECT COUNT(*) AS n FROM link_codes WHERE account_id = ?1", accountId);
const failures = async () => (await count("SELECT count AS n FROM rate WHERE bucket = 'link:fail'")) ?? 0;
/** A code of the right shape that nobody was given. */
const WRONG = "2222-2222";

describe("codes", () => {
  it("are eight clear characters, each as likely as the next", () => {
    expect(LINK_ALPHABET).toHaveLength(31);
    expect(new Set(LINK_ALPHABET).size).toBe(31);
    for (const c of "0O1IL") expect(LINK_ALPHABET).not.toContain(c);
    const seen = new Map<string, number>();
    const codes = new Set<string>();
    for (let i = 0; i < 2000; i++) {
      const code = newLinkCode();
      expect(code).toHaveLength(8);
      codes.add(code);
      for (const c of code) seen.set(c, (seen.get(c) ?? 0) + 1);
    }
    expect(codes.size).toBe(2000);
    expect([...seen.keys()].sort().join("")).toBe(LINK_ALPHABET);
    // 16,000 characters over 31 letters is 516 each, give or take 22; wrapped bytes would favour the first eight by 12%.
    for (const n of seen.values()) expect(Math.abs(n - 516)).toBeLessThan(150);
  });

  it("forgive case, spaces, dashes and full-width letters, and nothing else", () => {
    for (const raw of ["ABCD-2345", "abcd2345", " abcd 2345 ", "AB-CD-23-45", "abcd\u20132345", "ＡＢＣＤ－２３４５"]) expect(normalizeLinkCode(raw)).toBe("ABCD2345");
    for (const raw of ["", "ABCD-234", "ABCD-23456", "ABCD-234O", "ABCD-2340", "ABCD_2345", "ABCD-234é", "A".repeat(65), " ".repeat(500), 23452345, null, undefined, ["ABCD2345"]]) {
      expect(normalizeLinkCode(raw)).toBeNull();
    }
  });

  it("counts an IPv6 line as one network", () => {
    expect(linkNetwork("203.0.113.9")).toBe("203.0.113.9");
    expect(linkNetwork("2001:db8:1:2:3:4:5:6")).toBe("2001:db8:1:2::/64");
    expect(linkNetwork("2001:DB8:1:2::9")).toBe("2001:db8:1:2::/64");
    expect(linkNetwork("2001:db8::1")).toBe("2001:db8:0:0::/64");
    expect(linkNetwork("::1")).toBe("0:0:0:0::/64");
    expect(linkNetwork("unknown")).toBe("unknown");
  });

  it("clean device names", () => {
    expect(cleanDeviceName("  Chrome \n on\tWindows ")).toBe("Chrome on Windows");
    expect(cleanDeviceName("Pixel\u202e 9")).toBe("Pixel 9");
    expect(cleanDeviceName("x".repeat(100))).toBe("x".repeat(40));
    expect(cleanDeviceName("😀".repeat(50))).toBe("😀".repeat(40));
    for (const none of ["", "   ", "\u200b", 7, null, undefined, {}]) expect(cleanDeviceName(none)).toBeNull();
  });
});

describe("linking a device", () => {
  it("joins the account that made the code, under the new device's own key", async () => {
    const me = await person("Roshini");
    const before = Date.now();
    const made = await answer(call("POST", "/v1/social/links", { token: me.token }));
    expect(made.status).toBe(200);
    expect(Object.keys(made.body).sort()).toEqual(["code", "expiresAt"]);
    expect(made.body.code).toMatch(new RegExp(`^[${LINK_ALPHABET}]{4}-[${LINK_ALPHABET}]{4}$`));
    expect(made.body.expiresAt).toBeGreaterThanOrEqual(before + LINK_TTL_MS);
    expect(made.body.expiresAt).toBeLessThanOrEqual(Date.now() + LINK_TTL_MS);
    expect(made.headers.get("cache-control")).toBe("no-store");

    const browser = token();
    const joined = await claim(browser, ` ${made.body.code.toLowerCase().replace("-", " ")} `, "Chrome on Windows");
    expect(joined.status).toBe(200);
    // The same shape, and the same account, as GET /me gives on both devices.
    expect(joined.body).toEqual((await answer(call("GET", "/v1/social/me", { token: me.token }))).body);
    expect((await answer(call("GET", "/v1/social/me", { token: browser }))).body).toEqual(joined.body);

    // A post from the browser is the account's own post on the phone.
    const posted = await answer(call("POST", "/v1/social/posts", { token: browser, body: { caption: "From the browser" } }));
    expect(posted.status).toBe(200);
    const seen = await answer(call("GET", `/v1/social/posts/${posted.body.post.id}`, { token: me.token }));
    expect(seen.body.post).toMatchObject({ mine: true, author: { id: me.id } });
  });

  it("works once", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    expect((await claim(token(), code)).status).toBe(200);
    expect(await codesOf(me.id)).toBe(0);
    const again = await claim(token(), code);
    expect(again.status).toBe(404);
    expect(again.body).toEqual({ error: "link_code_invalid" });
    expect(await keysOf(me.id)).toBe(2);
  });

  it("lets only one of many claims at the same moment win", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    const all = await Promise.all(Array.from({ length: 8 }, () => claim(token(), code)));
    expect(all.filter((r) => r.status === 200)).toHaveLength(1);
    for (const r of all) if (r.status !== 200) expect([r.status, r.body.error]).toEqual([404, "link_code_invalid"]);
    expect(await keysOf(me.id)).toBe(2);
  });

  it("answers one device that sends its claim twice at once with one success", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    const t = token();
    const both = await Promise.all([claim(t, code), claim(t, code)]);
    expect(both.map((r) => r.status).sort()).toEqual([200, 409]);
    expect(both.find((r) => r.status === 409)!.body).toEqual({ error: "already_has_account" });
    expect(await keysOf(me.id)).toBe(2);
  });

  it("stops working after five minutes", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    await E.DB.prepare("UPDATE link_codes SET expires_at = ?2 WHERE account_id = ?1").bind(me.id, Date.now() - 1).run();
    const late = await claim(token(), code);
    expect(late.status).toBe(404);
    expect(late.body).toEqual({ error: "link_code_invalid" });
    expect(await keysOf(me.id)).toBe(1);
  });

  it("replaces an account's code when a new one is made", async () => {
    const me = await person();
    const first = await makeCode(me.token);
    const second = await makeCode(me.token);
    expect(await codesOf(me.id)).toBe(1);
    expect((await claim(token(), first)).status).toBe(404);
    expect((await claim(token(), second)).status).toBe(200);
  });

  it("says the same for wrong, used, expired and malformed codes", async () => {
    const me = await person();
    const used = await makeCode(me.token);
    await claim(token(), used);
    const expired = await makeCode(me.token);
    await E.DB.prepare("UPDATE link_codes SET expires_at = 1 WHERE account_id = ?1").bind(me.id).run();
    for (const code of [WRONG, used, expired, "", "nope", "0OIL-1111", 42, null]) {
      const r = await claim(token(), code);
      expect([r.status, r.body]).toEqual([404, { error: "link_code_invalid" }]);
    }
  });

  it("refuses a key that already has an account, and leaves the code for the right device", async () => {
    const me = await person();
    const other = await person();
    const code = await makeCode(me.token);
    for (const t of [other.token, me.token]) {
      const r = await claim(t, code);
      expect([r.status, r.body]).toEqual([409, { error: "already_has_account" }]);
      // Whatever the code: the answer says nothing about it.
      expect((await claim(t, WRONG)).body).toEqual({ error: "already_has_account" });
    }
    expect((await claim(token(), code)).status).toBe(200);
  });

  it("needs an account to make a code, and a key for everything", async () => {
    const r = await answer(call("POST", "/v1/social/links", { token: token() }));
    expect([r.status, r.body]).toEqual([403, { error: "no_account" }]);
    expect((await answer(call("GET", "/v1/social/links", { token: token() }))).status).toBe(403);
    expect((await answer(call("DELETE", "/v1/social/links/current", { token: token() }))).status).toBe(403);
    expect((await call("POST", "/v1/social/links")).status).toBe(401);
    expect((await call("POST", "/v1/social/links/claim", { body: { code: WRONG } })).status).toBe(401);
    expect((await call("POST", "/v1/social/links", { token: token(), e: { ...E, FEED_SECRET: undefined } })).status).toBe(501);
    for (const [m, path] of [["PUT", "/v1/social/links"], ["GET", "/v1/social/links/claim"], ["GET", "/v1/social/links/current"]]) {
      expect((await call(m, path, { token: token() })).status).toBe(405);
    }
  });

  it("keeps suspended accounts from making codes, joining, and being joined", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    await E.DB.prepare("UPDATE accounts SET status = 'banned' WHERE account_id = ?1").bind(me.id).run();
    const make = await answer(call("POST", "/v1/social/links", { token: me.token }));
    expect([make.status, make.body]).toEqual([403, { error: "account_suspended" }]);
    // A code made just before the suspension.
    expect((await claim(token(), code)).body).toEqual({ error: "link_code_invalid" });
    // The suspended device can't move into someone else's account.
    const friend = await person();
    const theirs = await claim(me.token, await makeCode(friend.token));
    expect([theirs.status, theirs.body]).toEqual([403, { error: "account_suspended" }]);
    expect(await keysOf(friend.id)).toBe(1);
  });

  it("stops at ten devices, also when two race for the last place", async () => {
    const me = await person();
    for (let i = 1; i < MAX_DEVICES - 1; i++) {
      await E.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'linked', ?3)").bind(`filler-${me.id}-${i}`, me.id, i).run();
    }
    const code = await makeCode(me.token);
    // The last place goes some other way while the code waits.
    await E.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'linked', 1)").bind(`last-${me.id}`, me.id).run();
    const full = await claim(token(), code);
    expect([full.status, full.body]).toEqual([409, { error: "too_many_devices" }]);
    const make = await answer(call("POST", "/v1/social/links", { token: me.token }));
    expect([make.status, make.body]).toEqual([409, { error: "too_many_devices" }]);
    expect(await keysOf(me.id)).toBe(MAX_DEVICES);
    // The code is still good once there is room.
    await E.DB.prepare("DELETE FROM account_keys WHERE key_id = ?1").bind(`last-${me.id}`).run();
    expect((await claim(token(), code)).status).toBe(200);
    expect(await keysOf(me.id)).toBe(MAX_DEVICES);
  });

  it("refuses browsers from other sites like every route", async () => {
    expect((await call("POST", "/v1/social/links/claim", { token: token(), body: { code: WRONG }, headers: { origin: "https://evil.example" } })).status).toBe(403);
  });
});

describe("limits", () => {
  it("allows ten tries an hour per network, whatever the key", async () => {
    const ip = "198.51.100.7";
    const me = await person();
    const code = await makeCode(me.token);
    for (let i = 0; i < 10; i++) expect((await claim(token(), WRONG, undefined, { ip })).status).toBe(404);
    // Even the right code is refused now, with when to come back.
    const r = await claim(token(), code, undefined, { ip });
    expect([r.status, r.body]).toEqual([429, { error: "rate_limited" }]);
    expect(Number(r.headers.get("retry-after"))).toBeGreaterThan(0);
    // The code itself is untouched.
    expect((await claim(token(), code)).status).toBe(200);
  });

  it("counts a whole IPv6 /64 as one network", async () => {
    for (let i = 1; i <= 10; i++) expect((await claim(token(), WRONG, undefined, { ip: `2001:db8:77:1::${i}` })).status).toBe(404);
    expect((await claim(token(), WRONG, undefined, { ip: "2001:db8:77:1:9:9:9:9" })).status).toBe(429);
    expect((await claim(token(), WRONG, undefined, { ip: "2001:db8:77:2::1" })).status).toBe(404);
  });

  it("allows ten tries an hour per key, whatever the network, and none for what can't be a code", async () => {
    const t = token();
    for (let i = 0; i < 12; i++) expect((await claim(t, "not a code")).status).toBe(404);
    for (let i = 0; i < 10; i++) expect((await claim(t, WRONG)).status).toBe(404);
    expect((await claim(t, WRONG)).status).toBe(429);
  });

  it("stops all tries at the server-wide ceiling of failed ones, also when they arrive together", async () => {
    const start = await failures();
    const e = { ...E, RATE_LINK_FAILURES_PER_HOUR: String(start + 5) } as Env;
    const me = await person();
    const code = await makeCode(me.token);
    const all = await Promise.all(Array.from({ length: 12 }, () => claim(token(), WRONG, undefined, { e })));
    expect(all.filter((r) => r.status === 404)).toHaveLength(5);
    expect(all.filter((r) => r.status === 429)).toHaveLength(7);
    expect((await claim(token(), code, undefined, { e })).status).toBe(429);
    expect(await keysOf(me.id)).toBe(1);
  });

  it("doesn't count a right code as a failure", async () => {
    const me = await person();
    const code = await makeCode(me.token);
    const before = await failures();
    expect((await claim(token(), code)).status).toBe(200);
    expect(await failures()).toBe(before);
    expect((await claim(token(), WRONG)).status).toBe(404);
    expect(await failures()).toBe(before + 1);
    // The counter is this hour's.
    expect(await count("SELECT win AS n FROM rate WHERE bucket = 'link:fail'")).toBe(windowStart(Math.floor(Date.now() / 1000), 3600));
  });

  it("limits new codes per account and per network", async () => {
    const me = await person();
    for (let i = 0; i < 10; i++) await makeCode(me.token);
    const r = await answer(call("POST", "/v1/social/links", { token: me.token }));
    expect([r.status, r.body]).toEqual([429, { error: "rate_limited" }]);
    expect(Number(r.headers.get("retry-after"))).toBeGreaterThan(0);

    const ip = "198.51.100.8";
    const e = { ...E, RATE_LINK_CODES_PER_HOUR_PER_IP: "3" } as Env;
    for (let i = 0; i < 3; i++) await makeCode((await person()).token, { ip, e });
    expect((await call("POST", "/v1/social/links", { token: (await person()).token, ip, e })).status).toBe(429);
  });
});

describe("devices", () => {
  it("lists every device, names old ones sensibly, and never gives the stored key", async () => {
    const me = await person();
    const alone = await devices(me.token);
    expect(alone).toEqual([{ id: expect.stringMatching(/^[0-9a-f]{16}$/), name: "First device", kind: "device", createdAt: expect.any(Number), current: true }]);

    const browser = await link(me.token, "Chrome on Windows");
    const phone = await link(browser);
    const list = await devices(browser);
    expect(list.map((d) => [d.name, d.kind, d.current])).toEqual([
      ["First device", "device", false],
      ["Chrome on Windows", "linked", true],
      ["Linked device", "linked", false],
    ]);
    expect(new Set(list.map((d) => d.id)).size).toBe(3);
    const text = JSON.stringify(list);
    for (const t of [me.token, browser, phone]) {
      const hash = (await idForToken(t))!;
      expect(list.map((d) => d.id)).toContain(await deviceId(hash));
      expect(hash.startsWith(await deviceId(hash))).toBe(false);
      expect(text).not.toContain(hash.slice(0, 16));
      expect(text).not.toContain(t.slice(0, 16));
    }
  });

  it("signs another device out at once, first device included", async () => {
    const me = await person();
    const browser = await link(me.token, "Browser");
    const id = (await devices(me.token)).find((d) => d.name === "Browser").id;
    expect(await signOut(me.token, id)).toMatchObject({ status: 200, body: { signedOut: true } });
    expect((await call("GET", "/v1/social/me", { token: browser })).status).toBe(404);
    expect((await call("POST", "/v1/social/posts", { token: browser, body: { caption: "Still here?" } })).status).toBe(403);
    expect(await devices(me.token)).toHaveLength(1);
    expect(await signOut(me.token, id)).toMatchObject({ status: 404, body: { error: "device_not_found" } });

    // A linked device can't sign the first one out, so a leaked code can't lock the owner out.
    const second = await link(me.token, "Browser again");
    const first = (await devices(second)).find((d) => d.kind === "device").id;
    expect(await signOut(second, first)).toMatchObject({ status: 403, body: { error: "first_device_only" } });
    expect(await devices(second)).toHaveLength(2);
    // When the first device leaves on its own, the oldest one left takes over.
    expect((await signOut(me.token, "current")).status).toBe(200);
    expect((await devices(second)).map((d) => [d.name, d.kind])).toEqual([["Browser again", "device"]]);
    const third = await link(second, "Tablet");
    const thirdID = (await devices(second)).find((d) => d.name === "Tablet").id;
    expect((await signOut(second, thirdID)).status).toBe(200);
    expect((await call("GET", "/v1/social/me", { token: third })).status).toBe(404);
    expect((await answer(call("GET", "/v1/social/me", { token: second }))).body.account.id).toBe(me.id);
  });

  it("can't touch another account's devices", async () => {
    const me = await person();
    const stranger = await person();
    const theirs = (await devices(stranger.token))[0].id;
    for (const id of [theirs, "0".repeat(16), "", "Browser", "a/b", (await idForToken(stranger.token))!]) {
      expect((await signOut(me.token, id)).status).toBe(404);
    }
    expect(await keysOf(stranger.id)).toBe(1);
  });

  it("signs this device out only by asking for it, and never the last one", async () => {
    const me = await person();
    const browser = await link(me.token, "Browser");
    const own = (await devices(browser)).find((d) => d.current).id;
    expect(await signOut(browser, own)).toMatchObject({ status: 400, body: { error: "use_sign_out" } });
    expect(await signOut(browser, "current")).toMatchObject({ status: 200, body: { signedOut: true } });
    expect((await call("GET", "/v1/social/me", { token: browser })).status).toBe(404);

    const code = await makeCode(me.token);
    expect(await signOut(me.token, "current")).toMatchObject({ status: 409, body: { error: "last_device" } });
    expect(await keysOf(me.id)).toBe(1);
    // Nothing else happened either: the waiting code still works, also for the browser that left.
    expect((await claim(browser, code, "Back again")).status).toBe(200);
  });

  it("keeps one device when two sign each other out, or both leave, at the same moment", async () => {
    const me = await person();
    const a = me.token;
    let b = await link(a, "B");
    const list = await devices(a);
    const idA = list.find((d) => d.current).id;
    const idB = list.find((d) => !d.current).id;
    await Promise.all([signOut(a, idB), signOut(b, idA)]);
    expect(await keysOf(me.id)).toBe(1);

    const left = (await call("GET", "/v1/social/me", { token: a })).status === 200 ? a : b;
    b = await link(left, "Again");
    const both = await Promise.all([signOut(left, "current"), signOut(b, "current")]);
    expect(both.map((r) => r.status).filter((s) => s === 200)).toHaveLength(1);
    expect(await keysOf(me.id)).toBe(1);
  });

  it("leaves a signed-out device no way back: its waiting code and the push tokens go too", async () => {
    const me = await person();
    const rogue = await link(me.token, "Rogue");
    const code = await makeCode(rogue);
    await E.DB.prepare("INSERT INTO push_tokens (account_id, token, created_at) VALUES (?1, 'abc', 1)").bind(me.id).run();
    const id = (await devices(me.token)).find((d) => d.name === "Rogue").id;
    expect((await signOut(me.token, id)).status).toBe(200);
    expect((await claim(rogue, code)).status).toBe(404);
    expect((await claim(token(), code)).status).toBe(404);
    expect((await answer(call("POST", "/v1/social/links", { token: rogue }))).body).toEqual({ error: "no_account" });
    expect(await count("SELECT COUNT(*) AS n FROM push_tokens WHERE account_id = ?1", me.id)).toBe(0);
  });
});

describe("clean-up and storage", () => {
  it("deletes an account's codes and every device with it", async () => {
    const me = await person();
    const browser = await link(me.token);
    const code = await makeCode(browser);
    expect((await call("DELETE", "/v1/social/me", { token: browser })).status).toBe(200);
    expect(await codesOf(me.id)).toBe(0);
    expect(await keysOf(me.id)).toBe(0);
    expect((await call("GET", "/v1/social/me", { token: me.token })).status).toBe(404);
    expect((await claim(token(), code)).status).toBe(404);
  });

  it("drops expired codes in the cron and keeps live ones", async () => {
    const old = await person();
    const live = await person();
    await makeCode(old.token);
    const code = await makeCode(live.token);
    const now = Math.floor(Date.now() / 1000);
    await E.DB.prepare("UPDATE link_codes SET expires_at = ?2 WHERE account_id = ?1").bind(old.id, (now - 60) * 1000).run();
    await cleanupSocial(E, now);
    expect(await codesOf(old.id)).toBe(0);
    expect(await codesOf(live.id)).toBe(1);
    expect((await claim(token(), code)).status).toBe(200);
  });

  it("stores no key and no code in the clear, in any table", async () => {
    const me = await person();
    const browser = await link(me.token, "Safari on Mac");
    const code = await makeCode(me.token);
    await claim(token(), WRONG);
    const tables = await E.DB.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE '\\_cf%' ESCAPE '\\' AND name NOT LIKE 'sqlite%'").all<{ name: string }>();
    const names = tables.results.map((t) => t.name);
    for (const expected of ["account_keys", "accounts", "link_codes", "rate"]) expect(names).toContain(expected);
    let dump = "";
    for (const name of names) dump += JSON.stringify((await E.DB.prepare(`SELECT * FROM "${name}"`).all()).results);
    const bare = code.replace("-", "");
    for (const secret of [me.token, browser, code, bare, bare.toLowerCase(), WRONG, WRONG.replace("-", "")]) expect(dump).not.toContain(secret);
    // What is there instead: the key's SHA-256, and a hash of the code that needs FEED_SECRET to work out.
    expect(dump).toContain((await idForToken(browser))!);
    expect(dump).toContain(await linkCodeHash(SECRET, bare));
    expect(await linkCodeHash("another secret", bare)).not.toBe(await linkCodeHash(SECRET, bare));
  });
});
