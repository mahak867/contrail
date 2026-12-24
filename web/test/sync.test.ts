import { beforeEach, describe, expect, it, vi } from "vitest";
import { parseIdentity, seal, open, generateIdentity, toBase64URL, toHex } from "../src/sync/identity";
import { apply, canonical, emptyLedger, localDocument, mark, merge, type SyncDocument } from "../src/sync/merge";
import { flight, T } from "./helpers";

const KEY = Uint8Array.from({ length: 32 }, (_, i) => i);
const exported = async () => { const c = new Uint8Array(await crypto.subtle.digest("SHA-256", KEY)); return "CS1-" + toBase64URL(new Uint8Array([...KEY, c[0]!, c[1]!])); };

describe("the shared key", () => {
  it("derives the same token and key as the phone app and the server's tests", async () => {
    // Values from backend/test/__snapshots__/crypto.test.ts.snap, which BackendClientTests.swift asserts too.
    const id = (await parseIdentity(await exported()))!;
    expect(id.token).toBe("3f2d4bbd06cca589d53519ed1042cdb974d9e7dbd6f1761bfe7eb5a647e510d3");
    const server = toHex(new Uint8Array(await crypto.subtle.digest("SHA-256", Uint8Array.from(id.token.match(/../g)!, (h) => parseInt(h, 16)))));
    expect(server).toBe("abf785882a873185115300f4fa8b44630d2d4a41c01bcf9990d034f8ca0430a2");
  });
  it("opens the document the app sealed, and seals the same bytes", async () => {
    const id = (await parseIdentity(await exported()))!, blob = "BwcHBwcHBwcHBwcHsZ8Yt4J/qE/vVchDI8zgCOvYhOVHpl0=";
    const text = await open(blob, id);
    expect(await seal(text, id, new Uint8Array(12).fill(7))).toBe(blob);
  });
  it("refuses a key that was cut short, mistyped or isn't one, and forgives spaces", async () => {
    const k = await exported();
    expect(await parseIdentity(`  ${k.slice(0, 20)}\n${k.slice(20)} `)).not.toBeNull();
    for (const bad of [k.slice(0, -1), k.slice(0, 10) + (k[10] === "A" ? "B" : "A") + k.slice(11), "hello", "CS1-", "CS1-!!!"]) expect(await parseIdentity(bad)).toBeNull();
  });
  it("can't open another key's document", async () => { const a = await generateIdentity(), b = await generateIdentity(); await expect(open(await seal("x", a), b)).rejects.toThrow(); });
});

