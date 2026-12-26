// A person's own past trips, saved as the app saves them: made up, on a made-up airline.
import { readFileSync } from "node:fs";
import type { Page } from "@playwright/test";
import { Airports } from "../../src/core/airports";
import type { Flight } from "../../src/core/models";
import { makeFlight } from "../../src/data/sample";

const TRIPS: [from: string, to: string, day: string, late: number, seat?: string][] = [
  ["MAA", "DEL", "2025-11-02T04:00", 0], ["DEL", "MAA", "2025-11-06T12:00", 10],
  ["MAA", "SIN", "2026-01-17T18:00", 5], ["SIN", "MAA", "2026-01-24T05:00", 0], ["MAA", "BOM", "2026-03-05T03:30", 47], ["BOM", "DXB", "2026-03-09T09:00", 0], ["DXB", "LHR", "2026-03-10T04:00", 12],
  ["LHR", "MAA", "2026-03-22T13:00", 0], ["MAA", "DEL", "2026-06-11T02:00", 95], ["DEL", "MAA", "2026-06-15T14:00", 0], ["MAA", "CMB", "2026-08-20T06:00", 0], ["CMB", "MAA", "2026-08-25T10:00", 8], ["MAA", "HND", "2026-10-03T19:00", 0], ["HND", "MAA", "2026-10-14T03:00", 20],
];
export function ownTrips(now = Date.UTC(2026, 11, 26, 5) / 1000): Flight[] {
  const db = new Airports(JSON.parse(readFileSync(new URL("../../public/data/airports.json", import.meta.url), "utf8")));
  const past = TRIPS.map(([a, b, day, late], i): Flight => ({ ...makeFlight(`VL ${201 + i}`, "Vela Airlines", db.get(a)!, db.get(b)!, Date.parse(day + ":00Z") / 1000, late, now), source: "live" }));
  // One still to come, by day and with a window seat, for the sunny side.
  return [...past, { ...makeFlight("VL 330", "Vela Airlines", db.get("BLR")!, db.get("DEL")!, Date.UTC(2026, 11, 28, 2) / 1000, 0, now), source: "manual", seat: "14A" }];
}
export const saveTrips = (page: Page, list = ownTrips()): Promise<unknown> => page.addInitScript((text) => { if (!localStorage.getItem("contrail.flights")) localStorage.setItem("contrail.flights", text); }, JSON.stringify(list));
