// The same cases as the phone app's SunSideTests, so both say the same thing about a flight.
import rows from "../public/data/airports.json?raw";
import { describe, expect, it } from "vitest";
import { Airports } from "../src/core/airports";
import { relativeBearing, seatWords, sideOf, sunHeadline, sunMinutes, sunnySide, sunPlan, windowSide, type SunPlan } from "../src/core/sunside";
import { makeFlight } from "../src/data/sample";

const db = new Airports(JSON.parse(rows)), at = (iso: string) => Date.parse(iso) / 1000;
const plan = (a: string, b: string, up: string, hours: number) => sunPlan(db.get(a)!, db.get(b)!, at(up), at(up) + hours * 3600);
const of = (left: number, right: number, other = 0, dark = 0): SunPlan => ({ left, right, other, dark, events: [], parts: [] });

describe("the sun's side", () => {
  it("measures from the nose, across north", () => { expect(relativeBearing(10, 350)).toBeCloseTo(20); expect(relativeBearing(350, 10)).toBeCloseTo(-20); expect(relativeBearing(190, 10)).toBe(180); });
  it("has no side ahead or behind", () => { expect([90, -90, 5, 180].map(sideOf)).toEqual(["right", "left", undefined, undefined]); });
  it("needs a clear majority", () => { expect(sunnySide(of(50, 10))).toBe("left"); expect(sunnySide(of(30, 25))).toBeUndefined(); expect(sunnySide(of(10, 5))).toBeUndefined(); });
  it("is on the right flying north in the morning in India", () => { const p = plan("BLR", "DEL", "2026-12-13T02:00:00Z", 2.5); expect(p.right).toBeGreaterThan(100); expect(p.left).toBeLessThan(10); expect(sunnySide(p)).toBe("right"); });
  it("is down all night", () => { const p = plan("BLR", "DEL", "2026-12-13T18:00:00Z", 2.5); expect(p.dark).toBeGreaterThan(140); expect(sunMinutes(p)).toBe(0); expect(sunHeadline(p)).toBe("The sun is down for the whole flight"); });
  it("is on the left over the Atlantic in winter, westbound", () => { const p = plan("LHR", "JFK", "2026-12-13T11:00:00Z", 8); expect(p.left).toBeGreaterThan(400); expect(sunnySide(p)).toBe("left"); });
  it("sets on an evening flight", () => { const p = plan("DEL", "BOM", "2026-12-13T11:30:00Z", 2); expect(p.events[0]?.kind).toBe("sunset"); expect(p.dark).toBeGreaterThan(30); });
  it("accounts for every minute once, in order", () => { const p = plan("DEL", "BOM", "2026-12-13T11:30:00Z", 2); expect(p.parts.reduce((n, x) => n + x.minutes, 0)).toBeCloseTo(120); expect(p.parts.at(-1)!.light).toBe("dark"); });
  it("says nothing for a flight that goes nowhere", () => { expect(plan("DEL", "DEL", "2026-12-13T11:30:00Z", 2).parts).toEqual([]); expect(plan("DEL", "BOM", "2026-12-13T11:30:00Z", 0).parts).toEqual([]); });
});
describe("your seat", () => {
  it("knows the windows", () => { expect([windowSide("14A", false), windowSide("14f", false), windowSide("40F", true), windowSide("40L", true), windowSide("12C", false), windowSide("", false), windowSide(undefined, true)]).toEqual(["left", "right", undefined, "right", undefined, undefined, undefined]); });
  it("says what the sun means for it", () => {
    const f = makeFlight("VL 1", "Vela Airlines", db.get("BLR")!, db.get("DEL")!, at("2026-12-13T02:00:00Z"), 0, at("2026-12-12T00:00:00Z")), p = of(5, 120);
    expect(seatWords({ ...f, seat: "14A" }, p)).toBe("Seat 14A is a window on the left, the shady side.");
    expect(seatWords({ ...f, seat: "14c" }, p)).toBeUndefined(); expect(seatWords({ ...f, seat: "14A" }, of(0, 0, 0, 150))).toBeUndefined();
  });
});
