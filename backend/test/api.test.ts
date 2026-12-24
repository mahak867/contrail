import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { MAX_BLOB, handleFetch } from "../src/api";
import { idForToken, toBase64 } from "../src/crypto";
import type { Env } from "../src/env";

const BASE = "https://contrail.example.workers.dev";
const TOKEN = "a".repeat(64);
const OTHER = "b".repeat(64);
const blob = toBase64(crypto.getRandomValues(new Uint8Array(64)));

let ipCounter = 0;
function call(method: string, path: string, opts: { token?: string | null; body?: unknown; headers?: Record<string, string>; ip?: string; e?: Env } = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.0.0.${++ipCounter % 250}`, ...opts.headers };
  if (opts.token !== null) headers.authorization = `Bearer ${opts.token ?? TOKEN}`;
  let body: string | undefined;
  if (opts.body !== undefined) {
    body = typeof opts.body === "string" ? opts.body : JSON.stringify(opts.body);
    headers["content-type"] ??= "application/json";
  }
  return handleFetch(new Request(BASE + path, { method, headers, body }), opts.e ?? (env as Env));
}

describe("info and the closed door", () => {
  it("describes the features without auth", async () => {
    const r = await call("GET", "/v1/info", { token: null });
    expect(r.status).toBe(200);
    expect(r.headers.get("access-control-allow-origin")).toBeNull();
    expect(r.headers.get("cache-control")).toBe("no-store");
    expect(await r.json()).toEqual({
      api: 1,
      features: { sync: true, watch: true, watchNeedsKey: true, email: true, share: true, social: true, socialPhotos: "r2", socialJobs: true, socialActivity: true, socialPush: false, plans: "off", payments: [] },
      email: { local: "trips", domain: "example.com" },
    });
  });

  it("turns email off when no domain is set", async () => {
    const r = await call("GET", "/v1/info", { token: null, e: { ...(env as Env), EMAIL_DOMAIN: "" } });
    expect(((await r.json()) as any).features.email).toBe(false);
  });

  it("refuses browsers and preflights", async () => {
    expect((await call("GET", "/v1/info", { headers: { origin: "https://evil.example" } })).status).toBe(403);
    expect((await call("OPTIONS", "/v1/sync")).status).toBe(405);
  });

  it("needs a well-formed token", async () => {
    expect((await call("GET", "/v1/sync", { token: null })).status).toBe(401);
    expect((await call("GET", "/v1/sync", { token: "short" })).status).toBe(401);
    expect((await call("GET", "/v1/sync", { token: "A".repeat(64) })).status).toBe(401);
    expect((await call("GET", "/nope")).status).toBe(404);
  });
});

describe("sync", () => {
  it("creates, reads and updates with compare-and-swap", async () => {
    expect(await (await call("GET", "/v1/sync")).json()).toEqual({ version: 0, updatedAt: null, blob: null });
    const created = await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob } });
    expect(created.status).toBe(200);
    expect(((await created.json()) as any).version).toBe(1);

    // A second device that also thinks it is first loses and gets the current copy.
    const stale = await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob: toBase64(new Uint8Array(40)) } });
    expect(stale.status).toBe(409);
    expect(await stale.json()).toMatchObject({ error: "conflict", version: 1, blob });

    const next = await call("PUT", "/v1/sync", { body: { baseVersion: 1, blob } });
    expect(((await next.json()) as any).version).toBe(2);
    expect(((await (await call("GET", "/v1/sync")).json()) as any).version).toBe(2);
    // Another key sees nothing.
    expect(((await (await call("GET", "/v1/sync", { token: OTHER })).json()) as any).version).toBe(0);
  });

  it("stores only an opaque id derived from the token", async () => {
    await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob } });
    const rows = await env.DB.prepare("SELECT id FROM sync_docs").all<{ id: string }>();
    expect(rows.results.map((r) => r.id)).toContain(await idForToken(TOKEN));
    expect(rows.results.map((r) => r.id)).not.toContain(TOKEN);
  });

  it("caps sizes and checks input", async () => {
    expect((await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob: "A".repeat(MAX_BLOB + 4) } })).status).toBe(400);
    expect((await call("PUT", "/v1/sync", { body: "x".repeat(MAX_BLOB + 10_000) })).status).toBe(413);
    expect((await call("PUT", "/v1/sync", { body: { baseVersion: -1, blob } })).status).toBe(400);
    expect((await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob: "AAAA" } })).status).toBe(400);
    expect((await call("PUT", "/v1/sync", { body: "{nope" })).status).toBe(400);
    expect((await call("PUT", "/v1/sync", { body: "{}", headers: { "content-type": "text/plain" } })).status).toBe(415);
  });
});

describe("watching flights and the feed", () => {
  it("registers flights and returns their cached status", async () => {
    const now = Math.floor(Date.now() / 1000);
    const r = await call("PUT", "/v1/watch", { body: { flights: [{ key: "ua 841|2030-01-15", dep: now + 3600, arr: now + 9 * 3600 }] } });
    expect(await r.json()).toEqual({ watching: ["UA841|2030-01-15"] });

    let feed = (await (await call("GET", "/v1/feed?since=0")).json()) as any;
    expect(feed.statuses).toEqual([]);
    expect(feed.inbox).toBe(0);

    await env.DB.prepare("UPDATE statuses SET data = ?1, fetched_at = ?2, changed_at = ?2 WHERE fkey = ?3").bind('[{"number":"UA 841"}]', 5000, "UA841|2030-01-15").run();
    feed = (await (await call("GET", "/v1/feed?since=0")).json()) as any;
    expect(feed.statuses).toEqual([{ key: "UA841|2030-01-15", fetchedAt: 5000, changedAt: 5000, data: '[{"number":"UA 841"}]' }]);
    // Nothing newer than what the device already has.
    feed = (await (await call("GET", "/v1/feed?since=5000")).json()) as any;
    expect(feed.statuses).toEqual([]);
    // Another key doesn't see flights it didn't register.
    feed = (await (await call("GET", "/v1/feed?since=0", { token: OTHER })).json()) as any;
    expect(feed.statuses).toEqual([]);

    // An empty list stops the checks.
    await call("PUT", "/v1/watch", { body: { flights: [] } });
    feed = (await (await call("GET", "/v1/feed?since=0")).json()) as any;
    expect(feed.statuses).toEqual([]);
  });

  it("is off when the server has no key and can't hold one", async () => {
    const e = { ...(env as Env), KEY_WRAP_SECRET: undefined, AERODATABOX_KEY: undefined };
    expect((await call("PUT", "/v1/watch", { body: { flights: [] }, e })).status).toBe(501);
    expect((await call("PUT", "/v1/provider-key", { body: { key: "abcdefghijkl" }, e })).status).toBe(501);
  });

  it("stores a shared provider key only wrapped", async () => {
    expect((await call("PUT", "/v1/provider-key", { body: { key: "plain-key-1234567890" } })).status).toBe(200);
    const row = await env.DB.prepare("SELECT wrapped FROM provider_keys").first<{ wrapped: string }>();
    expect(row?.wrapped).not.toContain("plain-key");
    expect((await call("PUT", "/v1/provider-key", { body: { key: "bad key!" } })).status).toBe(400);
    expect((await call("DELETE", "/v1/provider-key")).status).toBe(200);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM provider_keys").first("n")).toBe(0);
  });

  it("refuses bad watch lists", async () => {
    expect((await call("PUT", "/v1/watch", { body: { flights: "UA841" } })).status).toBe(400);
  });
});

describe("email inbox", () => {
  const pub = toBase64(crypto.getRandomValues(new Uint8Array(32)));

  it("registers a code once and gives the address", async () => {
    const r = await call("PUT", "/v1/inbox", { body: { code: "abcdefgh2345", publicKey: pub } });
    expect(await r.json()).toEqual({ address: "trips+abcdefgh2345@example.com" });
    // Another key can't take the same code.
    expect((await call("PUT", "/v1/inbox", { token: OTHER, body: { code: "abcdefgh2345", publicKey: pub } })).status).toBe(409);
    // The owner can move to a new code; the old one is freed.
    await call("PUT", "/v1/inbox", { body: { code: "zzzzzzzz2345", publicKey: pub } });
    expect((await call("PUT", "/v1/inbox", { token: OTHER, body: { code: "abcdefgh2345", publicKey: pub } })).status).toBe(200);
  });

  it("checks the code and key", async () => {
    expect((await call("PUT", "/v1/inbox", { body: { code: "ABC", publicKey: pub } })).status).toBe(400);
    expect((await call("PUT", "/v1/inbox", { body: { code: "abcdefgh2345", publicKey: "AAAA" } })).status).toBe(400);
  });

  it("lists and acknowledges items", async () => {
    const id = (await idForToken(TOKEN))!;
    const itemId = crypto.randomUUID();
    await env.DB.prepare("INSERT INTO inbox_items (item_id, id, received_at, box) VALUES (?1, ?2, 1, ?3)").bind(itemId, id, '{"v":1,"epk":"x","ct":"y"}').run();
    const list = (await (await call("GET", "/v1/inbox")).json()) as any;
    expect(list.items).toEqual([{ id: itemId, receivedAt: 1, box: { v: 1, epk: "x", ct: "y" } }]);
    expect(((await (await call("GET", "/v1/feed")).json()) as any).inbox).toBe(1);
    // Someone else can't delete it.
    await call("POST", "/v1/inbox/ack", { token: OTHER, body: { ids: [itemId] } });
    expect(((await (await call("GET", "/v1/inbox")).json()) as any).items).toHaveLength(1);
    await call("POST", "/v1/inbox/ack", { body: { ids: [itemId] } });
    expect(((await (await call("GET", "/v1/inbox")).json()) as any).items).toHaveLength(0);
    expect((await call("POST", "/v1/inbox/ack", { body: { ids: ["../../etc"] } })).status).toBe(400);
  });
});

describe("forgetting a key", () => {
  it("deletes everything stored for it", async () => {
    const now = Math.floor(Date.now() / 1000);
    await call("PUT", "/v1/sync", { body: { baseVersion: 0, blob } });
    await call("PUT", "/v1/watch", { body: { flights: [{ key: "UA841|2030-01-15", dep: now + 3600, arr: now + 7200 }] } });
    await call("PUT", "/v1/inbox", { body: { code: "forgetme2345", publicKey: toBase64(new Uint8Array(32)) } });
    await call("PUT", "/v1/provider-key", { body: { key: "plain-key-1234567890" } });
    const id = await idForToken(TOKEN);
    expect(await env.DB.prepare("SELECT COUNT(*) AS n FROM inboxes WHERE id = ?1").bind(id).first("n")).toBe(1);
    expect((await call("DELETE", "/v1/data")).status).toBe(200);
    for (const t of ["sync_docs", "watches", "inboxes", "inbox_items", "provider_keys"]) {
      expect(await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${t} WHERE id = ?1`).bind(id).first("n")).toBe(0);
    }
  });
});

describe("rate limits", () => {
  it("slows down one IP and one key", async () => {
    const statuses: number[] = [];
    for (let i = 0; i < 125; i++) statuses.push((await call("GET", "/v1/info", { token: null, ip: "203.0.113.9" })).status);
    expect(statuses.slice(0, 120).every((s) => s === 200)).toBe(true);
    const limited = statuses[124];
    expect(limited).toBe(429);

    const keyStatuses: number[] = [];
    for (let i = 0; i < 62; i++) keyStatuses.push((await call("GET", "/v1/sync", { token: "c".repeat(64) })).status);
    expect(keyStatuses[59]).toBe(200);
    expect(keyStatuses[61]).toBe(429);
  });
});
