import { describe, expect, it } from "vitest";
import { lookupPath, nextPoll, normaliseKey, statusSignature, utcDay, validateWatches } from "../src/schedule";

const H = 3600;

describe("watch keys", () => {
  it("normalises the flight number and checks the day", () => {
    expect(normaliseKey("ua0841|2025-01-15")).toBe("UA841|2025-01-15");
    expect(normaliseKey("UA 841|2025-01-15")).toBe("UA841|2025-01-15");
    expect(normaliseKey("UA841|15-01-2025")).toBeNull();
    expect(normaliseKey("hello|2025-01-15")).toBeNull();
    expect(normaliseKey(42)).toBeNull();
  });

  it("validates a device's list", () => {
    const now = 1_750_000_000;
    const ok = validateWatches(
      [
        { key: "UA841|2025-06-15", dep: now + 3 * H, arr: now + 14 * H },
        { key: "ua 841|2025-06-15", dep: now + 3 * H, arr: now + 14 * H },
        { key: "BA117|2025-06-10", dep: now - 20 * H, arr: now - 12 * H },
      ],
      now,
    );
    // Duplicate merged, finished flight dropped.
    expect(ok).toEqual([{ key: "UA841|2025-06-15", dep: now + 3 * H, arr: now + 14 * H }]);
    expect(validateWatches([{ key: "UA841|2025-06-15", dep: now, arr: now - 1 }], now)).toBeNull();
    expect(validateWatches("nope", now)).toBeNull();
    expect(validateWatches(Array.from({ length: 31 }, () => ({ key: "UA841|2025-06-15", dep: now, arr: now + H })), now)).toBeNull();
  });
});

describe("nextPoll", () => {
  const cfg = { nearMinutes: 15 };
  const dep = 1_000_000, arr = dep + 5 * H;
  it("checks rarely far out and often near the flight", () => {
    expect(nextPoll(dep, arr, dep - 3 * 86400, cfg)).toBe(dep - 3 * 86400 + 12 * H);
    expect(nextPoll(dep, arr, dep - 10 * H, cfg)).toBe(dep - 9 * H);
    expect(nextPoll(dep, arr, dep - 4 * H, cfg)).toBe(dep - 4 * H + 30 * 60);
    expect(nextPoll(dep, arr, dep - 30 * 60, cfg)).toBe(dep - 15 * 60);
    expect(nextPoll(dep, arr, dep + H, cfg)).toBe(dep + H + 15 * 60);
  });
  it("never sleeps into a faster band", () => {
    // 25 h out: 12 h gap would skip the hourly band, so wake at 24 h.
    expect(nextPoll(dep, arr, dep - 25 * H, cfg)).toBe(dep - 24 * H);
    expect(nextPoll(dep, arr, dep - 6.5 * H, cfg)).toBe(dep - 6 * H);
  });
  it("stops after arrival", () => {
    expect(nextPoll(dep, arr, arr + 3 * H, cfg)).toBeNull();
    expect(nextPoll(dep, arr, arr + H + 50 * 60, cfg)).toBe(arr + 2 * H);
  });
  it("has a 5-minute floor", () => {
    expect(nextPoll(dep, arr, dep, { nearMinutes: 1 })).toBe(dep + 5 * 60);
  });
});

describe("statusSignature", () => {
  const base = [
    {
      number: "UA 841",
      status: "Expected",
      departure: { airport: { iata: "SFO" }, revisedTime: { utc: "2025-01-15 19:10Z" }, gate: "G1", terminal: "I" },
      arrival: { airport: { iata: "NRT" } },
      aircraft: { reg: "N2645U" },
      location: { lat: 1, lon: 2 },
    },
  ];
  it("ignores position noise but sees a gate change", () => {
    const moved = structuredClone(base);
    moved[0].location = { lat: 5, lon: 6 };
    expect(statusSignature(moved)).toBe(statusSignature(base));
    const gate = structuredClone(base);
    gate[0].departure.gate = "G9";
    expect(statusSignature(gate)).not.toBe(statusSignature(base));
  });
});

describe("helpers", () => {
  it("formats days and paths", () => {
    expect(utcDay(0)).toBe("1970-01-01");
    expect(lookupPath("UA841|2025-01-15")).toBe("/flights/number/UA841/2025-01-15");
  });
});
