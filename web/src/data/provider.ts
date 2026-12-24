// Where live flights come from. The web app only ever talks to its own Worker (/data/live/...), which knows the
// configured source; swapping sources is a setting there plus a reader here. With no source set, the app says so and
// offers adding a flight by hand: it never invents a flight for a real number.
import { ensureSession } from "./api";
import { loadAirports } from "../core/airports";
import { compactNumber } from "../core/number";
import { localDay } from "../core/format";
import type { Flight } from "../core/models";
import { parseLegs, pickLeg } from "./aerodatabox";

export interface LiveConfig {
  /** Flight lookups: the source's id, its name to credit, and whether each person brings a key. */
  flights: { id: string; name: string; credit: string; needsKey: boolean } | null;
  /** Live positions around a place, for the sky view. */
  planes: { id: string; name: string; credit: string } | null;
}
export type LiveError = "off" | "needs_key" | "bad_key" | "not_found" | "busy" | "offline";
export class LiveFailure extends Error { constructor(readonly reason: LiveError) { super(reason); } }

const KEY = "contrail.flightKey";
export const flightKey = {
  get: (): string => { try { return localStorage.getItem(KEY) ?? ""; } catch { return ""; } },
  set: (k: string): void => { if (k) localStorage.setItem(KEY, k); else localStorage.removeItem(KEY); },
};

let config: Promise<LiveConfig> | null = null;
export function liveConfig(): Promise<LiveConfig> {
  config ??= fetch("/data/live/config").then((r) => (r.ok ? (r.json() as Promise<LiveConfig>) : Promise.reject(new Error("config"))))
    .catch(() => { config = null; return { flights: null, planes: null }; });
  return config;
}

const READERS: Record<string, typeof parseLegs> = { aerodatabox: parseLegs };

/** Every leg a number flies on a local departure day. */
export async function lookup(number: string, day: string): Promise<Flight[]> {
  const c = await liveConfig(), db = await loadAirports();
  if (!c.flights) throw new LiveFailure("off");
  const key = flightKey.get();
  if (c.flights.needsKey && !key) throw new LiveFailure("needs_key");
  let r: Response;
  try {
    await ensureSession();
    r = await fetch(`/data/live/flights?number=${encodeURIComponent(compactNumber(number))}&day=${day}`, key ? { headers: { "x-flight-key": key } } : {});
  } catch { throw new LiveFailure("offline"); }
  if (r.status === 401 || r.status === 403) throw new LiveFailure(key ? "bad_key" : "needs_key");
  if (r.status === 404 || r.status === 204) throw new LiveFailure("not_found");
  if (!r.ok) throw new LiveFailure("busy");
  const body = (await r.json()) as { source: string; items: unknown };
  const legs = READERS[body.source]?.(body.items, db) ?? [];
  if (!legs.length) throw new LiveFailure("not_found");
  return legs;
}

export async function refreshFlight(f: Flight): Promise<Flight | undefined> {
  return pickLeg(await lookup(f.operatingNumber ?? f.number, localDay(f.departure.scheduled, f.departure.airport.tz)), f);
}

export const LIVE_ERROR_TEXT: Record<LiveError, { title: string; body: string }> = {
  off: { title: "Live lookups aren't switched on here", body: "You can still add the flight by hand, or connect your phone to see the flights it tracks." },
  needs_key: { title: "Add your flight data key", body: "Live lookups use your own AeroDataBox key. Add it in Settings, or add the flight by hand." },
  bad_key: { title: "That key didn't work", body: "The flight data service refused the key in Settings. Check it, or add the flight by hand." },
  not_found: { title: "No flight with that number that day", body: "Check the date on your ticket. It's the local date where the flight leaves." },
  busy: { title: "The flight data service is busy", body: "It asked for a pause. Try again in a minute." },
  offline: { title: "You're offline", body: "Lookups need a connection. Your saved flights are still here." },
};
