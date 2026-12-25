// The maths behind the route map, with no canvas or React in it: where the camera looks, how it moves, how a route
// splits into flown and ahead, and which airport labels share one name.
import { distanceKm, EARTH_KM, greatCircle, interpolate, type Coord } from "../core/geo";

const rad = (d: number) => (d * Math.PI) / 180;
const deg = (r: number) => (r * 180) / Math.PI;
const clamp = (x: number, lo: number, hi: number) => Math.min(hi, Math.max(lo, x));
export const wrapLon = (lon: number): number => ((((lon + 180) % 360) + 360) % 360) - 180;
/** Angle between two places as seen from the centre of the Earth, in degrees. */
export const angle = (a: Coord, b: Coord): number => deg(distanceKm(a, b) / EARTH_KM);

// --- Camera -----------------------------------------------------------------------------------------------------

/** What the globe shows: the place in the middle and the globe's radius in pixels. */
export interface Camera { lat: number; lon: number; k: number }
export interface Size { w: number; h: number }
export interface Insets { top: number; right: number; bottom: number; left: number }

export const MAX_LAT = 86;
/** The closest zoom: about half a kilometre a pixel, as far as the outlines hold up. */
export const MAX_K = 12_000;
/** The furthest zoom: the whole globe with some sky round it. */
export const minK = (s: Size): number => Math.max(40, Math.min(s.w, s.h) * 0.36);
export const clampCamera = (c: Camera, s: Size): Camera => ({ lat: clamp(c.lat, -MAX_LAT, MAX_LAT), lon: wrapLon(c.lon), k: clamp(c.k, minK(s), MAX_K) });

/** The room left inside the insets, never less than a third of the map. */
export function frame(s: Size, i: Insets): { x: number; y: number; w: number; h: number } {
  const w = Math.max(s.w / 3, s.w - i.left - i.right), h = Math.max(s.h / 3, s.h - i.top - i.bottom);
  return { x: Math.min(i.left, s.w - w), y: Math.min(i.top, s.h - h), w, h };
}

/** A place on the unit globe seen from above `c`: x right, y up, z towards the viewer (behind the globe below 0). */
export function onGlobe(p: Coord, c: Coord): { x: number; y: number; z: number } {
  const f = rad(p.lat), f0 = rad(c.lat), l = rad(p.lon - c.lon);
  return {
    x: Math.cos(f) * Math.sin(l),
    y: Math.cos(f0) * Math.sin(f) - Math.sin(f0) * Math.cos(f) * Math.cos(l),
    z: Math.sin(f0) * Math.sin(f) + Math.cos(f0) * Math.cos(f) * Math.cos(l),
  };
}
/** The place at (x, y) on the unit globe seen from above `c`. */
function fromGlobe(x: number, y: number, c: Coord): Coord {
  const z = Math.sqrt(Math.max(0, 1 - x * x - y * y)), f0 = rad(c.lat);
  return { lat: deg(Math.asin(clamp(y * Math.cos(f0) + z * Math.sin(f0), -1, 1))), lon: wrapLon(c.lon + deg(Math.atan2(x, z * Math.cos(f0) - y * Math.sin(f0)))) };
}

