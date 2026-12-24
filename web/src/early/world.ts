// The world behind the launch page: stars, a globe seen from a cabin window or from space, the sample trip drawn round
// it, and the runway at the end. One canvas; the page decides where the camera is and when to draw.
import { geoOrthographic, geoPath, type GeoPermissibleObjects } from "d3-geo";
import { distanceKm, interpolate, type Coord } from "../core/geo";
import { PLANE_PATH } from "../ui/icons";

/** What the camera sees. `top` is where the globe's upper edge sits, as a share of the height; `k` its radius in pixels. */
export interface Shot { lat: number; lon: number; k: number; top: number; cx: number; dawn: number; stars: number; routes: number; runway: number }
type Vec = readonly [number, number, number];

const STOPS = { BLR: [13.2, 77.71, "IN"], DEL: [28.56, 77.1, "IN"], DXB: [25.25, 55.36, "AE"], LHR: [51.47, -0.45, "GB"], JFK: [40.64, -73.78, "US"], SFO: [37.62, -122.38, "US"], HND: [35.55, 139.78, "JP"], SIN: [1.36, 103.99, "SG"], SYD: [-33.95, 151.18, "AU"] } as const;
type Stop = keyof typeof STOPS;
const TRIP: Stop[] = ["BLR", "DEL", "DXB", "LHR", "JFK", "SFO", "HND", "SIN", "SYD", "BLR"];
const at = (s: Stop): Coord => ({ lat: STOPS[s][0], lon: STOPS[s][1] });
const rad = Math.PI / 180, clamp = (x: number) => Math.min(1, Math.max(0, x)), mix = (a: number, b: number, t: number) => a + (b - a) * t;
const unit = (c: Coord, r = 1): Vec => [r * Math.cos(c.lat * rad) * Math.cos(c.lon * rad), r * Math.cos(c.lat * rad) * Math.sin(c.lon * rad), r * Math.sin(c.lat * rad)];
const LEGS = TRIP.slice(1).map((to, i) => {
  const a = at(TRIP[i]!), b = at(to), km = distanceKm(a, b), lift = Math.min(0.09, km / 90_000);
  // A line that rises off the globe in the middle, so it reads as a flight.
  return { a, b, from: TRIP[i]!, to, km, line: Array.from({ length: 49 }, (_, n) => unit(interpolate(a, b, n / 48), 1 + lift * Math.sin((n / 48) * Math.PI))) };
});
export const LEG_COUNT = LEGS.length;

/** How far each leg is flown at `t` (0 to 1 over the whole trip): a short stop on the ground between them. */
const flown = (t: number, i: number): number => clamp((t * LEGS.length - i) / 0.86);
/** Where the plane is, which the camera follows round the world. */
export function follow(t: number): Coord {
  const i = Math.min(LEGS.length - 1, Math.floor(clamp(t) * LEGS.length)), f = flown(clamp(t), i), l = LEGS[i]!, c = interpolate(l.a, l.b, f * f * (3 - 2 * f));
  return { lat: c.lat * 0.62, lon: c.lon };
}
export function totals(t: number): { flights: number; km: number; airports: number; countries: number } {
  const seen = new Set<Stop>();
  let flights = 0, km = 0;
  LEGS.forEach((l, i) => { const f = flown(t, i); km += l.km * f; if (f > 0) seen.add(l.from); if (f === 1) { flights++; seen.add(l.to); } });
  return { flights, km: Math.round(km), airports: seen.size, countries: new Set([...seen].map((s) => STOPS[s][2])).size };
}

let seed = 9;
const dice = () => { seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0; return seed / 4294967296; };
const STARS = Array.from({ length: 150 }, () => ({ x: dice(), y: dice(), s: 0.7 + dice() * 1.3, a: 0.2 + dice() * 0.7 }));

