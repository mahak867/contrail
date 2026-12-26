// What a keepsake pass says, and how it follows the flight. Pure, tested in test/pass.test.ts. A pass is a souvenir:
// it never carries a booking code or anything a scanner could read, and says so on its face.
import { boardingStart, doorsClose, gateProgress, landing, phase, takeoff } from "../../core/clock";
import * as fmt from "../../core/format";
import { best, code, delayMinutes, hasDeparted, type Flight, type FlightEndpoint, type Secs } from "../../core/models";
import { isSample } from "../../store/flights";
import { outside, type Sky } from "../window/light";

export interface PassEnd { code: string; city: string; time: string; /** The first time, when it moved. */ was?: string }
export interface PassFacts {
  number: string; airline: string; sample: boolean;
  from: PassEnd; to: PassEnd;
  cells: [string, string][];
  /** The stub under the perforation: the next thing to happen, or how it ended. */
  stub: { label: string; value: string; tone: "plain" | "bad" };
  /** 0 to 1 along the way, gate to gate; null when it isn't flying. */
  along: number | null;
  /** The ink stamp a finished flight gets. */
  stamp: { code: string; day: string } | null;
  sky: { under: Sky; over: Sky; mix: number };
  words: string;
}
const TO_COME = "To come";

function end(e: FlightEndpoint): PassEnd {
  const time = fmt.time(best(e), e.airport.tz), was = Math.abs(delayMinutes(e)) >= 5 ? fmt.time(e.scheduled, e.airport.tz) : undefined;
  return { code: code(e.airport), city: e.airport.city, time, ...(was && was !== time ? { was } : {}) };
}

export function passFacts(f: Flight, t: Secs): PassFacts {
  const p = phase(f, t), d = f.departure, a = f.arrival, gone = hasDeparted(p), o = outside(f, t);
  const at = (label: string, s: Secs, tz: string): PassFacts["stub"] => ({ label, value: fmt.time(s, tz), tone: "plain" });
  const stub: PassFacts["stub"] =
    p === "cancelled" ? { label: "This flight", value: "Cancelled", tone: "bad" }
    : p === "diverted" ? { label: "This flight", value: "Diverted", tone: "bad" }
    : p === "boarding" ? at("Doors close", doorsClose(f), d.airport.tz)
    : p === "gateClosed" || p === "taxiOut" ? at("Takes off", takeoff(f), d.airport.tz)
    : p === "enRoute" ? at("Lands", landing(f), a.airport.tz)
    : p === "landed" ? at("At the gate", best(a), a.airport.tz)
    : p === "arrived" ? at("Arrived", best(a), a.airport.tz)
    : at("Boards about", boardingStart(f), d.airport.tz);
  const side = gone && p !== "diverted" ? a : d;
  // The weekday goes without saying next to the date, and there is little room.
  const date = fmt.dayYear(best(d), d.airport.tz).replace(/,?\s*\d{4}$/, "");
  const cells: [string, string][] = [["Date", date], ["Terminal", side.terminal || TO_COME], ["Gate", side.gate || TO_COME]];
  if (gone && a.baggageBelt) cells.push(["Bags on belt", a.baggageBelt]);
  const from = end(d), to = end(a), sample = isSample(f);
  return {
    number: f.number, airline: f.airlineName, sample, from, to, cells, stub,
    along: p === "cancelled" || p === "diverted" ? null : Math.round(gateProgress(f, t) * 100) / 100,
    stamp: p === "arrived" ? { code: to.code, day: fmt.dayYear(best(a), a.airport.tz) } : null,
    sky: { under: o.under, over: o.over, mix: Math.round(o.mix * 20) / 20 },
    words: `Keepsake pass for ${f.number}, ${from.city} to ${to.city}. Leaves ${from.time}, arrives ${to.time}. ${cells.map(([k, v]) => `${k}: ${v}`).join(". ")}. ${stub.label}: ${stub.value}. Not valid for travel.`,
  };
}
