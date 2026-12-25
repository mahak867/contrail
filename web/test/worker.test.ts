// @vitest-environment node
import { describe, expect, it } from "vitest";
import worker, { readKey, type Env } from "../worker/index";

const SITE = "https://contrail.example";
const KEY = "a".repeat(64);
function setup(vars: Partial<Env> = {}, answer: (r: Request) => Response = () => new Response("{}")) {
  const seen: Request[] = [], later: Promise<unknown>[] = [];
  const env = { ...vars, BACKEND: { fetch: async (i: Request | string, o?: RequestInit) => { const r = new Request(i, o); seen.push(r); return answer(r); } } } as unknown as Env;
  const ctx = { waitUntil: (p: Promise<unknown>) => later.push(p) } as unknown as ExecutionContext;
  const send = (path: string, init: RequestInit & { headers?: Record<string, string> } = {}) => worker.fetch(new Request(SITE + path, init) as never, env, ctx);
  return { seen, send, settle: () => Promise.all(later) };
}
const ours = { origin: SITE };

describe("the web Worker", () => {
  it("adds this browser's key from its cookie and hides everything about the browser", async () => {
    const w = setup();
    await w.send("/v1/social/me", { headers: { cookie: `x=1; __Host-contrail=${KEY}`, referer: `${SITE}/feed`, "cf-connecting-ip": "203.0.113.9" } });
    const h = w.seen[0]!.headers;
    expect(h.get("authorization")).toBe(`Bearer ${KEY}`); expect(h.get("cookie")).toBeNull(); expect(h.get("origin")).toBeNull(); expect(h.get("referer")).toBeNull(); expect(h.get("cf-connecting-ip")).toBe("203.0.113.9");
  });
  it("leaves a request's own key alone, as sync sends its own", async () => { const w = setup(); await w.send("/v1/sync", { headers: { cookie: `__Host-contrail=${KEY}`, authorization: "Bearer sync" } }); expect(w.seen[0]!.headers.get("authorization")).toBe("Bearer sync"); });
  it("refuses other websites, and any change without an Origin", async () => {
    const w = setup();
    for (const [path, init] of [["/v1/social/me", { headers: { origin: "https://evil.example" } }], ["/v1/social/me", { headers: { "sec-fetch-site": "cross-site" } }], ["/v1/social/me", { method: "DELETE" }], ["/session", { method: "POST", headers: { origin: "null" } }]] as const) expect((await w.send(path, init as never)).status).toBe(403);
    expect(w.seen).toHaveLength(0);
  });
  it("keeps the moderator's, helper's and payment routes out of the browser", async () => { const w = setup(); for (const p of ["/v1/mod/queue", "/v1/jobs/lease", "/v1/pay/stripe"]) expect((await w.send(p)).status).toBe(404); expect(w.seen).toHaveLength(0); });
  it("lets the owner's view reach its four moderation routes with the key it was given, and nothing more", async () => {
    const own = { authorization: "Bearer owner-key" }, cookie = `__Host-contrail=${KEY}`;
    const w = setup({}, () => new Response("{}", { headers: { "cache-control": "no-store" } }));
    const get = await w.send("/v1/mod/queue?limit=50", { headers: { ...own, cookie, "sec-fetch-site": "same-origin" } });
    expect(get.status).toBe(200); expect(get.headers.get("cache-control")).toBe("no-store");
    await w.send("/v1/mod/photo?post=abc", { headers: own });
    for (const p of ["/v1/mod/review", "/v1/mod/suspend"]) await w.send(p, { method: "POST", headers: { ...ours, ...own, cookie } });
    expect(w.seen.map((r) => `${r.method} ${new URL(r.url).pathname}${new URL(r.url).search}`)).toEqual(["GET /v1/mod/queue?limit=50", "GET /v1/mod/photo?post=abc", "POST /v1/mod/review", "POST /v1/mod/suspend"]);
    for (const r of w.seen) { expect(r.headers.get("authorization")).toBe("Bearer owner-key"); expect(r.headers.get("cookie")).toBeNull(); expect(r.headers.get("origin")).toBeNull(); }
  });
  it("never uses this browser's cookie for a moderation route, and keeps the rest closed whatever the key", async () => {
    const w = setup(), cookie = `__Host-contrail=${KEY}`, own = { authorization: "Bearer owner-key" };
    for (const [path, method, headers] of [
      ["/v1/mod/queue", "GET", { cookie }], ["/v1/mod/review", "POST", { ...ours, cookie }], ["/v1/mod/queue", "GET", { authorization: "Bearer " }], ["/v1/mod/queue", "GET", { authorization: "Basic abc" }],
      ["/v1/mod/queue", "POST", { ...ours, ...own }], ["/v1/mod/review", "GET", own], ["/v1/mod/", "GET", own], ["/v1/mod/queue/", "GET", own], ["/v1/mod/stats", "GET", own], ["/v1/jobs/claim", "POST", { ...ours, ...own }], ["/v1/jobs/stats", "GET", own],
    ] as [string, string, Record<string, string>][]) expect((await w.send(path, { method, headers })).status, `${method} ${path}`).toBe(404);
    for (const [path, init] of [["/v1/mod/queue", { headers: { ...own, origin: "https://evil.example" } }], ["/v1/mod/queue", { headers: { ...own, "sec-fetch-site": "cross-site" } }], ["/v1/mod/review", { method: "POST", headers: own }]] as const) expect((await w.send(path, init as never)).status).toBe(403);
    expect(w.seen).toHaveLength(0);
  });
  it("makes one key, in a cookie scripts can't read, and keeps it", async () => {
    const w = setup(), first = await w.send("/session", { method: "POST", headers: ours }), c = first.headers.get("set-cookie")!;
    expect(c).toMatch(/^__Host-contrail=[0-9a-f]{64}; Path=\/; HttpOnly; SameSite=Strict; Max-Age=\d+; Secure$/); expect(await first.text()).not.toMatch(/[0-9a-f]{64}/);
    const again = await w.send("/session", { method: "POST", headers: { ...ours, cookie: `__Host-contrail=${KEY}` } }); expect(again.headers.get("set-cookie")).toContain(KEY);
    expect(readKey(new Request(SITE, { headers: { cookie: "__Host-contrail=nope" } }) as never, new URL(SITE))).toBeNull();
  });
  it("joins an account with a new key only when the code is right, and takes the old key off its account", async () => {
    const bad = setup({}, () => new Response('{"error":"link_code_invalid"}', { status: 404 })), r = await bad.send("/session/link", { method: "POST", headers: { ...ours, cookie: `__Host-contrail=${KEY}` }, body: "{}" });
    expect(r.status).toBe(404); expect(r.headers.get("set-cookie")).toBeNull();
    const w = setup({}, () => new Response('{"account":{}}')), ok = await w.send("/session/link", { method: "POST", headers: { ...ours, cookie: `__Host-contrail=${KEY}` }, body: '{"code":"K7QM-3XVD"}' });
    await w.settle();
    const next = /=([0-9a-f]{64})/.exec(ok.headers.get("set-cookie")!)![1]!;
    expect(next).not.toBe(KEY); expect(w.seen[0]!.headers.get("authorization")).toBe(`Bearer ${next}`); expect(await w.seen[0]!.text()).toBe('{"code":"K7QM-3XVD"}');
    expect([w.seen[1]!.method, new URL(w.seen[1]!.url).pathname, w.seen[1]!.headers.get("authorization")]).toEqual(["DELETE", "/v1/social/links/current", `Bearer ${KEY}`]);
  });
  it("opens shared pages and photos to anyone with the link, without this browser's key", async () => { const w = setup(); await w.send("/s/abc", { headers: { cookie: `__Host-contrail=${KEY}`, "sec-fetch-site": "cross-site" } }); expect(w.seen[0]!.headers.get("authorization")).toBeNull(); });
  it("says live data is off until a source is chosen", async () => {
    const w = setup(); expect(await (await w.send("/data/live/config")).json()).toEqual({ flights: null, planes: null }); expect((await w.send("/data/live/flights?number=AI302&day=2026-12-24")).status).toBe(501); expect((await w.send("/data/live/planes?lat=1&lon=1")).status).toBe(501);
    const on = setup({ FLIGHT_SOURCE: "aerodatabox" }), mine = { headers: { cookie: `__Host-contrail=${KEY}` } };
    expect(await (await on.send("/data/live/config")).json()).toMatchObject({ flights: { name: "AeroDataBox", needsKey: true } }); expect((await on.send("/data/live/flights?number=AI302&day=2026-12-24", mine)).status).toBe(401); expect((await on.send("/data/live/flights?number=../x&day=2026-12-24", mine)).status).toBe(400);
  });
  it("never spends the shared key on a script, or without a limit", async () => {
    const q = "/data/live/flights?number=AI302&day=2026-12-24", mine = { headers: { cookie: `__Host-contrail=${KEY}`, "cf-connecting-ip": "203.0.113.9" } }, asked: string[] = [];
    const over = setup({ FLIGHT_SOURCE: "aerodatabox", FLIGHT_SOURCE_KEY: "k".repeat(20), LIVE_LIMIT: { limit: async (o) => { asked.push(o.key); return { success: false }; } } });
    expect(await (await over.send(q)).json()).toEqual({ error: "no_session" }); expect((await over.send(q, mine)).status).toBe(429); expect(asked).toEqual(["203.0.113.9"]);
    const open = setup({ FLIGHT_SOURCE: "aerodatabox", FLIGHT_SOURCE_KEY: "k".repeat(20) });
    expect(await (await open.send(q, mine)).json()).toEqual({ error: "needs_key" }); expect(await (await open.send("/data/live/config")).json()).toMatchObject({ flights: { needsKey: true } });
  });
  it("deletes the old account only after the code has worked, and never the account it just joined", async () => {
    const link = (answer: (r: Request) => Response) => { const w = setup({}, answer); return { w, go: () => w.send("/session/link", { method: "POST", headers: { ...ours, cookie: `__Host-contrail=${KEY}` }, body: '{"code":"K7QM-3XVD","name":"Safari","deleteOld":true}' }) }; };
    const deletes = (w: ReturnType<typeof setup>) => w.seen.filter((r) => r.method === "DELETE").map((r) => new URL(r.url).pathname);
    const me = (id: string) => new Response(JSON.stringify({ account: { id } }));
    const bad = link((r) => (r.method === "GET" ? me("old") : new Response('{"error":"link_code_invalid"}', { status: 404 }))); expect((await bad.go()).status).toBe(404); await bad.w.settle(); expect(deletes(bad.w)).toEqual([]);
    const good = link((r) => me(r.method === "GET" ? "old" : "phone")); expect(await (await good.go()).json()).toMatchObject({ account: { id: "phone" }, oldDeleted: true }); await good.w.settle(); expect(deletes(good.w)).toEqual(["/v1/social/me"]);
    expect(await good.w.seen.find((r) => r.method === "POST")!.text()).toBe('{"code":"K7QM-3XVD","name":"Safari"}');
    const same = link(() => me("phone")); await same.go(); await same.w.settle(); expect(deletes(same.w)).toEqual(["/v1/social/links/current"]);
  });
});
