// Dates, durations and distances in the reader's own locale (Shared/Format.swift). Clock times are always in the
// airport's time zone.
import type { FlightEndpoint, Secs } from "./models";

let hour12: boolean | undefined;
/** Settings: true for 12-hour, false for 24-hour, undefined for the browser's own. */
export function setHour12(v: boolean | undefined): void { hour12 = v; cache.clear(); }
const cache = new Map<string, Intl.DateTimeFormat>();
function dtf(tz: string | undefined, o: Intl.DateTimeFormatOptions): Intl.DateTimeFormat {
  const k = `${tz}|${JSON.stringify(o)}`;
  let f = cache.get(k);
  if (!f) {
    try { f = new Intl.DateTimeFormat(undefined, { ...o, timeZone: tz }); } catch { f = new Intl.DateTimeFormat(undefined, o); }
    cache.set(k, f);
  }
  return f;
}
const D = (s: Secs) => new Date(s * 1000);

export const time = (s: Secs, tz?: string): string => dtf(tz, { hour: "numeric", minute: "2-digit", hour12 }).format(D(s));
/** "Wed, 23 Dec" in the locale's order. */
export const day = (s: Secs, tz?: string): string => dtf(tz, { weekday: "short", day: "numeric", month: "short" }).format(D(s));
export const dayYear = (s: Secs, tz?: string): string => dtf(tz, { day: "numeric", month: "short", year: "numeric" }).format(D(s));

/** "GMT", "EST", or "Tokyo time" where the browser only knows an offset. */
export function zone(s: Secs, tz: string, place?: string): string {
  const part = dtf(tz, { timeZoneName: "short", hour: "numeric" }).formatToParts(D(s)).find((p) => p.type === "timeZoneName")?.value ?? "";
  if (part && !/^(GMT|UTC)?[+\u2212-]/.test(part)) return part === "UTC" ? "GMT" : part;
  const city = place || tz.split("/").pop()!.replace(/_/g, " ");
  return `${city} time`;
}

const pad = (n: number) => String(n).padStart(2, "0");
/** "2h 05m" */
export function duration(secs: number): string {
  const m = Math.round(Math.abs(secs) / 60);
  return m < 60 ? `${m}m` : `${Math.floor(m / 60)}h ${pad(m % 60)}m`;
}
/** "2 hours 5 minutes", for screen readers. */
export function spokenDuration(secs: number): string {
  const m = Math.round(Math.abs(secs) / 60), h = Math.floor(m / 60), r = m % 60;
  const u = (n: number, w: string) => `${n} ${w}${n === 1 ? "" : "s"}`;
  return [h ? u(h, "hour") : "", r || !h ? u(r, "minute") : ""].filter(Boolean).join(" ");
}
/** "3:42:32", or "2 days" from two days up. */
export function countdown(secs: number): string {
  const s = Math.max(0, Math.floor(secs));
  if (s >= 48 * 3600) return `${Math.floor(s / 86400)} days`;
  const h = Math.floor(s / 3600);
  return h ? `${h}:${pad(Math.floor((s % 3600) / 60))}:${pad(s % 60)}` : `${Math.floor(s / 60)}:${pad(s % 60)}`;
}
/** Under two days in hours and minutes, then in days. */
const span = (s: number) => (Math.abs(s) >= 48 * 3600 ? `${Math.round(Math.abs(s) / 86400)} days` : duration(s));
export function relative(s: Secs, t: Secs): string {
  const d = s - t;
  return Math.abs(d) < 60 ? "now" : d > 0 ? `in ${span(d)}` : `${span(d)} ago`;
}
export const ago = (s: Secs, t: Secs): string => (t - s < 60 ? "just now" : `${span(t - s)} ago`);
export function delay(min: number): string {
  return min >= 5 ? `${duration(min * 60)} late` : min <= -5 ? `${duration(min * 60)} early` : "On time";
}
export function distance(km: number, miles: boolean): string {
  return new Intl.NumberFormat(undefined, { style: "unit", unit: miles ? "mile" : "kilometer", maximumFractionDigits: 0 }).format(miles ? km / 1.609344 : km);
}
export const number = (n: number, digits = 0): string => new Intl.NumberFormat(undefined, { maximumFractionDigits: digits }).format(n);
/** 1,284 stays whole; 12,840 becomes 12.8K. */
export const compact = (n: number): string => (n < 10_000 ? number(n) : new Intl.NumberFormat(undefined, { notation: "compact", maximumFractionDigits: 1 }).format(n));
export const plural = (n: number, one: string, many = one + "s"): string => `${number(n)} ${n === 1 ? one : many}`;

/** "2026-12-24": the calendar day at a place. */
export function localDay(s: Secs, tz?: string): string {
  const p = Object.fromEntries(new Intl.DateTimeFormat("en-US", { timeZone: safeZone(tz), year: "numeric", month: "2-digit", day: "2-digit" }).formatToParts(D(s)).map((x) => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day}`;
}
function safeZone(tz?: string): string | undefined {
  if (!tz) return undefined;
  try { new Intl.DateTimeFormat("en-US", { timeZone: tz }); return tz; } catch { return undefined; }
}
/** The instant a wall clock at a place shows a day and time. "2026-12-24", "09:30", "Asia/Kolkata". */
export function instant(dayText: string, hhmm: string, tz: string): Secs {
  const [y, m, d] = dayText.split("-").map(Number) as [number, number, number];
  const [h, mi] = hhmm.split(":").map(Number) as [number, number];
  const wall = Date.UTC(y, m - 1, d, h, mi) / 1000;
  const f = new Intl.DateTimeFormat("en-US", { timeZone: safeZone(tz), hourCycle: "h23", year: "numeric", month: "numeric", day: "numeric", hour: "numeric", minute: "numeric", second: "numeric" });
  const offset = (s: Secs) => {
    const p = Object.fromEntries(f.formatToParts(D(s)).map((x) => [x.type, Number(x.value)])) as Record<string, number>;
    return Date.UTC(p.year!, p.month! - 1, p.day!, p.hour!, p.minute!, p.second!) / 1000 - s;
  };
  const guess = wall - offset(wall);
  return wall - offset(guess);
}
/** "+1" when the flight arrives on a later calendar day than it left. */
export function dayOffset(from: FlightEndpoint, a: Secs, to: FlightEndpoint, b: Secs): string {
  const x = Date.parse(localDay(a, from.airport.tz)), y = Date.parse(localDay(b, to.airport.tz));
  const n = Math.round((y - x) / 86400_000);
  return n === 0 ? "" : n > 0 ? `+${n}` : `\u2212${-n}`;
}
