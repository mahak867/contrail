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
    const on = setup({ FLIGHT_SOURCE: "aerodatabox" });
    expect(await (await on.send("/data/live/config")).json()).toMatchObject({ flights: { name: "AeroDataBox", needsKey: true } }); expect((await on.send("/data/live/flights?number=AI302&day=2026-12-24")).status).toBe(401); expect((await on.send("/data/live/flights?number=../x&day=2026-12-24")).status).toBe(400);
  });
});