/** The camera that shows every place inside `room`. Places too spread out for one side of the globe get all of it. */
export function fit(places: Coord[], room: Size): Camera {
  const whole = Math.min(room.w, room.h) * 0.54;
  if (!places.length) return { lat: 24, lon: 10, k: whole };
  let x = 0, y = 0, z = 0;
  for (const p of places) { x += Math.cos(rad(p.lat)) * Math.cos(rad(p.lon)); y += Math.cos(rad(p.lat)) * Math.sin(rad(p.lon)); z += Math.sin(rad(p.lat)); }
  // Routes all round the world can cancel out to nothing: look at the first place then.
  let c: Coord = Math.hypot(x, y, z) < places.length * 0.02 ? { lat: places[0]!.lat, lon: places[0]!.lon } : { lat: deg(Math.atan2(z, Math.hypot(x, y))), lon: deg(Math.atan2(y, x)) };
  c = { lat: clamp(c.lat, -MAX_LAT, MAX_LAT), lon: c.lon };
  let half = { x: 0, y: 0 };
  for (let i = 0; i < 6; i++) {
    const pts = places.map((p) => onGlobe(p, c));
    if (pts.some((p) => p.z < 0.12)) return { ...c, lat: clamp(c.lat, -50, 50), k: whole };
    const xs = pts.map((p) => p.x), ys = pts.map((p) => p.y);
    const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys);
    half = { x: (x1 - x0) / 2, y: (y1 - y0) / 2 };
    const next = fromGlobe((x0 + x1) / 2, (y0 + y1) / 2, c);
    c = { lat: clamp(next.lat, -MAX_LAT, MAX_LAT), lon: next.lon };
  }
  return { ...c, k: clamp(Math.min(room.w / 2 / Math.max(half.x, 1e-6), room.h / 2 / Math.max(half.y, 1e-6)), whole, 5_000) };
}

/** Gentle at both ends. */
export const ease = (t: number): number => (t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2);

/** The camera `t` (0 to 1) of the way from `a` to `b`: along the great circle, drawing back on the way when the move
 *  is long for the zoom, so the eye keeps its bearings. */
export function between(a: Camera, b: Camera, t: number): Camera {
  if (t <= 0) return a;
  if (t >= 1) return b;
  const p = interpolate(a, b, t);
  // How many globe radii the move covers on screen; over about 600 px it starts to draw back.
  const px = rad(angle(a, b)) * Math.min(a.k, b.k), dip = clamp((px - 600) / 4_000, 0, 0.6);
  return { lat: clamp(p.lat, -MAX_LAT, MAX_LAT), lon: p.lon, k: Math.exp(Math.log(a.k) + (Math.log(b.k) - Math.log(a.k)) * t) * (1 - dip * Math.sin(Math.PI * t)) };
}
/** How long a camera move takes, in milliseconds. */
export function moveTime(a: Camera, b: Camera): number {
  return Math.min(1_300, 320 + angle(a, b) * 9 + Math.abs(Math.log(b.k / a.k)) * 260);
}
/** Turns the globe as if the pointer had hold of its surface. */
export function drag(c: Camera, dx: number, dy: number): Camera {
  const d = deg(1 / c.k);
  return { ...c, lat: clamp(c.lat + dy * d, -MAX_LAT, MAX_LAT), lon: wrapLon(c.lon - (dx * d) / Math.max(0.25, Math.cos(rad(c.lat)))) };
}
/** Zooms while the place `dx, dy` pixels from the middle stays under the pointer. */
export function zoomAt(c: Camera, factor: number, dx: number, dy: number, s: Size): Camera {
  const k = clamp(c.k * factor, minK(s), MAX_K), next = { ...c, k };
  // Off the globe there is nothing to hold on to.
  if (Math.hypot(dx, dy) > Math.min(c.k, k) * 0.95) return next;
  const held = fromGlobe(dx / c.k, -dy / c.k, c), now = fromGlobe(dx / k, -dy / k, c);
  return { k, lat: clamp(c.lat + held.lat - now.lat, -MAX_LAT, MAX_LAT), lon: wrapLon(c.lon + wrapLon(held.lon - now.lon)) };
}

// --- Routes -----------------------------------------------------------------------------------------------------

export interface Line { behind: Coord[]; ahead: Coord[] }
/** A route as the part flown and the part ahead, with a point `every` so many degrees. Both go through the plane when
 *  it is off the great circle. */
