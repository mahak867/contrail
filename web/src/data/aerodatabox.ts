// Reads AeroDataBox answers into flights, the same way the app does (AeroDataBoxProvider.swift). Used both for the
// web app's own lookups and for the copies the Contrail server keeps for a phone's watched flights.
import type { Airports } from "../core/airports";
import { distanceKm, typicalBlockMinutes } from "../core/geo";
import { compactNumber, displayNumber, parseNumber } from "../core/number";
import { hasDeparted, now as nowSecs, uuid, type AirportRef, type Flight, type FlightEndpoint, type FlightPhase, type Secs } from "../core/models";

type J = Record<string, unknown>;
const obj = (v: unknown): J | undefined => (v && typeof v === "object" && !Array.isArray(v) ? (v as J) : undefined);
const str = (v: unknown): string | undefined => (typeof v === "string" && v.trim() ? v : undefined);
const num = (v: unknown): number | undefined => (typeof v === "number" && Number.isFinite(v) ? v : undefined);

/** "2026-12-24 04:30Z" or "2026-12-24 10:00+05:30". */
export function parseWhen(s?: string): Secs | undefined {
  if (!s) return undefined;
  const t = Date.parse(s.trim().replace(" ", "T"));
  return Number.isNaN(t) ? undefined : t / 1000;
}
function when(e: J, key: string): Secs | undefined {
  const d = obj(e[key]);
  if (d) return parseWhen(str(d.utc)) ?? parseWhen(str(d.local));
  return parseWhen(str(e[key + "Utc"])) ?? parseWhen(str(e[key + "Local"]));
}
const PHASE: Record<string, FlightPhase> = {
  checkin: "checkIn", boarding: "boarding", gateclosed: "gateClosed", departed: "taxiOut", enroute: "enRoute", approaching: "enRoute",
  arrived: "arrived", canceled: "cancelled", cancelled: "cancelled", canceleduncertain: "cancelled", diverted: "diverted",
};
const regionNames = typeof Intl.DisplayNames === "function" ? new Intl.DisplayNames(["en"], { type: "region" }) : null;

function airportOf(raw: J | undefined, db: Airports): AirportRef {
  const iata = str(raw?.iata), icao = str(raw?.icao);
  const known = (iata && db.get(iata)) || (icao && db.get(icao));
  if (known) return known;
  const loc = obj(raw?.location), cc = str(raw?.countryCode);
  const name = str(raw?.name);
  let country = "";
  try { country = (cc && regionNames?.of(cc.toUpperCase())) || ""; } catch { /* not a region code */ }
  return {
    iata: iata ?? "", icao: icao ?? "", name: name ?? iata ?? icao ?? "Airport", city: str(raw?.municipalityName) ?? str(raw?.shortName) ?? name ?? "", country,
    lat: num(loc?.lat) ?? 0, lon: num(loc?.lon) ?? 0, tz: str(raw?.timeZone) ?? "UTC",
  };
}
/** Leaves out undefined fields, so the synced JSON stays as the app writes it. */
const tidy = <T extends object>(o: T): T => { for (const k of Object.keys(o) as (keyof T)[]) if (o[k] === undefined) delete o[k]; return o; };

