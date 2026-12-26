// Made-up trips that follow the real clock, so every screen can be tried before adding a flight. Everything here has
// source "demo" and is labelled as a sample wherever it shows. Sample flights are never saved, synced or posted.
import type { Airports } from "../core/airports";
import { distanceKm, typicalBlockMinutes } from "../core/geo";
import { parseNumber } from "../core/number";
import { best, type AirportRef, type EventKind, type Flight, type InboundLeg, type Secs } from "../core/models";

export function hash(s: string): number {
  let h = 2166136261;
  for (const c of s) h = Math.imul(h ^ c.charCodeAt(0), 16777619) >>> 0;
  return h;
}
/** The same id each time, so a link to a sample flight keeps working after a reload. */
function sampleId(key: string): string {
  const h = [0, 1, 2, 3].map((i) => hash(`${key}#${i}`).toString(16).padStart(8, "0")).join("").toUpperCase();
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-4${h.slice(13, 16)}-A${h.slice(17, 20)}-${h.slice(20, 32)}`;
}
const pick = <T,>(xs: readonly T[], n: number): T => xs[n % xs.length]!;

export function makeFlight(number: string, airlineName: string, a: AirportRef, b: AirportRef, dep: Secs, delay: number, now: Secs): Flight {
  const seed = hash(number), km = distanceKm(a, b), block = typicalBlockMinutes(km) * 60, wide = km > 4500;
  const p = parseNumber(number);
  const [model, typeCode] = wide ? pick([["Boeing 787-9", "B789"], ["Airbus A350-900", "A359"], ["Boeing 777-300ER", "B77W"]] as const, seed) : pick([["Airbus A321neo", "A21N"], ["Boeing 737 MAX 8", "B38M"], ["Airbus A320neo", "A20N"]] as const, seed);
  const f: Flight = {
    id: sampleId(`${number}${a.iata}${b.iata}`), number, airlineName, airlineIATA: p?.airline ?? "CT", callsign: `${p?.airline ?? "CT"}${p?.number ?? ""}`,
    departure: { airport: a, scheduled: dep, terminal: `${1 + (seed % 3)}`, gate: `${pick(["A", "B", "C", "D", "E"], seed)}${2 + (seed % 40)}` },
    arrival: {
      airport: b, scheduled: dep + block, terminal: `${1 + ((seed >>> 3) % 4)}`, baggageBelt: `${1 + ((seed >>> 9) % 14)}`,
      gate: `${pick(["B", "C", "D", "M", "Z"], seed >>> 5)}${3 + ((seed >>> 7) % 50)}`,
    },
    phase: "scheduled", phaseIsReported: false, events: [], source: "demo", lastUpdated: now,
    aircraft: {
      registration: `N${100 + (seed % 899)}${pick(["CT", "DM", "QX"], seed)}`,
      model, typeCode, ageYears: 1.4 + (seed % 18), seats: wide ? 296 : 190, operatorName: airlineName,
    },
  };
  if (delay > 0) { f.departure.revised = dep + delay * 60; f.arrival.revised = dep + block + Math.max(0, delay - 8) * 60; }
  if (now > best(f.departure)) { f.departure.actual = best(f.departure); f.departure.runway = best(f.departure) + 14 * 60; }
  if (now > best(f.arrival)) { f.arrival.actual = best(f.arrival); f.arrival.runway = best(f.arrival) - 7 * 60; }
  f.stamps = Object.fromEntries(["depTime", "arrTime", "depGate", "arrGate", "status"].map((k) => [k, { source: "Sample", observedAt: now, changedAt: now }]));
  return f;
}

function inboundFor(f: Flight, db: Airports, now: Secs): InboundLeg | undefined {
  const h = hash(f.number + "in"), names = ["SEA", "DEN", "BOS", "CDG", "AMS", "BKK", "MUC", "DOH", "HYD", "MAA"];
  const from = db.get(pick(names, h));
  if (!from || from.iata === f.departure.airport.iata) return undefined;
  const late = ((best(f.departure) - f.departure.scheduled) / 60 > 0 ? (best(f.departure) - f.departure.scheduled) / 60 + 5 : h % 12) * 60;
  const arr = f.departure.scheduled - 75 * 60, dep = arr - typicalBlockMinutes(distanceKm(from, f.departure.airport)) * 60;
  return {
    number: `${f.airlineIATA} ${1000 + (h % 8000)}`, from, departureScheduled: dep, departure: dep + late, arrivalScheduled: arr, arrival: arr + late,
    phase: now > arr + late ? "arrived" : now > dep + late ? "enRoute" : "scheduled",
  };
}

export function sampleFlights(db: Airports, now: Secs): Flight[] {
  const base = Math.round(now / 300) * 300, H = 3600, M = 60;
  const out: Flight[] = [];
  const add = (n: string, air: string, a: string, b: string, dep: Secs, delay = 0, seat?: string): Flight | undefined => {
    const x = db.get(a), y = db.get(b);
    if (!x || !y) return undefined;
    const f = makeFlight(n, air, x, y, dep, delay, now);
    if (seat) { f.seat = seat; f.cabin = "Economy"; }
    out.push(f);
    return f;
  };
  const event = (f: Flight | undefined, date: Secs, kind: EventKind, message: string) => { f?.events.push({ id: sampleId(f.number + message), date, kind, message }); };

  const air = add("VL 12", "Vela Airlines", "LHR", "JFK", base - 3 * H - 10 * M, 18, "31K");
  event(air, base - 5 * H, "delay", "Departure moved 18 min later");
  if (air) event(air, air.departure.runway!, "takeoff", "Took off from London");

  const leg1 = add("HY 431", "Halcyon", "SFO", "ORD", base + 55 * M, 25, "14A");
  if (leg1) {
    leg1.arrival.terminal = "1"; leg1.arrival.gate = "C18"; leg1.inbound = inboundFor(leg1, db, now);
    event(leg1, base - 40 * M, "inboundLate", "Your aircraft is arriving late, so departure moved 25 min");
    leg1.forecast = {
      expectedMinutes: 28, buckets: [0.18, 0.44, 0.27, 0.09, 0.02], confidence: "medium", computedAt: now,
      reasons: ["The plane flying this trip is arriving late", "This flight ran late on 3 of the last 7 days"],
    };
    const leg2 = add("HY 88", "Halcyon", "ORD", "FRA", leg1.arrival.scheduled + 95 * M, 0, "22C");
    if (leg2) { leg2.departure.terminal = "5"; leg2.departure.gate = "M11"; }
  }
  const late = add("HY 702", "Halcyon", "AMS", "BCN", base + 2 * H, 205, "8F");
  event(late, base - 30 * M, "delay", "Departure moved 3 h 25 min later");
  const gone = add("CB 515", "Cobalt Air", "BLR", "DEL", base + 5 * H, 0, "12C");
  if (gone) { gone.phase = "cancelled"; gone.phaseIsReported = true; event(gone, base - 20 * M, "cancelled", "Flight cancelled by the airline"); }
  add("VL 3", "Vela Airlines", "JFK", "HND", base + 26 * H, 0, "54A");
  add("CB 907", "Cobalt Air", "SIN", "SYD", base - 10 * H, 0, "41D");
  for (const [n, a, b, d, dl] of [
    ["CT 211", "BLR", "DXB", 18, 0], ["CT 4", "DXB", "LHR", 17.7, 42], ["CT 77", "DEL", "BOM", 40, 0], ["CT 610", "BOM", "SIN", 75, 16],
    ["CT 19", "LHR", "SFO", 120, 0], ["CT 905", "SFO", "HNL", 200, 65], ["CT 300", "CDG", "FCO", 260, 0], ["CT 52", "HKG", "NRT", 330, 0],
  ] as const) add(n, "Keepsky Sample", a, b, base - d * 24 * H, dl);
  return out;
}
