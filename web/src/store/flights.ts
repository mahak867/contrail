// The person's flights, kept in this browser and, when connected, in step with their phone.
import { airports, loadAirports } from "../core/airports";
import { phase } from "../core/clock";
import { localDay } from "../core/format";
import { best, code, hasDeparted, now, readable, uuid, type Flight, type Secs } from "../core/models";
import { applyFresh } from "../data/merge";
import { LiveFailure, liveConfig, refreshFlight, type LiveError } from "../data/provider";
import { sampleFlights } from "../data/sample";
import { createStore, readJSON, writeJSON } from "./store";

interface State {
  /** Saved flights. Samples are never in here. */
  own: Flight[];
  samples: Flight[];
  ready: boolean;
  /** The airport list couldn't be loaded, so nothing can be shown yet. */
  failed: boolean;
  refreshing: boolean;
  problem: LiveError | null;
  lastRefresh?: Secs;
  /** The browser refused to save (private window or full disk). */
  unsaved: boolean;
}
const KEY = "contrail.flights";
/** The saved list. Anything damaged is left out, so one bad entry can't stop the app. */
export function savedFlights(): Flight[] {
  const list = readJSON<unknown>(KEY, null), good = Array.isArray(list) ? list.filter(readable) : [];
  // Part of the list is gone without anyone deleting it. Forget what was synced too, or the next sync would take
  // the gap for deletions and remove those flights from the person's phone.
  if (!Array.isArray(list) || good.length < list.length) try { localStorage.removeItem("contrail.sync"); } catch { /* private window */ }
  return good;
}
export const flights = createStore<State>({ own: savedFlights(), samples: [], ready: false, failed: false, refreshing: false, problem: null, unsaved: false });

// Another tab saved: take its list, or the next save here would undo it.
addEventListener("storage", (e) => { if (e.key === KEY || e.key === null) flights.set({ own: savedFlights() }); });

const listeners = new Set<() => void>();
/** Runs after a change made here (not one that arrived from sync). */
export const onFlightsEdited = (f: () => void): (() => void) => { listeners.add(f); return () => listeners.delete(f); };

export function setOwn(own: Flight[], fromSync = false): void {
  flights.set({ own, unsaved: !writeJSON(KEY, own) });
  if (!fromSync) listeners.forEach((f) => f());
}

/** What the screens show: the person's flights, or sample trips until they add one or put the samples away. */
export function visible(s: State, samplesHidden: boolean): Flight[] {
  return s.own.length || samplesHidden ? s.own : s.samples;
}
export const isSample = (f: Flight): boolean => f.source === "demo";
export const findFlight = (id: string): Flight | undefined => flights.get().own.find((f) => f.id === id) ?? flights.get().samples.find((f) => f.id === id);

export async function start(): Promise<void> {
  try {
    const db = await loadAirports();
    flights.set({ samples: sampleFlights(db, now()), ready: true, failed: false });
  } catch { flights.set({ failed: true }); }
}

const numbers = (f: Flight): string[] => [f.number, f.operatingNumber, ...(f.marketingNumbers ?? [])].filter((x): x is string => Boolean(x)).map((x) => x.replace(/\s/g, "").toUpperCase());
/** The same rule as SyncMerge.sameTrip in the app: a shared number, airport and local day, and both yours or both a friend's. */
export function sameTrip(a: Flight, b: Flight): boolean {
  const theirs = numbers(b), day = (f: Flight) => localDay(f.departure.scheduled, f.departure.airport.tz);
  return code(a.departure.airport) === code(b.departure.airport) && numbers(a).some((n) => theirs.includes(n)) && Boolean(a.friendName) === Boolean(b.friendName) && day(a) === day(b);
}
/** Adds a flight; returns the saved one if the trip was already there. */
export function addFlight(f: Flight): Flight {
  const dupe = flights.get().own.find((x) => sameTrip(x, f));
  if (dupe) return dupe;
  const added: Flight = { ...f, events: [...f.events, { id: uuid(), date: now(), kind: "added", message: "Added to Contrail" }] };
  setOwn([...flights.get().own, added]);
  return added;
}
export const updateFlight = (id: string, change: (f: Flight) => Flight): void => setOwn(flights.get().own.map((f) => (f.id === id ? change(f) : f)));
export function removeFlight(id: string): Flight | undefined {
  const gone = flights.get().own.find((f) => f.id === id);
  if (gone) setOwn(flights.get().own.filter((f) => f.id !== id));
  return gone;
}
/** Puts back a flight just removed, as it was. */
export const restoreFlight = (f: Flight): void => setOwn([...flights.get().own.filter((x) => x.id !== f.id), f]);

/** Minutes between checks: often around departure and landing, rarely far ahead. */
export function dueEvery(f: Flight, t: Secs): number {
  const ph = phase(f, t);
  if (ph === "arrived" || ph === "cancelled") return t - best(f.arrival) < 1800 ? 5 : Infinity;
  if (hasDeparted(ph)) return 2;
  const h = (best(f.departure) - t) / 3600;
  return h < 3 ? 3 : h < 24 ? 20 : h < 72 ? 180 : Infinity;
}

/** Checks live flights that are due. `force` checks every current one, for the refresh button. */
export async function refresh(force = false): Promise<void> {
  const s = flights.get();
  if (!airports || s.refreshing) return;
  if (s.samples.length) flights.set({ samples: sampleFlights(airports, now()) });
  const t = now();
  const due = s.own.filter((f) => f.source === "live" && (force ? dueEvery(f, t) < Infinity : t - (f.lastUpdated ?? 0) > dueEvery(f, t) * 60));
  if (!due.length) { if (force) flights.set({ lastRefresh: t, problem: null }); return; }
  if (!(await liveConfig()).flights) { flights.set({ problem: null }); return; }
  flights.set({ refreshing: true });
  let problem: LiveError | null = null;
  for (const f of due.slice(0, 12)) {
    try {
      const fresh = await refreshFlight(f);
      if (fresh) applyAnswer(f.id, fresh, now());
    } catch (e) {
      problem = e instanceof LiveFailure ? e.reason : "busy";
      if (problem !== "not_found") break;
      problem = null;
    }
  }
  flights.set({ refreshing: false, problem, lastRefresh: problem ? flights.get().lastRefresh : now() });
}
/** Lays a fresh answer over a saved flight. */
export function applyAnswer(id: string, fresh: Flight, at: Secs): void {
  const cur = flights.get().own.find((f) => f.id === id);
  if (!cur || (cur.lastUpdated ?? 0) > at) return;
  updateFlight(id, (f) => applyFresh(f, fresh, at));
}
