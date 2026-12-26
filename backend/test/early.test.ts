// The early access list (src/early.ts, migrations/0013_early_access.sql and 0015_early_plan.sql).
import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import { EARLY_TTL, cleanEmail, cleanupEarly } from "../src/early";
import type { Env } from "../src/env";
import { cleanup } from "../src/poller";

const E = env as unknown as Env;
const BASE = "https://keepsky.example.workers.dev";
let address = 0;
async function call(method: string, path: string, body?: unknown, opts: { key?: string; ip?: string; e?: Env } = {}): Promise<{ status: number; body: any; headers: Headers }> {
  address++;
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.9.${address >> 8}.${address & 255}` };
  if (opts.key) headers.authorization = `Bearer ${opts.key}`;
  if (body !== undefined) headers["content-type"] = "application/json";
  const r = await handleFetch(new Request(BASE + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) }), opts.e ?? E);
  return { status: r.status, body: await r.json(), headers: r.headers };
}
const join = (body: unknown, opts = {}) => call("POST", "/v1/early", body, opts);
const rows = async () => (await env.DB.prepare("SELECT * FROM early_access ORDER BY email").all()).results;

beforeEach(async () => { await env.DB.batch([env.DB.prepare("DELETE FROM early_access"), env.DB.prepare("DELETE FROM rate")]); });

describe("joining", () => {
  it("keeps one row for an email, whatever its capitals, and nothing about the network", async () => {
    expect(await join({ email: " Asha@Example.com " })).toMatchObject({ status: 200, body: { ok: true } });
    expect(await join({ email: "asha@example.com" })).toMatchObject({ status: 200, body: { ok: true } });
    const all = await rows();
    expect(all).toHaveLength(1);
    expect(Object.keys(all[0]).sort()).toEqual(["created_at", "currency", "email", "plan", "price"]);
    expect(all[0]).toMatchObject({ email: "asha@example.com", plan: "free", price: null, currency: null });
  });
  it("takes the price answer afterwards, once", async () => {
    await join({ email: "asha@example.com" });
    await join({ email: "asha@example.com", price: "mid", currency: "INR" });
    await join({ email: "asha@example.com", price: "free", currency: "USD" });
    await join({ email: "asha@example.com" });
    expect(await rows()).toMatchObject([{ price: "mid", currency: "INR" }]);
    await join({ email: "ben@example.com", price: "free", currency: "USD" });
    expect((await rows())[1]).toMatchObject({ price: "free", currency: null });
  });
  it("keeps the version someone picked, and lets free move to premium but never back", async () => {
    await join({ email: "asha@example.com", plan: "free", price: "low", currency: "INR" });
    await join({ email: "ben@example.com", plan: "premium" });
    expect(await rows()).toMatchObject([{ plan: "free" }, { plan: "premium", price: null }]);
    await join({ email: "ASHA@example.com", plan: "premium" });
    await join({ email: "ben@example.com", plan: "free" }); await join({ email: "ben@example.com" });
    await join({ email: "ben@example.com", price: "mid", currency: "USD" });
    expect(await rows()).toMatchObject([{ plan: "premium", price: "low", currency: "INR" }, { plan: "premium", price: "mid", currency: "USD" }]);
    // Going back is leaving and joining again.
    await call("POST", "/v1/early/remove", { email: "ben@example.com" }); await join({ email: "ben@example.com", plan: "free" });
    expect((await rows())[1]).toMatchObject({ plan: "free", price: null });
    for (const plan of ["gold", "", 1, {}]) expect((await join({ email: "cy@example.com", plan })).body).toEqual({ error: "bad_plan" });
    expect(await rows()).toHaveLength(2);
  });
  it("refuses what isn't an email or an answer", async () => {
    for (const email of ["", "asha", "asha@", "@example.com", "a b@example.com", "a@example", "a..b@example.com", "a.@example.com", "=1+1@example.com", "+a@example.com", 'a"b@example.com', "a,b@example.com", "a@exa_mple.com", "a@-x.com", `${"a".repeat(65)}@example.com`, 7, null]) expect((await join({ email })).body, String(email)).toEqual({ error: "bad_email" });
    for (const extra of [{ price: "999" }, { price: "mid" }, { price: "mid", currency: "EUR" }, { price: { a: 1 } }]) expect((await join({ email: "asha@example.com", ...extra })).body).toEqual({ error: "bad_price" });
    expect(await rows()).toEqual([]);
    for (const ok of ["o'neil+trips@mail.example.co.in", "a_b-c@xn--bcher-kva.example", "1@example.com"]) expect(cleanEmail(ok)).toBe(ok);
  });
  it("tells a program that filled in the hidden field that it worked, and keeps nothing", async () => {
    expect((await join({ email: "bot@example.com", nickname: "x" })).body).toEqual({ ok: true });
    expect(await rows()).toEqual([]);
    expect((await join({ email: "asha@example.com", nickname: "" })).status).toBe(200);
    expect(await rows()).toHaveLength(1);
  });
  it("slows down one network, and everyone together", async () => {
    const e = { ...E, RATE_EARLY_JOINS_PER_HOUR_PER_IP: "3" } as Env, ip = "2001:db8:1:2::1";
    for (let i = 0; i < 3; i++) expect((await join({ email: `p${i}@example.com` }, { e, ip })).status).toBe(200);
    const r = await join({ email: "p4@example.com" }, { e, ip: "2001:db8:1:2::ffff" });
    expect(r.status).toBe(429); expect(Number(r.headers.get("retry-after"))).toBeGreaterThan(0);
    expect((await join({ email: "p5@example.com" }, { e })).status).toBe(200);
    expect((await join({ email: "p6@example.com" }, { e: { ...E, RATE_EARLY_JOINS_PER_HOUR: "4" } as Env })).status).toBe(429);
  });
  it("refuses other websites", async () => {
    const r = await handleFetch(new Request(`${BASE}/v1/early`, { method: "POST", headers: { origin: "https://evil.example", "content-type": "application/json" }, body: "{}" }), E);
    expect(r.status).toBe(403);
  });
});

describe("removing", () => {
  it("takes the email off and answers the same for one that was never there", async () => {
    await join({ email: "asha@example.com" }); await join({ email: "ben@example.com" });
    const gone = await call("POST", "/v1/early/remove", { email: "ASHA@example.com" }), never = await call("POST", "/v1/early/remove", { email: "nobody@example.com" });
    expect([gone.status, gone.body]).toEqual([never.status, never.body]);
    expect(await rows()).toMatchObject([{ email: "ben@example.com" }]);
  });
});

describe("the owner's list", () => {
  it("opens only with the owner's key", async () => {
    await join({ email: "asha@example.com" });
    for (const key of [undefined, "a".repeat(64), E.MOD_TOKEN]) { const r = await call("GET", "/v1/early/list", undefined, { key }); expect(r.status).toBe(401); expect(JSON.stringify(r.body)).not.toContain("asha"); }
    expect((await call("GET", "/v1/early/list", undefined, { key: E.EARLY_LIST_KEY, e: { ...E, EARLY_LIST_KEY: undefined } })).status).toBe(404);
    expect((await call("GET", "/v1/early/list", undefined, { key: "short", e: { ...E, EARLY_LIST_KEY: "short" } })).status).toBe(401);
  });
  it("counts people and answers, newest first", async () => {
    await env.DB.batch([["a", "mid", "INR", 10], ["b", "mid", "INR", 30], ["c", "free", null, 20], ["d", null, null, 40]].map(([n, p, c, t]) => env.DB.prepare("INSERT INTO early_access (email, price, currency, created_at) VALUES (?1, ?2, ?3, ?4)").bind(`${n}@example.com`, p, c, t)));
    await join({ email: "a@example.com", plan: "premium" });
    const { body } = await call("GET", "/v1/early/list", undefined, { key: E.EARLY_LIST_KEY });
    expect(body.plans).toEqual({ free: 3, premium: 1 });
    expect(body.count).toBe(4);
    expect(body.people.map((p: any) => p.email[0])).toEqual(["d", "b", "c", "a"]);
    expect(body.people[1]).toEqual({ email: "b@example.com", plan: "free", price: "mid", currency: "INR", joinedAt: 30 });
    expect(body.answers).toContainEqual({ price: "mid", currency: "INR", people: 2 });
  });
});

describe("clean-up", () => {
  it("deletes an email after its year, in the hourly run", async () => {
    const now = 2_000_000_000;
    await env.DB.batch([["old", now - EARLY_TTL - 1], ["new", now - EARLY_TTL + 60]].map(([n, t]) => env.DB.prepare("INSERT INTO early_access (email, created_at) VALUES (?1, ?2)").bind(`${n}@example.com`, t)));
    await cleanup(E, now, true);
    expect(await rows()).toMatchObject([{ email: "new@example.com" }]);
  });
  it("carries on when the table isn't there yet", async () => {
    await env.DB.prepare("ALTER TABLE early_access RENAME TO early_away").run();
    expect(await cleanupEarly(E, 2_000_000_000)).toBe(false);
    await env.DB.prepare("ALTER TABLE early_away RENAME TO early_access").run();
  });
});
