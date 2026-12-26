// What the window shows: the sky at the plane's own place and time. Pure, tested in test/window.test.ts.
import { landing, phase, positionEstimate, takeoff } from "../../core/clock";
import { sunAltitude } from "../../core/geo";
import { hasDeparted, isFinished, type Flight, type Secs } from "../../core/models";

export type Sky = "night" | "dusk" | "sun" | "day";
export interface Outside {
  /** The sky underneath, the one fading in over it, and how far that has come (0 to 1). */
  under: Sky; over: Sky; mix: number;
  /** How much low sun falls on the window's surround, 0 to 1. */
  glow: number;
  words: string; when: string;
}
/** Sun heights, in degrees, at which each picture is the whole view. */
const STOPS: [number, Sky][] = [[-14, "night"], [-5, "dusk"], [2, "sun"], [16, "day"]];

export function skyFor(sun: number): Pick<Outside, "under" | "over" | "mix" | "glow"> {
  const glow = Math.max(0, 1 - Math.abs(sun - 3) / 9);
  if (sun <= STOPS[0]![0]) return { under: "night", over: "night", mix: 0, glow };
  for (let i = 1; i < STOPS.length; i++) {
    const [low, under] = STOPS[i - 1]!, [high, over] = STOPS[i]!;
    if (sun < high) return { under, over, mix: (sun - low) / (high - low), glow };
  }
  return { under: "day", over: "day", mix: 0, glow };
}

/** Now for a flight in the air, otherwise just after takeoff or at landing. */
export function outside(f: Flight, t: Secs): Outside {
  const p = phase(f, t), up = p === "enRoute", done = isFinished(p) || p === "landed";
  const at = up ? t : done ? landing(f) : takeoff(f), place = up ? positionEstimate(f, t).coord : done ? f.arrival.airport : f.departure.airport;
  const sun = sunAltitude(place, at), rising = sunAltitude(place, at + 600) > sun;
  const words = sun > 6 ? "Daylight" : sun > -1 ? (rising ? "Sunrise" : "Sunset") : sun > -8 ? (rising ? "First light" : "Twilight") : "Night";
  return { ...skyFor(sun), words, when: up ? "now" : done ? "at landing" : hasDeparted(p) ? "after takeoff" : "at takeoff" };
}
