import rows from "../public/data/airports.json?raw";
import { describe, expect, it } from "vitest";
import { Airports } from "../src/core/airports";
import type { Flight } from "../src/core/models";
import { makeFlight, sampleFlights } from "../src/data/sample";
import { delays, flownRoutes, hoursOf, kmOf, lapsWords, overTime, pastFlights, records, tops, totals, yearOf, yearRecap, yearsOf } from "../src/passport/stats";

const db = new Airports(JSON.parse(rows));
const NOW = Date.UTC(2026, 11, 24, 12) / 1000;
const at = (y: number, m: number, d: number, h = 10) => Date.UTC(y, m - 1, d, h) / 1000;
const fly = (n: string, a: string, b: string, dep: number, delay = 0, more: Partial<Flight> = {}): Flight => ({ ...makeFlight(n, "Vela Airlines", db.get(a)!, db.get(b)!, dep, delay, NOW), source: "live", ...more });

describe("pastFlights", () => {
  it("keeps landed flights of your own, newest first", () => {
    const list = [fly("VL 1", "LHR", "JFK", at(2026, 3, 1)), fly("VL 2", "JFK", "LHR", at(2026, 5, 1)), fly("VL 3", "LHR", "JFK", at(2027, 1, 1)),
      fly("VL 4", "LHR", "CDG", at(2026, 1, 1), 0, { phase: "cancelled" }), fly("VL 5", "LHR", "CDG", at(2026, 1, 1), 0, { friendName: "Sam" })];
    expect(pastFlights(list, NOW).map((f) => f.number)).toEqual(["VL 2", "VL 1"]);
  });
  it("files a flight under the year where it left", () => {
    const f = fly("VL 6", "AKL", "SYD", Date.UTC(2025, 11, 31, 20) / 1000);
    expect(yearOf(f)).toBe(2026);
    expect(yearsOf([f, fly("VL 7", "LHR", "JFK", at(2024, 6, 1))])).toEqual([2026, 2024]);
  });
});

describe("totals", () => {
  const past = [fly("VL 1", "LHR", "JFK", at(2026, 3, 1)), fly("VL 2", "JFK", "LHR", at(2026, 3, 9)), fly("VL 8", "LHR", "CDG", at(2026, 4, 1), 0, { airlineName: "Halcyon" })];
  it("adds up distance, hours and places", () => {
    const s = totals(past);
    expect(s).toMatchObject({ flights: 3, airports: 3, airlines: 2, longHaul: 2 });
    expect(s.countries).toHaveLength(3);
    expect(s.km).toBeGreaterThan(11_300); expect(s.km).toBeLessThan(11_600);
    expect(s.laps).toBeCloseTo(s.km / 40_075);
    expect(s.hours).toBeGreaterThan(10);
  });
  it("counts where a diverted flight really ended", () => {
    const f = fly("VL 1", "LHR", "JFK", at(2026, 3, 1), 0, { divertedTo: db.get("BOS")! });
    expect(kmOf(f)).toBeLessThan(kmOf(past[0]!));
    expect(flownRoutes([f])[0]!.id).toBe("BOS-LHR");
  });
  it("leaves out the distance when a place isn't known", () => {
    const f = fly("VL 1", "LHR", "JFK", at(2026, 3, 1));
    f.arrival.airport = { ...f.arrival.airport, lat: 0, lon: 0 };
    expect(kmOf(f)).toBe(0); expect(flownRoutes([f])).toEqual([]);
  });
  it("is all zeros for no flights", () => expect(totals([])).toMatchObject({ flights: 0, km: 0, hours: 0, airports: 0, countries: [] }));
  it("says how far round the world", () => { const n = (x: number) => String(x); expect(lapsWords(0.9, n)).toBe("0.9 times round the world"); expect(lapsWords(0.01, n)).toBe(""); });
});

