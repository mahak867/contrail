// Prints a keepsake pass on a canvas: the same print is the one that tilts on the screen and the one that is shared.
// Everything is made on the device.
import type { Sky } from "../window/light";
import type { PassEnd, PassFacts } from "./facts";

export const PASS = { w: 1000, h: 1400, sky: 392, fold: 1034, notch: 27, round: 46 } as const;
export const SHARE = { w: 1080, h: 1350 } as const;
/** The trail of the Keepsky mark, in the pass's own units. foil.svg holds the same shape for the light that moves on it. */
export const TRAIL = "M-20 356C300 322 640 254 930 134L955 140C700 292 370 376 -20 420Z";
const PAPER = "#fbf6ec", INK = "#15171c", SOFT = "#6a6459", BLUE = "#1a4ca8", RULE = "#ddd3c2", BAD = "#b82a2a";
const FACE = `"Hanken Grotesk", system-ui, sans-serif`;
const SKIES: Record<Sky, [number, string][]> = {
  night: [[0, "#070d20"], [0.55, "#12264f"], [1, "#33548c"]],
  dusk: [[0, "#1a2a5e"], [0.45, "#5a5590"], [0.78, "#c47f74"], [1, "#f0b081"]],
  sun: [[0, "#15408f"], [0.5, "#5b92d6"], [0.76, "#bcd0e6"], [0.9, "#f6d3ad"], [1, "#f1ae7c"]],
  day: [[0, "#1a4ca8"], [0.5, "#4a86d0"], [0.82, "#9cc3ec"], [1, "#dcebf8"]],
};
/** The letters have to be here before the pass is printed: a canvas doesn't wait for them. */
export const passFonts = (): Promise<unknown> => Promise.all(["700 100px", "600 40px"].map((f) => document.fonts?.load(`${f} ${FACE}`, "LHR 3:40"))).catch(() => undefined);

type G = CanvasRenderingContext2D;
function paintSky(g: G, s: PassFacts["sky"], w: number, h: number): void {
  const one = (k: Sky, alpha: number) => { const fill = g.createLinearGradient(0, 0, 0, h); for (const [at, c] of SKIES[k]) fill.addColorStop(at, c); g.globalAlpha = alpha; g.fillStyle = fill; g.fillRect(0, 0, w, h); g.globalAlpha = 1; };
  one(s.under, 1); if (s.mix > 0) one(s.over, s.mix);
}
/** The outline: round corners, and a notch bitten out of each side at the fold. */
export function outline(g: G): void {
  const { w, h, fold, notch: n, round: r } = PASS;
  g.beginPath(); g.moveTo(r, 0); g.arcTo(w, 0, w, h, r); g.lineTo(w, fold - n); g.arc(w, fold, n, -Math.PI / 2, Math.PI / 2, true); g.arcTo(w, h, 0, h, r); g.arcTo(0, h, 0, 0, r);
  g.lineTo(0, fold + n); g.arc(0, fold, n, Math.PI / 2, -Math.PI / 2, true); g.arcTo(0, 0, w, 0, r); g.closePath();
}