describe("merging", () => {
  const doc = (...e: SyncDocument["entries"]): SyncDocument => ({ v: 1, entries: e });
  const one = flight({ dep: T, id: "11111111-1111-4111-A111-111111111111" }), two = flight({ dep: T + 90000, number: "VL 9", id: "22222222-2222-4222-A222-222222222222" });
  const entry = (f = one, at = 100, deleted = false) => (deleted ? { id: f.id, updatedAt: at, deleted } : { id: f.id, updatedAt: at, deleted, flight: f });

  it("keeps the newer of two edits, and a delete wins a tie", () => {
    const edited = { ...one, seat: "12A" };
    expect(merge(doc(entry(edited, 200)), doc(entry(one, 100))).entries[0]!.flight?.seat).toBe("12A");
    expect(merge(doc(entry(edited, 100)), doc(entry(one, 200))).entries[0]!.flight?.seat).toBeUndefined();
    expect(merge(doc(entry(one, 100, true)), doc(entry(one, 100))).entries[0]!.deleted).toBe(true);
  });
  it("makes one trip of the same flight added on two devices", () => {
    const twin = { ...one, id: "33333333-3333-4333-A333-333333333333" };
    const out = merge(doc(entry(one)), doc(entry(twin))).entries;
    expect(out.filter((e) => !e.deleted).map((e) => e.id)).toEqual([one.id]); expect(out).toHaveLength(2);
  });
  it("never loses what it doesn't understand: settings, unknown fields and flights from a newer app", () => {
    const newer = { id: "44444444-4444-4444-A444-444444444444", updatedAt: 5, deleted: false, flight: { shape: "future" } as never };
    const odd = { ...one, somethingNew: { a: 1 } } as typeof one;
    const remote = { ...doc(newer, entry(odd, 100)), settingsJSON: '{"usesMiles":true}', settingsUpdatedAt: 7, later: [1] } as SyncDocument;
    const out = merge(doc(entry(two)), remote);
    expect(out.settingsJSON).toBe('{"usesMiles":true}'); expect(out.settingsUpdatedAt).toBe(7); expect((out as unknown as { later: number[] }).later).toEqual([1]);
    expect(out.entries.find((e) => e.id === newer.id)).toEqual(newer);
    expect((out.entries.find((e) => e.id === one.id)!.flight as unknown as { somethingNew: unknown }).somethingNew).toEqual({ a: 1 });
    expect(apply(out, [], []).own.map((f) => f.id).sort()).toEqual([one.id, two.id]);
  });
  it("sends edits, additions and deletes once, and never samples", () => {
    const first = localDocument([one, { ...two, source: "demo" }], emptyLedger(), 100);
    expect(first.changed).toBe(true); expect(first.doc.entries.map((e) => e.id)).toEqual([one.id]);
    const { ledger } = apply(first.doc, [one], [one]);
    expect(localDocument([one], ledger, 200)).toMatchObject({ changed: false, doc: { entries: [{ updatedAt: 100 }] } });
    expect(localDocument([{ ...one, seat: "1A" }], ledger, 200)).toMatchObject({ changed: true, doc: { entries: [{ updatedAt: 200 }] } });
    expect(localDocument([], ledger, 200)).toMatchObject({ changed: true, doc: { entries: [{ id: one.id, deleted: true, updatedAt: 200 }] } });
  });
  it("counts a change made here as newer than what it changed, even in the same instant or after a clock that runs ahead", () => {
    const deleted = { flights: {}, tombstones: { [one.id]: 500 } }, had = { flights: { [one.id]: { hash: mark(one), at: 500 } }, tombstones: {} };
    for (const t of [500, 400]) {
      const back = localDocument([one], deleted, t); expect(merge(back.doc, doc(entry(one, 500, true)), back.unknown).entries[0]!.deleted).toBe(false);
      const edit = localDocument([{ ...one, seat: "3C" }], had, t); expect(merge(edit.doc, doc(entry(one, 500)), edit.unknown).entries[0]!.flight?.seat).toBe("3C");
      const gone = localDocument([], had, t); expect(merge(gone.doc, doc(entry(one, 500))).entries[0]!.deleted).toBe(true);
    }
  });
  it("keeps a flight added or edited while the server was answering", () => {
    const edited = { ...one, seat: "9C" }, out = apply(doc(entry(one)), [edited, two], [one]);
    expect(out.own).toEqual([edited, two]); expect(out.ledger.flights[one.id]!.hash).toBe(mark(one));
    expect(apply(doc(entry(one)), [], [one]).own).toEqual([]);
  });
  it("marks the same content the same way whatever the key order", () => { expect(canonical({ b: 1, a: { d: 2, c: undefined } })).toBe('{"a":{"d":2},"b":1}'); expect(mark({ ...one })).toBe(mark(JSON.parse(JSON.stringify(one)))); });
});

