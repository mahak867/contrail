import * as fmt from "../src/core/format";
import { describe, expect, it } from "vitest";
import { best, type Flight } from "../src/core/models";
import { parseLegs, pickLeg } from "../src/data/aerodatabox";
import { applyFresh, sameGate } from "../src/data/merge";
import { sampleFlights } from "../src/data/sample";
import { byHand } from "../src/flights/AddFlight";
import { connectionAfter, group, lead, matches, shareText, steps, toRoute } from "../src/flights/logic";
import { effective, type Plan } from "../src/premium/plan";
import { price, safeCheckout } from "../src/premium/PremiumPage";
import { browserName, tidyCode } from "../src/settings/links";
import { dueEvery, sameTrip } from "../src/store/flights";
import { airport, DB, flight, T } from "./helpers";

const H = 3600, fmtDay = (day: string, time: string) => fmt.instant(day, time, airport("DEL").tz);
describe("the list", () => {
  it("groups by what matters now", () => {
    const air = flight({ dep: T - H }), soon = flight({ dep: T + 5 * H }), later = flight({ dep: T + 50 * H }), old = flight({ dep: T - 50 * H }), off: Flight = { ...flight({ dep: T + 3 * H }), phase: "cancelled" }, just = flight({ dep: T - 8 * H });
    const g = group([later, old, soon, air, off, just], T);
    expect(g.now).toEqual([just, air, off, soon]); expect(g.ahead).toEqual([later]); expect(g.past).toEqual([old]);
  });
  it("finds by number, city and airline", () => {
    const f = flight({ dep: T, from: "DEL", to: "BOM", number: "AI 302" });
    for (const q of ["ai302", "mumbai", "vela delhi", "", "bom"]) expect(matches(f, q)).toBe(true);
    expect(matches(f, "london")).toBe(false);
  });
  it("rates connections by the airport's own minimum", () => {
    const a = flight({ dep: T, from: "BOM", to: "LHR" }), next = (min: number) => flight({ dep: best(a.arrival) + min * 60, from: "LHR", to: "JFK", number: "VL 7" });
    expect([60, 100, 120, 200].map((m) => connectionAfter(a, [a, next(m)])!.rating)).toEqual(["risky", "tight", "normal", "relaxed"]);
    expect(connectionAfter(a, [a, { ...next(100), phase: "cancelled" }])).toBeNull(); expect(connectionAfter(a, [a, next(25 * 60)])).toBeNull();
  });
  it("leads a row with the time left, but not for a finished flight", () => {
    expect(lead(flight({ dep: T + 50 * H }), T)).toEqual({ big: "2", small: "days" }); expect(lead(flight({ dep: T + 65 * 60 }), T)).toEqual({ big: "1h 05", small: "to go" }); expect(lead(flight({ dep: T - 20 * H }), T)).toBeNull();
  });
  it("lists the steps with one current, none when cancelled, and draws the route", () => {
    const f = flight({ dep: T - 2 * H }), s = steps(f, T);
    expect(s.map((x) => x.done)).toEqual([true, true, true, true, true, false, false, false]); expect(steps({ ...f, phase: "cancelled" }, T)).toEqual([]);
    const r = toRoute(f, T); expect(r.style).toBe("active"); expect(r.plane?.live).toBe(false); expect(r.progress).toBeGreaterThan(0.1); expect(r.progress).toBeLessThan(0.5);
  });
  it("never puts a seat or booking code in shared text", () => { const s = shareText({ ...flight({ dep: T }), seat: "31K", bookingCode: "QX7PLM" }, String, String); expect(s).toContain("LHR → JFK"); expect(s).not.toMatch(/31K|QX7PLM/); });
});
describe("adding by hand", () => {
  const v = { number: "ai302", from: airport("DEL"), to: airport("BOM"), day: "2026-12-30", leaves: "22:30", arrives: "00:45" };
  it("lands the next day when the clock says so, and across the date line", () => {
    const f = byHand(v); expect(f.number).toBe("AI 302"); expect(f.arrival.scheduled - f.departure.scheduled).toBe(2.25 * H);
    const back = byHand({ ...v, from: airport("HND"), to: airport("HNL"), leaves: "22:00", arrives: "10:00" }); expect(back.arrival.scheduled - back.departure.scheduled).toBe(7 * H);
    const guess = byHand({ ...v, arrives: "" }); expect(guess.arrival.scheduled).toBeGreaterThan(guess.departure.scheduled + H);
  });
  it("writes every field the phone app needs to read it", () => {
    const f = JSON.parse(JSON.stringify(byHand(v))) as Record<string, unknown>;
    for (const k of ["id", "number", "airlineName", "airlineIATA", "departure", "arrival", "phase", "phaseIsReported", "events", "source"]) expect(f).toHaveProperty(k);
    expect(f.id).toMatch(/^[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}$/); expect(Object.keys((f.departure as { airport: object }).airport).sort()).toEqual(["city", "country", "iata", "icao", "lat", "lon", "name", "tz"]);
  });
});
describe("live answers", () => {
  const raw = (over: object = {}) => ({
    number: "AI 302", status: "Expected", codeshareStatus: "IsOperator", airline: { name: "Air India", iata: "AI" }, aircraft: { reg: "VT-ABC", modeS: "80078C", model: "Airbus A320" },
    departure: { airport: { iata: "DEL" }, scheduledTime: { utc: "2026-12-24 09:00Z", local: "2026-12-24 14:30+05:30" }, revisedTime: { utc: "2026-12-24 09:25Z" }, terminal: "3", gate: "42" },
    arrival: { airport: { iata: "BOM" }, scheduledTime: { utc: "2026-12-24 11:15Z" }, baggageBelt: "5" }, ...over,
  });
  it("reads a flight, and prefers the operating listing over a codeshare", () => {
    const legs = parseLegs([raw({ number: "LH 9001", codeshareStatus: "IsCodeshared" }), raw(), { junk: true }, null], DB, T);
    expect(legs).toHaveLength(1);
    expect(legs[0]).toMatchObject({ number: "AI 302", source: "live", phase: "scheduled", departure: { gate: "42", scheduled: Date.UTC(2026, 11, 24, 9) / 1000 }, aircraft: { icao24: "80078c" } });
    expect("actual" in legs[0]!.departure).toBe(false);
  });
  it("picks the right leg and turns down a different day", () => { const [f] = parseLegs(raw(), DB, T); expect(pickLeg([f!], f!)).toBe(f); expect(pickLeg([{ ...f!, departure: { ...f!.departure, airport: airport("LHR") } }], f!)).toBeUndefined(); });
  it("logs what changed, keeps personal details, and refuses an impossible answer", () => {
    const old = { ...parseLegs(raw(), DB, T)[0]!, seat: "4A" }, fresh = parseLegs(raw({ departure: { ...raw().departure, gate: "44B", revisedTime: { utc: "2026-12-24 10:10Z" } } }), DB, T + 600)[0]!;
    const out = applyFresh(old, fresh, T + 600);
    expect(out.seat).toBe("4A"); expect(out.id).toBe(old.id); expect(out.events.map((e) => e.kind)).toEqual(["delay", "gateChange"]); expect(out.stamps?.depGate?.changedAt).toBe(T + 600);
    expect(applyFresh(out, fresh, T + 900).events).toHaveLength(2);
    expect(applyFresh(old, { ...fresh, arrival: { ...fresh.arrival, scheduled: T - 1e5 } }, T)).toBe(old);
  });
  it("shows a retimed flight as late, drops a delay the airline took back, and keeps where a diverted one was going", () => {
    const end = (o: object) => ({ ...raw().departure, ...o }), told = parseLegs(raw(), DB, T)[0]!, old = { ...told, departure: { ...told.departure, revised: undefined }, arrival: { ...told.arrival, revised: undefined } }, sched = old.departure.scheduled;
    const at = (s: number) => new Date(s * 1000).toISOString().replace("T", " ").slice(0, 16) + "Z";
    const moved = applyFresh(old, { ...old, departure: { ...old.departure, scheduled: sched + 3 * H }, arrival: { ...old.arrival, scheduled: old.arrival.scheduled + 3 * H } }, T);
    expect(moved.departure.scheduled).toBe(sched); expect(best(moved.departure)).toBe(sched + 3 * H); expect(moved.events.map((e) => e.kind)).toEqual(["delay"]);
    const late = parseLegs(raw({ departure: end({ revisedTime: { utc: at(sched + 2 * H) } }) }), DB, T)[0]!;
    expect(best(applyFresh(applyFresh(old, late, T), old, T + 60).departure)).toBe(sched);
    const away = applyFresh(old, { ...old, phase: "diverted", phaseIsReported: true, arrival: { ...old.arrival, airport: airport("DEL") } }, T);
    expect(away.arrival.airport.iata).toBe(old.arrival.airport.iata); expect(away.divertedTo?.iata).toBe("DEL"); expect(away.events.map((e) => e.kind)).toEqual(["diverted"]);
    expect(applyFresh(old, { ...old, phase: "cancelled", phaseIsReported: true, isCodeshared: true }, T).phase).toBe(old.phase);
  });
  it("lands at the clock time typed in when the clocks change overnight", () => {
    for (const day of ["2027-03-27", "2027-10-30", "2027-06-01"]) expect(new Date(byHand({ number: "VL 1", from: airport("JFK"), to: airport("LHR"), day, leaves: "21:00", arrives: "09:00" }).arrival.scheduled * 1000).toLocaleTimeString("en-GB", { timeZone: "Europe/London", hour: "2-digit", minute: "2-digit" })).toBe("09:00");
  });
  it("keeps two days of one number apart, and friends apart from each other", () => {
    const a = flight({ dep: fmtDay("2027-03-01", "22:30") }), b = flight({ dep: fmtDay("2027-03-02", "09:00") });
    expect(sameTrip(a, { ...b, number: a.number })).toBe(false); expect(sameTrip(a, { ...a, number: "XX 9", marketingNumbers: [a.number] })).toBe(true);
    const x = flight({ dep: T, from: "BOM", to: "LHR" }), y = flight({ dep: best(x.arrival) + 2 * H, from: "LHR", to: "JFK" });
    expect(connectionAfter({ ...x, friendName: "Priya" }, [{ ...y, friendName: "Rahul" }])).toBeNull(); expect(connectionAfter({ ...x, friendName: "Priya" }, [{ ...y, friendName: "Priya" }])).not.toBeNull();
  });
  it("knows two ways of writing one gate", () => { expect(sameGate("A36", "36")).toBe(true); expect(sameGate("Gate 4", "04")).toBe(true); expect(sameGate("A36", "B36")).toBe(false); });
  it("checks often near the flight and rarely far ahead", () => { expect(dueEvery(flight({ dep: T - H }), T)).toBe(2); expect(dueEvery(flight({ dep: T + 10 * H }), T)).toBe(20); expect(dueEvery(flight({ dep: T + 100 * H }), T)).toBe(Infinity); expect(dueEvery(flight({ dep: T - 100 * H }), T)).toBe(Infinity); });
});
describe("samples", () => { it("are all marked, and keep their ids between visits", () => { const a = sampleFlights(DB, T), b = sampleFlights(DB, T + 3000); expect(a.length).toBeGreaterThan(1); expect(a.every((f) => f.source === "demo")).toBe(true); expect(new Set(a.map((f) => f.id)).size).toBe(a.length); expect(b.map((f) => f.id)).toEqual(a.map((f) => f.id)); }); });
describe("the plan", () => {
  const p = { enabled: true, plan: "premium", features: ["detailed_stats"], state: "active", offlineUntil: 1000, badge: true } as Plan;
  it("trusts a saved Premium only until the server's date", () => { expect(effective(p, 999).plan).toBe("premium"); expect(effective(p, 1001)).toMatchObject({ plan: "free", features: [], enabled: true }); });
  it("shows the provider's price and only opens a real payment page", () => {
    expect(price({ provider: "razorpay", period: "yearly", amount: 99900, currency: "INR" })).toMatch(/999/); expect(price({ provider: "stripe", period: "yearly", amount: 900, currency: "JPY" })).toMatch(/900/);
    expect(safeCheckout("https://checkout.stripe.com/c/pay/x")).toBeTruthy(); expect(safeCheckout("https://rzp.io/i/x")).toBeTruthy();
    for (const bad of ["http://checkout.stripe.com/", "https://stripe.com.evil.example/", "javascript:alert(1)", "https://user@stripe.com/", "nope"]) expect(safeCheckout(bad)).toBeNull();
  });
});
describe("linking", () => {
  it("groups the code while typing and names the browser simply", () => {
    expect(tidyCode("k7qm 3xvd9")).toBe("K7QM-3XVD"); expect(tidyCode("k7")).toBe("K7");
    expect(browserName("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15", false)).toBe("Safari on Mac");
    expect(browserName("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36 Edg/131.0", false)).toBe("Edge on Windows");
    expect(browserName("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0 Mobile/15E148 Safari/604.1", true)).toBe("Chrome on iPhone");
  });
});
