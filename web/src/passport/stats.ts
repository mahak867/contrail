// The logbook's numbers from past flights, the same way the phone app counts them (Keepsky/Services/Passport.swift).
import { landing, takeoff } from "../core/clock";
import { distanceKm } from "../core/geo";
import { localDay } from "../core/format";
import { best, code, delayMinutes, type AirportRef, type Flight, type Secs } from "../core/models";

export const EARTH_ROUND_KM = 40_075, LONG_HAUL_KM = 4_800;
export interface Count { name: string; detail: string; count: number }

/** Flights that have landed, newest first: the person's own, not a friend's, and not cancelled ones. */
export function pastFlights(all: Flight[], t: Secs): Flight[] {
  return all.filter((f) => !f.friendName && f.phase !== "cancelled" && best(f.arrival) <= t).sort((a, b) => best(b.departure) - best(a.departure));
}
/** The year on the calendar where the flight left. */
export const yearOf = (f: Flight): number => Number(localDay(f.departure.scheduled, f.departure.airport.tz).slice(0, 4));
export const yearsOf = (past: Flight[]): number[] => [...new Set(past.map(yearOf))].sort((a, b) => b - a);

const placed = (a: AirportRef) => a.lat !== 0 || a.lon !== 0;
export const endOf = (f: Flight): AirportRef => f.divertedTo ?? f.arrival.airport;
/** 0 when an airport's place isn't known. */
export const kmOf = (f: Flight): number => (placed(f.departure.airport) && placed(endOf(f)) ? distanceKm(f.departure.airport, endOf(f)) : 0);
export const hoursOf = (f: Flight): number => Math.max(0, landing(f) - takeoff(f)) / 3600;
/** Flights typed in or imported have no real arrival time, so they say nothing about delays. */
const timed = (f: Flight): boolean => f.source === "live" || f.source === "demo";

export interface Totals { flights: number; km: number; hours: number; laps: number; longHaul: number; airports: number; countries: string[]; airlines: number }
export function totals(past: Flight[]): Totals {
  const km = past.reduce((n, f) => n + kmOf(f), 0), ends = past.flatMap((f) => [f.departure.airport, endOf(f)]);
  return {
    flights: past.length, km, hours: past.reduce((n, f) => n + hoursOf(f), 0), laps: km / EARTH_ROUND_KM, longHaul: past.filter((f) => kmOf(f) > LONG_HAUL_KM).length,
    airports: new Set(ends.map(code)).size, countries: [...new Set(ends.map((a) => a.country).filter(Boolean))].sort((a, b) => a.localeCompare(b)), airlines: new Set(past.map(airlineOf).filter(Boolean)).size,
  };
}
const airlineOf = (f: Flight): string => f.airlineName || f.airlineIATA;

function tally(items: [name: string, detail: string][]): Count[] {
  const out = new Map<string, Count>();
  for (const [name, detail] of items) {
    if (!name) continue;
    const c = out.get(name);
    if (c) c.count++; else out.set(name, { name, detail, count: 1 });
  }
  return [...out.values()].sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
}
export interface Tops { routes: Count[]; airports: Count[]; airlines: Count[]; aircraft: Count[] }
export function tops(past: Flight[]): Tops {
  return {
    // Both directions are one route.
    routes: tally(past.map((f) => { const [a, b] = [f.departure.airport, endOf(f)].sort((x, y) => code(x).localeCompare(code(y))) as [AirportRef, AirportRef]; return [`${code(a)} – ${code(b)}`, `${a.city || code(a)} and ${b.city || code(b)}`]; })),
    airports: tally(past.flatMap((f): [string, string][] => [f.departure.airport, endOf(f)].map((a) => [code(a), a.city || a.name]))),
    airlines: tally(past.map((f) => [airlineOf(f), f.airlineIATA])),
    aircraft: tally(past.map((f) => [f.aircraft?.model?.trim() ?? "", ""])),
  };
}

export interface Delays { timed: number; onTime: number; share: number; averageLate: number; lostMinutes: number; worst?: Flight }
/** How flights with real times did against the plan. On time is up to 15 minutes late. Null with no such flight. */
export function delays(past: Flight[]): Delays | null {
  const list = past.filter(timed);
  if (!list.length) return null;
  const late = (f: Flight) => Math.max(0, delayMinutes(f.arrival)), lost = list.reduce((n, f) => n + late(f), 0), onTime = list.filter((f) => late(f) <= 15).length;
  const worst = [...list].sort((a, b) => late(b) - late(a))[0]!;
  return { timed: list.length, onTime, share: onTime / list.length, averageLate: lost / list.length, lostMinutes: lost, worst: late(worst) > 15 ? worst : undefined };
}

export interface Records { longest?: Flight; shortest?: Flight; fastest?: { flight: Flight; kmh: number }; busiestDay?: { day: string; count: number } }
export function records(past: Flight[]): Records {
  const far = past.filter((f) => kmOf(f) > 0).sort((a, b) => kmOf(b) - kmOf(a));
  const quick = past.filter((f) => timed(f) && f.departure.runway && f.arrival.runway && hoursOf(f) > 0.4).map((flight) => ({ flight, kmh: kmOf(flight) / hoursOf(flight) })).sort((a, b) => b.kmh - a.kmh)[0];
  const days = tally(past.map((f) => [localDay(f.departure.scheduled, f.departure.airport.tz), ""]))[0];
  return { longest: far[0], shortest: far.length > 1 ? far.at(-1) : undefined, fastest: quick, busiestDay: days && days.count > 1 ? { day: days.name, count: days.count } : undefined };
}

