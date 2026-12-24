// The app's own list of 5,400 airports, loaded once and searched in the browser (AirportDatabase.swift).
import type { AirportRef } from "./models";

interface Row { i: string; c: string; n: string; t: string; k: string; la: number; lo: number; z: string }
const fold = (s: string) => s.normalize("NFD").replace(/\p{M}/gu, "").toLowerCase();

export class Airports {
  readonly all: AirportRef[];
  private byIATA = new Map<string, AirportRef>();
  private byICAO = new Map<string, AirportRef>();
  private keys: { city: string; name: string; iata: string }[];

  constructor(rows: Row[]) {
    this.all = rows.map((r) => ({ iata: r.i, icao: r.c, name: r.n, city: r.t, country: r.k, lat: r.la, lon: r.lo, tz: r.z }));
    for (const a of this.all) {
      if (a.iata) this.byIATA.set(a.iata, a);
      if (a.icao) this.byICAO.set(a.icao, a);
    }
    this.keys = this.all.map((a) => ({ city: fold(a.city), name: fold(a.name), iata: a.iata.toLowerCase() }));
  }
  get(raw: string): AirportRef | undefined {
    const c = raw.trim().toUpperCase();
    if (!c) return undefined;
    return c.length === 4 ? (this.byICAO.get(c) ?? this.byIATA.get(c)) : (this.byIATA.get(c) ?? this.byICAO.get(c));
  }
  /** Exact codes first, then cities that start with the text, then anything that contains it. */
  search(q: string, limit = 8): AirportRef[] {
    const s = fold(q.trim());
    if (!s) return [];
    const exact = s.length <= 4 ? this.get(s) : undefined;
    const starts: AirportRef[] = [], has: AirportRef[] = [];
    this.keys.forEach((k, i) => {
      const a = this.all[i]!;
      if (a === exact) return;
      if (k.city.startsWith(s) || (s.length < 4 && k.iata.startsWith(s))) starts.push(a);
      else if (s.length > 2 && (k.city.includes(s) || k.name.includes(s))) has.push(a);
    });
    return [...(exact ? [exact] : []), ...starts, ...has].slice(0, limit);
  }
}

let loading: Promise<Airports> | null = null;
export let airports: Airports | null = null;
export function loadAirports(): Promise<Airports> {
  loading ??= fetch("/data/airports.json")
    .then((r) => { if (!r.ok) throw new Error("airports"); return r.json() as Promise<Row[]>; })
    .then((rows) => (airports = new Airports(rows)))
    .catch((e) => { loading = null; throw e; });
  return loading;
}
/** For tests. */
export function useAirportRows(rows: Row[]): Airports { airports = new Airports(rows); loading = Promise.resolve(airports); return airports; }
