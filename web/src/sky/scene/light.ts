// What the sky and the light look like for a height of the sun, in clear weather and in rain. No three.js here, so it can be tested.
export type RGB = [number, number, number];
export interface Light { zenith: RGB; horizon: RGB; sun: RGB; /** Strength of the direct sun. */ power: number; /** Strength of the light from the whole sky. */ fill: number; /** How much of the ground's own colour is left. */ ground: number }
const hex = (h: string): RGB => [1, 3, 5].map((i) => { const c = parseInt(h.slice(i, i + 2), 16) / 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; }) as RGB;
const at = (up: number, zenith: string, horizon: string, sun: string, power: number, fill: number, ground: number): [number, Light] => [up, { zenith: hex(zenith), horizon: hex(horizon), sun: hex(sun), power, fill, ground }];
const CLEAR: [number, Light][] = [
  at(-14, "#050912", "#0e1a2c", "#8fa8d8", 0, 0.16, 0.09), at(-5, "#101d40", "#5c4a63", "#ff9a6a", 0, 0.3, 0.2), at(0, "#2b4a80", "#e0a27c", "#ff9a5c", 0.7, 0.5, 0.42),
  at(7, "#3a6cab", "#efcba4", "#ffc48c", 2.3, 0.75, 0.75), at(20, "#2a62ab", "#c9dae6", "#ffe7c6", 3.2, 0.95, 1), at(50, "#1c55a3", "#b4d0e8", "#fff6e8", 3.7, 1.05, 1.08),
];
const mix = (a: number, b: number, t: number) => a + (b - a) * t;
const blend = (a: RGB, b: RGB, t: number): RGB => [mix(a[0], b[0], t), mix(a[1], b[1], t), mix(a[2], b[2], t)];
/** `rain` 0 to 1: how much of the clear light a rain cloud takes away. */
export function lightFor(sunUp: number, rain = 0): Light {
  let i = CLEAR.findIndex(([up]) => up >= sunUp);
  if (i < 0) i = CLEAR.length - 1;
  const [u1, b] = CLEAR[i]!, [u0, a] = CLEAR[Math.max(0, i - 1)]!, t = u1 === u0 ? 1 : Math.max(0, Math.min(1, (sunUp - u0) / (u1 - u0)));
  const c: Light = { zenith: blend(a.zenith, b.zenith, t), horizon: blend(a.horizon, b.horizon, t), sun: blend(a.sun, b.sun, t), power: mix(a.power, b.power, t), fill: mix(a.fill, b.fill, t), ground: mix(a.ground, b.ground, t) };
  if (!rain) return c;
  const grey = (x: RGB, by: number): RGB => { const l = (x[0] * 0.3 + x[1] * 0.55 + x[2] * 0.15) * by; return [l * 0.9, l, l * 1.1]; };
  return { zenith: blend(c.zenith, grey(c.zenith, 2.4), rain * 0.9), horizon: blend(c.horizon, grey(c.horizon, 0.8), rain * 0.92), sun: c.sun, power: c.power * (1 - 0.86 * rain), fill: c.fill * (1 + 1.3 * rain), ground: c.ground * (1 - 0.1 * rain) };
}
