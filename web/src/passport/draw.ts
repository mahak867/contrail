// Draws a year on one picture, 1080 by 1920 like a phone's screen: the year's own flights as trails over the Earth,
// then what they add up to. Made on the device; nothing is sent anywhere. No names, dates or booking codes go on it.
import { geoOrthographic, geoPath } from "d3-geo";
import { greatCircle } from "../core/geo";
import { plural } from "../core/format";
import { fit } from "../map/logic";
import type { Land } from "../map/paint";
import type { FlownRoute, YearRecap } from "./stats";

export const CARD = { w: 1080, h: 1920 } as const;
export type Look = "dark" | "light";
const LOOKS = {
  dark: { top: "#03060c", bottom: "#0a2f3d", sea: ["#12304f", "#071222"], land: "#2b4668", coast: "#6d93bb66", rim: "#6cbcff", ink: "#ffffff", soft: "#ffffffb8", line: "#ffffff2e", trail: "#ff4fb8", core: "#ffe3f3", dot: "#ffffff" },
  light: { top: "#dbe8f3", bottom: "#fbf6f0", sea: ["#ffffff", "#b9d3e6"], land: "#fffdf8", coast: "#7f9db866", rim: "#ffffff", ink: "#0b1220", soft: "#3f4c5e", line: "#0b122026", trail: "#c2187a", core: "#c2187a", dot: "#0b1220" },
} as const;
const ROUND = `"Nunito Variable", ui-rounded, sans-serif`, PLAIN = `"Inter Variable", system-ui, sans-serif`;
/** The card's type has to be here before it is drawn: a canvas doesn't wait for it. */
export const cardFonts = (): Promise<unknown> => Promise.all([`900 200px ${ROUND}`, `800 60px ${ROUND}`, `600 30px ${PLAIN}`].map((f) => document.fonts?.load(f, "2026 km"))).catch(() => undefined);

