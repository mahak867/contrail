import { describe, expect, it } from "vitest";
import { checkText, cleanText, fold, reportThreshold, squeeze } from "../src/moderation";
import { looksLike, newId, sameHex } from "../src/photos";
import { parseCursor, parseFlight } from "../src/social";

describe("text checks", () => {
  it("folds case, accents and look-alike characters", () => {
    expect(fold("Sh1T")).toBe("shit");
    expect(fold("Fück")).toBe("fuck");
    expect(fold("@$$")).toBe("ass");
    expect(squeeze("fuuuuck")).toBe("fuck");
  });

  it("masks swear words in place and leaves other words alone", async () => {
    expect((await checkText("What the FUCK, that landing")).text).toBe("What the F***, that landing");
    expect((await checkText("sh1t happens")).text).toBe("s*** happens");
    // Whole words only: Scunthorpe, class and assessment are fine.
    const fine = await checkText("Scunthorpe class assessment Dickens");
    expect(fine).toEqual({ text: "Scunthorpe class assessment Dickens", blocked: false, masked: 0, hasLink: false });
  });

  it("finds slurs and links", async () => {
    expect((await checkText("ugh f4ggot")).blocked).toBe(true);
    expect((await checkText("faaaggot")).blocked).toBe(true);
    expect((await checkText("Niger and Nigeria")).blocked).toBe(false);
    expect((await checkText("a raccoon on the apron")).blocked).toBe(false);
    expect((await checkText("see www.example.com")).hasLink).toBe(true);
    expect((await checkText("deals on cheapflights.xyz")).hasLink).toBe(true);
    expect((await checkText("Flight 12. Gate 4")).hasLink).toBe(false);
  });

  it("tidies text", () => {
    expect(cleanText("  hello\u202E  world \r\n\n\n\nbye ", 50)).toBe("hello world\n\nbye");
    expect(cleanText("   ", 50)).toBeNull();
    expect(cleanText("", 50, true)).toBe("");
    expect(cleanText(undefined, 50, true)).toBe("");
    expect(cleanText("abc", 2)).toBeNull();
    expect(cleanText(42, 50)).toBeNull();
  });

  it("reads the report threshold", () => {
    expect(reportThreshold(undefined)).toBe(3);
    expect(reportThreshold("5")).toBe(5);
    expect(reportThreshold("0")).toBe(3);
    expect(reportThreshold("abc")).toBe(3);
  });
});

describe("feed helpers", () => {
  it("makes 22-character ids", () => {
    const ids = new Set(Array.from({ length: 50 }, newId));
    expect(ids.size).toBe(50);
    for (const id of ids) expect(id).toMatch(/^[A-Za-z0-9_-]{22}$/);
  });

  it("compares hex without shortcuts", () => {
    expect(sameHex("ab12", "ab12")).toBe(true);
    expect(sameHex("ab12", "ab13")).toBe(false);
    expect(sameHex("ab", "ab12")).toBe(false);
  });

  it("checks image magic bytes", () => {
    expect(looksLike("image/jpeg", new Uint8Array([0xff, 0xd8, 0xff, 0xe1, 0]))).toBe(true);
    expect(looksLike("image/png", new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0]))).toBe(true);
    expect(looksLike("image/jpeg", new Uint8Array([0x89, 0x50, 0x4e, 0x47]))).toBe(false);
  });

  it("parses cursors and flights", () => {
    expect(parseCursor("1700000000000_" + "a".repeat(22))).toEqual({ t: 1700000000000, id: "a".repeat(22) });
    expect(parseCursor("x")).toBeNull();
    expect(parseFlight(null)).toBeNull();
    expect(parseFlight({ number: "ua841", from: "sfo", to: "nrt", date: "2027-01-02" })).toEqual({
      number: "UA841", airline: null, from: "SFO", to: "NRT", date: "2027-01-02", aircraft: null, registration: null,
    });
    expect(() => parseFlight({ number: "UA841", from: "SFO", to: "NRT", date: "2027-13-45" })).toThrow();
    expect(() => parseFlight({ number: "UA841", from: "SFO", to: "NRT", date: "2027-01-02", registration: "N 1" })).toThrow();
    expect(() => parseFlight("UA841")).toThrow();
  });
});
