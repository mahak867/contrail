import { describe, expect, it } from "vitest";
import { distanceKm, interpolate } from "../src/core/geo";
import { angle, between, clampCamera, distanceToLine, drag, ease, fit, frame, groupLabels, labelWidth, MAX_K, minK, moveTime, onGlobe, routeWords, splitRoute, wrapLon, zoomAt } from "../src/map/logic";

const LHR = { lat: 51.47, lon: -0.45 }, JFK = { lat: 40.64, lon: -73.78 }, HND = { lat: 35.55, lon: 139.78 }, AKL = { lat: -37, lon: 174.79 }, SYD = { lat: -33.95, lon: 151.18 };
const size = { w: 400, h: 300 };

describe("fit", () => {
  const inside = (places: { lat: number; lon: number }[]) => {
    const c = fit(places, size);
    return places.map((p) => onGlobe(p, c)).every((p) => p.z > 0 && Math.abs(p.x * c.k) <= 200.5 && Math.abs(p.y * c.k) <= 150.5);
  };
  it("puts both ends of a route on screen", () => {
    expect(inside([LHR, JFK])).toBe(true);
    expect(inside([JFK, HND])).toBe(true);
  });
  it("frames a route over the date line around the Pacific", () => {
    const c = fit([AKL, { lat: 21.3, lon: -157.9 }], size);
    expect(Math.abs(wrapLon(c.lon - 180))).toBeLessThan(20);
  });
  it("shows the whole globe when places are too far apart for one side", () => {
    const c = fit([LHR, JFK, HND, SYD, { lat: -23, lon: -46 }], size);
    expect(c.k).toBeCloseTo(162, 0);
  });
  it("has an answer for no places, one place and places that cancel out", () => {
    for (const p of [[], [LHR], [{ lat: 0, lon: 0 }, { lat: 0, lon: 180 }]]) {
      const c = fit(p, size);
      expect([c.lat, c.lon, c.k].every(Number.isFinite)).toBe(true);
    }
    expect(fit([LHR], size).k).toBeLessThanOrEqual(MAX_K);
  });
  it("keeps some room when the insets are larger than the map", () => {
    expect(frame(size, { top: 0, right: 0, bottom: 200, left: 0 })).toEqual({ x: 0, y: 0, w: 400, h: 100 });
    expect(frame(size, { top: 400, right: 0, bottom: 400, left: 0 }).h).toBe(100);
  });
});

describe("camera", () => {
  const a = { ...LHR, k: 300 }, b = { ...JFK, k: 900 };
  it("starts and ends exactly where asked", () => { expect(between(a, b, 0)).toEqual(a); expect(between(a, b, 1)).toEqual(b); expect(ease(0)).toBe(0); expect(ease(1)).toBe(1); });
  it("goes the short way across the date line", () => {
    const m = between({ lat: 0, lon: 170, k: 300 }, { lat: 0, lon: -170, k: 300 }, 0.5);
    expect(Math.abs(m.lon)).toBeCloseTo(180, 5);
  });
  it("draws back on a long move when zoomed in, not on a short one", () => {
    expect(between({ ...LHR, k: 4000 }, { ...JFK, k: 4000 }, 0.5).k).toBeLessThan(3000);
    expect(between(a, { ...LHR, k: 300, lon: 5 }, 0.5).k).toBeCloseTo(300, 5);
  });
  it("keeps moves under 1.3 seconds", () => { expect(moveTime(a, a)).toBe(320); expect(moveTime(a, { ...SYD, k: 9000 })).toBe(1300); });
  it("drags the surface with the pointer", () => {
    const c = drag({ lat: 0, lon: 0, k: 300 }, 30, -30);
    expect(c.lon).toBeLessThan(0); expect(c.lat).toBeLessThan(0);
    expect(drag({ lat: 80, lon: 0, k: 100 }, 0, 500).lat).toBeLessThanOrEqual(86);
  });
  it("keeps the place under the pointer while zooming", () => {
    const c = { lat: 45, lon: 10, k: 400 }, z = zoomAt(c, 1.5, 90, -60, { w: 800, h: 600 });
    const p = interpolate({ lat: 45, lon: 10 }, { lat: 60, lon: 40 }, 0.4);
    const before = onGlobe(p, c);
    const at = zoomAt(c, 1.5, before.x * c.k, -before.y * c.k, { w: 800, h: 600 }), after = onGlobe(p, at);
    expect(Math.hypot(before.x * c.k - after.x * at.k, before.y * c.k - after.y * at.k)).toBeLessThan(12);
    expect(z.k).toBe(600);
  });
  it("stays within its limits", () => {
    expect(clampCamera({ lat: 99, lon: 190, k: 1e9 }, size)).toEqual({ lat: 86, lon: -170, k: MAX_K });
    expect(zoomAt({ lat: 0, lon: 0, k: 300 }, 0.001, 0, 0, size).k).toBe(minK(size));
  });
});

