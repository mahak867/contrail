import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { handleFetch } from "../src/api";
import { aesOpen, aesSeal, fromBase64, idForToken, toBase64 } from "../src/crypto";
import type { Env } from "../src/env";
import { cleanup } from "../src/poller";
import { MAX_ACTIVE_SHARES, MAX_SHARE_BLOB } from "../src/share";
import { LAND_PATH } from "../src/shareMap";
import { contentSecurityPolicy, pageHTML } from "../src/sharePage";

const BASE = "https://contrail.example.workers.dev";
const WRITE = "d".repeat(64);
const OTHER = "e".repeat(64);
const SID = "AAECAwQFBgcICQoLDA0ODw";
const enc = new TextEncoder();
const blob = toBase64(crypto.getRandomValues(new Uint8Array(200)));
const nowS = () => Math.floor(Date.now() / 1000);

let ip = 0;
function call(method: string, path: string, opts: { token?: string | null; body?: unknown; headers?: Record<string, string>; ip?: string } = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": opts.ip ?? `10.1.${++ip % 250}.1`, ...opts.headers };
  if (opts.token !== null && opts.token !== undefined) headers.authorization = `Bearer ${opts.token}`;
  let body: string | undefined;
  if (opts.body !== undefined) {
    body = typeof opts.body === "string" ? opts.body : JSON.stringify(opts.body);
    headers["content-type"] ??= "application/json";
  }
  return handleFetch(new Request(BASE + path, { method, headers, body }), env as Env);
}
const put = (sid: string, body: unknown, token = WRITE, ipAddr?: string) => call("PUT", `/v1/share/${sid}`, { token, body, ip: ipAddr });

beforeEach(async () => {
  await env.DB.batch(["shares", "rate"].map((t) => env.DB.prepare(`DELETE FROM ${t}`)));
});

describe("live page uploads", () => {
  it("creates, updates, serves and stops a share", async () => {
    const arrival = nowS() + 3 * 3600;
    const created = await put(SID, { blob, arrival });
    expect(created.status).toBe(200);
    const c = (await created.json()) as any;
    expect(c).toMatchObject({ id: SID, expiresAt: (arrival + 6 * 3600) * 1000 });

    // Anyone with the link reads it, without a token.
    const read = await call("GET", `/s/${SID}/data`);
    expect(read.status).toBe(200);
    expect(read.headers.get("set-cookie")).toBeNull();
    expect(read.headers.get("access-control-allow-origin")).toBeNull();
    expect(await read.json()).toEqual({ v: 1, blob, updatedAt: c.updatedAt, expiresAt: c.expiresAt });

    // An update moves the expiry with the new landing time.
    const blob2 = toBase64(new Uint8Array(64));
    const later = arrival + 1800;
    const upd = (await (await put(SID, { blob: blob2, arrival: later })).json()) as any;
    expect(upd.expiresAt).toBe((later + 6 * 3600) * 1000);
    expect(((await (await call("GET", `/s/${SID}/data`)).json()) as any).blob).toBe(blob2);

    // Another token can neither overwrite nor delete it.
    expect((await put(SID, { blob, arrival }, OTHER)).status).toBe(403);
    expect(await (await call("DELETE", `/v1/share/${SID}`, { token: OTHER })).json()).toEqual({ deleted: false });
    expect((await call("GET", `/s/${SID}/data`)).status).toBe(200);

    // The owner stops it; the page then reports it gone.
    expect(await (await call("DELETE", `/v1/share/${SID}`, { token: WRITE })).json()).toEqual({ deleted: true });
    expect((await call("GET", `/s/${SID}/data`)).status).toBe(404);
  });

  it("stores the hash of the write token, not the token", async () => {
    await put(SID, { blob, arrival: nowS() + 3600 });
    const row = await env.DB.prepare("SELECT owner FROM shares WHERE sid = ?1").bind(SID).first<{ owner: string }>();
    expect(row?.owner).toBe(await idForToken(WRITE));
  });

  it("needs a token to write", async () => {
    expect((await call("PUT", `/v1/share/${SID}`, { body: { blob, arrival: nowS() + 3600 } })).status).toBe(401);
    expect((await call("DELETE", `/v1/share/${SID}`)).status).toBe(401);
    expect((await call("POST", `/v1/share/${SID}`, { token: WRITE, body: {} })).status).toBe(405);
  });

  it("checks the id, the blob and the landing time", async () => {
    const arrival = nowS() + 3600;
    expect((await put("short", { blob, arrival })).status).toBe(404);
    expect((await put(SID + "x", { blob, arrival })).status).toBe(404);
    expect((await put(SID, { blob: "not base64!", arrival })).status).toBe(400);
    expect((await put(SID, { blob: "AAAA", arrival })).status).toBe(400);
    expect((await put(SID, { blob: "A".repeat(MAX_SHARE_BLOB + 4), arrival })).status).toBe(400);
    expect((await put(SID, { blob, arrival: "soon" })).status).toBe(400);
    expect((await put(SID, { blob, arrival: arrival + 0.5 })).status).toBe(400);
    // Months ahead is refused; a flight that landed over 6 hours ago is over.
    expect((await put(SID, { blob, arrival: nowS() + 40 * 86400 })).status).toBe(400);
    expect((await put(SID, { blob, arrival: nowS() - 7 * 3600 })).status).toBe(410);
    // Landed 5 hours ago still has an hour to go.
    expect((await put(SID, { blob, arrival: nowS() - 5 * 3600 })).status).toBe(200);
    // Bodies are small and JSON.
    expect((await put(SID, "x".repeat(20_000))).status).toBe(413);
    expect((await call("PUT", `/v1/share/${SID}`, { token: WRITE, body: "{}", headers: { "content-type": "text/plain" } })).status).toBe(415);
  });
});