/** Prints the pass. `seat` is only ever given for the owner's own screen, never for a picture that leaves it. */
export function drawPass(canvas: HTMLCanvasElement, f: PassFacts, o: { scale: number; seat?: string }): void {
  const g = canvas.getContext("2d"), { w, h, sky, fold } = PASS, X = 62;
  if (!g) throw new Error("canvas");
  canvas.width = Math.round(w * o.scale); canvas.height = Math.round(h * o.scale);
  g.setTransform(o.scale, 0, 0, o.scale, 0, 0);
  const text = (t: string, x: number, y: number, size: number, weight: 600 | 700, colour: string, room: number, align: CanvasTextAlign = "left", tight = 0) => {
    let s = size;
    const set = () => { g.font = `${weight} ${s}px ${FACE}`; if ("letterSpacing" in g) g.letterSpacing = `${tight * s}px`; };
    // A long city or airline gets smaller letters, then is shortened, rather than running into its neighbour.
    set(); const wide = g.measureText(t).width; if (wide > room) { s = Math.max(size * 0.62, (size * room) / wide); set(); }
    let said = t; while (said.length > 2 && g.measureText(said).width > room) said = `${said.replace(/…$/, "").slice(0, -1).trimEnd()}…`;
    g.textAlign = align; g.fillStyle = colour; g.fillText(said, x, y);
    return g.measureText(said).width;
  };
  g.save(); outline(g); g.clip();
  g.fillStyle = PAPER; g.fillRect(0, 0, w, h);

  // The sky outside the plane, with the mark's trail across it.
  g.save(); g.beginPath(); g.rect(0, 0, w, sky); g.clip();
  paintSky(g, f.sky, w, sky);
  const dark = (f.sky.under === "night" ? 1 - f.sky.mix : 0);
  if (dark > 0.1) { g.fillStyle = "#ffffff"; for (let i = 0; i < 46; i++) { g.globalAlpha = dark * (0.25 + ((i * 37) % 60) / 100); g.beginPath(); g.arc((i * 389) % w, (i * 211) % (sky * 0.8), 1 + (i % 3) * 0.6, 0, 7); g.fill(); } g.globalAlpha = 1; }
  const foil = g.createLinearGradient(0, 390, 940, 130);
  for (const [at, c] of [[0, "#c9a87a"], [0.22, "#fff3dc"], [0.4, "#e0c08f"], [0.58, "#fffaf0"], [0.78, "#d3b07e"], [1, "#fff6e4"]] as const) foil.addColorStop(at, c);
  g.shadowColor = "#0a1c4466"; g.shadowBlur = 16 * o.scale; g.shadowOffsetY = 7 * o.scale;
  g.fillStyle = foil; g.fill(new Path2D(TRAIL)); g.shadowColor = "transparent";
  g.restore();
  text("Keepsky", X, 92, 40, 700, "#ffffff", 400, "left", -0.02);
  text(f.sample ? `${f.number}, sample` : f.number, w - X, 92, 40, 700, "#ffffff", 420, "right", -0.01);

  // Where from, where to.
  const place = (e: PassEnd, right: boolean) => {
    const x = right ? w - X : X, align = right ? "right" : "left";
    text(e.code, x, 548, 132, 700, INK, 330, align, -0.045);
    text(e.city, x, 604, 34, 600, SOFT, 350, align);
    const wide = text(e.time, x, 664, 46, 700, INK, 250, align, -0.015);
    if (e.was) { const at = right ? x - wide - 18 : x + wide + 18, was = text(e.was, at, 662, 32, 600, SOFT, 170, align); g.fillStyle = SOFT; g.fillRect(right ? at - was : at, 650, was, 3); }
  };
  place(f.from, false); place(f.to, true);
  way(g, f.along);

  const rule = (y: number) => { g.fillStyle = RULE; g.fillRect(X, y, w - X * 2, 3); };
  rule(722);
  text(f.airline, X, 788, 34, 600, SOFT, w - X * 2);
  const cells = o.seat ? [...f.cells.slice(0, 3), ["Seat", o.seat] as [string, string]] : f.cells, col = (w - X * 2) / cells.length;
  cells.forEach(([k, v], i) => { const x = X + i * col; text(k, x, 876, 30, 600, SOFT, col - 24); text(v, x, 934, 48, 700, INK, col - 24, "left", -0.015); });

  // The fold, and the stub that follows the day.
  g.strokeStyle = "#cbbfa9"; g.lineWidth = 5; g.lineCap = "round"; g.setLineDash([1, 17]); g.beginPath(); g.moveTo(X, fold); g.lineTo(w - X, fold); g.stroke(); g.setLineDash([]);
  text(f.stub.label, X, 1120, 34, 600, SOFT, 470);
  text(f.stub.value, X, 1218, 104, 700, f.stub.tone === "bad" ? BAD : INK, f.stamp ? 540 : w - X * 2, "left", -0.035);
  text("A keepsake from Keepsky. Not valid for travel.", X, 1330, 30, 600, SOFT, f.stamp ? 620 : w - X * 2);
  if (f.stamp) stamp(g, f.stamp);

  // Paper is never quite flat: a little light from the top left, and a fine edge.
  const lit = g.createLinearGradient(0, 0, w, h); lit.addColorStop(0, "#ffffff2e"); lit.addColorStop(0.5, "#ffffff00"); lit.addColorStop(1, "#5a43201f"); g.fillStyle = lit; g.fillRect(0, 0, w, h);
  g.restore();
  outline(g); g.strokeStyle = "#ffffff80"; g.lineWidth = 2; g.stroke();
}

