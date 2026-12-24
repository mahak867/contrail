// What a flight is doing right now, worked out from its times (FlightClock in Shared/FlightMath.swift).
import { bearing, destination, distanceKm, interpolate, type Coord } from "./geo";
import { best, hasDeparted, isWidebody, now as nowSecs, PHASES, type Flight, type FlightPhase, type Secs } from "./models";

const TAXI_OUT = 16 * 60, TAXI_IN = 8 * 60;
export const takeoff = (f: Flight): Secs => f.departure.runway ?? best(f.departure) + TAXI_OUT;
export const landing = (f: Flight): Secs => f.arrival.runway ?? best(f.arrival) - TAXI_IN;
export const boardingStart = (f: Flight): Secs => best(f.departure) - (isWidebody(f.aircraft) ? 50 : 35) * 60;
export const checkInOpens = (f: Flight): Secs => f.departure.scheduled - 24 * 3600;
export const doorsClose = (f: Flight): Secs => best(f.departure) - 10 * 60;
export const bagsOnBelt = (f: Flight): Secs => best(f.arrival) + 22 * 60;
export const isInternational = (f: Flight): boolean => f.departure.airport.country !== f.arrival.airport.country;

export function derivedPhase(f: Flight, t: Secs): FlightPhase {
  const dep = best(f.departure);
  if (f.arrival.actual !== undefined || t >= best(f.arrival)) return "arrived";
  if (t >= landing(f)) return "landed";
  if (t >= takeoff(f)) return "enRoute";
  if (t >= dep || f.departure.actual !== undefined) return "taxiOut";
  if (t >= doorsClose(f)) return "gateClosed";
  if (t >= boardingStart(f)) return "boarding";
  if (t >= checkInOpens(f)) return "checkIn";
  return "scheduled";
}

/** The reported phase while it is fresh (20 minutes), otherwise what the clock says. */
export function phase(f: Flight, t: Secs = nowSecs()): FlightPhase {
  if (f.phase === "cancelled" || f.phase === "diverted") return f.phase;
  const derived = derivedPhase(f, t);
  if (f.phaseIsReported && f.lastUpdated !== undefined && t - f.lastUpdated < 20 * 60) {
    return PHASES.indexOf(derived) > PHASES.indexOf(f.phase) && f.phase !== "enRoute" ? derived : f.phase;
  }
  return derived;
}

const clamp01 = (x: number) => Math.min(1, Math.max(0, x));

/** 0 to 1 along the airborne part. */
export function airProgress(f: Flight, t: Secs = nowSecs()): number {
  const ph = phase(f, t);
  if (ph === "arrived" || ph === "landed") return 1;
  if (!hasDeparted(ph)) return 0;
  const p = f.position;
  if (p && !p.onGround && t - p.reportedAt < 15 * 60) {
    const flown = distanceKm(f.departure.airport, p), left = distanceKm(p, f.arrival.airport);
    if (flown + left > 0) return clamp01(flown / (flown + left));
  }
  const t0 = takeoff(f), t1 = landing(f);
  return t1 > t0 ? clamp01((t - t0) / (t1 - t0)) : 0;
}

/** 0 to 1 from leaving the gate to reaching the gate, for progress bars. */
export function gateProgress(f: Flight, t: Secs = nowSecs()): number {
  const t0 = best(f.departure), t1 = best(f.arrival);
  if (t1 <= t0) return 0;
  if (phase(f, t) === "enRoute") {
    const a = takeoff(f) - t0, b = landing(f) - t0;
    return clamp01((a + airProgress(f, t) * (b - a)) / (t1 - t0));
  }
  return clamp01((t - t0) / (t1 - t0));
}

export interface PositionEstimate {
  coord: Coord;
  /** A real fix under 5 minutes old. */
  isLive: boolean;
  /** Carried forward from an older fix at its last speed and heading. */
  isDeadReckoned: boolean;
  age?: number;
}

const STALE_FIX = 5 * 60, MAX_RECKON = 90 * 60;

