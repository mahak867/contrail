// Applies a fresh answer to a saved flight: personal details, notes and the alert history stay, changes are logged.
import * as fmt from "../core/format";
import { best, code, delayMinutes, hasDeparted, uuid, type EventKind, type Flight, type FlightEndpoint, type Secs } from "../core/models";

const normGate = (g?: string) => (g ?? "").toUpperCase().replace(/^(GATE|TERMINAL)\s*/, "").replace(/\s|-/g, "").replace(/^0+(?=\d)/, "");
/** "A36" and "36" are the same gate. */
export function sameGate(a?: string, b?: string): boolean {
  const x = normGate(a), y = normGate(b);
  return x === y || (Boolean(x && y) && x.replace(/^\D+/, "") === y.replace(/^\D+/, "") && (/^\d/.test(x) || /^\d/.test(y)));
}

const word = (s?: string) => normGate(s);
/** One end of the flight, as FlightReconciler.mergeEndpoint does it in the app. */
function mergeEnd(old: FlightEndpoint, fresh: FlightEndpoint): FlightEndpoint {
  // The timetable stays as first told, so a retimed flight shows up as late or early instead of quietly moving.
  const e: FlightEndpoint = { ...old, ...fresh, airport: old.airport, scheduled: old.scheduled };
  const revised = fresh.revised ?? (Math.abs(fresh.scheduled - old.scheduled) >= 60 ? fresh.scheduled : undefined);
  // No revised time in a new answer means the airline took the delay back.
  if (revised === undefined) delete e.revised; else e.revised = revised;
  if (old.gate && sameGate(old.gate, fresh.gate)) e.gate = old.gate;
  if (old.terminal && word(old.terminal) === word(fresh.terminal)) e.terminal = old.terminal;
  return e;
}

export function applyFresh(old: Flight, fresh: Flight, at: Secs): Flight {
  // An answer that lands before it leaves, or jumps to another day, is a mistake at the source: keep what we have.
  if (best(fresh.arrival) <= best(fresh.departure) || Math.abs(fresh.departure.scheduled - old.departure.scheduled) > 36 * 3600) return old;
  const f: Flight = {
    ...old, callsign: fresh.callsign ?? old.callsign,
    departure: mergeEnd(old.departure, fresh.departure), arrival: mergeEnd(old.arrival, fresh.arrival),
    phase: fresh.phaseIsReported ? fresh.phase : old.phase, phaseIsReported: fresh.phaseIsReported || old.phaseIsReported, lastUpdated: at, events: [...old.events],
    stamps: { ...old.stamps, ...Object.fromEntries(Object.entries(fresh.stamps ?? {}).map(([k, v]) => [k, { ...v, changedAt: old.stamps?.[k]?.changedAt ?? v.changedAt }])) },
  };
  // A codeshare partner's "cancelled" waits until the airline that flies it says so.
  if (f.phase === "cancelled" && old.phase !== "cancelled" && fresh.isCodeshared && !fresh.operatingVerified) { f.phase = old.phase; f.phaseIsReported = old.phaseIsReported; }
  // Landing somewhere else: keep where it was going, and say where it went.
  if (code(fresh.arrival.airport) && code(fresh.arrival.airport) !== code(old.arrival.airport) && fresh.phaseIsReported && (fresh.phase === "diverted" || hasDeparted(fresh.phase))) f.divertedTo = fresh.divertedTo ?? fresh.arrival.airport;
  if (f.divertedTo && code(f.divertedTo) === code(f.arrival.airport)) delete f.divertedTo;
  if (fresh.aircraft) f.aircraft = { ...old.aircraft, ...fresh.aircraft };
  if (fresh.position && fresh.position.reportedAt >= (old.position?.reportedAt ?? 0)) f.position = fresh.position;
  const log = (kind: EventKind, message: string, field?: string) => {
    f.events.push({ id: uuid(), date: at, kind, message });
    if (field && f.stamps?.[field]) f.stamps[field] = { ...f.stamps[field], changedAt: at };
  };
  if (f.phase === "cancelled" && old.phase !== "cancelled") log("cancelled", "Flight cancelled by the airline", "status");
  if ((f.phase === "diverted" || f.divertedTo) && old.phase !== "diverted" && !old.divertedTo) log("diverted", f.divertedTo ? `Diverted to ${f.divertedTo.city || code(f.divertedTo)}` : "Flight diverted", "status");
  const was = delayMinutes(old.departure), is = delayMinutes(f.departure);
  if (f.departure.actual === undefined && Math.abs(is - was) >= 5) {
    log(is > was ? "delay" : "earlier", `Departure moved to ${fmt.time(best(f.departure), f.departure.airport.tz)}, ${fmt.delay(is).toLowerCase()}`, "depTime");
  }
  for (const [side, field] of [["departure", "depGate"], ["arrival", "arrGate"]] as const) {
    const a = old[side].gate, b = f[side].gate;
    if (b && !sameGate(a, b)) log("gateChange", a ? `${side === "departure" ? "Departure" : "Arrival"} gate ${a} is now ${b}` : `${side === "departure" ? "Departure" : "Arrival"} gate ${b}`, field);
  }
  if (f.arrival.baggageBelt && old.arrival.baggageBelt !== f.arrival.baggageBelt) log("baggageBelt", `Bags on belt ${f.arrival.baggageBelt}`, "belt");
  if (old.aircraft?.registration && fresh.aircraft?.registration && old.aircraft.registration !== fresh.aircraft.registration) {
    log("aircraftChange", `Aircraft changed to ${fresh.aircraft.model ?? fresh.aircraft.registration}`, "aircraft");
  }
  return f;
}
