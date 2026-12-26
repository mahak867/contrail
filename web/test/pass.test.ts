import { expect, test } from "vitest";
import { passFacts } from "../src/flights/pass/facts";
import { hasModel } from "../src/flights/plane/models";
import { modelFor } from "../src/sky/scene/planes";
import { flight, T } from "./helpers";

const f = { ...flight({ dep: T }), seat: "32A", bookingCode: "QX7ABC", notes: "aisle" };
f.departure = { ...f.departure, terminal: "3", gate: "C30" };
f.arrival = { ...f.arrival, terminal: "8", baggageBelt: "4" };
const H = 3600;

test("the stub says the next thing, from boarding to arrival", () => {
  const says = (at: number) => passFacts(f, T + at).stub.label;
  expect([-30 * H, -2 * H, -20 * 60, -5 * 60, 5 * 60, 3 * H, 7 * H - 120, 8 * H].map(says)).toEqual(["Boards about", "Boards about", "Doors close", "Takes off", "Takes off", "Lands", "At the gate", "Arrived"]);
});
test("terminal and gate change sides once the plane has left", () => {
  expect(passFacts(f, T - H).cells.slice(1)).toEqual([["Terminal", "3"], ["Gate", "C30"]]);
  expect(passFacts(f, T + 3 * H).cells.slice(1)).toEqual([["Terminal", "8"], ["Gate", "To come"], ["Bags on belt", "4"]]);
});
test("only a flight that arrived is stamped", () => {
  expect(passFacts(f, T + 3 * H).stamp).toBeNull();
  expect(passFacts(f, T + 9 * H).stamp).toMatchObject({ code: "JFK" });
  const off = passFacts({ ...f, phase: "cancelled" }, T + 9 * H);
  expect(off).toMatchObject({ stamp: null, along: null, stub: { value: "Cancelled", tone: "bad" } });
});
test("a pass holds nothing private: no seat, booking code or notes", () => {
  for (const at of [-30 * H, 0, 9 * H]) { const all = JSON.stringify(passFacts(f, T + at)); for (const secret of ["32A", "QX7ABC", "aisle"]) expect(all).not.toContain(secret); expect(all).toContain("Not valid for travel"); }
});
test("the aircraft card offers a 3D plane exactly for the types that have one", () => {
  for (const type of ["B789", "A21N", "A321", "B739", "A359", "B77W", "B38M", "E75L", "E75S", "A20N", "A388", "C172"]) expect(hasModel(type), type).toBe(modelFor(type) !== null);
  expect(hasModel(undefined)).toBe(false);
});
