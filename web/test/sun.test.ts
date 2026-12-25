// Day and night on the maps: the sun's place against the sunrise and sunset times almanacs give, and what the maps make of it.
import { describe, expect, it } from "vitest";
import { subsolarPoint, sunAltitude, type Coord } from "../src/core/geo";
import { starAt, turnOf } from "../src/map/earth";
import * as flat from "../src/map/flat";

const at = (iso: string) => Date.parse(iso) / 1000;
const CHENNAI = { lat: 13.0827, lon: 80.2707 }, LONDON = { lat: 51.5074, lon: -0.1278 }, SYDNEY = { lat: -33.8688, lon: 151.2093 };
/** When the sun's upper edge crosses the horizon (0.833 degrees counts its size and the bend of the air), near a time. */
function crossing(p: Coord, near: number): number {
  let lo = near - 3 * 3600, hi = near + 3 * 3600;
  const above = (t: number) => sunAltitude(p, t) > -0.833, first = above(lo);
  expect(above(hi)).toBe(!first);
  while (hi - lo > 1) { const mid = (lo + hi) / 2; if (above(mid) === first) lo = mid; else hi = mid; }
  return lo;
}
// Rise and set in UTC from an independent library (astronomy-engine 2.1.19); London's match the printed almanac.
const TIMES: [string, Coord, string, string][] = [
  ["Chennai, equinox", CHENNAI, "2026-03-20T00:43:18Z", "2026-03-20T12:49:44Z"], ["Chennai, June solstice", CHENNAI, "2026-06-21T00:13:47Z", "2026-06-21T13:07:36Z"], ["Chennai, December solstice", CHENNAI, "2026-12-21T00:56:07Z", "2026-12-21T12:17:37Z"],
  ["London, equinox", LONDON, "2026-03-20T06:03:24Z", "2026-03-20T18:13:30Z"], ["London, June solstice", LONDON, "2026-06-21T03:43:08Z", "2026-06-21T20:21:31Z"], ["London, December solstice", LONDON, "2026-12-21T08:03:43Z", "2026-12-21T15:53:26Z"],
  ["Sydney, equinox", SYDNEY, "2026-03-19T19:57:57Z", "2026-03-20T08:06:57Z"], ["Sydney, June solstice", SYDNEY, "2026-06-20T20:59:59Z", "2026-06-21T06:53:47Z"], ["Sydney, December solstice", SYDNEY, "2026-12-20T18:40:37Z", "2026-12-21T09:05:25Z"],
];
describe("the sun's place", () => {
  it.each(TIMES)("%s: rises and sets within two minutes of the real times", (_, p, rise, set) => {
    expect(Math.abs(crossing(p, at(rise)) - at(rise))).toBeLessThan(120);
    expect(Math.abs(crossing(p, at(set)) - at(set))).toBeLessThan(120);
  });
  it("leans with the seasons", () => {
    expect(subsolarPoint(at("2026-06-21T12:00:00Z")).lat).toBeCloseTo(23.4, 0);
    expect(subsolarPoint(at("2026-12-21T12:00:00Z")).lat).toBeCloseTo(-23.4, 0);
    expect(Math.abs(subsolarPoint(at("2026-03-20T14:46:00Z")).lat)).toBeLessThan(0.1);
  });
});

describe("day and night on the globe", () => {
  const seen = (cam: { lat: number; lon: number }, p: Coord) => {
    const t = turnOf({ ...cam, k: 300 }), f = (p.lat * Math.PI) / 180, l = (p.lon * Math.PI) / 180, v = [Math.cos(f) * Math.sin(l), Math.sin(f), Math.cos(f) * Math.cos(l)];
    return [0, 3, 6].map((i) => t[i]! * v[0]! + t[i + 1]! * v[1]! + t[i + 2]! * v[2]!);
  };
  it("lights each place by the real sun, however the globe is turned", () => {
    const t = at("2026-12-25T06:30:00Z"), sun = subsolarPoint(t);
    for (const lon of [-170, -20, 80, 135]) {
      const a = seen({ lat: 16, lon }, CHENNAI), b = seen({ lat: 16, lon }, sun), sine = a[0]! * b[0]! + a[1]! * b[1]! + a[2]! * b[2]!;
      expect((Math.asin(sine) * 180) / Math.PI).toBeCloseTo(sunAltitude(CHENNAI, t), 1);
    }
  });
  it("shows the sun only past the edge, on the side it is on", () => {
    const sun = { lat: 0, lon: 0 };
    expect(starAt({ lat: 0, lon: 180, k: 300 }, sun).shows).toBe(0);
    expect(starAt({ lat: 0, lon: 0, k: 300 }, sun).shows).toBe(0);
    expect(starAt({ lat: 0, lon: 90, k: 300 }, sun).shows).toBe(0);
    // Turned past the middle of the night, it comes out in the east, where the sun is about to rise.
    const out = starAt({ lat: 0, lon: -160, k: 300 }, sun);
    expect(out.shows).toBe(1); expect(out.x).toBeGreaterThan(1); expect(out.y).toBeCloseTo(0);
    expect(starAt({ lat: 0, lon: 160, k: 300 }, sun).x).toBeLessThan(-1);
    expect(starAt({ lat: 20, lon: 180, k: 300 }, sun).y).toBeGreaterThan(1);
  });
});

describe("night on the flat map", () => {
  /** How deep the night is at a place, with the map centred on it. */
  const depth = (p: Coord, t: number) => flat.nightOver({ ...p, k: 200 }, 80, 80, 21, 21, 8, t)?.[10 * 21 + 10] ?? 0;
  it("begins at sunset and is full when twilight ends", () => {
    const set = at("2026-12-21T12:17:37Z");
    expect(depth(CHENNAI, set - 600)).toBe(0);
    expect(depth(CHENNAI, set + 25 * 60)).toBeGreaterThan(0.3); expect(depth(CHENNAI, set + 25 * 60)).toBeLessThan(0.7);
    expect(depth(CHENNAI, set + 60 * 60)).toBe(1);
  });
  it("has polar night and midnight sun", () => {
    const tromso = { lat: 69.65, lon: 18.96 };
    expect(depth(tromso, at("2026-12-21T22:00:00Z"))).toBe(1);
    expect(flat.nightOver({ ...tromso, k: 4000 }, 80, 80, 21, 21, 8, at("2026-06-21T22:45:00Z"))).toBeNull();
  });
  it("is fainter close in", () => { expect(flat.shadeFor(2)).toBe(1); expect(flat.shadeFor(9)).toBe(0.55); });
});
