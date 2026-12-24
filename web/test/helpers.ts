import { useAirportRows } from "../src/core/airports";
import type { AirportRef, Flight, Secs } from "../src/core/models";
import { distanceKm, typicalBlockMinutes } from "../src/core/geo";

/** 24 December 2026, 06:00 UTC. */
export const T: Secs = Date.UTC(2026, 11, 24, 6) / 1000;
const ROWS = [
  ["LHR", "EGLL", "London Heathrow Airport", "London", "United Kingdom", 51.4706, -0.4619, "Europe/London"], ["JFK", "KJFK", "John F Kennedy International Airport", "New York", "United States", 40.6398, -73.7789, "America/New_York"],
  ["DEL", "VIDP", "Indira Gandhi International Airport", "Delhi", "India", 28.5665, 77.1031, "Asia/Kolkata"], ["BOM", "VABB", "Chhatrapati Shivaji Maharaj International Airport", "Mumbai", "India", 19.0887, 72.8679, "Asia/Kolkata"],
  ["HND", "RJTT", "Tokyo Haneda International Airport", "Tokyo", "Japan", 35.5523, 139.78, "Asia/Tokyo"], ["HNL", "PHNL", "Honolulu International Airport", "Honolulu", "United States", 21.3187, -157.922, "Pacific/Honolulu"],
] as const;
export const DB = useAirportRows(ROWS.map(([i, c, n, t, k, la, lo, z]) => ({ i, c, n, t, k, la, lo, z })));
export const airport = (c: string): AirportRef => DB.get(c)!;
let n = 0;
export function flight(o: { dep: Secs; number?: string; from?: string; to?: string; id?: string; source?: Flight["source"] }): Flight {
  const a = airport(o.from ?? "LHR"), b = airport(o.to ?? "JFK"), num = o.number ?? "VL 12";
  return {
    id: o.id ?? `00000000-0000-4000-A000-${String(++n).padStart(12, "0")}`, number: num, airlineIATA: num.split(" ")[0]!, airlineName: "Vela", departure: { airport: a, scheduled: o.dep },
    arrival: { airport: b, scheduled: o.dep + (o.from || o.to ? typicalBlockMinutes(distanceKm(a, b)) : 420) * 60 }, phase: "scheduled", phaseIsReported: false, events: [], source: o.source ?? "manual",
  };
}