export class World {
  private g: CanvasRenderingContext2D | null;
  private w = 0; private h = 0; private scale = 1; private limit = 1.5;
  private land: GeoPermissibleObjects | null = null;
  private plane = new Path2D(PLANE_PATH);
  /** Milliseconds the last picture took, for the page's own check and the tests. */
  cost = 0;
  constructor(private canvas: HTMLCanvasElement) { this.g = canvas.getContext("2d"); }
  size(): void {
    this.w = this.canvas.clientWidth; this.h = this.canvas.clientHeight; this.scale = Math.min(devicePixelRatio || 1, this.limit);
    this.canvas.width = Math.round(this.w * this.scale); this.canvas.height = Math.round(this.h * this.scale);
  }
  /** Fewer pixels for a phone that can't keep up. False when there is nothing left to give. */
  ease(): boolean { if (this.limit <= 0.8) return false; this.limit = Math.max(0.75, Math.min(this.limit, this.scale) * 0.7); this.size(); return true; }
  async load(): Promise<void> {
    const [{ feature }, t] = await Promise.all([import("topojson-client"), fetch("/data/countries-110m.json").then((r) => { if (!r.ok) throw new Error("land"); return r.json(); })]);
    this.land = feature(t, t.objects.land) as unknown as GeoPermissibleObjects;
  }
  draw(v: Shot, trip: number): void {
    const g = this.g; if (!g || !this.w) return;
    const began = performance.now(), { w, h } = this;
    g.setTransform(this.scale, 0, 0, this.scale, 0, 0); g.clearRect(0, 0, w, h);
    if (v.stars > 0.01) {
      g.fillStyle = "#dfeaff"; const slide = ((v.lon * 1.6) % w + w) % w;
      for (const s of STARS) { g.globalAlpha = s.a * v.stars; g.fillRect((s.x * w - slide + w) % w, s.y * h, s.s, s.s); }
      g.globalAlpha = 1;
    }
    if (v.top < 1.12) this.globe(g, v, trip);
    if (v.runway > 0) this.runway(g, v.runway);
    this.cost = performance.now() - began;
  }
  private globe(g: CanvasRenderingContext2D, v: Shot, trip: number): void {
    const { w, h } = this, { k } = v, cx = v.cx * w, cy = v.top * h + k, disc = (r: number) => {
      g.beginPath();
      if (k < Math.max(w, h)) { g.arc(cx, cy, r, 0, 7); return; }
      // Close to the ground only the top of a huge circle shows, and Safari's engine draws such an arc in the wrong place: a fine line does it.
      for (let i = 0; i <= 64; i++) { const x = -20 + ((w + 40) * i) / 64, y = cy - Math.sqrt(Math.max(0, r * r - (x - cx) ** 2)); if (i) g.lineTo(x, y); else g.moveTo(x, y); }
      g.lineTo(w + 20, h + 20); g.lineTo(-20, h + 20); g.closePath();
    };
    const air = Math.min(170, 34 + k * 0.1), edge = (k * 0.985) / (k + air), at = (x: number) => edge + (1 - edge) * x;
    // From the centre out: a ring between two nearly equal, very large circles comes out as pale blocks in Safari's engine.
    const halo = g.createRadialGradient(cx, cy, 0, cx, cy, k + air); halo.addColorStop(0, "#7cc6ff00"); halo.addColorStop(Math.max(0, edge - 0.001), "#7cc6ff00");
    halo.addColorStop(edge, "#7cc6ffb0"); halo.addColorStop(at(0.22), "#4aa8ff4d"); halo.addColorStop(1, "#4aa8ff00");
    g.fillStyle = halo; disc(k + air); g.fill();
    const sea = g.createRadialGradient(cx - k * 0.3, cy - k * 0.55, k * 0.05, cx, cy, k);
    sea.addColorStop(0, "#15396a"); sea.addColorStop(0.7, "#0b1d38"); sea.addColorStop(1, "#081428");
    g.fillStyle = sea; disc(k); g.fill();
    if (this.land) {
      const path = geoPath(geoOrthographic().rotate([-v.lon, -v.lat]).scale(k).translate([cx, cy]).clipAngle(90).clipExtent([[-20, -20], [w + 20, h + 20]]).precision(0), g);
      g.beginPath(); path(this.land); g.fillStyle = "#23426b"; g.fill(); g.strokeStyle = "#5b8bc4"; g.lineWidth = 0.9; g.stroke();
    }
    // Night comes in from the lower right.
    const dark = g.createLinearGradient(cx - k * 0.5, cy - k * 0.7, cx + k * 0.75, cy + k * 0.8);
    dark.addColorStop(0.35, "#02060e00"); dark.addColorStop(1, "#02060ee6"); g.fillStyle = dark; disc(k); g.fill();
    if (v.dawn > 0.02) {
      // Sunrise, just under the edge.
      const sx = cx + w * 0.03, r = Math.max(w, h) * 0.62, sun = g.createRadialGradient(sx, v.top * h + 8, 0, sx, v.top * h + 8, r);
      sun.addColorStop(0, "#fff0c9"); sun.addColorStop(0.05, "#ffc37d"); sun.addColorStop(0.3, "#ff7d6a66"); sun.addColorStop(1, "#ff5a7a00");
      g.save(); g.globalCompositeOperation = "lighter"; g.globalAlpha = v.dawn * 0.85; g.fillStyle = sun; g.fillRect(0, 0, w, h); g.restore();
    }
    g.lineWidth = 1.5; g.strokeStyle = "#a9dcff90"; disc(k); g.stroke();
    if (v.routes > 0.01) this.trip(g, v, cx, cy, trip);
  }
  private trip(g: CanvasRenderingContext2D, v: Shot, cx: number, cy: number, t: number): void {
    const { k } = v, a = v.lon * rad, b = v.lat * rad, sa = Math.sin(a), ca = Math.cos(a), sb = Math.sin(b), cb = Math.cos(b);
    // On the canvas, or null behind the globe.
    const see = ([x, y, z]: Vec): [number, number] | null => {
      const rx = -sa * x + ca * y, ry = -sb * ca * x - sb * sa * y + cb * z, rz = cb * ca * x + cb * sa * y + sb * z;
      return rz > 0 || Math.hypot(rx, ry) > 1 ? [cx + k * rx, cy - k * ry] : null;
    };
    g.save(); g.globalAlpha = v.routes; g.lineCap = "round"; g.lineJoin = "round"; g.strokeStyle = "#ff4fb8";
    const shown = new Set<Stop>();
    let head: { p: [number, number]; q: [number, number] } | null = null;
    LEGS.forEach((l, i) => {
      const f = flown(t, i); if (f <= 0) return;
      shown.add(l.from); if (f === 1) shown.add(l.to);
      const e = f * f * (3 - 2 * f), last = e * 48, n = Math.floor(last), pts = l.line.slice(0, n + 1);
      if (n < 48) { const p = l.line[n]!, q = l.line[n + 1]!, m = last - n; pts.push([mix(p[0], q[0], m), mix(p[1], q[1], m), mix(p[2], q[2], m)]); }
      g.beginPath(); let pen = false;
      const xy = pts.map(see); for (const p of xy) { if (!p) { pen = false; continue; } if (pen) g.lineTo(p[0], p[1]); else g.moveTo(p[0], p[1]); pen = true; }
      g.lineWidth = 9; g.globalAlpha = v.routes * 0.16; g.stroke(); g.lineWidth = 2.6; g.globalAlpha = v.routes; g.stroke();
      const p = xy.at(-1), q = xy.at(-2); if (f < 1 && p && q) head = { p, q };
    });
    g.font = '800 13px "Nunito Variable", system-ui, sans-serif'; g.textAlign = "center"; g.lineWidth = 3.5;
    for (const s of shown) {
      const p = see(unit(at(s))); if (!p) continue;
      g.beginPath(); g.arc(p[0], p[1], 4.5, 0, 7); g.fillStyle = "#0b1220"; g.fill(); g.strokeStyle = "#ff4fb8"; g.lineWidth = 2.5; g.stroke();
      g.strokeStyle = "#050a13e6"; g.lineWidth = 4; g.strokeText(s, p[0], p[1] + 21); g.fillStyle = "#f4f6fa"; g.fillText(s, p[0], p[1] + 21);
    }
    const now = head as { p: [number, number]; q: [number, number] } | null;
    if (now) { g.translate(now.p[0], now.p[1]); g.rotate(Math.atan2(now.p[0] - now.q[0], now.q[1] - now.p[1])); g.scale(1.5, 1.5); g.translate(-12, -12); g.fillStyle = "#fff"; g.fill(this.plane); }
    g.restore();
  }
  /** The runway from the flight deck: `r` 0 is over a kilometre out, 1 is just short of the green threshold lights. */
  private runway(g: CanvasRenderingContext2D, r: number): void {
    const { w, h } = this, f = Math.max(w, h) * 0.9, hy = h * (w >= 940 ? 0.6 : h < 760 ? 0.76 : 0.68), cx = w / 2, out = 1 - r, height = 13 + 105 * out * out, gone = 1195 * (1 - out * out), fade = clamp(r * 5);
    const light = (x: number, z: number, colour: string, size: number) => {
      const d = z - gone; if (d < 9) return;
      const sx = cx + (f * x) / d, sy = hy + (f * height) / d; if (sy > h + 30 || sx < -30 || sx > w + 30) return;
      const s = Math.min(9, Math.max(0.9, (f * size) / d));
      g.globalAlpha = fade * clamp(2600 / d - 0.3); g.fillStyle = colour; g.beginPath(); g.arc(sx, sy, s, 0, 7); g.fill();
      if (s > 2) { g.globalAlpha *= 0.18; g.beginPath(); g.arc(sx, sy, s * 3.2, 0, 7); g.fill(); }
    };
    g.save();
    g.globalAlpha = fade; g.fillStyle = "#050a13"; g.fillRect(0, hy, w, h - hy);
    // The surface, a shade lighter than the ground.
    const edge = (z: number) => { const d = Math.max(9, z - gone); return [(f * 23) / d, hy + (f * height) / d] as const; }, near = edge(1250), far = edge(4200);
    g.globalAlpha = fade * 0.85; g.fillStyle = "#16233a"; g.beginPath(); g.moveTo(cx - far[0], far[1]); g.lineTo(cx + far[0], far[1]); g.lineTo(cx + near[0], near[1]); g.lineTo(cx - near[0], near[1]); g.fill();
    for (let z = 350; z < 1250; z += 30) { light(0, z, "#eaf4ff", 0.42); if ((z - 350) % 150 === 0) for (const x of [-12, -8, -4, 4, 8, 12]) light(x, z, "#eaf4ff", 0.34); }
    for (let x = -23; x <= 23; x += 3.8) light(x, 1250, "#3ccf8e", 0.5);
    for (let z = 1270; z < 4200; z += 60) { light(-25, z, "#ffdf9e", 0.42); light(25, z, "#ffdf9e", 0.42); light(0, z, "#ffffff", 0.24); }
    for (const [i, x] of [-52, -46, -40, -34].entries()) light(x, 1560, i < 2 ? "#ffffff" : "#ff5a5a", 0.7);
    g.restore();
  }
}