describe("expiry", () => {
  it("stops serving after landing + 6 h, and the cron job deletes it", async () => {
    const now = nowS();
    await env.DB.prepare("INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, 'o', ?2, 1, ?3)").bind(SID, blob, now - 1).run();
    expect((await call("GET", `/s/${SID}/data`)).status).toBe(404);
    const live = "BBECAwQFBgcICQoLDA0ODw";
    await env.DB.prepare("INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, 'o', ?2, 1, ?3)").bind(live, blob, now + 600).run();
    await cleanup(env as Env, now);
    const left = await env.DB.prepare("SELECT sid FROM shares").all<{ sid: string }>();
    expect(left.results.map((r) => r.sid)).toEqual([live]);
  });

  it("lets the owner reuse an expired id but nobody else", async () => {
    await env.DB.prepare("INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, ?2, ?3, 1, ?4)")
      .bind(SID, await idForToken(WRITE), blob, nowS() - 1)
      .run();
    expect((await put(SID, { blob, arrival: nowS() + 3600 }, OTHER)).status).toBe(403);
    expect((await put(SID, { blob, arrival: nowS() + 3600 })).status).toBe(200);
  });
});

describe("limits", () => {
  it("limits new pages per IP but not updates", async () => {
    const arrival = nowS() + 3600;
    const statuses: number[] = [];
    for (let i = 0; i < 21; i++) {
      const sid = `${String(i).padStart(2, "0")}${"A".repeat(20)}`;
      statuses.push((await put(sid, { blob, arrival }, WRITE, "198.51.100.7")).status);
    }
    expect(statuses.slice(0, 20).every((s) => s === 200)).toBe(true);
    expect(statuses[20]).toBe(429);
    // Updating an existing page from the same IP is still fine.
    expect((await put(`00${"A".repeat(20)}`, { blob, arrival }, WRITE, "198.51.100.7")).status).toBe(200);
  });

  it("caps how many pages are live at once", async () => {
    const exp = nowS() + 3600;
    const stmts = [];
    for (let i = 0; i < MAX_ACTIVE_SHARES; i++) {
      stmts.push(env.DB.prepare("INSERT INTO shares (sid, owner, blob, updated_at, expires_at) VALUES (?1, 'o', 'x', 1, ?2)").bind(`s${i}`, exp));
    }
    await env.DB.batch(stmts);
    expect((await put(SID, { blob, arrival: nowS() + 3600 })).status).toBe(503);
  });
});