export function parseFlight(raw: unknown, db: Airports, now: Secs = nowSecs()): Flight | null {
  const j = obj(raw), d = obj(j?.departure), a = obj(j?.arrival);
  if (!j || !d || !a) return null;
  const from = airportOf(obj(d.airport), db), to = airportOf(obj(a.airport), db);
  const dep = when(d, "scheduledTime") ?? when(d, "revisedTime");
  if (dep === undefined) return null;
  const km = num(obj(j.greatCircleDistance)?.km) ?? distanceKm(from, to);
  const arr = when(a, "scheduledTime") ?? dep + typicalBlockMinutes(km) * 60;
  const phase = PHASE[(str(j.status) ?? "").toLowerCase()] ?? "scheduled";
  const end = (e: J, airport: AirportRef, scheduled: Secs, done: boolean): FlightEndpoint => {
    const revised = when(e, "revisedTime") ?? when(e, "predictedTime");
    return tidy({
      airport, scheduled, revised, actual: done && revised !== undefined && revised <= now + 120 ? revised : undefined, runway: when(e, "runwayTime"),
      terminal: str(e.terminal), gate: str(e.gate), baggageBelt: str(e.baggageBelt), checkInDesk: str(e.checkInDesk), runwayName: str(e.runway),
    });
  };
  const number = displayNumber(str(j.number) ?? "??"), airline = obj(j.airline), ac = obj(j.aircraft), img = obj(ac?.image), loc = obj(j.location);
  const f: Flight = tidy({
    id: uuid(), number, airlineName: str(airline?.name) ?? "", airlineIATA: str(airline?.iata) ?? parseNumber(number)?.airline ?? "", callsign: str(j.callSign),
    departure: end(d, from, dep, hasDeparted(phase)), arrival: end(a, to, arr, phase === "arrived"), phase, phaseIsReported: true, events: [], source: "live" as const, lastUpdated: now,
    aircraft: ac ? tidy({ registration: str(ac.reg), icao24: str(ac.modeS)?.toLowerCase(), model: str(ac.model), photoURL: str(img?.url), photoCredit: str(img?.author) }) : undefined,
  });
  const share = (str(j.codeshareStatus) ?? "").toLowerCase();
  if (share === "iscodeshared") f.isCodeshared = true;
  if (share === "isoperator") f.isCodeshared = false;
  const lat = num(loc?.lat), lon = num(loc?.lon);
  if (loc && lat !== undefined && lon !== undefined) {
    f.position = tidy({
      lat, lon, altitudeFt: num(obj(loc.altitude)?.feet), groundSpeedKt: num(obj(loc.groundSpeed)?.kt), trackDeg: num(obj(loc.trueTrack)?.deg),
      onGround: false, reportedAt: parseWhen(str(loc.reportedAtUtc)) ?? now, source: "AeroDataBox",
    });
  }
  stamp(f, "AeroDataBox", now);
  return f;
}

/** Marks every value the answer carries with where it came from and when. */
export function stamp(f: Flight, source: string, at: Secs): void {
  const s = { source, observedAt: at, changedAt: at };
  const has: Record<string, unknown> = {
    depTime: true, arrTime: true, status: true, depGate: f.departure.gate, arrGate: f.arrival.gate, depTerminal: f.departure.terminal,
    arrTerminal: f.arrival.terminal, belt: f.arrival.baggageBelt, position: f.position, aircraft: f.aircraft,
  };
  f.stamps = Object.fromEntries(Object.entries(has).filter(([, v]) => v !== undefined).map(([k]) => [k, { ...s }]));
}

/** Every leg in an answer, earliest first; a codeshare listing gives way to the operating one. */
export function parseLegs(raw: unknown, db: Airports, now?: Secs): Flight[] {
  const items = Array.isArray(raw) ? raw : raw ? [raw] : [];
  const legs: Flight[] = [];
  for (const f of items.map((x) => parseFlight(x, db, now)).filter((x): x is Flight => x !== null).sort((a, b) => a.departure.scheduled - b.departure.scheduled)) {
    const i = legs.findIndex((l) => l.departure.airport.iata === f.departure.airport.iata && l.arrival.airport.iata === f.arrival.airport.iata && Math.abs(l.departure.scheduled - f.departure.scheduled) < 3600);
    if (i < 0) legs.push(f);
    else if (legs[i]!.isCodeshared && !f.isCodeshared) legs[i] = f;
  }
  return legs;
}

/** The leg that is this flight: same origin first, then destination, then the closest departure. */
export function pickLeg(legs: Flight[], f: Flight): Flight | undefined {
  const score = (x: Flight) =>
    Math.abs(x.departure.scheduled - f.departure.scheduled) + (x.departure.airport.iata !== f.departure.airport.iata ? 1e8 : 0) +
    (x.arrival.airport.iata !== f.arrival.airport.iata && x.arrival.airport.iata !== f.divertedTo?.iata ? 1e6 : 0);
  const top = [...legs].sort((a, b) => score(a) - score(b))[0];
  return top && score(top) < 1e6 + 36 * 3600 ? top : undefined;
}

/** "UA841|2026-12-24": how the server files a watched flight (BackendClient.watchKey). */
export const watchKey = (f: Flight, localDay: (s: Secs, tz?: string) => string): string =>
  `${compactNumber(f.operatingNumber ?? f.number)}|${localDay(f.departure.scheduled, f.departure.airport.tz)}`;
