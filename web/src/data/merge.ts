// Applies a fresh answer to a saved flight: personal details, notes and the alert history stay, changes are logged.
import * as fmt from "../core/format";
import { best, delayMinutes, uuid, type EventKind, type Flight, type Secs } from "../core/models";

const normGate = (g?: string) => (g ?? "").toUpperCase().replace(/^(GATE|TERMINAL)\s*/, "").replace(/\s|-/g, "").replace(/^0+(?=\d)/, "");
/** "A36" and "36" are the same gate. */
export function sameGate(a?: string, b?: string): boolean {
  const x = normGate(a), y = normGate(b);
  return x === y || (Boolean(x && y) && x.replace(/^\D+/, "") === y.replace(/^\D+/, "") && (/^\d/.test(x) || /^\d/.test(y)));
}

export function applyFresh(old: Flight, fresh: Flight, at: Secs): Flight {
  // An answer that lands before it leaves, or jumps to another day, is a mistake at the source: keep what we have.
  if (best(fresh.arrival) <= best(fresh.departure) || Math.abs(fresh.departure.scheduled - old.departure.scheduled) > 36 * 3600) return old;
  const f: Flight = {
    ...old, callsign: fresh.callsign ?? old.callsign,
    departure: { ...old.departure, ...fresh.departure }, arrival: { ...old.arrival, ...fresh.arrival },
    phase: fresh.phase, phaseIsReported: fresh.phaseIsReported, lastUpdated: at, events: [...old.events],
    stamps: { ...old.stamps, ...Object.fromEntries(Object.entries(fresh.stamps ?? {}).map(([k, v]) => [k, { ...v, changedAt: old.stamps?.[k]?.changedAt ?? v.changedAt }])) },
  };
  if (fresh.aircraft) f.aircraft = { ...old.aircraft, ...fresh.aircraft };
  if (fresh.position && fresh.position.reportedAt >= (old.position?.reportedAt ?? 0)) f.position = fresh.position;
  const log = (kind: EventKind, message: string, field?: string) => {
    f.events.push({ id: uuid(), date: at, kind, message });
    if (field && f.stamps?.[field]) f.stamps[field] = { ...f.stamps[field], changedAt: at };
  };
  if (fresh.phase === "cancelled" && old.phase !== "cancelled") log("cancelled", "Flight cancelled by the airline", "status");
  if (fresh.phase === "diverted" && old.phase !== "diverted") log("diverted", "Flight diverted", "status");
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
