import { expect, test } from "vitest";
import { skyFor } from "../src/flights/window/light";

test("the window's sky follows the sun without a jump", () => {
  expect(skyFor(-40)).toMatchObject({ under: "night", over: "night", mix: 0 });
  expect(skyFor(-5)).toMatchObject({ under: "dusk", mix: 0 });
  expect(skyFor(2)).toMatchObject({ under: "sun", mix: 0 });
  expect(skyFor(60)).toMatchObject({ under: "day", over: "day", mix: 0, glow: 0 });
  // Between two pictures the next one fades in steadily, and a stop is the same from either side.
  for (const at of [-14, -5, 2, 16]) {
    const a = skyFor(at - 0.01), b = skyFor(at + 0.01);
    const shown = (s: typeof a) => (s.mix > 0.5 ? s.over : s.under);
    expect(shown(a)).toBe(shown(b));
  }
  for (let sun = -30; sun < 60; sun += 0.5) { const s = skyFor(sun); expect(s.mix).toBeGreaterThanOrEqual(0); expect(s.mix).toBeLessThanOrEqual(1); expect(s.glow).toBeLessThanOrEqual(1); }
});
