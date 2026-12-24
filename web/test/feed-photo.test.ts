import { describe, expect, it } from "vitest";
import { averageTint, encodeWithin, fitted, isHeic, middleSquare, PHOTO, shapeProblem, THUMB } from "../src/feed/photo";

const bytes = (s: string) => Uint8Array.from([0, 0, 0, 24, ...[...s].map((c) => c.charCodeAt(0))]);
describe("photo sizes", () => {
  it("shrinks to the long side and never enlarges", () => {
    expect(fitted({ width: 4032, height: 3024 }, 2048)).toEqual({ width: 2048, height: 1536 });
    expect(fitted({ width: 3024, height: 4032 }, 1080)).toEqual({ width: 810, height: 1080 });
    expect(fitted({ width: 640, height: 480 }, 2048)).toEqual({ width: 640, height: 480 });
  });
  it("keeps the small copy inside the server's shape tolerance", () => {
    for (const s of [{ width: 2048, height: 1365 }, { width: 2048, height: 271 }, { width: 1537, height: 2048 }]) {
      const t = fitted(s, THUMB.side), a = t.width / t.height, b = s.width / s.height;
      expect(Math.abs(a - b) / b).toBeLessThan(0.03 + 1 / Math.min(t.width, t.height));
    }
  });
  it("refuses strips and specks", () => {
    expect(shapeProblem({ width: 9000, height: 1000 })).toBe("strip");
    expect(shapeProblem({ width: 8000, height: 1000 })).toBeNull();
    expect(shapeProblem({ width: 12, height: 12 })).toBe("small");
  });
  it("cuts a profile photo from the middle", () => expect(middleSquare({ width: 300, height: 100 })).toEqual({ x: 100, y: 0, side: 100 }));
});
describe("encoding", () => {
  /** A pretend encoder: bytes grow with pixels and quality. */
  const at = (perPixel: number, tries: [number, number][] = []) => async (s: { width: number; height: number }, q: number) => { tries.push([Math.max(s.width, s.height), q]); return { size: Math.round(s.width * s.height * q * perPixel) }; };
  const photo = { width: 4000, height: 3000 };
  it("takes the first quality that fits", async () => {
    const r = await encodeWithin(photo, PHOTO, at(0.38));
    expect(r).toMatchObject({ width: 2048, height: 1536 });
    expect(r!.blob.size).toBeLessThanOrEqual(PHOTO.target);
  });
  it("shrinks a very detailed photo until it fits", async () => {
    const tries: [number, number][] = [], r = await encodeWithin(photo, PHOTO, at(1.4, tries));
    expect(r!.width).toBeLessThan(2048);
    expect(r!.blob.size).toBeLessThanOrEqual(PHOTO.target);
    expect(tries.slice(0, 6).map((t) => t[1])).toEqual(PHOTO.qualities);
  });
  it("falls back to the smallest under the hard cap, and gives up past it", async () => {
    const fixed = (size: number) => async () => ({ size });
    expect((await encodeWithin(photo, PHOTO, fixed(1_400_000)))?.blob.size).toBe(1_400_000);
    expect(await encodeWithin(photo, PHOTO, fixed(1_600_000))).toBeNull();
    expect(await encodeWithin(photo, PHOTO, async () => null)).toBeNull();
  });
  it("stays inside the server's limits", () => { expect(PHOTO.cap).toBeLessThanOrEqual(1_500_000); expect(THUMB.cap).toBeLessThanOrEqual(250_000); expect(THUMB.side).toBeLessThanOrEqual(1080); });
});
describe("reading photos", () => {
  it("averages the colour", () => { expect(averageTint([255, 0, 0, 255, 0, 0, 255, 255])).toBe("#800080"); expect(averageTint([])).toBe("#000000"); });
  it("knows a HEIC photo by its bytes, name or type", () => {
    expect([isHeic("", "", bytes("ftypheic")), isHeic("IMG_1.HEIC", "", new Uint8Array()), isHeic("x", "image/heif", new Uint8Array()), isHeic("x.jpg", "image/jpeg", bytes("ftypavif"))]).toEqual([true, true, true, false]);
  });
});