describe("the page", () => {
  it("serves one static page with a strict policy and no cookies", async () => {
    const r = await call("GET", `/s/${SID}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe("text/html; charset=utf-8");
    expect(r.headers.get("set-cookie")).toBeNull();
    expect(r.headers.get("referrer-policy")).toBe("no-referrer");
    expect(r.headers.get("x-frame-options")).toBe("DENY");
    const policy = r.headers.get("content-security-policy")!;
    expect(policy).toContain("default-src 'none'");
    expect(policy).toContain("connect-src 'self'");
    expect(policy).not.toContain("unsafe");
    expect(policy).toBe(await contentSecurityPolicy());
    const html = await r.text();
    expect(html).toBe(pageHTML);
    // Same page for any id, and no database read: an unknown id still gets it.
    expect((await call("GET", `/s/${"Z".repeat(22)}`)).status).toBe(200);
  });

  it("allows exactly its own inline script and style by hash", async () => {
    const policy = await contentSecurityPolicy();
    const script = /<script>([\s\S]*)<\/script>/.exec(pageHTML)![1];
    const style = /<style>([\s\S]*)<\/style>/.exec(pageHTML)![1];
    const hash = async (s: string) => btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.digest("SHA-256", enc.encode(s)))));
    expect(policy).toContain(`script-src 'sha256-${await hash(script)}'`);
    expect(policy).toContain(`style-src 'sha256-${await hash(style)}'`);
    // One script, one style, nothing loaded from elsewhere, no inline handlers or style attributes.
    expect(pageHTML.match(/<script/g)).toHaveLength(1);
    expect(pageHTML).not.toMatch(/<script[^>]+src=|<link[^>]+stylesheet|https?:\/\/|\son[a-z]+=|\sstyle=/);
    expect(script).not.toMatch(/innerHTML|outerHTML|insertAdjacentHTML|document\.write|eval\(|new Function|localStorage|document\.cookie/);
  });

  it("refuses other sites, other methods and odd paths", async () => {
    expect((await call("GET", `/s/${SID}/data`, { headers: { origin: "https://evil.example" } })).status).toBe(403);
    expect((await call("GET", `/s/${SID}/data`, { headers: { origin: BASE } })).status).toBe(404);
    expect((await call("POST", `/s/${SID}/data`)).status).toBe(405);
    expect((await call("GET", `/s/${SID}/other`)).status).toBe(404);
    expect((await call("GET", "/s/")).status).toBe(404);
  });

  it("counts against the per-IP limit like the rest of the server", async () => {
    let last = 0;
    for (let i = 0; i < 121; i++) last = (await call("GET", `/s/${SID}`, { ip: "203.0.113.50" })).status;
    expect(last).toBe(429);
  });
});

describe("the live page's map", () => {
  it("serves the coastline from the same server, cacheable and same-origin only", async () => {
    const r = await call("GET", LAND_PATH);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toContain("application/json");
    expect(r.headers.get("cache-control")).toContain("immutable");
    expect(r.headers.get("cross-origin-resource-policy")).toBe("same-origin");
    expect(r.headers.get("set-cookie")).toBeNull();
    const land = (await r.json()) as { v: number; unit: number; rings: number[][] };
    expect(land.v).toBe(1);
    expect(land.unit).toBeGreaterThan(0);
    expect(land.rings.length).toBeGreaterThan(500);
    // Each ring is an even list: a starting point, then steps. Decoded, every point is a real longitude and latitude.
    for (const ring of land.rings) {
      expect(ring.length % 2).toBe(0);
      let x = 0, y = 0;
      for (let i = 0; i < ring.length; i += 2) {
        x += ring[i]; y += ring[i + 1];
        expect(Math.abs(x * land.unit)).toBeLessThanOrEqual(180.001);
        expect(Math.abs(y * land.unit)).toBeLessThanOrEqual(90.001);
      }
    }
    expect((await call("HEAD", LAND_PATH)).status).toBe(200);
    expect((await call("POST", LAND_PATH)).status).toBe(405);
    // Another site can't read it either.
    expect((await call("GET", LAND_PATH, { headers: { origin: "https://evil.example" } })).status).toBe(403);
    // Any other path under /s/map is not a page.
    expect((await call("GET", "/s/map/land-v2.json")).status).toBe(404);
  });

  it("asks only its own server for the coastline, and draws on a canvas with a text alternative", () => {
    const script = /<script>([\s\S]*)<\/script>/.exec(pageHTML)![1];
    expect(script).toContain(`"${LAND_PATH}"`);
    expect(pageHTML).toMatch(/<canvas id="map" role="img" aria-label="[^"]+">/);
    // The legend and the note say in words what the map shows, so colour and the picture are never the only cue.
    for (const id of ["lgFlown", "lgPlan", "lgLive", "lgEst", "mapNote", "eta", "count", "stale"]) expect(pageHTML).toContain(`id="${id}"`);
    expect(pageHTML).toContain("Map: Natural Earth.");
  });

  it("reads in the sharer's units, with one distance and no pilots' units", () => {
    const script = /<script>([\s\S]*)<\/script>/.exec(pageHTML)![1];
    // The app sends "km" or "mi"; pages from older apps fall back to the viewer's language.
    expect(script).toContain('s.units === "mi"');
    expect(script).toContain("LOCALE_MILES");
    // Ground speed follows the distance unit, never knots.
    expect(script).not.toMatch(/" kt"/);
    expect(script).toContain('" km/h"');
    // "out" and "to go" used to show two different distances for the same moment.
    expect(script).not.toContain('" out"');
    // Offset-only zone names ("GMT+5:30") become the place, like the app.
    expect(script).toContain('place + " time"');
  });

  it("gives every legend entry a visible swatch", () => {
    const css = /<style>([\s\S]*?)<\/style>/.exec(pageHTML)![1];
    // The legend's "Flown" line once picked up the progress track's absolute, zero-width rule and vanished.
    // So no bare class rule may share a name with a swatch class.
    for (const sw of ["flown", "plan", "dot", "est"]) {
      expect(css).not.toMatch(new RegExp(`(^|[}\\s,])\\.${sw}[{,]`));
      expect(css).toMatch(new RegExp(`\\.sw(\\.\\w+)*\\.${sw}[{\\s.]`));
    }
    expect(pageHTML).toContain('<span class="sw flown"></span>Flown');
    expect(pageHTML).toContain('<div class="track-flown"></div>');
  });
});

describe("encryption format shared with the app", () => {
  // The same vector is asserted in ContrailTests/LiveShareTests.swift (CryptoKit). Key bytes 0...31,
  // nonce a0...ab, share id = base64url of bytes 0...15, additional data "contrail-share-v1:<id>".
  const key = Uint8Array.from({ length: 32 }, (_, i) => i);
  const nonce = Uint8Array.from({ length: 12 }, (_, i) => 0xa0 + i);
  const plain = '{"v":1,"number":"UA 841"}';
  const expected = "oKGio6SlpqeoqaqrnToKD3/6Lp0MEOqxYgji5FL5GDCqg3NO4dJW+qWY2f5ImuAB/hGjmX0=";
  const aad = enc.encode(`contrail-share-v1:${SID}`);

  it("seals to the fixed vector", async () => {
    expect(toBase64(await aesSeal(key, enc.encode(plain), aad, nonce))).toBe(expected);
  });

  it("opens the vector the way the page does, and only with the right id", async () => {
    const box = fromBase64(expected)!;
    expect(new TextDecoder().decode((await aesOpen(key, box, aad))!)).toBe(plain);
    // Same steps as the page's script: importKey raw, decrypt with iv = first 12 bytes.
    const k = await crypto.subtle.importKey("raw", key, "AES-GCM", false, ["decrypt"]);
    const out = await crypto.subtle.decrypt({ name: "AES-GCM", iv: box.slice(0, 12), additionalData: aad }, k, box.slice(12));
    expect(new TextDecoder().decode(out)).toBe(plain);
    expect(await aesOpen(key, box, enc.encode("contrail-share-v1:BBECAwQFBgcICQoLDA0ODw"))).toBeNull();
  });
});
