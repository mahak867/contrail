// The maths of the flat map: the same moves as the globe's (logic.ts), on the projection most web maps use. A camera's
// `k` is the radius in pixels of the globe the map was unrolled from, so the world is 2πk pixels wide.
import { subsolarPoint, type Coord } from "../core/geo";
import { MAX_LAT as TURN, wrapLon, type Camera, type Size } from "./logic";

const rad = (d: number) => (d * Math.PI) / 180, deg = (r: number) => (r * 180) / Math.PI;
const clamp = (x: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, x));
/** Where the projection is cut, so that the world is a square. */
export const EDGE = 85.0511287798;
export const TWO_PI = Math.PI * 2;
/** How far up the map a latitude is, from -π at the south edge to π at the north. */
export const up = (lat: number): number => Math.log(Math.tan(Math.PI / 4 + rad(clamp(lat, -EDGE, EDGE)) / 2));
export const latAt = (y: number): number => deg(2 * Math.atan(Math.exp(y)) - Math.PI / 2);
/** The zoom number web maps use: at 0 the world is 256 pixels wide, and each step doubles it. */
export const zoomOf = (k: number): number => Math.log2((TWO_PI * k) / 256);

/** The closest zoom: about 150 m a pixel, as far as the lines hold up. */
export const MAX_K = (256 * 2 ** 9) / TWO_PI;
/** As far as a hand zooms out: the world fills the map, so no place shows twice. */
export const minK = (s: Size): number => Math.max(s.w, s.h, 120) / TWO_PI;
/** Framing a long route beside a panel may go further, down to a world this wide, and repeats it at the sides. */
const SMALLEST = 260 / TWO_PI;

/** Keeps the top and bottom of the world at the edges of the map, or all of the world on the map when it is
 *  shorter. `middle` is where the camera's place is drawn. */
export function clampCamera(c: Camera, s: Size, middle = s.h / 2): Camera {
  const k = clamp(c.k, SMALLEST, MAX_K), lo = -Math.PI + (s.h - middle) / k, hi = Math.PI - middle / k;
  // With room to spare the world may slide in it, but not leave it.
  const y = clamp(up(c.lat), Math.min(lo, hi), Math.max(lo, hi));
  return { lat: latAt(y), lon: wrapLon(c.lon), k };
}

/** The camera that shows every place inside `room`, across the date line when that is shorter. */
export function fit(places: Coord[], room: Size): Camera {
  if (!places.length) return { lat: 24, lon: 10, k: room.w / TWO_PI };
  const lons = places.map((p) => wrapLon(p.lon)).sort((a, b) => a - b);
  // The widest stretch with nothing in it is what stays off the map.
  let gap = lons[0]! + 360 - lons.at(-1)!, west = lons[0]!;
  for (let i = 1; i < lons.length; i++) if (lons[i]! - lons[i - 1]! > gap) { gap = lons[i]! - lons[i - 1]!; west = lons[i]!; }
  const wide = rad(360 - gap), ys = places.map((p) => up(p.lat)), lo = Math.min(...ys), hi = Math.max(...ys);
  return { lat: latAt((lo + hi) / 2), lon: wrapLon(west + (360 - gap) / 2), k: clamp(Math.min(room.w / Math.max(wide, 1e-6), room.h / Math.max(hi - lo, 1e-6)), 1, 5_000) };
}
export function drag(c: Camera, dx: number, dy: number): Camera {
  return { ...c, lon: wrapLon(c.lon - deg(dx / c.k)), lat: latAt(clamp(up(c.lat) + dy / c.k, -Math.PI, Math.PI)) };
}
export function zoomAt(c: Camera, factor: number, dx: number, dy: number, s: Size): Camera {
  const k = clamp(c.k * factor, Math.min(c.k, minK(s)), MAX_K), d = 1 / c.k - 1 / k;
  return { k, lon: wrapLon(c.lon + deg(dx * d)), lat: latAt(clamp(up(c.lat) - dy * d, -Math.PI, Math.PI)) };
}
export function between(a: Camera, b: Camera, t: number): Camera {
  if (t <= 0) return a;
  if (t >= 1) return b;
  const dl = wrapLon(b.lon - a.lon), ya = up(a.lat), dy = up(b.lat) - ya;
  const px = Math.hypot(rad(dl), dy) * Math.min(a.k, b.k), dip = clamp((px - 600) / 4_000, 0, 0.6);
  return { lon: wrapLon(a.lon + dl * t), lat: latAt(ya + dy * t), k: a.k * (b.k / a.k) ** t * (1 - dip * Math.sin(Math.PI * t)) };
}
/** The flat camera that shows the middle of the globe at the size it has there, and back. */
export const fromGlobe = (c: Camera): Camera => ({ ...c, k: c.k * Math.cos(rad(c.lat)) });
export const toGlobe = (c: Camera): Camera => ({ ...c, lat: clamp(c.lat, -TURN, TURN), k: c.k / Math.max(0.1, Math.cos(rad(c.lat))) });

