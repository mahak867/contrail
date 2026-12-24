// Great-circle maths, the same as Shared/FlightMath.swift (GeoMath).

export interface Coord { lat: number; lon: number }
export const EARTH_KM = 6371.0088;
const rad = (d: number) => (d * Math.PI) / 180;
const deg = (r: number) => (r * 180) / Math.PI;

export function distanceKm(a: Coord, b: Coord): number {
  const dLat = rad(b.lat - a.lat), dLon = rad(b.lon - a.lon);
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(dLon / 2) ** 2;
  return 2 * EARTH_KM * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Initial bearing from a to b, degrees clockwise from north. */
export function bearing(a: Coord, b: Coord): number {
  const p1 = rad(a.lat), p2 = rad(b.lat), dl = rad(b.lon - a.lon);
  const y = Math.sin(dl) * Math.cos(p2);
  const x = Math.cos(p1) * Math.sin(p2) - Math.sin(p1) * Math.cos(p2) * Math.cos(dl);
  return (deg(Math.atan2(y, x)) + 360) % 360;
}

/** The point a fraction f of the way along the great circle from a to b. */
export function interpolate(a: Coord, b: Coord, f: number): Coord {
  const d = distanceKm(a, b) / EARTH_KM;
  if (d < 1e-9) return { lat: a.lat, lon: a.lon };
  const p1 = rad(a.lat), l1 = rad(a.lon), p2 = rad(b.lat), l2 = rad(b.lon);
  const A = Math.sin((1 - f) * d) / Math.sin(d), B = Math.sin(f * d) / Math.sin(d);
  const x = A * Math.cos(p1) * Math.cos(l1) + B * Math.cos(p2) * Math.cos(l2);
  const y = A * Math.cos(p1) * Math.sin(l1) + B * Math.cos(p2) * Math.sin(l2);
  const z = A * Math.sin(p1) + B * Math.sin(p2);
  return { lat: deg(Math.atan2(z, Math.hypot(x, y))), lon: deg(Math.atan2(y, x)) };
}

/** The point reached by going `km` from `a` along the great circle that starts at `bearingDeg`. */
export function destination(a: Coord, bearingDeg: number, km: number): Coord {
  const d = km / EARTH_KM, t = rad(bearingDeg), p1 = rad(a.lat), l1 = rad(a.lon);
  const p2 = Math.asin(Math.sin(p1) * Math.cos(d) + Math.cos(p1) * Math.sin(d) * Math.cos(t));
  const l2 = l1 + Math.atan2(Math.sin(t) * Math.sin(d) * Math.cos(p1), Math.cos(d) - Math.sin(p1) * Math.sin(p2));
  return { lat: deg(p2), lon: ((deg(l2) + 540) % 360) - 180 };
}

export function greatCircle(a: Coord, b: Coord, segments = 96): Coord[] {
  return Array.from({ length: segments + 1 }, (_, i) => interpolate(a, b, i / segments));
}

/** Typical gate-to-gate minutes for a distance; used for flights added by hand and sample data. */
export const typicalBlockMinutes = (km: number): number => Math.round((km / 820) * 60 + 32);

const NAMES = ["north", "north-east", "east", "south-east", "south", "south-west", "west", "north-west"];
export const compassWords = (d: number): string => NAMES[Math.round((((d % 360) + 360) % 360) / 45) % 8]!;

/** Where the sun is straight overhead at a time: the centre of the day side. Good to about a degree. */
export function subsolarPoint(secs: number): Coord {
  const days = secs / 86400 + 2440587.5 - 2451545;
  const g = rad((357.529 + 0.98560028 * days) % 360);
  const q = (280.459 + 0.98564736 * days) % 360;
  const L = rad(q + 1.915 * Math.sin(g) + 0.02 * Math.sin(2 * g));
  const e = rad(23.439 - 0.00000036 * days);
  const ra = deg(Math.atan2(Math.cos(e) * Math.sin(L), Math.cos(L)));
  const gmst = (18.697374558 + 24.06570982441908 * days) * 15;
  return { lat: deg(Math.asin(Math.sin(e) * Math.sin(L))), lon: ((((ra - gmst) % 360) + 540) % 360) - 180 };
}

/** Sun height above the horizon at a place, degrees. */
export function sunAltitude(at: Coord, secs: number): number {
  return 90 - (distanceKm(at, subsolarPoint(secs)) / EARTH_KM) * (180 / Math.PI);
}