describe("detail", () => {
  const past = [fly("VL 1", "LHR", "JFK", at(2026, 3, 1), 40), fly("VL 2", "JFK", "LHR", at(2026, 3, 9), 0), fly("VL 3", "LHR", "CDG", at(2026, 3, 9, 6), 10), fly("VL 9", "AMS", "BCN", at(2024, 7, 2), 0, { source: "manual" })];
  it("reads delays only from flights with real times", () => {
    const d = delays(past)!;
    expect(d.timed).toBe(3); expect(d.onTime).toBe(2); expect(d.worst?.number).toBe("VL 1"); expect(d.lostMinutes).toBeGreaterThanOrEqual(30);
    expect(delays([past[3]!])).toBeNull();
    expect(delays([past[1]!])!.worst).toBeUndefined();
  });
  it("counts both directions as one route", () => {
    const t = tops(past);
    expect(t.routes[0]).toMatchObject({ name: "JFK – LHR", count: 2 }); expect(t.airports[0]).toMatchObject({ name: "LHR", count: 3 });
    expect(flownRoutes(past).find((r) => r.id === "JFK-LHR")!.count).toBe(2);
  });
  it("finds the records", () => {
    const r = records(past);
    expect(r.longest!.number).toMatch(/VL [12]/); expect(r.shortest!.number).toBe("VL 3"); expect(r.busiestDay).toEqual({ day: "2026-03-09", count: 2 });
    expect(r.fastest!.kmh).toBeGreaterThan(300); expect(r.fastest!.kmh).toBeLessThan(1200);
    expect(records([])).toEqual({ longest: undefined, shortest: undefined, fastest: undefined, busiestDay: undefined });
    expect(hoursOf(past[0]!)).toBeGreaterThan(5);
  });
  it("fills quiet months and years with zero", () => {
    const m = overTime(past, 2026, (i) => String(i + 1));
    expect(m).toHaveLength(12); expect(m[2]!.count).toBe(3); expect(m[0]!.count).toBe(0);
    expect(overTime(past, null, String)).toEqual([{ label: "2024", count: 1 }, { label: "2025", count: 0 }, { label: "2026", count: 3 }]);
    expect(overTime([], null, String)).toEqual([]);
  });
  it("works on the sample trips", () => expect(totals(pastFlights(sampleFlights(db, NOW), NOW)).flights).toBeGreaterThan(6));
});

describe("yearRecap", () => {
  const say = { km: (n: number) => `${Math.round(n)} km`, number: String, delay: (m: number) => `${m} late`, plural: (n: number, one: string, many = one + "s") => `${n} ${n === 1 ? one : many}` };
  const all = [fly("VL 1", "LHR", "JFK", at(2025, 3, 1)), fly("VL 2", "LHR", "CDG", at(2026, 4, 1), 50), fly("VL 3", "CDG", "LHR", at(2026, 4, 5)), fly("HY 4", "LHR", "SIN", at(2026, 5, 1), 0, { airlineName: "Halcyon" })];
  it("sums a year up as the phone app does", () => {
    const r = yearRecap(all, 2026, say)!;
    expect(r.flights).toBe(3);
    expect(r.totals.map((x) => x.label)).toEqual(["Distance", "Hours", "Airports", "Countries", "Airlines", "On time"]);
    expect(r.totals.at(-1)!.value).toBe("67%");
    expect(r.records[0]!.value).toMatch(/^LHR to SIN, 108\d\d km$/); expect(r.records[1]!.value).toMatch(/^LHR to CDG, \d+ late$/); expect(r.records[2]!.value).toBe("CDG and LHR, 2 flights");
    expect(r.fresh).toBe("2 new airports, 2 new countries, 1 new airline");
    expect(r.words).toContain("New this year: 2 new airports");
  });
  it("calls nothing new in the first year, and has no card for an empty one", () => { expect(yearRecap(all, 2025, say)!.fresh).toBeUndefined(); expect(yearRecap(all, 2024, say)).toBeNull(); });
});