describe("syncing with a server", () => {
  beforeEach(() => { localStorage.clear(); vi.resetModules(); });
  it("brings the phone's flights here, sends one added here, and survives another device saving first", async () => {
    const id = (await parseIdentity(await exported()))!, phone = flight({ dep: T, id: "55555555-5555-4555-A555-555555555555", number: "VL 1" });
    const server = { version: 1, blob: await seal(JSON.stringify({ v: 1, entries: [{ id: phone.id, updatedAt: 10, deleted: false, flight: phone }], settingsJSON: "{}", settingsUpdatedAt: 1 }), id) };
    let clash = false;
    vi.stubGlobal("fetch", async (path: string, init: RequestInit = {}) => {
      const answer = (b: unknown, status = 200) => new Response(JSON.stringify(b), { status });
      if (path.startsWith("/data/airports")) return answer([]);
      expect((init.headers as Record<string, string>).authorization).toBe(`Bearer ${id.token}`);
      if (path.startsWith("/v1/feed")) return answer({ sync: { version: server.version }, statuses: [] });
      if (init.method === "GET") return answer(server);
      const body = JSON.parse(init.body as string) as { baseVersion: number; blob: string };
      if (clash) { clash = false; server.version++; }
      if (body.baseVersion !== server.version) return answer(server, 409);
      server.version++; server.blob = body.blob;
      return answer({ version: server.version });
    });
    const flights = await import("../src/store/flights"), sync = await import("../src/sync/sync");
    expect(await sync.join(await exported())).toBe(true);
    expect(flights.flights.get().own.map((f) => f.number)).toEqual(["VL 1"]); expect(server.version).toBe(1);
    clash = true;
    flights.addFlight(flight({ dep: T + 1e5, number: "VL 2" }));
    await sync.syncNow(true);
    const saved = JSON.parse(await open(server.blob, id)) as SyncDocument;
    expect(saved.entries.map((e) => e.flight?.number).sort()).toEqual(["VL 1", "VL 2"]); expect(saved.settingsJSON).toBe("{}"); expect(sync.sync.get().problem).toBeNull();
    sync.disconnect(); expect(flights.flights.get().own).toHaveLength(2); expect(localStorage.getItem("contrail.syncKey")).toBeNull();
    vi.unstubAllGlobals();
  });
  it("never takes flights this browser lost for deletions, and picks up what another tab saved", async () => {
    const id = (await parseIdentity(await exported()))!, a = flight({ dep: T, id: "66666666-6666-4666-A666-666666666666", number: "VL 6" }), b = flight({ dep: T + 1e5, id: "77777777-7777-4777-A777-777777777777", number: "VL 7" });
    const server = { version: 1, blob: await seal(JSON.stringify({ v: 1, entries: [a, b].map((f) => ({ id: f.id, updatedAt: 10, deleted: false, flight: f })) }), id) };
    vi.stubGlobal("fetch", async (path: string, init: RequestInit = {}) => {
      const answer = (x: unknown) => new Response(JSON.stringify(x));
      if (path.startsWith("/data/airports")) return answer([]);
      if (path.startsWith("/v1/feed")) return answer({ sync: { version: server.version }, statuses: [] });
      if (init.method === "PUT") { server.version++; server.blob = (JSON.parse(init.body as string) as { blob: string }).blob; }
      return answer(server);
    });
    const load = async () => { vi.resetModules(); return { flights: await import("../src/store/flights"), sync: await import("../src/sync/sync") }; };
    let app = await load();
    await app.sync.join(await exported());
    for (const broken of [null, "{oops", "7", JSON.stringify([a, { id: b.id }])]) {
      if (broken === null) localStorage.removeItem("contrail.flights"); else localStorage.setItem("contrail.flights", broken);
      app = await load();
      await app.sync.syncNow(true);
      expect(app.flights.flights.get().own.map((f) => f.number).sort()).toEqual(["VL 6", "VL 7"]);
      expect((JSON.parse(await open(server.blob, id)) as SyncDocument).entries.filter((e) => e.deleted)).toEqual([]);
    }
    const c = flight({ dep: T + 2e5, id: "88888888-8888-4888-A888-888888888888", number: "VL 8" });
    localStorage.setItem("contrail.flights", JSON.stringify([a, b, c]));
    await app.sync.syncNow(true);
    expect((JSON.parse(await open(server.blob, id)) as SyncDocument).entries.filter((e) => !e.deleted)).toHaveLength(3);
    app.sync.disconnect(); vi.unstubAllGlobals();
  });
  /** A phone and this browser on one server, both starting with the same flight. */
  async function pair() {
    const id = (await parseIdentity(await exported()))!, f = { ...flight({ dep: T, id: "99999999-9999-4999-A999-999999999999", number: "VL 9" }), source: "live" as const };
    const server = { version: 1, blob: await seal(JSON.stringify({ v: 1, entries: [{ id: f.id, updatedAt: 10, deleted: false, flight: f }] }), id) }, puts: number[] = [];
    let during: (() => void) | undefined;
    vi.stubGlobal("fetch", async (path: string, init: RequestInit = {}) => {
      const answer = (x: unknown) => new Response(JSON.stringify(x));
      if (path.startsWith("/data/airports")) return answer([]);
      if (path.startsWith("/v1/feed")) return answer({ sync: { version: server.version }, statuses: [] });
      if (init.method === "PUT") { during?.(); during = undefined; server.version++; server.blob = (JSON.parse(init.body as string) as { blob: string }).blob; puts.push(server.version); }
      return answer(server);
    });
    const app = { flights: await import("../src/store/flights"), sync: await import("../src/sync/sync") };
    const read = async () => (JSON.parse(await open(server.blob, id)) as SyncDocument).entries;
    return { id, f, server, puts, app, read, during: (g: () => void) => { during = g; }, phone: async (entries: SyncDocument["entries"]) => { server.version++; server.blob = await seal(JSON.stringify({ v: 1, entries }), id); }, one: () => app.flights.flights.get().own[0] };
  }
  it("lets the phone's edit win over fresh airline data, and over an old copy when joining again", async () => {
    const p = await pair(), now = Date.now() / 1000; await p.app.sync.join(p.id.exported);
    p.app.flights.updateFlight(p.f.id, (x) => ({ ...x, departure: { ...x.departure, gate: "B2" } }));
    await p.phone([{ id: p.f.id, updatedAt: now, deleted: false, flight: { ...p.f, seat: "12A" } }]);
    await p.app.sync.syncNow(true);
    expect(p.one()?.seat).toBe("12A"); expect((await p.read())[0]!.flight?.seat).toBe("12A");
    // The gate alone does go up when nobody else changed anything.
    p.app.flights.updateFlight(p.f.id, (x) => ({ ...x, departure: { ...x.departure, gate: "B3" } })); await p.app.sync.syncNow(true);
    expect((await p.read())[0]!.flight?.departure.gate).toBe("B3");
    p.app.sync.disconnect();
    await p.phone([{ id: p.f.id, updatedAt: now + 5, deleted: false, flight: { ...p.f, seat: "14C" } }]);
    await p.app.sync.join(p.id.exported); expect(p.one()?.seat).toBe("14C");
    p.app.sync.disconnect(); await p.phone([{ id: p.f.id, updatedAt: now + 9, deleted: true }]);
    await p.app.sync.join(p.id.exported); expect(p.app.flights.flights.get().own).toEqual([]);
    p.app.sync.disconnect(); vi.unstubAllGlobals();
  });
  it("keeps a flight put back with Undo while its delete was being sent", async () => {
    const p = await pair(); await p.app.sync.join(p.id.exported);
    const gone = p.app.flights.removeFlight(p.f.id)!;
    p.during(() => p.app.flights.restoreFlight(gone));
    await p.app.sync.syncNow(true); expect(p.one()?.number).toBe("VL 9");
    await p.app.sync.syncNow(true); expect((await p.read()).filter((e) => !e.deleted)).toHaveLength(1);
    p.app.sync.disconnect(); vi.unstubAllGlobals();
  });
  it("stops when another tab stopped or erased, also halfway through", async () => {
    const p = await pair(); await p.app.sync.join(p.id.exported); const puts = p.puts.length;
    localStorage.removeItem("contrail.syncKey"); localStorage.removeItem("contrail.sync"); localStorage.setItem("contrail.flights", "[]");
    await p.app.sync.syncNow(true); expect(p.puts).toHaveLength(puts); expect(localStorage.getItem("contrail.flights")).toBe("[]");
    await p.app.sync.join(p.id.exported); p.app.flights.updateFlight(p.f.id, (x) => ({ ...x, seat: "1A" }));
    p.during(() => { p.app.sync.disconnect(); p.app.flights.setOwn([], true); });
    await p.app.sync.syncNow(true); expect(localStorage.getItem("contrail.flights")).toBe("[]"); expect(localStorage.getItem("contrail.sync")).toBeNull();
    vi.unstubAllGlobals();
  });
});
