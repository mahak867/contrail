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
/** Forgets measurements made before a typeface had loaded. */
export const measureAgain = (): void => widths.clear();

export interface Writer { write(kind: Kind, list: Name[], at: (lon: number, lat: number) => [number, number] | null, upTo?: number): void }
/** `taken` holds what is already on the map: the routes' airports and their codes. */
export function writer(g: CanvasRenderingContext2D, size: { w: number; h: number }, zoom: number, family: string, colours: Colours, taken: Box[]): Writer {
  g.textBaseline = "middle"; g.lineJoin = "round";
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
        const line = 14, half = (rows.length * line) / 2, [x, y] = xy;
        // A town's name sits right of its dot, or left when that side is taken.
        const spots: [number, CanvasTextAlign][] = look.dot ? [[x + 7, "left"], [x - 7, "right"]] : [[x, "center"]];
        const spot = spots.find(([sx, align]) => { const left = align === "left" ? sx : align === "right" ? sx - w : sx - w / 2, box = { x0: left - look.pad, y0: y - half, x1: left + w + look.pad, y1: y + half }; if (taken.some((t) => meets(t, box))) return false; taken.push(box); return true; });
        if (!spot) continue;
        g.textAlign = spot[1];
        rows.forEach((r, i) => {
          const ry = y + (i - (rows.length - 1) / 2) * line;
          if (look.halo) { g.lineWidth = look.halo; g.strokeStyle = colours["rmap-halo"]; g.strokeText(r, spot[0], ry); }
          g.fillStyle = colours[look.colour]; g.fillText(r, spot[0], ry);
        });
        if (look.dot) {
          taken.push({ x0: x - 4, y0: y - 4, x1: x + 4, y1: y + 4 });
          g.beginPath();
          if (kind === "airport" || n[5]) g.rect(x - 2.6, y - 2.6, 5.2, 5.2); else g.arc(x, y, 2.4, 0, Math.PI * 2);
          g.fillStyle = colours["rmap-dot"]; g.fill(); g.lineWidth = 1.5; g.strokeStyle = colours[look.colour]; g.stroke();
        }
      }
    },
  };
}
