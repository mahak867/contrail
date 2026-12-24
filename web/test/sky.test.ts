import rows from "../public/data/airports.json?raw";
import { describe, expect, it } from "vitest";
import { Airports } from "../src/core/airports";
import { positionEstimate } from "../src/core/clock";
import { distanceKm } from "../src/core/geo";
import { makeFlight } from "../src/data/sample";
import { ahead, band, callsignsOf, chartPoint, elevation, fists, glide, growTrails, headingFrom, kindChips, kindOf, knownSize, lightAt, nextAsk, OUTLINE, overhead, passingSoon, placeLabels, plainCallsign, RANGE_KM, relative, roundSpot, sampleSky, turnTowards, upWords, type LabelItem, type Plane, type TrailPoint } from "../src/sky/logic";

const HERE = { lat: 51.47, lon: -0.45 }, T = Date.UTC(2026, 11, 24, 12) / 1000;
const plane = (p: Partial<Plane> = {}): Plane => ({ hex: "abc", callsign: "BAW12", lat: 51.6, lon: -0.45, altitudeFt: 12_000, onGround: false, speedKt: 300, track: 180, climbFpm: 0, type: "B789", registration: "G-X", category: "A5", military: false, squawk: null, seenAt: T, ...p });

describe("geometry", () => {
  it("puts a plane overhead at 90 and a far one near the horizon", () => {
    expect(elevation(0, 30_000)).toBeCloseTo(90); expect(elevation(9.144, 30_000)).toBeCloseTo(45, 0); expect(elevation(400, 30_000)).toBeLessThan(0);
  });
  it("draws straight up in the middle, the horizon on the rim, and the way you face on top", () => {
    expect(Math.hypot(...Object.values(chartPoint(123, 90, 0, 100)))).toBeCloseTo(0);
    const e = chartPoint(90, 0, 0, 100); expect(e.x).toBeCloseTo(100); expect(e.y).toBeCloseTo(0);
    const up = chartPoint(90, 0, 90, 100); expect(up.x).toBeCloseTo(0); expect(up.y).toBeCloseTo(-100);
    expect(Math.hypot(...Object.values(chartPoint(10, -5, 0, 100)))).toBeCloseTo(100);
    expect(relative(350, 10)).toBe(-20); expect(relative(180, 0)).toBe(180);
  });
  it("carries a plane on for at most half a minute", () => {
    const p = plane();
    expect(distanceKm(p, glide(p, T + 10))).toBeCloseTo((300 * 1.852 * 10) / 3600, 2);
    expect(distanceKm(p, glide(p, T + 300))).toBeCloseTo((300 * 1.852 * 30) / 3600, 2);
    expect(glide(plane({ track: null }), T + 10)).toMatchObject({ lat: p.lat }); expect(ahead(plane({ speedKt: null }), 60)).toBeNull();
    expect(ahead(plane({ climbFpm: -20_000 }), 60)!.altitudeFt).toBe(0);
  });
});

describe("kinds and sizes", () => {
  it.each([["A388", "wide"], ["B38M", "narrow"], ["A20N", "narrow"], ["E75L", "regional"], ["C172", "light"], ["ZZZZ", undefined], [null, undefined]] as const)("%s is %s", (t, s) => expect(knownSize(t)).toBe(s));
  it.each([
    [{ type: "B789", callsign: "BAW12" }, "airliner"], [{ type: "GLF6", callsign: "N1" }, "business"], [{ type: "E55P", callsign: "EJA345" }, "business"], [{ type: "C172", callsign: "N172SF" }, "private"],
    [{ type: "EC35", callsign: "N135LF" }, "helicopter"], [{ type: "C17", callsign: "RCH871" }, "military"], [{ type: "B738", military: true }, "military"], [{ type: null, category: "A7" }, "helicopter"],
    [{ type: null, category: "A2", callsign: "SKW5521" }, "airliner"], [{ type: null, category: null, callsign: "GABCD" }, "private"], [{ type: null, category: null, callsign: null }, "other"],
  ] as const)("%o is %s", (p, k) => expect(kindOf({ category: null, callsign: null, military: false, ...p })).toBe(k));
  it("bands heights", () => expect([9_999, 10_000, 25_000, 25_001, null].map(band)).toEqual(["low", "mid", "mid", "high", "unknown"]));
  it("has a closed outline for each size", () => { for (const p of Object.values(OUTLINE)) expect(p).toMatch(/^M0 -.*Z$/); });
});

