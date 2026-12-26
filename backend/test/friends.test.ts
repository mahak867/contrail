// Friends, invites and comparing totals (src/friends.ts, migrations/0014_friends.sql), above all who can't see what.
import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import type { Env } from "../src/env";
import { cleanCard } from "../src/friends";

const BASE = "https://keepsky.example.workers.dev";
const E = env as unknown as Env;
let counter = 0x9000, address = 0;

async function call(method: string, path: string, token?: string, body?: unknown, e: Env = E): Promise<{ status: number; body: any }> {
  address++;
  const headers: Record<string, string> = { "cf-connecting-ip": `10.9.${address >> 8}.${address & 255}` };
  if (token) headers.authorization = `Bearer ${token}`;
  if (body !== undefined) headers["content-type"] = "application/json";
  const r = await handleFetch(new Request(BASE + "/v1/social" + path, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) }), e);
  return { status: r.status, body: await r.json() };
}
interface P { token: string; id: string }
async function person(name = "Sky Watcher"): Promise<P> {
  const token = (++counter).toString(16).padStart(8, "0").repeat(8);
  const r = await call("PUT", "/me", token, { displayName: name });
  expect(r.status).toBe(200);
  return { token, id: r.body.account.id };
}
const card = (flights = 10, countries = ["India", "Singapore"], year = 2026) => ({
  all: { flights, km: flights * 1000, hours: flights * 2, countries: countries.length, airports: 5, longestKm: 6731 },
  year: { year, flights: Math.min(1, flights), km: Math.min(1000, flights * 1000), hours: Math.min(2, flights * 2), countries: 1, airports: 2, longestKm: 1000 }, countries,
});
const invite = async (p: P): Promise<string> => (await call("POST", "/friends/invite", p.token)).body.invite.code;
const list = async (p: P) => (await call("GET", "/friends", p.token)).body;
async function friends(a: P, b: P): Promise<void> {
  await call("POST", "/friends/requests", b.token, { code: await invite(a), via: "link" });
  expect((await call("PUT", `/friends/requests/${b.id}`, a.token)).status).toBe(200);
}
const agree = (a: P, b: P, c: unknown = card(), e?: Env) => call("PUT", `/friends/${b.id}/compare`, a.token, { card: c }, e);
const compare = (a: P, b: P) => call("GET", `/friends/${b.id}/compare`, a.token);
const cards = async (p: P) => (await E.DB.prepare("SELECT COUNT(*) AS n FROM compare_cards WHERE account_id = ?1").bind(p.id).first<{ n: number }>())!.n;

