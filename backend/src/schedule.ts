// Pure rules for the flight-status poller: which flights a device may register, how often each is
// checked, and whether a fetched status really changed. Kept free of I/O so they are easy to test.

import { parseFlightNumber } from "./importParser";

export interface WatchInput {
  /** "UA841|2025-01-15": compact flight number and local departure day. */
  key: string;
  /** Scheduled departure and arrival, Unix seconds. */
  dep: number;
  arr: number;
}

export const MAX_WATCHES = 30;

/** Normalises and validates a watch key; nil when it isn't "<flight number>|YYYY-MM-DD". */
export function normaliseKey(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 24) return null;
  const [num, day] = raw.split("|");
  if (!num || !day || !/^\d{4}-\d{2}-\d{2}$/.test(day)) return null;
  const p = parseFlightNumber(num);
  return p ? `${p.airline}${p.number}|${day}` : null;
}

/** Checks a device's list: at most 30 flights, sane times, nothing long finished or more than a year out. */
export function validateWatches(input: unknown, nowSec: number): WatchInput[] | null {
  if (!Array.isArray(input) || input.length > MAX_WATCHES) return null;
  const out: WatchInput[] = [];
  const seen = new Set<string>();
  for (const w of input) {
    if (typeof w !== "object" || w === null) return null;
    const { key, dep, arr } = w as Record<string, unknown>;
    const k = normaliseKey(key);
    if (!k || typeof dep !== "number" || typeof arr !== "number" || !Number.isFinite(dep) || !Number.isFinite(arr)) return null;
    if (arr <= dep || arr - dep > 30 * 3600) return null;
    if (arr < nowSec - 6 * 3600 || dep > nowSec + 366 * 86400) continue;
    if (seen.has(k)) continue;
    seen.add(k);
    out.push({ key: k, dep: Math.floor(dep), arr: Math.floor(arr) });
  }
  return out;
}

export interface PollConfig {
  /** Minutes between checks from 2 h before departure until 2 h after arrival. */
  nearMinutes: number;
}

/**
 * When to check a flight next (Unix seconds), or nil when it is finished.
 * More than a day out: every 12 h. 6-24 h: hourly. 2-6 h: every 30 min. From 2 h before departure
 * to 2 h after arrival: every `nearMinutes`.
 */
export function nextPoll(dep: number, arr: number, now: number, cfg: PollConfig): number | null {
  if (now > arr + 2 * 3600) return null;
  const toDep = dep - now;
  let gap: number;
  if (toDep > 24 * 3600) gap = 12 * 3600;
  else if (toDep > 6 * 3600) gap = 3600;
  else if (toDep > 2 * 3600) gap = 30 * 60;
  else gap = Math.max(5, cfg.nearMinutes) * 60;
  // Never sleep past the start of the next, faster band.
  const bands = [dep - 24 * 3600, dep - 6 * 3600, dep - 2 * 3600].filter((t) => t > now);
  const next = Math.min(now + gap, ...bands);
  return Math.min(next, arr + 2 * 3600);
}

/** UTC day "YYYY-MM-DD" for daily budgets. */
export function utcDay(nowSec: number): string {
  return new Date(nowSec * 1000).toISOString().slice(0, 10);
}

/**
 * The parts of an AeroDataBox answer a traveller would be alerted about: status, revised and actual
 * times, gates, terminals, belt and aircraft. Position and fetch-time noise are left out, so the
 * signature only changes when something worth telling devices about changed.
 */
export function statusSignature(json: unknown): string {
  const items = Array.isArray(json) ? json : [json];
  const pick = (e: any) => ({
    rev: e?.revisedTime?.utc ?? e?.revisedTime ?? null,
    pred: e?.predictedTime?.utc ?? null,
    rwy: e?.runwayTime?.utc ?? null,
    gate: e?.gate ?? null,
    term: e?.terminal ?? null,
    belt: e?.baggageBelt ?? null,
    apt: e?.airport?.iata ?? null,
  });
  return JSON.stringify(
    items.map((it: any) => ({
      n: it?.number ?? null,
      s: it?.status ?? null,
      d: pick(it?.departure),
      a: pick(it?.arrival),
      reg: it?.aircraft?.reg ?? null,
    })),
  );
}

/** Splits a key into the AeroDataBox path parts. */
export function lookupPath(key: string): string {
  const [num, day] = key.split("|");
  return `/flights/number/${encodeURIComponent(num)}/${day}`;
}
