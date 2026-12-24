import { describe, expect, it } from "vitest";
import { useAirportRows } from "../src/core/airports";
import { airProgress, featured, gateProgress, nextMilestone, phase, positionEstimate } from "../src/core/clock";
import * as fmt from "../src/core/format";
import { bearing, destination, distanceKm, interpolate, subsolarPoint, sunAltitude } from "../src/core/geo";
import { compactNumber, displayNumber, parseNumber } from "../src/core/number";
import type { Flight } from "../src/core/models";
import { DB, flight, T } from "./helpers";

describe("flight numbers", () => {
  it("reads what people type", () => {
    expect(displayNumber("ua841")).toBe("UA 841");
    expect(displayNumber("UA 0841")).toBe("UA 841");
    expect(compactNumber("ba-117")).toBe("BA117");
    expect(parseNumber("6E 5123")).toEqual({ airline: "6E", number: "5123" });
    expect(parseNumber("EZY123")).toEqual({ airline: "EZY", number: "123" });
    for (const bad of ["", "12", "HELLO", "UA", "UA12345", "123456"]) expect(parseNumber(bad)).toBeNull();
  });
});
describe("geography", () => {
  const lhr = { lat: 51.4706, lon: -0.4619 }, jfk = { lat: 40.6398, lon: -73.7789 };
  it("measures and follows great circles", () => {
    expect(distanceKm(lhr, jfk)).toBeCloseTo(5540, -1.2);
    expect(bearing(lhr, jfk)).toBeGreaterThan(285); expect(bearing(lhr, jfk)).toBeLessThan(290);
    const mid = interpolate(lhr, jfk, 0.5);
    expect(distanceKm(lhr, mid)).toBeCloseTo(distanceKm(mid, jfk), 3);
    expect(mid.lat).toBeGreaterThan(51);
    const there = destination(lhr, bearing(lhr, jfk), distanceKm(lhr, jfk));
    expect(distanceKm(there, jfk)).toBeLessThan(0.5);
  });
  it("puts the sun where it belongs", () => {
    const solstice = Date.UTC(2026, 5, 21, 12) / 1000, s = subsolarPoint(solstice);
    expect(s.lat).toBeCloseTo(23.4, 0); expect(Math.abs(s.lon)).toBeLessThan(1.5);
    expect(sunAltitude(lhr, solstice)).toBeGreaterThan(55);
    expect(sunAltitude(lhr, Date.UTC(2026, 11, 21, 0) / 1000)).toBeLessThan(-50);
  });
});
describe("clock times", () => {
  it("turns a wall clock at an airport into an instant, both sides of a clock change", () => {
    expect(fmt.instant("2026-12-24", "09:30", "Asia/Kolkata")).toBe(Date.UTC(2026, 11, 24, 4, 0) / 1000);
    expect(fmt.instant("2026-03-29", "00:30", "Europe/London")).toBe(Date.UTC(2026, 2, 29, 0, 30) / 1000);
    expect(fmt.instant("2026-03-29", "09:00", "Europe/London")).toBe(Date.UTC(2026, 2, 29, 8, 0) / 1000);
    expect(fmt.localDay(Date.UTC(2026, 11, 24, 20) / 1000, "Asia/Tokyo")).toBe("2026-12-25");
  });
  it("shows durations and countdowns", () => {
    expect(fmt.duration(7500)).toBe("2h 05m"); expect(fmt.duration(2700)).toBe("45m");
    expect(fmt.countdown(3 * 3600 + 62)).toBe("3:01:02"); expect(fmt.countdown(-5)).toBe("0:00"); expect(fmt.countdown(3 * 86400)).toBe("3 days");
    expect(fmt.spokenDuration(3660)).toBe("1 hour 1 minute"); expect(fmt.delay(18)).toBe("18m late"); expect(fmt.delay(-10)).toBe("10m early"); expect(fmt.delay(3)).toBe("On time");
    expect(fmt.relative(T + 30, T)).toBe("now"); expect(fmt.relative(T - 3 * 86400, T)).toBe("3 days ago");
  });
  it("names a zone by its place when there is only an offset", () => { expect(fmt.zone(T, "Asia/Tokyo", "Tokyo")).toMatch(/^(JST|Tokyo time)$/); expect(fmt.zone(T, "Etc/UTC")).toBe("GMT"); });
});
describe("airports", () => {
  it("finds by code first, then city, ignoring accents", () => {
    expect(DB.get("lhr")?.city).toBe("London"); expect(DB.get("EGLL")?.iata).toBe("LHR"); expect(DB.get("")).toBeUndefined();
    const db = useAirportRows([{ i: "AGP", c: "LEMG", n: "Málaga Airport", t: "Málaga", k: "Spain", la: 36.6, lo: -4.5, z: "Europe/Madrid" }]);
    expect(db.search("malaga")[0]?.iata).toBe("AGP"); expect(db.search("agp")[0]?.iata).toBe("AGP"); expect(db.search("  ")).toEqual([]);
  });
});
describe("what a flight is doing", () => {
  const at = (min: number, change: Partial<Flight> = {}) => phase({ ...flight({ dep: T }), ...change }, T + min * 60);
  it("follows the clock from check-in to the gate", () => {
    expect([-2000, -600, -30, -5, 5, 60, 415, 425].map((m) => at(m))).toEqual(["scheduled", "checkIn", "boarding", "gateClosed", "taxiOut", "enRoute", "landed", "arrived"]);
  });
  it("trusts a fresh report, moves past a stale one, and never undoes a cancellation", () => {
    expect(at(-600, { phase: "boarding", phaseIsReported: true, lastUpdated: T - 600 * 60 })).toBe("boarding");
    expect(at(60, { phase: "scheduled", phaseIsReported: true, lastUpdated: T + 59 * 60 })).toBe("enRoute");
    expect(at(-600, { phase: "boarding", phaseIsReported: true, lastUpdated: T - 1200 * 60 })).toBe("checkIn");
    expect(at(60, { phase: "cancelled" })).toBe("cancelled");
  });
  it("estimates progress and position, and says which are live", () => {
    const f = flight({ dep: T }), mid = T + 210 * 60;
    expect(airProgress(f, mid)).toBeGreaterThan(0.4); expect(airProgress(f, mid)).toBeLessThan(0.6);
    expect(gateProgress(f, T - 60)).toBe(0); expect(gateProgress(f, T + 1000 * 60)).toBe(1);
    expect(positionEstimate(f, mid)).toMatchObject({ isLive: false, isDeadReckoned: false });
    const fix = { lat: 52, lon: -20, onGround: false, reportedAt: mid - 60, source: "test", groundSpeedKt: 480, trackDeg: 270 };
    expect(positionEstimate({ ...f, position: fix }, mid).isLive).toBe(true);
    const later = positionEstimate({ ...f, position: fix }, mid + 1800);
    expect(later).toMatchObject({ isLive: false, isDeadReckoned: true }); expect(later.coord.lon).toBeLessThan(-22);
  });
  it("features the flight under way, then the next, then the last", () => {
    const air = flight({ dep: T - 3600, number: "A1 1" }), soon = flight({ dep: T + 3600, number: "A1 2" }), off = { ...flight({ dep: T + 600, number: "A1 3" }), phase: "cancelled" as const }, old = flight({ dep: T - 90000, number: "A1 4" });
    expect(featured([old, soon, air, off], T)?.number).toBe("A1 1"); expect(featured([old, off, soon], T)?.number).toBe("A1 2"); expect(featured([old], T)?.number).toBe("A1 4"); expect(featured([], T)).toBeUndefined();
    expect(nextMilestone(air, T)?.label).toBe("Lands in"); expect(nextMilestone(old, T)).toBeNull();
  });
});
