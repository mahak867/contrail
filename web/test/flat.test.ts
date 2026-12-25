import { describe, expect, it } from "vitest";
import { isCut } from "../src/map/basemap";
import * as flat from "../src/map/flat";
import { unpack } from "../src/map/land";
import { wrapLon } from "../src/map/logic";
import { meets, wrapName } from "../src/map/names";

const LHR = { lat: 51.47, lon: -0.45 }, JFK = { lat: 40.64, lon: -73.78 }, HND = { lat: 35.55, lon: 139.78 }, SFO = { lat: 37.62, lon: -122.38 };
const size = { w: 900, h: 600 };

describe("the flat map", () => {
  it("puts a latitude back where it came from", () => { for (const lat of [-80, -33.9, 0, 51.5, 80]) expect(flat.latAt(flat.up(lat))).toBeCloseTo(lat, 8); expect(flat.up(90)).toBeCloseTo(Math.PI, 6); });
  it("shows both ends of a route", () => {
    const c = flat.clampCamera(flat.fit([LHR, JFK], { w: 800, h: 500 }), size);
    for (const p of [LHR, JFK]) { const [x, y] = flat.place(p, c, 450, 300); expect(x).toBeGreaterThan(49); expect(x).toBeLessThan(851); expect(y).toBeGreaterThan(49); expect(y).toBeLessThan(551); }
  });
  it("frames a Pacific route across the date line, not round the other way", () => {
    const c = flat.fit([SFO, HND], size);
    expect(Math.abs(wrapLon(c.lon - 180))).toBeLessThan(15);
  });
  it("keeps the world's top and bottom at the edges, also when the middle is off centre", () => {
    for (const middle of [300, 200]) for (const lat of [85, -85]) {
      const c = flat.clampCamera({ lat, lon: 0, k: 200 }, size, middle), top = flat.place({ lat: flat.EDGE, lon: 0 }, c, 450, middle)[1], bottom = flat.place({ lat: -flat.EDGE, lon: 0 }, c, 450, middle)[1];
      expect(top).toBeLessThanOrEqual(0.001); expect(bottom).toBeGreaterThanOrEqual(599.999);
    }
  });
  it("fits a long route beside a wide panel, repeating the world rather than hiding an end", () => {
    const wide = { w: 745, h: 768 }, SYD = { lat: -33.95, lon: 151.18 };
    const c = flat.clampCamera(flat.fit([LHR, SYD], { w: 180, h: 600 }), wide), [a] = flat.place(LHR, c, 560, 384), [b] = flat.place(SYD, c, 560, 384);
    expect(a).toBeGreaterThan(465); expect(b).toBeLessThan(655);
    expect(flat.copies(c.k, 560, 745).length).toBeGreaterThan(1);
    // By hand it goes no further out, and not back to a jump either.
    expect(flat.zoomAt(c, 0.5, 0, 0, wide).k).toBe(c.k); expect(flat.zoomAt(c, 1.1, 0, 0, wide).k).toBeCloseTo(c.k * 1.1, 6);
    expect(flat.copies(500, 450, 900)).toEqual([0]);
  });
  it("keeps the place under the pointer while it zooms", () => {
    const c = { ...LHR, k: 1500 }, [x, y] = flat.place(JFK, c, 0, 0), z = flat.zoomAt(c, 1.7, x, y, size), [x2, y2] = flat.place(JFK, z, 0, 0);
    expect(z.k).toBeCloseTo(2550, 6); expect(x2).toBeCloseTo(x, 4); expect(y2).toBeCloseTo(y, 4);
  });
  it("moves with the hand", () => { const c = { ...LHR, k: 1500 }, [x, y] = flat.place(LHR, flat.drag(c, 40, -25), 0, 0); expect(x).toBeCloseTo(40, 6); expect(y).toBeCloseTo(-25, 6); });
  it("goes between two views and back to the globe at the same size", () => {
    const a = { ...LHR, k: 900 }, b = { ...JFK, k: 2000 };
    expect(flat.between(a, b, 0)).toEqual(a); expect(flat.between(a, b, 1)).toEqual(b);
    const g = flat.toGlobe(flat.fromGlobe(a)); expect(g.k).toBeCloseTo(900, 6); expect(g.lat).toBe(LHR.lat);
  });
  it("draws a line over the date line without a jump, once on each side it shows", () => {
    const lines = flat.unrolled([{ lat: 10, lon: 170 }, { lat: 10, lon: -170 }], { lat: 0, lon: 0, k: 143.3 }, 450, 300, 900);
    expect(lines).toHaveLength(2);
    for (const l of lines) expect(Math.abs(l[1]![0] - l[0]![0])).toBeCloseTo(50, 0);
  });
  it("asks only for the tiles on show", () => {
    const c = { lat: 51.5, lon: 0, k: (256 * 2 ** 7) / flat.TWO_PI }, t = flat.tilesIn(c, size, 450, 300);
    expect(t.every((x) => x.z === 6)).toBe(true); expect(t.length).toBeLessThanOrEqual(9);
    expect(t.some((x) => x.x === 31) && t.some((x) => x.x === 32)).toBe(true);
    // Across the date line the count starts again.
    const seam = flat.tilesIn({ ...c, lon: 180 }, size, 450, 300).map((x) => x.x);
    expect(seam).toContain(63); expect(seam).toContain(0);
    expect([1, 3, 5, 8].map(flat.levelFor)).toEqual([0, 2, 4, 6]);
  });
});

describe("map files", () => {
  it("tells a shore from the edge of a tile, the date line and the bottom of the map", () => {
    expect(isCut(-48, 10, -48, 900, 4, 3, 3)).toBe(true); expect(isCut(20, 4144, 900, 4144, 4, 3, 3)).toBe(true);
    expect(isCut(0, 10, 0, 900, 4, 0, 3)).toBe(true); expect(isCut(0, 10, 0, 900, 4, 3, 3)).toBe(false);
    expect(isCut(10, 4096, 900, 4096, 2, 1, 3)).toBe(true); expect(isCut(10, 20, 30, 40, 4, 0, 0)).toBe(false);
  });
  it("reads a line back from its steps", () => expect(unpack([[100, 50, -10, 5]], 0.01).coordinates).toEqual([[[1, 0.5], [0.9, 0.55]]]));
  it("splits a long name near its middle and leaves a short one", () => { expect(wrapName("United States of America")).toEqual(["United States", "of America"]); expect(wrapName("Sri Lanka")).toEqual(["Sri Lanka"]); });
  it("knows when two names meet", () => { expect(meets({ x0: 0, y0: 0, x1: 10, y1: 10 }, { x0: 9, y0: 9, x1: 20, y1: 20 })).toBe(true); expect(meets({ x0: 0, y0: 0, x1: 10, y1: 10 }, { x0: 10, y0: 0, x1: 20, y1: 10 })).toBe(false); });
});