/** Flights in each month of a year, or in each year when none is picked. Quiet ones in between stay as zero. */
export function overTime(past: Flight[], year: number | null, month: (i: number) => string): { label: string; count: number }[] {
  if (year !== null) {
    const out = Array.from({ length: 12 }, (_, i) => ({ label: month(i), count: 0 }));
    for (const f of past) if (yearOf(f) === year) out[Number(localDay(f.departure.scheduled, f.departure.airport.tz).slice(5, 7)) - 1]!.count++;
    return out;
  }
  const ys = yearsOf(past);
  if (!ys.length) return [];
  return Array.from({ length: ys[0]! - ys.at(-1)! + 1 }, (_, i) => ys.at(-1)! + i).map((y) => ({ label: String(y), count: past.filter((f) => yearOf(f) === y).length }));
}

export interface FlownRoute { id: string; from: AirportRef; to: AirportRef; count: number }
/** Each pair of airports once, however often and whichever way it was flown. */
export function flownRoutes(past: Flight[]): FlownRoute[] {
  const out = new Map<string, FlownRoute>();
  for (const f of past) {
    const a = f.departure.airport, b = endOf(f), id = [code(a), code(b)].sort().join("-");
    if (!placed(a) || !placed(b) || code(a) === code(b)) continue;
    const r = out.get(id);
    if (r) r.count++; else out.set(id, { id, from: a, to: b, count: 1 });
  }
  return [...out.values()];
}
/** "0.9 times round the world", from a tenth of the way. */
export const lapsWords = (laps: number, n: (x: number) => string): string => (laps < 0.05 ? "" : `${n(Math.round(laps * 10) / 10)} times round the world`);

export interface YearRecap { year: number; flights: number; totals: { label: string; value: string }[]; records: { label: string; value: string }[]; /** "3 new airports, 1 new country", only after a year with earlier flights. */ fresh?: string; /** What a screen reader says for the picture. */ words: string }
/** A year on one card, the same lines as the phone app's (YearStory.recap in Passport.swift). `all` is every past flight. */
export function yearRecap(all: Flight[], year: number, say: { km: (n: number) => string; number: (n: number) => string; delay: (min: number) => string; plural: (n: number, one: string, many?: string) => string }): YearRecap | null {
  const mine = all.filter((f) => yearOf(f) === year), before = all.filter((f) => yearOf(f) < year);
  if (!mine.length) return null;
  const t = totals(mine), late = delays(mine), rec = records(mine), worst = [...mine].reverse().filter(timed).reduce<Flight | undefined>((w, f) => (delayMinutes(f.arrival) >= 15 && (!w || delayMinutes(f.arrival) > delayMinutes(w.arrival)) ? f : w), undefined), route = tops(mine).routes[0], legs = (f: Flight) => `${code(f.departure.airport)} to ${code(endOf(f))}`;
  const list = [...(t.km ? [{ label: "Distance", value: say.km(t.km) }] : []), { label: "Hours", value: say.number(Math.round(t.hours)) }, { label: "Airports", value: say.number(t.airports) }, { label: "Countries", value: say.number(t.countries.length) }, { label: "Airlines", value: say.number(t.airlines) }];
  if (late) list.push({ label: "On time", value: `${Math.round(late.share * 100)}%` });
  const lines: YearRecap["records"] = [];
  if (rec.longest) lines.push({ label: "Longest flight", value: `${legs(rec.longest)}, ${say.km(kmOf(rec.longest))}` });
  if (worst) lines.push({ label: "Most delayed", value: `${legs(worst)}, ${say.delay(delayMinutes(worst.arrival))}` });
  if (route && route.count > 1) lines.push({ label: "Top route", value: `${route.name.replace(" – ", " and ")}, ${say.plural(route.count, "flight")}` });
  const was = totals(before), seen = { a: new Set(before.flatMap((f) => [code(f.departure.airport), code(endOf(f))])), c: new Set(was.countries), l: new Set(before.map(airlineOf)) };
  const news: [number, string, string][] = [
    [new Set(mine.flatMap((f) => [code(f.departure.airport), code(endOf(f))]).filter((x) => !seen.a.has(x))).size, "new airport", "new airports"],
    [t.countries.filter((c) => !seen.c.has(c)).length, "new country", "new countries"], [new Set(mine.map(airlineOf).filter((x) => x && !seen.l.has(x))).size, "new airline", "new airlines"],
  ];
  const fresh = before.length ? news.filter(([n]) => n).map(([n, one, many]) => say.plural(n, one, many)).join(", ") || undefined : undefined;
  const words = `${year} in review. ${[say.plural(mine.length, "flight"), ...[...list, ...lines].map((x) => `${x.label}: ${x.value}`), ...(fresh ? [`New this year: ${fresh}`] : [])].join(". ")}.`;
  return { year, flights: mine.length, totals: list, records: lines, fresh, words };
}
