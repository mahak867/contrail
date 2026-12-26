// Which side of the plane the sun is on, worked out along the great-circle route the way the phone app does it
// (Keepsky/Services/SunSide.swift). Seat letter A is the left-hand window on every airliner.
import { landing, takeoff } from "./clock";
import { bearing, distanceKm, interpolate, subsolarPoint, sunAltitude, type Coord } from "./geo";
import { isWidebody, type Flight, type Secs } from "./models";

export type Side = "left" | "right";
/** Where the sun is for a stretch of the flight: on a side, ahead, behind or nearly overhead ("other"), or down. */
export type Light = Side | "other" | "dark";
export interface SunEvent { kind: "sunrise" | "sunset"; at: Secs; /** None when it is ahead of or behind the plane. */ side?: Side }
export interface SunPlan { left: number; right: number; other: number; dark: number; events: SunEvent[]; /** The flight in order, neighbours with the same light joined. Minutes. */ parts: { light: Light; minutes: number }[] }

/** The sun's direction from the nose, -180 to 180: negative to the left. */
export function relativeBearing(sun: number, heading: number): number {
  const r = (((sun - heading) % 360) + 360) % 360;
  return r > 180 ? r - 360 : r;
}
/** A side only when the sun is at least 20 degrees off the nose and the tail. */
export const sideOf = (r: number): Side | undefined => (r >= 20 && r <= 160 ? "right" : r <= -20 && r >= -160 ? "left" : undefined);

export function sunPlan(a: Coord, b: Coord, up: Secs, down: Secs, step = 300): SunPlan {
  const total = down - up, secs: Record<Light, number> = { left: 0, right: 0, other: 0, dark: 0 }, events: SunEvent[] = [], parts: SunPlan["parts"] = [];
  if (total > 0 && distanceKm(a, b) > 1) {
    let was: boolean | undefined;
    for (let t = 0; t < total; t += step) {
      const dt = Math.min(step, total - t), mid = t + dt / 2, frac = mid / total, at = interpolate(a, b, frac), when = up + mid;
      const heading = frac < 0.99 ? bearing(at, interpolate(a, b, Math.min(1, frac + 0.01))) : bearing(interpolate(a, b, 0.98), b);
      const height = sunAltitude(at, when), lit = height > -0.833, side = sideOf(relativeBearing(bearing(at, subsolarPoint(when)), heading));
      const light: Light = !lit ? "dark" : height > 75 ? "other" : side ?? "other", last = parts.at(-1);
      secs[light] += dt;
      if (last?.light === light) last.minutes += dt / 60; else parts.push({ light, minutes: dt / 60 });
      if (was !== undefined && was !== lit) events.push({ kind: lit ? "sunrise" : "sunset", at: when, side });
      was = lit;
    }
  }
  const m = (s: number) => Math.round(s / 60);
  return { left: m(secs.left), right: m(secs.right), other: m(secs.other), dark: m(secs.dark), events, parts };
}
export const sunMinutes = (p: SunPlan): number => p.left + p.right + p.other;
/** The side with at least 60% of the side-on sun, when there are 20 minutes or more of it. */
export function sunnySide(p: SunPlan): Side | undefined {
  const both = p.left + p.right;
  return both < 20 ? undefined : p.left >= 0.6 * both ? "left" : p.right >= 0.6 * both ? "right" : undefined;
}
export const flightSun = (f: Flight): SunPlan => sunPlan(f.departure.airport, f.arrival.airport, takeoff(f), landing(f));

export function sunHeadline(p: SunPlan): string {
  if (!sunMinutes(p)) return "The sun is down for the whole flight";
  const side = sunnySide(p);
  return side ? `Sun mostly on the ${side} side` : p.left + p.right < 20 ? "The sun stays mostly ahead of or behind the plane" : "Sun on both sides";
}
/** Wide-body when the aircraft says so or, with no aircraft yet, on routes long enough to need one. */
const wide = (f: Flight) => (f.aircraft?.model ? isWidebody(f.aircraft) : distanceKm(f.departure.airport, f.arrival.airport) > 4500);
/** The side a window seat is on: A, or F, K and L on a narrow-body, K and L on a wide-body. */
export function windowSide(seat: string | undefined, widebody: boolean): Side | undefined {
  const l = seat?.trim().toUpperCase().at(-1) ?? "";
  return l === "A" ? "left" : (widebody ? "KL" : "FKL").includes(l) && l ? "right" : undefined;
}
/** What the person's own seat means for the sun; nothing when it isn't a window or the sun is down. */
export function seatWords(f: Flight, p: SunPlan): string | undefined {
  const seat = f.seat?.trim().toUpperCase(), side = windowSide(seat, wide(f)), main = sunnySide(p);
  if (!side || !sunMinutes(p)) return undefined;
  return `Seat ${seat} is a window on the ${side}${!main ? "." : side === main ? ", the sunny side. Keep the blind handy." : ", the shady side."}`;
}