export function drawYear(canvas: HTMLCanvasElement, r: YearRecap, routes: FlownRoute[], o: { look: Look; scale?: number; land: Land | null; icon?: HTMLImageElement | null; sample: boolean; brand: string; site: string }): void {
  const s = o.scale ?? 1, g = canvas.getContext("2d"), c = LOOKS[o.look], { w, h } = CARD, X = 76;
  if (!g) throw new Error("canvas");
  canvas.width = w * s; canvas.height = h * s;
  g.setTransform(s, 0, 0, s, 0, 0);
  const sky = g.createLinearGradient(0, 0, 0, h); sky.addColorStop(0, c.top); sky.addColorStop(1, c.bottom);
  g.fillStyle = sky; g.fillRect(0, 0, w, h);

  // The Earth, close enough to fill the width and turned to where they flew.
  const cam = fit(routes.flatMap((x) => greatCircle(x.from, x.to, 12)), { w: 760, h: 620 }), k = Math.min(1500, Math.max(500, cam.k)), cx = w / 2, cy = 590;
  const proj = geoOrthographic().rotate([-cam.lon, -cam.lat]).scale(k).translate([cx, cy]).clipAngle(90).clipExtent([[-60, -60], [w + 60, 1300]]), path = geoPath(proj, g);
  const air = g.createRadialGradient(cx, cy, k * 0.97, cx, cy, k * 1.14); air.addColorStop(0, `${c.rim}8c`); air.addColorStop(1, `${c.rim}00`);
  g.fillStyle = air; g.beginPath(); g.arc(cx, cy, k * 1.14, 0, 7); g.fill();
  const sea = g.createRadialGradient(cx - k * 0.35, cy - k * 0.4, k * 0.05, cx, cy, k); sea.addColorStop(0, c.sea[0]); sea.addColorStop(1, c.sea[1]);
  g.fillStyle = sea; g.beginPath(); g.arc(cx, cy, k, 0, 7); g.fill();
  if (o.land) { g.beginPath(); path(o.land.land); g.fillStyle = c.land; g.fill(); g.lineWidth = 1.2; g.strokeStyle = c.coast; g.stroke(); }
  // It fades into the words below.
  const fade = g.createLinearGradient(0, 800, 0, 1130), floor = o.look === "dark" ? "#071d2a" : "#ecf0f2"; fade.addColorStop(0, `${floor}00`); fade.addColorStop(1, floor);
  g.fillStyle = fade; g.fillRect(0, 800, w, 330);
  const under = g.createLinearGradient(0, 1130, 0, h); under.addColorStop(0, floor); under.addColorStop(1, c.bottom); g.fillStyle = under; g.fillRect(0, 1130, w, h - 1130);

  // Each route once: a wide soft trail with a thin bright line in it, wider the more often it was flown.
  g.lineCap = "round"; g.lineJoin = "round";
  const lines = routes.map((x) => ({ x, line: { type: "LineString" as const, coordinates: greatCircle(x.from, x.to, 64).map((p) => [p.lon, p.lat]) } }));
  const pass = (width: (n: number) => number, colour: string, alpha: number) => { g.strokeStyle = colour; g.globalAlpha = alpha; for (const { x, line } of lines) { g.lineWidth = width(Math.min(4, x.count)); g.beginPath(); path(line); g.stroke(); } };
  pass((n) => 20 + n * 4, c.trail, 0.1); pass((n) => 9 + n * 2, c.trail, 0.28); pass((n) => 4 + n, c.trail, 1); if (o.look === "dark") pass(() => 1.8, c.core, 0.95);
  g.globalAlpha = 1; g.fillStyle = c.dot;
  const spots = new Map(routes.flatMap((x) => [x.from, x.to]).map((a) => [`${a.lat},${a.lon}`, a]));
  for (const a of spots.values()) { const at = front(cam, a) && proj([a.lon, a.lat]); if (at) { g.beginPath(); g.arc(at[0], at[1], 7, 0, 7); g.fill(); } }

  const text = (t: string, x: number, y: number, size: number, weight: number, face: string, colour: string, room = w - X - x, align: CanvasTextAlign = "left") => {
    g.textAlign = align; g.fillStyle = colour; g.font = `${weight} ${size}px ${face}`;
    // Long words in another language, or a large number, get smaller letters rather than being cut.
    const wide = g.measureText(t).width; if (wide > room) g.font = `${weight} ${Math.floor((size * room) / wide)}px ${face}`;
    g.fillText(t, x, y);
  };
  text(String(r.year), X - 8, 1118, 268, 900, ROUND, c.ink);
  text(`${plural(r.flights, "flight")}, my year in the air`, X, 1184, 44, 700, PLAIN, c.soft);
  const col = (w - X * 2) / 3;
  r.totals.forEach((x, i) => { const left = X + (i % 3) * col, y = 1316 + Math.floor(i / 3) * 134; text(x.value, left, y, 60, 800, ROUND, c.ink, col - 46); text(x.label, left, y + 38, 28, 600, PLAIN, c.soft, col - 24); });
  const rows = [...r.records, ...(r.fresh ? [{ label: "New this year", value: r.fresh }] : [])];
  g.strokeStyle = c.line; g.lineWidth = 2;
  rows.forEach((x, i) => { const y = 1590 + i * 62; g.beginPath(); g.moveTo(X, y - 42); g.lineTo(w - X, y - 42); g.stroke(); text(x.label, X, y, 28, 600, PLAIN, c.soft, 300); text(x.value, w - X, y, 30, 700, PLAIN, c.ink, w - X * 2 - 320, "right"); });
  const foot = 1866;
  if (o.icon?.complete && o.icon.naturalWidth) { g.save(); if (g.roundRect) { g.beginPath(); g.roundRect(X, foot - 36, 48, 48, 12); g.clip(); } g.drawImage(o.icon, X, foot - 36, 48, 48); g.restore(); }
  text(o.brand, X + 64, foot, 34, 800, ROUND, c.ink, 400); text(o.site, w - X, foot, 28, 600, PLAIN, c.soft, 500, "right");
  if (o.sample) {
    g.font = `800 34px ${PLAIN}`; const t = "SAMPLE TRIPS", box = g.measureText(t).width + 48;
    g.fillStyle = "#ffb547"; g.beginPath(); if (g.roundRect) g.roundRect(X, 72, box, 64, 32); else g.rect(X, 72, box, 64); g.fill(); text(t, X + 24, 116, 34, 800, PLAIN, "#241400", 900);
  }
}
/** On the side of the Earth that shows. */
function front(c: { lat: number; lon: number }, p: { lat: number; lon: number }): boolean {
  const r = Math.PI / 180;
  return Math.sin(c.lat * r) * Math.sin(p.lat * r) + Math.cos(c.lat * r) * Math.cos(p.lat * r) * Math.cos((p.lon - c.lon) * r) > 0;
}
