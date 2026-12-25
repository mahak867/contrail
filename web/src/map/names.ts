// Writes place names on a map without letting two meet. The most important go first; one with no room waits for a
// closer zoom.
import type { Name } from "./basemap";
import type { Colours } from "./paint";

export interface Box { x0: number; y0: number; x1: number; y1: number }
export const meets = (a: Box, b: Box): boolean => a.x0 < b.x1 && b.x0 < a.x1 && a.y0 < b.y1 && b.y0 < a.y1;
export type Kind = "country" | "sea" | "state" | "city" | "airport";
interface Look { font: (zoom: number, n: Name) => string; colour: keyof Colours; halo: number; dot?: boolean; upper?: boolean; pad: number }
const LOOKS: Record<Kind, Look> = {
  country: { font: (z) => `700 ${z > 4.5 ? 14 : 12.5}px`, colour: "rmap-name", halo: 3, pad: 10 },
  sea: { font: (z) => `italic 500 ${z > 4 ? 12.5 : 11.5}px`, colour: "rmap-sea-name", halo: 0, pad: 14 },
  state: { font: () => "600 11px", colour: "rmap-state-name", halo: 2.5, upper: true, pad: 12 },
  city: { font: (z, n) => `${n[5] || n[4] <= 1 ? 700 : 500} ${n[4] <= 2 && z > 5 ? 13.5 : 12}px`, colour: "rmap-city-name", halo: 3, dot: true, pad: 4 },
  airport: { font: () => "700 10.5px", colour: "rmap-airport-name", halo: 2.5, dot: true, pad: 3 },
};
/** Long names go on two lines, split nearest the middle. */
export function wrapName(s: string): string[] {
  if (s.length < 15 || !s.includes(" ")) return [s];
  let best = -1;
  for (let i = s.indexOf(" "); i >= 0; i = s.indexOf(" ", i + 1)) if (best < 0 || Math.abs(i - s.length / 2) < Math.abs(best - s.length / 2)) best = i;
  return [s.slice(0, best), s.slice(best + 1)];
}
const widths = new Map<string, number>();
/** Each name is written once on a small canvas of its own and copied from there: writing text with an outline is the
 *  slowest part of a map without a graphics card, and copying is quick with one too. */
const written = new Map<string, HTMLCanvasElement>();
const EDGE = 4, LINE = 14;
/** Forgets what was measured and written before a typeface had loaded. */
export const measureAgain = (): void => { widths.clear(); written.clear(); };
function write(key: string, rows: string[], w: number, font: string, align: CanvasTextAlign, ink: string, halo: number, edge: string, dpr: number): HTMLCanvasElement {
  const old = written.get(key);
  if (old) return old;
  const c = document.createElement("canvas"), h = rows.length * LINE + 6;
  c.width = Math.ceil((w + EDGE * 2) * dpr); c.height = Math.ceil((h + EDGE * 2) * dpr);
  const g = c.getContext("2d");
  if (g) {
    g.scale(dpr, dpr); g.font = font; g.textAlign = align; g.textBaseline = "middle"; g.lineJoin = "round";
    const x = align === "center" ? EDGE + w / 2 : EDGE;
    rows.forEach((row, i) => { const y = EDGE + h / 2 + (i - (rows.length - 1) / 2) * LINE; if (halo) { g.lineWidth = halo; g.strokeStyle = edge; g.strokeText(row, x, y); } g.fillStyle = ink; g.fillText(row, x, y); });
  }
  if (written.size > 900) written.clear();
  written.set(key, c);
  return c;
}

export interface Writer { write(kind: Kind, list: Name[], at: (lon: number, lat: number) => [number, number] | null, upTo?: number): void }
/** `taken` holds what is already on the map: the routes' airports and their codes. */
export function writer(g: CanvasRenderingContext2D, size: { w: number; h: number }, zoom: number, family: string, colours: Colours, taken: Box[], onPhoto = false): Writer {
  const dpr = g.getTransform?.().a || 1;
  return {
    write(kind, list, at, upTo = zoom) {
      const look = LOOKS[kind];
      for (const n of list) {
        // Sorted by zoom, so the rest are for closer views too.
        if (n[3] > upTo) break;
        const xy = at(n[1], n[2]);
        if (!xy || xy[0] < -30 || xy[1] < -10 || xy[0] > size.w + 30 || xy[1] > size.h + 10) continue;
        const font = `${look.font(zoom, n)} ${family}`, text = look.upper ? n[0].toUpperCase() : n[0], rows = look.dot ? [text] : wrapName(text);
        g.font = font;
        const w = Math.max(...rows.map((r) => { const key = font + r; let m = widths.get(key); if (m === undefined) { m = g.measureText(r).width || r.length * 6.5; if (widths.size > 6000) widths.clear(); widths.set(key, m); } return m; }));
        const half = (rows.length * LINE) / 2, [x, y] = xy;
        // A town's name sits right of its dot, or left when that side is taken.
        const spots: [number, CanvasTextAlign][] = look.dot ? [[x + 7, "left"], [x - 7, "right"]] : [[x, "center"]];
        const spot = spots.find(([sx, align]) => { const left = align === "left" ? sx : align === "right" ? sx - w : sx - w / 2, box = { x0: left - look.pad, y0: y - half, x1: left + w + look.pad, y1: y + half }; if (taken.some((t) => meets(t, box))) return false; taken.push(box); return true; });
        if (!spot) continue;
        // On a photo every name needs an outline, and a colour that stands off ground and sea alike.
        const ink = colours[onPhoto ? (kind === "sea" ? "rmap-sea-photo" : "rmap-name-photo") : look.colour], halo = onPhoto ? 3 : look.halo, edge = colours["rmap-halo"];
        const pic = write(`${font}|${text}|${ink}|${halo}|${edge}|${dpr}`, rows, w, font, look.dot ? "left" : "center", ink, halo, edge, dpr);
        const left = spot[1] === "right" ? spot[0] - w : spot[1] === "center" ? spot[0] - w / 2 : spot[0];
        // On whole pixels, so the letters stay crisp.
        g.drawImage(pic, Math.round((left - EDGE) * dpr) / dpr, Math.round((y - pic.height / dpr / 2) * dpr) / dpr, pic.width / dpr, pic.height / dpr);
        if (look.dot) {
          taken.push({ x0: x - 4, y0: y - 4, x1: x + 4, y1: y + 4 });
          g.beginPath();
          if (kind === "airport" || n[5]) g.rect(x - 2.6, y - 2.6, 5.2, 5.2); else g.arc(x, y, 2.4, 0, Math.PI * 2);
          g.fillStyle = colours["rmap-dot"]; g.fill(); g.lineWidth = 1.5; g.strokeStyle = ink; g.stroke();
        }
      }
    },
  };
}