describe("splitRoute", () => {
  it("splits at the share flown and joins there", () => {
    const { behind, ahead } = splitRoute(LHR, JFK, "active", 0.25);
    expect(distanceKm(LHR, behind.at(-1)!) / distanceKm(LHR, JFK)).toBeCloseTo(0.25, 3);
    expect(distanceKm(behind.at(-1)!, ahead[0]!)).toBeLessThan(0.01);
  });
  it("goes through a plane that is off the great circle", () => {
    const at = { lat: 60, lon: -30 }, { behind, ahead } = splitRoute(LHR, JFK, "active", 0.4, at);
    expect(distanceKm(behind.at(-1)!, at)).toBeLessThan(0.01); expect(distanceKm(ahead[0]!, at)).toBeLessThan(0.01);
  });
  it("is all solid once flown and all dashed before", () => {
    expect(splitRoute(LHR, JFK, "flown").ahead).toEqual([]);
    expect(splitRoute(LHR, JFK, "active", 1).ahead).toEqual([]);
    expect(splitRoute(LHR, JFK, "planned").behind).toEqual([]);
    expect(splitRoute(LHR, JFK, "active", 0).behind).toEqual([]);
    expect(splitRoute(LHR, JFK, "active", 0, LHR).behind).toEqual([]);
    expect(splitRoute(LHR, LHR, "flown").behind).toEqual([]);
  });
});

describe("groupLabels", () => {
  const dot = (code: string, x: number, y: number, weight = 1) => ({ code, x, y, weight });
  it("leaves clear labels alone", () => expect(groupLabels([dot("LHR", 0, 0), dot("JFK", 200, 0)]).map((l) => l.text).sort()).toEqual(["JFK", "LHR"]));
  it("names the busiest and counts the rest", () => {
    const l = groupLabels([dot("CDG", 8, 6), dot("LHR", 0, 0, 5), dot("AMS", 12, -4), dot("JFK", 300, 0)]);
    expect(l.map((x) => x.text).sort()).toEqual(["JFK", "LHR +2"]);
  });
  it("never leaves two labels printed over each other", () => {
    const l = groupLabels(Array.from({ length: 40 }, (_, i) => dot(`A${String(i).padStart(2, "0")}`, (i * 37) % 260, (i * 53) % 90, i % 5)));
    expect(l.reduce((n, x) => n + x.members.length, 0)).toBe(40);
    for (const a of l) for (const b of l) if (a !== b) expect(Math.abs(a.x - b.x) >= (a.w + b.w) / 2 || Math.abs(a.y - b.y) >= 18, `${a.text} on ${b.text}`).toBe(true);
    expect(l[0]!.w).toBe(labelWidth(l[0]!.text));
  });
});

describe("the rest", () => {
  it("measures to a line with gaps", () => {
    expect(distanceToLine(5, 4, [[0, 0], [10, 0]])).toBe(4);
    expect(distanceToLine(5, 4, [[0, 0], null, [10, 0]])).toBe(Infinity);
    expect(angle(LHR, LHR)).toBe(0);
  });
  it("says a route in words", () => {
    const from = { city: "London", iata: "LHR" }, to = { city: "New York", iata: "JFK" };
    expect(routeWords({ from, to, style: "active", progress: 0.452, plane: { live: false } })).toBe("London to New York, 45 percent flown, position estimated");
    expect(routeWords({ from, to, style: "planned" })).toBe("London to New York, planned");
  });
});