/** Canvas x and y of a place: the copy of it nearest the middle. */
export const place = (p: Coord, c: Camera, cx: number, cy: number): [number, number] => [cx + rad(wrapLon(p.lon - c.lon)) * c.k, cy - (up(p.lat) - up(c.lat)) * c.k];
/** How far each copy of the world on show is from the middle one, in pixels; 0 first. */
export function copies(k: number, cx: number, width: number): number[] {
  const world = TWO_PI * k, out = [0];
  for (let dx = world; cx - world / 2 + dx < width; dx += world) out.push(dx);
  for (let dx = -world; cx + world / 2 + dx > 0; dx -= world) out.push(dx);
  return out;
}
/** A line as canvas points that never jump at the date line, once for each copy of the world it shows on. */
export function unrolled(pts: Coord[], c: Camera, cx: number, cy: number, width: number): [number, number][][] {
  if (!pts.length) return [];
  const y0 = up(c.lat), world = TWO_PI * c.k;
  let lon = wrapLon(pts[0]!.lon - c.lon);
  const line = pts.map((p, i): [number, number] => { if (i) lon += wrapLon(p.lon - pts[i - 1]!.lon); return [cx + rad(lon) * c.k, cy - (up(p.lat) - y0) * c.k]; });
  const xs = line.map((p) => p[0]), lo = Math.min(...xs), hi = Math.max(...xs), out: [number, number][][] = [];
  for (let n = Math.ceil((-40 - hi) / world); lo + n * world < width + 40; n++) out.push(n ? line.map(([x, y]) => [x + n * world, y]) : line);
  return out;
}

export interface TileAt { z: number; x: number; y: number; /** Canvas corner and side. */ left: number; top: number; side: number }
/** The tile level for a zoom: each serves two steps. */
export const levelFor = (zoom: number): number => (zoom < 2.5 ? 0 : zoom < 4.5 ? 2 : zoom < 6.5 ? 4 : 6);
/** The tiles that cover the canvas. */
export function tilesIn(c: Camera, s: Size, cx: number, cy: number, z = levelFor(zoomOf(c.k))): TileAt[] {
  const n = 2 ** z, world = TWO_PI * c.k, side = world / n, x0 = cx - (rad(c.lon) + Math.PI) * c.k, y0 = cy - (Math.PI - up(c.lat)) * c.k, out: TileAt[] = [];
  for (let ty = Math.max(0, Math.floor(-y0 / side)); ty < n && y0 + ty * side < s.h; ty++)
    for (let tx = Math.floor(-x0 / side); x0 + tx * side < s.w; tx++) out.push({ z, x: ((tx % n) + n) % n, y: ty, left: x0 + tx * side, top: y0 + ty * side, side });
  return out;
}

/** The sun's height, as a sine, where its upper edge touches the horizon and where the last of twilight has gone (12 degrees down). */
const SET = Math.sin(rad(-0.833)), DARK = Math.sin(rad(-12));
/** How deep the night is over a grid of points `step` pixels apart, 0 by day to 1 after twilight; null when it is day everywhere. */
export function nightOver(c: Camera, cx: number, cy: number, w: number, h: number, step: number, secs: number): Float32Array | null {
  const sun = subsolarPoint(secs), sd = Math.sin(rad(sun.lat)), cd = Math.cos(rad(sun.lat)), y0 = up(c.lat), out = new Float32Array(w * h);
  const across = Array.from({ length: w }, (_, x) => cd * Math.cos(rad(c.lon - sun.lon) + (x * step - cx) / c.k));
  let any = false;
  for (let y = 0; y < h; y++) {
    const f = rad(latAt(y0 + (cy - y * step) / c.k)), a = Math.sin(f) * sd, b = Math.cos(f);
    for (let x = 0; x < w; x++) {
      const t = clamp((SET - a - b * across[x]!) / (SET - DARK), 0, 1);
      if (t > 0) { out[y * w + x] = t * t * (3 - 2 * t); any = true; }
    }
  }
  return any ? out : null;
}
/** Fainter close in, where the whole map is on one side of the line and the streets matter more. */
export const shadeFor = (zoom: number): number => clamp(1 - (zoom - 4) * 0.15, 0.55, 1);
