import { beforeEach, describe, expect, it, vi } from "vitest";
import { finished, take, type Done } from "../src/move/bring";
import { flights } from "../src/store/flights";
import { settings } from "../src/store/settings";
import { flight, T } from "./helpers";

const NEW: Done = { since: 0, had: false, taken: [], account: "no" };
const list = () => JSON.parse(localStorage.getItem("contrail.flights") ?? "[]") as { id: string; seat?: string }[];
beforeEach(() => { vi.unstubAllGlobals(); localStorage.clear(); });

describe("moving to the new address", () => {
  const a = flight({ dep: T, number: "VL 1" }), b = flight({ dep: T + 90000, number: "VL 2" });
  const old = (...f: unknown[]) => ({ "contrail.flights": JSON.stringify(f) });

  it("adds what isn't here yet, each trip once, and never replaces what is", () => {
    localStorage.setItem("contrail.settings", '{"miles":true}'); localStorage.setItem("contrail.flights", JSON.stringify([{ ...a, seat: "9C" }]));
    const r = take({ ...old(a, b, { ...b, id: "another-id" }), "contrail.settings": '{"miles":false}', "contrail.syncKey": "CS1-x", "something.else": "x" }, NEW)!;
    expect(r).toEqual({ taken: [a.id, b.id, "another-id"], changed: true });
    expect(list().map((f) => [f.id, f.seat])).toEqual([[a.id, "9C"], [b.id, undefined]]);
    expect(localStorage.getItem("contrail.settings")).toBe('{"miles":true}'); expect(localStorage.getItem("contrail.syncKey")).toBe("CS1-x"); expect(localStorage.getItem("something.else")).toBeNull();
  });
  it("shows at once in the running app, so the next change there keeps it", () => {
    take({ ...old(a), "contrail.settings": '{"miles":true}' }, NEW);
    expect(flights.get().own.map((f) => f.id)).toEqual([a.id]); expect(settings.get().miles).toBe(true);
  });
  it("later takes only flights it hasn't seen, and no settings", () => {
    const first = take(old(a), NEW)!; localStorage.setItem("contrail.flights", "[]");
    expect(take({ ...old(a, b), "contrail.syncKey": "CS1-x" }, { ...NEW, since: T, taken: first.taken })!.changed).toBe(true);
    expect(list().map((f) => f.id)).toEqual([b.id]); expect(localStorage.getItem("contrail.syncKey")).toBeNull();
  });
  it("brings the record of the last sync only with exactly the list it belongs to", () => {
    const sync = { "contrail.syncKey": "CS1-x", "contrail.sync": '{"version":4}' }, record = () => localStorage.getItem("contrail.sync");
    take({ ...old(a, b), ...sync }, NEW); expect(record()).toBe('{"version":4}');
    localStorage.clear(); take({ ...old(a, { id: 1 }), ...sync }, NEW); expect(record()).toBeNull();
    localStorage.clear(); localStorage.setItem("contrail.flights", JSON.stringify([b])); take({ ...old(a), ...sync }, NEW); expect(record()).toBeNull();
    localStorage.clear(); localStorage.setItem("contrail.syncKey", "CS1-mine"); take({ ...old(a), ...sync }, NEW); expect(record()).toBeNull(); expect(localStorage.getItem("contrail.syncKey")).toBe("CS1-mine");
  });
  it("leaves the sync key behind when there is no room for the flights, and says it wasn't done", () => {
    const tried: string[] = [];
    vi.stubGlobal("localStorage", { getItem: () => null, removeItem: () => undefined, setItem: (k: string) => { if (k === "contrail.flights") throw new Error("full"); tried.push(k); } });
    expect(take({ ...old(a), "contrail.syncKey": "CS1-x" }, NEW)).toBeNull();
    expect(tried).toEqual([]);
  });
  it("copes with nothing and with damaged lists", () => {
    for (const v of [undefined, "null", "{", '[{"id":1}]']) expect(take(v === undefined ? {} : { "contrail.flights": v }, NEW)).toEqual({ taken: [], changed: false });
  });
  it("stops asking after a week without anything there, or 90 days with", () => {
    const day = 86400;
    expect([finished(NEW, T), finished({ ...NEW, since: T }, T + 6 * day), finished({ ...NEW, since: T }, T + 8 * day), finished({ ...NEW, since: T, had: true }, T + 89 * day), finished({ ...NEW, since: T, had: true }, T + 91 * day)]).toEqual([false, false, true, false, true]);
  });
});