export function splitRoute(from: Coord, to: Coord, style: "active" | "planned" | "flown" | "quiet", progress?: number, at?: Coord, every = 3): Line {
  const path = (a: Coord, b: Coord) => (distanceKm(a, b) < 0.5 ? [] : greatCircle(a, b, Math.max(2, Math.ceil(angle(a, b) / every))));
  if (style === "flown" || style === "quiet") return { behind: path(from, to), ahead: [] };
  const f = progress === undefined ? undefined : clamp(progress, 0, 1);
  if (f === 1) return { behind: path(from, to), ahead: [] };
  if (!f && !at) return { behind: [], ahead: path(from, to) };
  const mid = at ?? interpolate(from, to, f!);
  return { behind: path(from, mid), ahead: path(mid, to) };
}
/** Pixels from a point to a line drawn through `pts`; a null is a gap where the line goes behind the globe. */
export function distanceToLine(x: number, y: number, pts: ([number, number] | null)[]): number {
  let best = Infinity;
  for (let i = 1; i < pts.length; i++) {
    const a = pts[i - 1], b = pts[i];
    if (!a || !b) continue;
    const dx = b[0] - a[0], dy = b[1] - a[1], len = dx * dx + dy * dy;
    const t = len ? clamp(((x - a[0]) * dx + (y - a[1]) * dy) / len, 0, 1) : 0;
    best = Math.min(best, Math.hypot(x - a[0] - t * dx, y - a[1] - t * dy));
  }
  return best;
}

// --- Labels -----------------------------------------------------------------------------------------------------

export interface Dot { code: string; x: number; y: number; /** Higher keeps its name when labels meet. */ weight: number }
export interface Label { code: string; text: string; x: number; y: number; w: number; members: string[] }
export const LABEL_H = 18, LABEL_DY = 17;
export const labelWidth = (text: string): number => text.length * 8.4 + 6;

/** One label under each airport, or one for several whose labels would print over each other: the busiest one's code
 *  and how many more ("LHR +2"). Each airport keeps its own dot. */
export function groupLabels(dots: Dot[], width: (text: string) => number = labelWidth): Label[] {
  const out: Label[] = [];
  const meets = (a: Label, b: Label) => Math.abs(a.x - b.x) < (a.w + b.w) / 2 + 2 && Math.abs(a.y - b.y) < LABEL_H;
  for (const d of [...dots].sort((a, b) => b.weight - a.weight || a.code.localeCompare(b.code))) {
    const own: Label = { code: d.code, text: d.code, x: d.x, y: d.y + LABEL_DY, w: width(d.code), members: [d.code] };
    let host = out.find((l) => meets(l, own)), more = [d.code];
    if (!host) { out.push(own); continue; }
    // A wider label can reach one that was clear before, so keep joining until it stands alone.
    while (host) {
      const l: Label = host;
      l.members.push(...more); l.text = `${l.code} +${l.members.length - 1}`; l.w = width(l.text);
      const hit = out.find((x) => x !== l && meets(x, l));
      if (!hit) break;
      const [keep, drop] = out.indexOf(l) < out.indexOf(hit) ? [l, hit] : [hit, l];
      out.splice(out.indexOf(drop), 1);
      more = drop.members; host = keep;
    }
  }
  return out;
}

// --- Sky behind the globe ---------------------------------------------------------------------------------------

/** The same stars each time: x and y from 0 to 1, size in pixels, brightness from 0 to 1. */
export function starField(count: number, seed = 7): { x: number; y: number; r: number; a: number }[] {
  let s = seed;
  const next = () => { s = (Math.imul(s, 1664525) + 1013904223) >>> 0; return s / 2 ** 32; };
  return Array.from({ length: count }, () => ({ x: next(), y: next(), r: 0.35 + next() ** 3 * 0.9, a: 0.2 + next() * 0.6 }));
}

/** A route in words, for the list that stands in for the picture. */
export function routeWords(r: { from: { city: string; iata: string }; to: { city: string; iata: string }; style: string; progress?: number; plane?: { live: boolean }; label?: string }): string {
  const name = r.label ?? `${r.from.city || r.from.iata} to ${r.to.city || r.to.iata}`;
  const share = r.progress !== undefined && r.progress > 0 && r.progress < 1 ? `, ${Math.round(r.progress * 100)} percent flown` : "";
  const how = r.plane ? (r.plane.live ? ", live position" : ", position estimated") : "";
  const state = share || how ? "" : r.style === "planned" ? ", planned" : r.style === "flown" ? ", flown" : "";
  return name + share + how + state;
}
