// Merging the synced flight list, the same rules as SyncMerge.swift: per flight id the newer entry wins, a delete
// wins a tie, and the same trip added on two devices becomes one. Entries this browser can't read are passed on
// untouched, so it never erases what a newer phone wrote.
import { sameTrip } from "../store/flights";
import type { Flight, Secs } from "../core/models";

export interface SyncEntry { id: string; updatedAt: Secs; deleted: boolean; flight?: Flight }
export interface SyncDocument { v: number; entries: SyncEntry[]; settingsJSON?: string; settingsUpdatedAt?: Secs }
/** What this browser last agreed with the server: a content mark and time per flight, and recent deletes. */
export interface Ledger { flights: Record<string, { hash: string; at: Secs }>; tombstones: Record<string, Secs> }
export const emptyLedger = (): Ledger => ({ flights: {}, tombstones: {} });
const TOMBSTONE_LIFE = 60 * 86400;

/** JSON with sorted keys, so the same content always gives the same text. */
export function canonical(v: unknown): string {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
  if (v && typeof v === "object") return `{${Object.keys(v).sort().filter((k) => (v as Record<string, unknown>)[k] !== undefined).map((k) => `${JSON.stringify(k)}:${canonical((v as Record<string, unknown>)[k])}`).join(",")}}`;
  return JSON.stringify(v) ?? "null";
}
/** A short content mark. Only ever compared with this browser's own marks. */
export function mark(f: Flight): string {
  const s = canonical(f);
  let a = 0xdeadbeef, b = 0x41c6ce57;
  for (let i = 0; i < s.length; i++) { const c = s.charCodeAt(i); a = Math.imul(a ^ c, 2654435761); b = Math.imul(b ^ c, 1597334677); }
  a = Math.imul(a ^ (a >>> 16), 2246822507) ^ Math.imul(b ^ (b >>> 13), 3266489909);
  b = Math.imul(b ^ (b >>> 16), 2246822507) ^ Math.imul(a ^ (a >>> 13), 3266489909);
  return (b >>> 0).toString(36) + (a >>> 0).toString(36) + s.length.toString(36);
}
/** True when a synced flight has what the screens need. */
export function readable(f: unknown): f is Flight {
  const x = f as Flight | undefined;
  return Boolean(x && typeof x.id === "string" && typeof x.number === "string" && x.departure?.airport && x.arrival?.airport && typeof x.departure.scheduled === "number" && typeof x.arrival.scheduled === "number" && Array.isArray(x.events));
}

export function localDocument(own: Flight[], old: Ledger, t: Secs): { doc: SyncDocument; changed: boolean } {
  let changed = false;
  const entries: SyncEntry[] = [], present = new Set(own.map((f) => f.id));
  for (const f of own) {
    if (f.source === "demo") continue;
    const h = mark(f), was = old.flights[f.id];
    const at = was?.hash === h ? was.at : t;
    if (was?.hash !== h) changed = true;
    entries.push({ id: f.id, updatedAt: at, deleted: false, flight: f });
  }
  const gone: Record<string, Secs> = Object.fromEntries(Object.entries(old.tombstones).filter(([id, at]) => t - at < TOMBSTONE_LIFE && !present.has(id)));
  for (const id of Object.keys(old.flights)) if (!present.has(id) && gone[id] === undefined) { gone[id] = t; changed = true; }
  for (const [id, at] of Object.entries(gone)) entries.push({ id, updatedAt: at, deleted: true });
  return { doc: { v: 1, entries }, changed };
}

export function merge(local: SyncDocument, remote: SyncDocument): SyncDocument {
  const by = new Map(remote.entries.map((e) => [e.id, e]));
  for (const e of local.entries) {
    const r = by.get(e.id);
    if (!r || e.updatedAt > r.updatedAt || (e.updatedAt === r.updatedAt && e.deleted && !r.deleted)) by.set(e.id, e);
  }
  const entries = [...by.values()].sort((a, b) => (a.id < b.id ? -1 : 1));
  for (let i = 0; i < entries.length; i++) {
    const a = entries[i]!;
    if (a.deleted || !readable(a.flight)) continue;
    for (let j = i + 1; j < entries.length; j++) {
      const b = entries[j]!;
      if (!b.deleted && readable(b.flight) && sameTrip(a.flight, b.flight)) entries[j] = { id: b.id, updatedAt: Math.max(a.updatedAt, b.updatedAt), deleted: true };
    }
  }
  // The browser has no copy of the app's settings: whatever the phones wrote goes back exactly as it came.
  const out: SyncDocument = { ...remote, entries };
  if (out.settingsJSON === undefined) { delete out.settingsJSON; delete out.settingsUpdatedAt; }
  return out;
}

/**
 * The flights to keep after a merge, and the ledger that says they match the server. A flight added or edited here
 * while the request was under way is newer than the merge, so it stays and the next sync sends it.
 */
export function apply(doc: SyncDocument, current: Flight[], sent: Flight[]): { own: Flight[]; ledger: Ledger } {
  const ledger = emptyLedger(), live = new Map<string, Flight>(), dead = new Set<string>(), sentBy = new Map(sent.map((f) => [f.id, f]));
  for (const e of doc.entries) {
    if (e.deleted) { ledger.tombstones[e.id] = e.updatedAt; dead.add(e.id); continue; }
    if (!readable(e.flight)) continue;
    live.set(e.id, e.flight);
    ledger.flights[e.id] = { hash: mark(e.flight), at: e.updatedAt };
  }
  const own: Flight[] = [];
  for (const f of current) {
    const m = live.get(f.id);
    if (m) { live.delete(f.id); own.push(sentBy.get(f.id) === f ? m : f); }
    else if (!sentBy.has(f.id) && !dead.has(f.id)) own.push(f);
  }
  // Gone from here while the request was under way: leave it out; the next sync sends the delete.
  const stillHere = new Set(current.map((f) => f.id));
  for (const f of [...live.values()].sort((a, b) => a.departure.scheduled - b.departure.scheduled)) if (!sentBy.has(f.id) || stillHere.has(f.id)) own.push(f);
  return { own, ledger };
}