describe("overhead", () => {
  it("lists planes in range and in the air, nearest first", () => {
    const list = overhead(HERE, [plane({ hex: "far", lat: 51.8 }), plane({ hex: "near", lat: 51.5 }), plane({ hex: "ground", onGround: true }), plane({ hex: "old", seenAt: T - 90 }), plane({ hex: "away", lat: 53 })], T);
    expect(list.map((s) => s.id)).toEqual(["near", "far"]);
    expect(list[0]!.airline).toBe("British Airways");
    expect(kindChips(list)).toEqual([]);
    expect(kindChips([...list, ...overhead(HERE, [plane({ type: "C172" })], T)])).toEqual([{ kind: "airliner", count: 2 }, { kind: "private", count: 1 }]);
  });
  const db = new Airports(JSON.parse(rows));
  const mine = makeFlight("BA 12", "British Airways", db.get("LHR")!, db.get("JFK")!, T - 2 * 3600, 0, T);
  it("matches your flight to its plane by any of its callsigns", () => {
    expect([...callsignsOf(mine)].sort()).toEqual(["BA12", "BAW12"]); expect(plainCallsign("baw 0012")).toBe("BAW12");
    const list = overhead(HERE, [plane({ callsign: "BAW012" })], T, [mine]);
    expect(list).toHaveLength(1); expect(list[0]!.own).toBe(mine); expect(list[0]!.estimated).toBe(false);
  });
  it("adds your flight from its times when no plane matches, only where it would be in view", () => {
    const over = positionEstimate(mine, T).coord;
    const [s] = overhead(over, [], T, [mine]);
    expect(s).toMatchObject({ estimated: true }); expect(s!.own).toBe(mine); expect(s!.up).toBeGreaterThan(80);
    expect(overhead(HERE, [], T, [mine])).toEqual([]);
    expect(overhead(over, [], T, [{ ...mine, friendName: "Sam" }])).toEqual([]);
  });
  it("warns before a plane passes over, not for one going away", () => {
    const near = (p: Partial<Plane>) => passingSoon(HERE, overhead(HERE, [plane({ lat: 51.55, altitudeFt: 10_000, ...p })], T));
    expect(near({})!.seconds).toBeGreaterThan(20); expect(near({})!.seconds).toBeLessThan(75); expect(near({ track: 0 })).toBeNull();
  });
});

describe("labels", () => {
  it("never overlap each other or a plane, and stay on the chart", () => {
    const items: LabelItem[] = Array.from({ length: 24 }, (_, i) => ({ id: String(i), x: ((i * 71) % 300) - 150, y: ((i * 47) % 300) - 150, w: 60, r: 16 }));
    const at = placeLabels(items, 18, 198), all = [...at.values()];
    expect(all.length).toBeGreaterThan(8);
    all.forEach((a, i) => {
      expect(Math.abs(a.x) + 30).toBeLessThanOrEqual(198);
      for (const b of all.slice(i + 1)) expect(Math.abs(a.x - b.x) >= 60 || Math.abs(a.y - b.y) >= 18).toBe(true);
      for (const p of items) expect(Math.abs(a.x - p.x) >= 46 || Math.abs(a.y - p.y) >= 25).toBe(true);
    });
  });
});

describe("words, compass and asking", () => {
  it("says how high to look", () => { expect(upWords(4)).toBe("Just above the horizon"); expect(upWords(80)).toBe("Nearly overhead"); expect(fists(21)).toBe("about 2 fists above the horizon"); expect(fists(3)).toBeNull(); expect(fists(85)).toBeNull(); });
  it("knows day from night", () => { expect(lightAt(HERE, T)).toBe("day"); expect(lightAt(HERE, T + 12 * 3600)).toBe("night"); });
  it("reads iPhone and Android compasses", () => {
    expect(headingFrom({ alpha: 10, webkitCompassHeading: 350 }, 90)).toBe(80); expect(headingFrom({ alpha: 90, absolute: true }, 0)).toBe(270);
    expect(headingFrom({ alpha: 90, absolute: false }, 0)).toBeNull(); expect(headingFrom({ alpha: null, absolute: true }, 0)).toBeNull();
    expect(turnTowards(350, 10, 0.5)).toBe(0);
  });
  it("asks less often after failures, and only about a rounded spot", () => { expect([0, 1, 2, 3, 4, 9].map(nextAsk)).toEqual([5, 10, 20, 40, 60, 60]); expect(roundSpot({ lat: 51.47061, lon: -0.46194 })).toEqual({ lat: 51.47, lon: -0.46 }); });
  it("keeps two minutes of trail", () => {
    const m = new Map<string, TrailPoint[]>();
    for (let i = 0; i <= 40; i++) growTrails(m, [plane({ lat: 51 + i * 0.01, seenAt: T + i * 5 })], T + i * 5);
    expect(m.get("abc")!.length).toBe(24);
    growTrails(m, [], T + 1000); expect(m.size).toBe(0);
  });
});

describe("sample sky", () => {
  it("always has planes about, moving without jumps in view", () => {
    for (let i = 0; i < 200; i++) {
      const a = sampleSky(HERE, T + i * 37), b = sampleSky(HERE, T + i * 37 + 1), seen = overhead(HERE, a.planes, T + i * 37);
      expect(seen.length).toBeGreaterThanOrEqual(5);
      for (const s of seen) if (s.km < 44) expect(distanceKm(s.plane, b.planes.find((p) => p.hex === s.id)!)).toBeLessThan(0.3);
      for (const t of a.trails.values()) for (let n = 1; n < t.length; n++) expect(distanceKm(t[n - 1]!, t[n]!)).toBeLessThan(3);
    }
    expect(RANGE_KM).toBeCloseTo(46.3);
  });
});
