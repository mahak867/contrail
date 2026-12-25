import stored from "../basemap/countries.json";
import { describe, expect, it } from "vitest";
import { piecesIn, turnOf } from "../src/map/earth";
import { angle, fit, onGlobe } from "../src/map/logic";
import { countryAt, facing, framePoints, placeWords, readCountries } from "../src/map/where";

const world = readCountries(stored, false), fromIndia = readCountries(stored, true);
const named = (lat: number, lon: number, all = world) => countryAt({ lat, lon }, all)?.country.name ?? null;

describe("which country a place is in", () => {
  it("finds the usual ones, on the coast too", () => {
    expect(named(28.61, 77.21)).toBe("India"); expect(named(13.05, 80.285)).toBe("India"); expect(named(51.5, -0.12)).toBe("United Kingdom"); expect(named(40.7, -74.02)).toBe("United States of America"); expect(named(-33.86, 151.21)).toBe("Australia");
  });
  it("finds small ones", () => { expect(named(1.3, 103.85)).toBe("Singapore"); expect(named(41.903, 12.453)).toMatch(/Vatican|Italy/); expect(named(25.2, 55.3)).toBe("United Arab Emirates"); });
  it("finds both sides of the date line", () => { expect(named(-17.8, 178)).toBe("Fiji"); expect(named(66, -172)).toBe("Russia"); });
  it("says nothing at sea", () => { expect(named(0, -30)).toBeNull(); expect(named(15, 65)).toBeNull(); });
  it("follows India's own map for someone in India", () => { for (const [lat, lon] of [[34.08, 74.8], [35.92, 74.31], [28.2, 94.7]] as const) expect(named(lat, lon, fromIndia)).toBe("India"); expect(named(31.55, 74.34, fromIndia)).toBe("Pakistan"); });
});
describe("framing a country", () => {
  const frame = (lat: number, lon: number) => { const at = countryAt({ lat, lon }, world)!; return framePoints(at.country, at.part); };
  it("takes in all of India", () => {
    const pts = frame(13.05, 80.2), c = fit(pts, { w: 700, h: 700 });
    expect(Math.min(...pts.map((p) => p.lat))).toBeLessThan(9); expect(Math.max(...pts.map((p) => p.lat))).toBeGreaterThan(32);
    for (const p of pts) { const g = onGlobe(p, c); expect(Math.abs(g.x * c.k)).toBeLessThan(352); expect(Math.abs(g.y * c.k)).toBeLessThan(352); }
  });
  it("leaves far territories out", () => {
    expect(Math.min(...frame(48.85, 2.35).map((p) => p.lat))).toBeGreaterThan(40);
    expect(Math.min(...frame(40.7, -74).map((p) => p.lon))).toBeGreaterThan(-130);
  });
  it("keeps a country of islands together", () => { const lons = frame(-6.2, 106.8).map((p) => p.lon); expect(Math.max(...lons) - Math.min(...lons)).toBeGreaterThan(40); });
  it("frames Fiji across the date line, not the whole world", () => { const pts = frame(-17.8, 178), c = fit(pts, { w: 600, h: 600 }); expect(pts.every((p) => angle(p, c) < 6)).toBe(true); });
});
describe("before anyone says where they are", () => {
  it("faces the side this device's clock is on, by old names too", () => {
    const airports = [{ tz: "Asia/Kolkata", lat: 28, lon: 77 }, { tz: "Asia/Kolkata", lat: 13, lon: 80 }, { tz: "Pacific/Fiji", lat: -17, lon: 177.5 }, { tz: "Pacific/Fiji", lat: -17, lon: -179.5 }];
    expect(facing("Asia/Calcutta", airports)).toBeCloseTo(78.5, 1); expect(Math.abs(facing("Pacific/Fiji", airports))).toBeCloseTo(179, 1); expect(facing("Etc/UTC", airports)).toBe(15);
  });
});
describe("the satellite globe", () => {
  it("turns a point on screen into the place that is there", () => {
    const cam = { lat: 20, lon: 78, k: 300 }, m = turnOf(cam), p = { lat: 13, lon: 80 }, g = onGlobe(p, cam);
    const n = [0, 1, 2].map((i) => m[i]! * g.x + m[3 + i]! * g.y + m[6 + i]! * g.z) as [number, number, number];
    expect((Math.asin(n[1]) * 180) / Math.PI).toBeCloseTo(13, 3); expect((Math.atan2(n[0], n[2]) * 180) / Math.PI).toBeCloseTo(80, 3);
  });
  it("asks only for the pieces that show", () => { const india = piecesIn({ lat: 22, lon: 79, k: 1500 }); expect(india).toContain(2); expect(india).not.toContain(0); expect(india).not.toContain(1); expect(piecesIn({ lat: 0, lon: 45, k: 300 }).length).toBeLessThan(8); const pacific = piecesIn({ lat: 30, lon: 180, k: 1500 }); expect(pacific).toEqual(expect.arrayContaining([0, 3])); expect(pacific).not.toContain(1); });
});
describe("what it says", () => {
  const all = world, fields = [{ country: "Italy", city: "Lampedusa", lat: 35.498, lon: 12.618 }, { country: "Gibraltar", city: "Gibraltar", lat: 36.151, lon: -5.35 }, { country: "India", city: "Agatti", lat: 10.824, lon: 72.176 }];
  const words = (lat: number, lon: number, within = 50) => { const me = { lat, lon, within }; return placeWords(me, countryAt(me, all), all, fields); };
  it("names the country when it's sure", () => { expect(words(13.05, 80.2)).toBe("You're in India"); expect(words(13.05, 80.2, 40_000)).toBe("You're in India"); });
  it("only says near when the position is rough or the border close", () => { expect(words(31.6, 74.6, 20_000)).toBe("You're near India"); expect(words(36.14, -5.35)).toBe("You're near Gibraltar"); });
  it("doesn't call a small island the sea", () => { expect(words(10.85, 72.19)).toMatch(/Agatti|India/); expect(words(35.5, 12.6)).toMatch(/Lampedusa|Italy/); expect(words(0, -30)).toBe("You're at sea"); });
});