describe("connecting", () => {
  it("adds nobody before the code's owner says yes, then both follow each other", async () => {
    const a = await person("Asha Rao"), b = await person("Bilal Khan"), code = await invite(a);
    expect(code).toMatch(/^[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$/);
    expect((await call("GET", "/friends", a.token)).body.invite.url).toMatch(new RegExp(`^https://.+/f/${code.replace("-", "")}$`));
    expect((await call("GET", `/friends/invites/${code}`, b.token)).body).toMatchObject({ person: { id: a.id, displayName: "Asha Rao" }, friends: false });
    expect((await call("POST", "/friends/requests", b.token, { code: code.toLowerCase(), via: "code" })).body).toEqual({ state: "asked" });
    expect(await list(b)).toMatchObject({ friends: [], requests: [] });
    expect(await list(a)).toMatchObject({ friends: [], requests: [{ id: b.id, displayName: "Bilal Khan", via: "code" }] });
    expect((await call("PUT", `/friends/requests/${b.id}`, a.token)).body).toEqual({ friends: true });
    expect((await list(a)).friends).toMatchObject([{ id: b.id, comparing: "off", totals: null }]);
    expect((await list(b)).friends).toMatchObject([{ id: a.id, comparing: "off", totals: null }]);
    expect((await list(a)).requests).toEqual([]);
  });
  it("counts two people who already follow each other as friends, and one-way follows not", async () => {
    const a = await person(), b = await person();
    await call("PUT", `/follows/${b.id}`, a.token);
    expect((await list(a)).friends).toEqual([]);
    await call("PUT", `/follows/${a.id}`, b.token);
    expect((await list(a)).friends).toHaveLength(1);
    await call("DELETE", `/follows/${b.id}`, a.token);
    expect((await list(b)).friends).toEqual([]);
  });
  it("accepts nobody who never asked", async () => {
    const a = await person(), b = await person();
    expect((await call("PUT", `/friends/requests/${b.id}`, a.token)).status).toBe(404);
    expect((await list(b)).friends).toEqual([]);
  });
  it("declines quietly, and connects at once when each used the other's code", async () => {
    const a = await person(), b = await person(), code = await invite(a);
    await call("POST", "/friends/requests", b.token, { code, via: "link" });
    await call("DELETE", `/friends/requests/${b.id}`, a.token);
    expect((await list(a)).requests).toEqual([]);
    await call("POST", "/friends/requests", b.token, { code, via: "link" });
    expect((await call("POST", "/friends/requests", a.token, { code: await invite(b), via: "code" })).body).toEqual({ state: "friends" });
    expect((await list(b)).friends).toHaveLength(1);
  });
  it("gives one answer for wrong, replaced and expired codes and for blocked people", async () => {
    const a = await person(), b = await person(), old = await invite(a), code = await invite(a);
    const gone = { status: 404, body: { error: "invite_invalid" } };
    for (const c of ["ABCD-2345", "x", old]) expect(await call("GET", `/friends/invites/${c}`, b.token)).toMatchObject(gone);
    expect((await call("GET", `/friends/invites/${code}`, b.token)).status).toBe(200);
    await call("PUT", `/blocks/${b.id}`, a.token);
    expect(await call("GET", `/friends/invites/${code}`, b.token)).toMatchObject(gone);
    expect(await call("POST", "/friends/requests", b.token, { code, via: "link" })).toMatchObject(gone);
    const c = await person();
    await E.DB.prepare("UPDATE friend_invites SET expires_at = 1 WHERE account_id = ?1").bind(a.id).run();
    expect(await call("GET", `/friends/invites/${code}`, c.token)).toMatchObject(gone);
    expect((await call("GET", `/friends/invites/${await invite(c)}`, c.token)).body.error).toBe("own_invite");
  });
  it("needs an account", async () => {
    expect(await call("GET", "/friends", "f".repeat(64))).toMatchObject({ status: 403, body: { error: "no_account" } });
  });
});

describe("comparing", () => {
  it("shows no number until both said yes, then the same to both", async () => {
    const a = await person(), b = await person();
    await friends(a, b);
    expect((await agree(a, b, card(48, ["India", "Sri Lanka", "Singapore"]))).body).toEqual({ comparing: "asked" });
    expect((await list(b)).friends).toMatchObject([{ comparing: "asks", totals: null }]);
    expect((await list(a)).friends).toMatchObject([{ comparing: "asked", totals: null }]);
    for (const [x, y] of [[a, b], [b, a]] as const) expect(await compare(x, y)).toMatchObject({ status: 404, body: { error: "not_comparing" } });
    // Asking twice isn't a second yes.
    expect((await agree(a, b)).body).toEqual({ comparing: "asked" });
    expect((await agree(b, a, card(62, ["Singapore", "India", "Qatar"]))).body).toEqual({ comparing: "on" });
    const mine = (await compare(a, b)).body, theirs = (await compare(b, a)).body;
    expect(mine).toMatchObject({ friend: { id: b.id }, year: 2026, me: { all: { flights: 10 } }, them: { all: { flights: 62 } }, bothBeenTo: ["India", "Singapore"] });
    expect(theirs.me).toEqual(mine.them);
    // The other person's own countries don't come along, only the shared ones.
    expect(JSON.stringify(mine)).not.toContain("Qatar");
    expect((await list(a)).friends).toMatchObject([{ comparing: "on", totals: { flights: 62 } }]);
  });
  it("only with a friend", async () => {
    const a = await person(), b = await person();
    expect((await agree(a, b)).status).toBe(404);
    await call("PUT", `/follows/${b.id}`, a.token);
    expect((await agree(a, b)).status).toBe(404);
    expect(await cards(a)).toBe(0);
  });
  it.each([
    ["stopping", (a: P, b: P) => call("DELETE", `/friends/${b.id}/compare`, a.token)],
    ["the friend stopping", (a: P, b: P) => call("DELETE", `/friends/${a.id}/compare`, b.token)],
    ["unfollowing", (a: P, b: P) => call("DELETE", `/follows/${b.id}`, a.token)],
    ["blocking", (a: P, b: P) => call("PUT", `/blocks/${b.id}`, a.token)],
    ["deleting the account", (_: P, b: P) => call("DELETE", "/me", b.token)],
  ])("%s ends it for both and deletes the totals", async (_, end) => {
    const a = await person(), b = await person();
    await friends(a, b); await agree(a, b); await agree(b, a);
    expect((await compare(a, b)).status).toBe(200);
    await end(a, b);
    expect((await compare(a, b)).status).toBe(404);
    expect(await cards(a) + await cards(b)).toBe(0);
  });
  it("keeps a person's totals while they still compare with someone else", async () => {
    const a = await person(), b = await person(), c = await person();
    await friends(a, b); await friends(a, c);
    await agree(a, b); await agree(b, a); await agree(a, c); await agree(c, a);
    await call("DELETE", `/friends/${b.id}/compare`, a.token);
    expect((await compare(c, a)).status).toBe(200);
    expect([await cards(a), await cards(b)]).toEqual([1, 0]);
    // Friends of one friend see nothing of each other.
    expect((await compare(b, c)).status).toBe(404);
  });
  it("hides a suspended friend", async () => {
    const a = await person(), b = await person();
    await friends(a, b); await agree(a, b); await agree(b, a);
    await E.DB.prepare("UPDATE accounts SET status = 'banned' WHERE account_id = ?1").bind(b.id).run();
    expect((await compare(a, b)).status).toBe(404);
    expect((await list(a)).friends).toEqual([]);
  });
  it("takes new totals only while comparing, and only from the device whose flights they are", async () => {
    const a = await person(), b = await person(), put = (t: string, n: number) => call("PUT", "/friends/card", t, { card: card(n) });
    expect((await put(a.token, 5)).body).toEqual({ saved: false });
    await friends(a, b); await agree(a, b); await agree(b, a);
    expect((await put(a.token, 11)).body).toEqual({ saved: true });
    const other = (++counter).toString(16).padStart(8, "0").repeat(8), code = (await call("POST", "/links", a.token)).body.code;
    expect((await call("POST", "/links/claim", other, { code, name: "Empty browser" })).status).toBe(200);
    expect((await put(other, 0)).body).toEqual({ saved: false });
    expect((await compare(b, a)).body.them.all.flights).toBe(11);
    await call("DELETE", "/links/current", a.token);
    expect((await put(other, 12)).body).toEqual({ saved: true });
  });
  it("leaves the year open for a friend who hasn't opened the app since New Year", async () => {
    const a = await person(), b = await person();
    await friends(a, b); await agree(a, b, card(9, ["India"], 2027)); await agree(b, a);
    expect((await compare(a, b)).body).toMatchObject({ year: 2027, me: { year: { flights: 1 } }, them: { year: null } });
  });
  it("lets only totals and country names in", () => {
    const c = cleanCard({ ...card(), flights: [{ number: "AI 302" }], all: { ...card().all, seat: "32A" } });
    expect(JSON.stringify(c)).not.toMatch(/AI 302|32A/);
    const bad: unknown[] = [null, {}, { ...card(), countries: ["https://x.example"] }, { ...card(), all: { ...card().all, km: -1 } }, { ...card(), all: { ...card().all, hours: "9" } }, { ...card(1), year: { ...card().year, flights: 5 } }, { ...card(), countries: ["India", "Singapore", "Peru"] }];
    for (const x of bad) expect(() => cleanCard(x)).toThrow();
    expect(cleanCard(card(1, ["Côte d’Ivoire", "Cote d'Ivoire", "Congo (Kinshasa)"])).countries).toHaveLength(3);
  });
});

describe("Premium", () => {
  it("asks for it only to start a comparison, and only once plans are on", async () => {
    const a = await person(), b = await person();
    await friends(a, b);
    expect((await list(a)).mayAsk).toBe(true);
    await E.DB.prepare("ALTER TABLE accounts ADD COLUMN premium_until INTEGER NOT NULL DEFAULT 0").run().catch(() => undefined);
    const live = { ...E, PLAN_MODE: "live" } as Env;
    expect((await call("GET", "/friends", a.token, undefined, live)).body.mayAsk).toBe(false);
    expect(await agree(a, b, card(), live)).toMatchObject({ status: 402, body: { error: "premium_needed" } });
    await E.DB.prepare("UPDATE accounts SET premium_until = 4102444800 WHERE account_id = ?1").bind(a.id).run();
    expect((await agree(a, b, card(), live)).body).toEqual({ comparing: "asked" });
    // The friend has no Premium and needs none.
    expect((await agree(b, a, card(), live)).body).toEqual({ comparing: "on" });
  });
});
