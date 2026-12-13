import { describe, expect, it } from "vitest";
import { findDates, findTimes, htmlToText, parseFlightNumber, parseText } from "../src/importParser";

const NOW = new Date("2025-01-02T12:00:00Z");

describe("parseFlightNumber (mirrors FlightNumber.parse)", () => {
  it("reads the usual spellings", () => {
    expect(parseFlightNumber("ua841")).toEqual({ airline: "UA", number: "841" });
    expect(parseFlightNumber("UA 0841")).toEqual({ airline: "UA", number: "841" });
    expect(parseFlightNumber("BA-117")).toEqual({ airline: "BA", number: "117" });
    expect(parseFlightNumber("6E2134")).toEqual({ airline: "6E", number: "2134" });
    expect(parseFlightNumber("AAL100")).toEqual({ airline: "AAL", number: "100" });
  });
  it("refuses non-flight strings", () => {
    expect(parseFlightNumber("12345")).toBeNull();
    expect(parseFlightNumber("HELLO")).toBeNull();
    expect(parseFlightNumber("")).toBeNull();
  });
});

describe("findDates", () => {
  const d = (s: string, order: "DMY" | "MDY" = "DMY") => findDates(s, NOW, order).map((x) => x.date);
  it("reads ISO, day-month and month-day forms", () => {
    expect(d("Departs 2025-01-15")).toEqual(["2025-01-15"]);
    expect(d("15 Jan 2025")).toEqual(["2025-01-15"]);
    expect(d("Wednesday, 15 January 2025")).toEqual(["2025-01-15"]);
    expect(d("15-Jan-25")).toEqual(["2025-01-15"]);
    expect(d("15JAN25")).toEqual(["2025-01-15"]);
    expect(d("January 15, 2025")).toEqual(["2025-01-15"]);
    expect(d("Sat, Mar 1 2025")).toEqual(["2025-03-01"]);
    expect(d("1st March")).toEqual(["2025-03-01"]);
  });
  it("uses the configured order for numeric dates, unless only one reading is valid", () => {
    expect(d("03/04/2025")).toEqual(["2025-04-03"]);
    expect(d("03/04/2025", "MDY")).toEqual(["2025-03-04"]);
    expect(d("12/25/2025")).toEqual(["2025-12-25"]);
  });
  it("fills a missing year with the nearest one that isn't long past", () => {
    expect(d("15 Jan")).toEqual(["2025-01-15"]);
    // Two months back is too old: next year.
    expect(d("1 Oct")).toEqual(["2025-10-01"]);
    expect(findDates("20 Dec", new Date("2025-01-02T00:00:00Z")).map((x) => x.date)).toEqual(["2024-12-20"]);
  });
  it("doesn't take a clock time for a year and rejects impossible days", () => {
    expect(d("15 Jan 13:30")).toEqual(["2025-01-15"]);
    expect(d("31 Feb 2025")).toEqual([]);
    expect(d("UA 841")).toEqual([]);
  });
});

describe("findTimes", () => {
  const t = (s: string) => findTimes(s).map((x) => x.time);
  it("reads 24-hour, am/pm and French forms", () => {
    expect(t("Departs 13:30 arrives 16:05")).toEqual(["13:30", "16:05"]);
    expect(t("1:30 PM")).toEqual(["13:30"]);
    expect(t("12:15am")).toEqual(["00:15"]);
    expect(t("9 a.m.")).toEqual(["09:00"]);
    expect(t("départ 07h45")).toEqual(["07:45"]);
  });
  it("ignores bare numbers and impossible times", () => {
    expect(t("Terminal 2, gate 34")).toEqual([]);
    expect(t("25:10")).toEqual([]);
  });
});

describe("htmlToText", () => {
  it("keeps the words and line structure", () => {
    const html = "<html><head><style>p{}</style></head><body><table><tr><td>UA&nbsp;841</td><td>SFO &amp; NRT</td></tr></table><p>Seat 32A</p></body></html>";
    const text = htmlToText(html);
    expect(text).toContain("UA 841");
    expect(text).toContain("SFO & NRT");
    expect(text).toContain("Seat 32A");
    expect(text).not.toContain("p{}");
  });
});

describe("parseText (port of ImportParser.parseText)", () => {
  it("finds a flight with its route, date, times, seat and booking code", () => {
    const text = [
      "Your booking confirmation: QX7Y2B",
      "Wednesday, 15 January 2025",
      "Flight UA 841  San Francisco (SFO) 11:10 → Tokyo Narita (NRT) 15:25",
      "Seat: 32A",
    ].join("\n");
    expect(parseText(text, { now: NOW })).toEqual([
      { number: "UA 841", date: "2025-01-15", time: "11:10", arrivalTime: "15:25", from: "SFO", to: "NRT", seat: "32A", bookingCode: "QX7Y2B" },
    ]);
  });

  it("needs two airports nearby or the word flight", () => {
    expect(parseText("Call us on AB 1234 for help", { now: NOW })).toEqual([]);
    expect(parseText("Flight 6E 2134 on 3 Feb 2025", { now: NOW })).toEqual([{ number: "6E 2134", date: "2025-02-03" }]);
  });

  it("reads each leg of an itinerary once", () => {
    const text = [
      "Booking reference ABC123",
      "Leg 1: BA 117 LHR to JFK 15 Mar 2025",
      "Leg 2: AA 100 JFK to LAX 15 Mar 2025",
      "Reminder: BA 117 LHR JFK 15 Mar 2025",
    ].join("\n");
    const found = parseText(text, { now: NOW });
    expect(found.map((c) => [c.number, c.from, c.to, c.date])).toEqual([
      ["BA 117", "LHR", "JFK", "2025-03-15"],
      ["AA 100", "JFK", "LAX", "2025-03-15"],
    ]);
  });

  it("ignores words that only look like codes and currencies", () => {
    const found = parseText("Total USD 450 for THE 2 flights\nFlight EK 501 BOM DXB 2025-02-10", { now: NOW });
    expect(found.map((c) => c.number)).toEqual(["EK 501"]);
    expect(found[0].from).toBe("BOM");
    expect(found[0].to).toBe("DXB");
  });

  it("does not take an ordinary word for the booking code", () => {
    const found = parseText("Confirmation number QX7Y2B\nFlight LH 400 FRA JFK 2025-02-10", { now: NOW });
    expect(found[0].bookingCode).toBe("QX7Y2B");
  });

  it("reads airports from the flight's own line first and skips words that aren't in capitals", () => {
    const text = ["Leg 1 of your trip", "Mar 3: flight LH 400 FRA to JFK, then on to BOS"].join("\n");
    const [c] = parseText(text, { now: NOW });
    expect([c.from, c.to, c.date]).toEqual(["FRA", "JFK", "2025-03-03"]);
  });

  it("stops at the limit", () => {
    const lines = Array.from({ length: 30 }, (_, i) => `Flight LH ${400 + i} FRA JFK 2025-02-10`);
    expect(parseText(lines.join("\n"), { now: NOW, limit: 5 })).toHaveLength(5);
  });
});
