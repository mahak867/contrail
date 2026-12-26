// What the flights screens work out from the list: groups, connections, milestones. Pure, tested in test/flights.test.ts.
import { bagsOnBelt, boardingStart, checkInOpens, doorsClose, landing, phase, positionEstimate, takeoff } from "../core/clock";
import { bearing } from "../core/geo";
import { best, code, delayMinutes, hasDeparted, isFinished, type Flight, type Secs } from "../core/models";
import type { MapRoute } from "../map/RouteMap";

export interface Groups { now: Flight[]; ahead: Flight[]; past: Flight[] }
/** Under way or leaving within a day, then later, then done (newest first). A flight stays in "now" for 3 hours after landing. */
export function group(list: Flight[], t: Secs): Groups {
  const g: Groups = { now: [], ahead: [], past: [] };
  for (const f of list) {
    const p = phase(f, t), dep = best(f.departure);
    if (isFinished(p) ? t - (p === "arrived" ? best(f.arrival) : Math.max(dep, f.departure.scheduled)) > 3 * 3600 : t - best(f.arrival) > 3 * 3600) g.past.push(f);
    else if (hasDeparted(p) || dep - t < 24 * 3600) g.now.push(f);
    else g.ahead.push(f);
  }
  const byDep = (a: Flight, b: Flight) => best(a.departure) - best(b.departure);
  g.now.sort(byDep); g.ahead.sort(byDep); g.past.sort((a, b) => byDep(b, a));
  return g;
}

const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();
/** Every typed word has to appear in the number, airline, or either airport. */
export function matches(f: Flight, query: string): boolean {
  const words = fold(query).split(/\s+/).filter(Boolean);
  if (!words.length) return true;
  const text = fold([f.number, f.number.replace(/\s/g, ""), f.airlineName, f.friendName ?? "", ...[f.departure, f.arrival].flatMap((e) => [e.airport.iata, e.airport.city, e.airport.name, e.airport.country])].join(" "));
  return words.every((w) => text.includes(w));
}

/** Minimum minutes to change planes: [domestic, international] (AirportDatabase.minimumConnection). */
const MCT: Record<string, [number, number]> = {
  LHR: [60, 90], CDG: [60, 90], FRA: [45, 45], AMS: [40, 50], JFK: [60, 90], LAX: [60, 90], ORD: [50, 90], ATL: [45, 75], DFW: [45, 75], DXB: [75, 75], DOH: [45, 60], SIN: [60, 60],
  HKG: [60, 60], NRT: [60, 90], HND: [60, 90], IST: [60, 60], MUC: [30, 45], ZRH: [40, 40], SFO: [45, 90], EWR: [45, 90], IAH: [45, 75], DEN: [40, 75], YYZ: [60, 90], SYD: [60, 90],
  DEL: [60, 120], BOM: [75, 120], BLR: [60, 120], ICN: [60, 60], MAD: [45, 60], FCO: [45, 60],
};
export interface Connection { from: Flight; to: Flight; minutes: number; minimum: number; rating: "relaxed" | "normal" | "tight" | "risky"; changeTerminal: boolean }
/** The flight that leaves from where `f` lands within a day of it, and how comfortable the change is. */
export function connectionAfter(f: Flight, list: Flight[]): Connection | null {
  if (f.phase === "cancelled" || f.phase === "diverted") return null;
  const next = list.filter((x) => x.id !== f.id && (x.friendName ?? "") === (f.friendName ?? "") && x.phase !== "cancelled" && code(x.departure.airport) === code(f.arrival.airport) && x.departure.scheduled > f.arrival.scheduled && x.departure.scheduled - f.arrival.scheduled < 24 * 3600)
    .sort((a, b) => a.departure.scheduled - b.departure.scheduled)[0];
  if (!next) return null;
  const minutes = Math.round((best(next.departure) - best(f.arrival)) / 60);
  const abroad = new Set([f.departure.airport.country, f.arrival.airport.country, next.arrival.airport.country]).size > 1;
  const minimum = MCT[code(f.arrival.airport)]?.[abroad ? 1 : 0] ?? (abroad ? 75 : 45), spare = minutes - minimum;
  return {
    from: f, to: next, minutes, minimum, rating: spare < 0 ? "risky" : spare < 15 ? "tight" : spare < 45 ? "normal" : "relaxed",
    changeTerminal: Boolean(f.arrival.terminal && next.departure.terminal && f.arrival.terminal !== next.departure.terminal),
  };
}