export function positionEstimate(f: Flight, t: Secs = nowSecs()): PositionEstimate {
  const p = f.position, age = p ? Math.max(0, t - p.reportedAt) : undefined;
  if (p && age! < STALE_FIX) return { coord: p, isLive: true, isDeadReckoned: false, age };
  const ph = phase(f, t), to = f.divertedTo ?? f.arrival.airport;
  if (p && age! <= MAX_RECKON && !p.onGround && ph === "enRoute" && (p.groundSpeedKt ?? 0) >= 60) {
    const km = Math.min((p.groundSpeedKt! * 1.852 * age!) / 3600, distanceKm(p, to));
    return { coord: destination(p, p.trackDeg ?? bearing(p, to), km), isLive: false, isDeadReckoned: true, age };
  }
  let c: Coord;
  if (!hasDeparted(ph) || ph === "taxiOut") c = f.departure.airport;
  else if (ph === "arrived" || ph === "landed") c = to;
  else c = interpolate(f.departure.airport, f.arrival.airport, airProgress(f, t));
  return { coord: { lat: c.lat, lon: c.lon }, isLive: false, isDeadReckoned: false, age };
}

/** Height and speed: the live fix when fresh, otherwise a typical climb, cruise and descent. */
export function telemetry(f: Flight, t: Secs = nowSecs()): { altitudeFt: number; speedKt: number; estimated: boolean } {
  const p = f.position;
  if (p && t - p.reportedAt < STALE_FIX) return { altitudeFt: p.altitudeFt ?? 0, speedKt: p.groundSpeedKt ?? 0, estimated: false };
  if (phase(f, t) !== "enRoute") return { altitudeFt: 0, speedKt: 0, estimated: true };
  const air = (landing(f) - takeoff(f)) / 60, e = (t - takeoff(f)) / 60;
  const km = distanceKm(f.departure.airport, f.arrival.airport);
  const cruise = km > 1500 ? 37_000 : km > 600 ? 33_000 : 24_000;
  const climb = Math.min(22, air * 0.35), descent = Math.min(28, air * 0.45);
  if (e < climb) return { altitudeFt: (cruise * e) / climb, speedKt: 250 + (220 * e) / climb, estimated: true };
  if (e > air - descent) {
    const r = Math.max(0, (air - e) / descent);
    return { altitudeFt: cruise * r, speedKt: 150 + 320 * r, estimated: true };
  }
  return { altitudeFt: cruise, speedKt: 470, estimated: true };
}

/** The next thing to count down to. */
export function nextMilestone(f: Flight, t: Secs = nowSecs()): { label: string; at: Secs } | null {
  switch (phase(f, t)) {
    case "scheduled": return { label: "Departs in", at: best(f.departure) };
    case "checkIn": return boardingStart(f) > t ? { label: "Boarding in", at: boardingStart(f) } : { label: "Departs in", at: best(f.departure) };
    case "boarding": case "gateClosed": return { label: "Departs in", at: best(f.departure) };
    case "taxiOut": return takeoff(f) > t ? { label: "Takes off in", at: takeoff(f) } : null;
    case "enRoute": return { label: "Lands in", at: landing(f) };
    case "landed": return { label: "At the gate in", at: best(f.arrival) };
    default: return null;
  }
}

/** The flight to feature: one under way, else the next to leave, else the last to land. */
export function featured(flights: Flight[], t: Secs = nowSecs()): Flight | undefined {
  const mine = flights.filter((f) => !f.friendName);
  const under = mine.find((f) => { const p = phase(f, t); return hasDeparted(p) && p !== "arrived" && p !== "diverted"; });
  if (under) return under;
  const ahead = mine.filter((f) => best(f.departure) > t && phase(f, t) !== "cancelled").sort((a, b) => best(a.departure) - best(b.departure));
  return ahead[0] ?? mine.filter((f) => phase(f, t) === "arrived").sort((a, b) => best(b.arrival) - best(a.arrival))[0];
}