/** A small arc between the codes, inked in as far as the flight has come. */
function way(g: G, along: number | null): void {
  const a = { x: 408, y: 536 }, c = { x: 500, y: 430 }, b = { x: 592, y: 536 }, k = along ?? 0;
  const at = (u: number) => ({ x: (1 - u) ** 2 * a.x + 2 * u * (1 - u) * c.x + u * u * b.x, y: (1 - u) ** 2 * a.y + 2 * u * (1 - u) * c.y + u * u * b.y });
  g.lineCap = "round"; g.strokeStyle = along === null ? "#b9ae9b" : BLUE;
  g.lineWidth = 5; g.setLineDash([1, 13]); g.beginPath(); g.moveTo(a.x, a.y); g.quadraticCurveTo(c.x, c.y, b.x, b.y); g.stroke(); g.setLineDash([]);
  if (along === null) return;
  if (k > 0) { g.lineWidth = 6; g.beginPath(); g.moveTo(a.x, a.y); for (let i = 1; i <= 40; i++) { const p = at((k * i) / 40); g.lineTo(p.x, p.y); } g.stroke(); }
  const here = at(k), next = at(Math.min(1, k + 0.02)), before = at(Math.max(0, k - 0.02));
  g.save(); g.translate(here.x, here.y); g.rotate(Math.atan2(next.y - before.y, next.x - before.x) + Math.PI / 2); g.scale(2.5, 2.5);
  const plane = new Path2D("M0-11c1.2 0 1.8 1.6 1.8 3.4v4L11 2v2.4L1.8 1.600v5L4.400 8.800v1.800L0 9.400l-4.400 1.200V8.800l2.600-2.200v-5L-11 4.400V2l9.200-5.600v-4C-1.800-9.400-1.200-11 0-11Z");
  g.lineWidth = 3.4; g.lineJoin = "round"; g.strokeStyle = PAPER; g.stroke(plane); g.fillStyle = BLUE; g.fill(plane); g.restore();
}

/** An inked postmark, a little uneven, as if pressed by hand. */
function stamp(g: G, s: { code: string; day: string }): void {
  g.save(); g.translate(808, 1190); g.rotate(-0.2); g.strokeStyle = BLUE; g.fillStyle = BLUE; g.globalAlpha = 0.86; g.textAlign = "center";
  if ("letterSpacing" in g) g.letterSpacing = "0px";
  g.lineWidth = 6; g.beginPath(); g.arc(0, 0, 122, 0, 7); g.stroke(); g.lineWidth = 2.5; g.beginPath(); g.arc(0, 0, 108, 0, 7); g.stroke();
  g.font = `600 25px ${FACE}`; g.fillText("Arrived", 0, -42); g.font = `700 72px ${FACE}`; g.fillText(s.code, 0, 26, 190); g.font = `600 25px ${FACE}`; g.fillText(s.day, 0, 66, 178);
  // Where the ink didn't take.
  g.globalCompositeOperation = "source-over"; g.fillStyle = PAPER; g.globalAlpha = 0.75;
  for (let i = 0; i < 90; i++) { const a = i * 2.4, r = 18 + ((i * 53) % 108); g.beginPath(); g.arc(Math.cos(a) * r, Math.sin(a) * r, 0.8 + (i % 4) * 0.55, 0, 7); g.fill(); }
  g.restore();
}

/** The picture to share: the pass lying in the light of its own sky. It leaves out the seat. */
export function drawShare(canvas: HTMLCanvasElement, f: PassFacts): void {
  const g = canvas.getContext("2d"), { w, h } = SHARE, print = document.createElement("canvas"), s = 0.83;
  if (!g) throw new Error("canvas");
  drawPass(print, f, { scale: 1.2 });
  canvas.width = w; canvas.height = h;
  paintSky(g, f.sky, w, h);
  const veil = g.createRadialGradient(w * 0.28, h * 0.1, 60, w / 2, h / 2, h * 0.8); veil.addColorStop(0, "#ffffff2b"); veil.addColorStop(1, "#050b1f66"); g.fillStyle = veil; g.fillRect(0, 0, w, h);
  g.translate(w / 2, h / 2); g.rotate(-0.052); g.imageSmoothingQuality = "high";
  g.shadowColor = "#04091a8c"; g.shadowBlur = 80; g.shadowOffsetX = 14; g.shadowOffsetY = 44;
  g.drawImage(print, (-PASS.w * s) / 2, (-PASS.h * s) / 2, PASS.w * s, PASS.h * s);
  g.shadowBlur = 10; g.shadowOffsetX = 2; g.shadowOffsetY = 6; g.shadowColor = "#04091a66";
  g.drawImage(print, (-PASS.w * s) / 2, (-PASS.h * s) / 2, PASS.w * s, PASS.h * s);
}