export interface Step { id: string; label: string; at: Secs; planned?: Secs; done: boolean; tz: string; estimated: boolean }
/** Check-in to bags, with what has happened. The first step not done is the current one. */
export function steps(f: Flight, t: Secs): Step[] {
  const d = f.departure, a = f.arrival, dz = d.airport.tz, az = a.airport.tz;
  if (phase(f, t) === "cancelled") return [];
  const list: Omit<Step, "done">[] = [
    { id: "checkin", label: "Check-in opens", at: checkInOpens(f), tz: dz, estimated: true },
    { id: "boarding", label: "Boarding", at: boardingStart(f), tz: dz, estimated: true },
    { id: "doors", label: "Doors close", at: doorsClose(f), tz: dz, estimated: true },
    { id: "out", label: "Leaves the gate", at: best(d), planned: d.scheduled, tz: dz, estimated: d.actual === undefined && d.revised === undefined },
    { id: "off", label: "Takeoff", at: takeoff(f), tz: dz, estimated: d.runway === undefined },
    { id: "on", label: "Landing", at: landing(f), tz: az, estimated: a.runway === undefined },
    { id: "in", label: "Reaches the gate", at: best(a), planned: a.scheduled, tz: az, estimated: a.actual === undefined && a.revised === undefined },
    { id: "bags", label: a.baggageBelt ? `Bags on belt ${a.baggageBelt}` : "Bags", at: bagsOnBelt(f), tz: az, estimated: true },
  ];
  return list.map((s) => ({ ...s, done: t >= s.at }));
}

/** The flight as a line on the map: solid behind the plane, dashed ahead. */
export function toRoute(f: Flight, t: Secs): MapRoute {
  const p = phase(f, t), r: MapRoute = { id: f.id, from: f.departure.airport, to: f.divertedTo ?? f.arrival.airport, style: "planned", label: `${f.number}, ${f.departure.airport.city} to ${f.arrival.airport.city}` };
  if (p === "arrived" || p === "landed") return { ...r, style: "flown", progress: 1 };
  if (p === "cancelled") return { ...r, style: "quiet" };
  if (p !== "enRoute") return { ...r, progress: 0 };
  const e = positionEstimate(f, t);
  const flown = progressOf(f, e.coord);
  return { ...r, style: "active", progress: flown, plane: { at: e.coord, track: (e.isLive ? f.position?.trackDeg : undefined) ?? bearing(e.coord, f.arrival.airport), live: e.isLive, type: f.aircraft?.typeCode } };
}
function progressOf(f: Flight, at: { lat: number; lon: number }): number {
  const rad = Math.PI / 180, d = (a: { lat: number; lon: number }, b: { lat: number; lon: number }) =>
    Math.acos(Math.min(1, Math.max(-1, Math.sin(a.lat * rad) * Math.sin(b.lat * rad) + Math.cos(a.lat * rad) * Math.cos(b.lat * rad) * Math.cos((a.lon - b.lon) * rad))));
  const x = d(f.departure.airport, at), y = d(at, f.arrival.airport);
  return x + y > 0 ? x / (x + y) : 0;
}

/** The big figure at the start of a list row: "3h", "2 days", or where the flight has got to. */
export function lead(f: Flight, t: Secs): { big: string; small: string } | null {
  const p = phase(f, t);
  if (p === "cancelled" || p === "diverted" || p === "arrived" || p === "landed") return null;
  const left = (hasDeparted(p) ? landing(f) : best(f.departure)) - t, m = Math.max(0, Math.round(left / 60)), small = hasDeparted(p) ? "to land" : "to go";
  if (m >= 48 * 60) return { big: `${Math.floor(m / 1440)}`, small: "days" };
  return m >= 60 ? { big: `${Math.floor(m / 60)}h ${String(m % 60).padStart(2, "0")}`, small } : { big: `${m}m`, small };
}

/** Text a friend can read. Leaves out the seat and booking code on purpose. */
export function shareText(f: Flight, clock: (s: Secs, tz: string) => string, day: (s: Secs, tz: string) => string): string {
  const d = f.departure, a = f.arrival, late = delayMinutes(d);
  const bits = [`${f.number} ${code(d.airport)} → ${code(a.airport)}`, `Leaves ${d.airport.city} ${clock(best(d), d.airport.tz)}, ${day(best(d), d.airport.tz)}${late >= 5 ? ` (${late} min late)` : ""}${d.gate ? `, gate ${d.gate}` : ""}`,
    `Lands in ${a.airport.city} ${clock(best(a), a.airport.tz)}${a.terminal ? `, terminal ${a.terminal}` : ""}`];
  if (f.phase === "cancelled") bits.splice(1, 2, "Cancelled");
  return bits.join("\n");
}
