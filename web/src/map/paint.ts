// Draws the globe and the routes on a canvas. The page decides when; nothing here keeps state.
import { geoCircle, geoGraticule10, geoOrthographic, geoPath, type GeoPermissibleObjects, type GeoProjection } from "d3-geo";
import { destination, subsolarPoint, type Coord } from "../core/geo";
import { code } from "../core/models";
import { PLANE_PATH } from "../ui/icons";
import { groupLabels, labelWidth, splitRoute, starField, type Camera, type Dot, type Size } from "./logic";
import type { MapRoute } from "./RouteMap";

export interface Land { land: GeoPermissibleObjects; borders: GeoPermissibleObjects }
/** Names of the colours in map.css and tokens.css that the canvas needs, resolved for the current appearance. */
export const COLOURS = ["route", "sky", "ink", "muted", "rmap-sea", "rmap-sea-lit", "rmap-land", "rmap-coast", "rmap-border", "rmap-grid", "rmap-air", "rmap-air-mid", "rmap-air-end", "rmap-night", "rmap-rim", "rmap-star", "rmap-halo", "rmap-dot"] as const;
export type Colours = Record<(typeof COLOURS)[number], string>;
export interface View { size: Size; /** Middle of the globe on the canvas. */ cx: number; cy: number; cam: Camera; colours: Colours; dark: boolean; font: string }

const GRID = geoGraticule10(), STARS = starField(170), TWO_PI = Math.PI * 2;

export function projectionFor(v: View): GeoProjection {
  return geoOrthographic().rotate([-v.cam.lon, -v.cam.lat]).scale(v.cam.k).translate([v.cx, v.cy]).clipAngle(90)
    // Zoomed in, most of the world is off the canvas: don't trace it.
    .clipExtent([[-60, -60], [v.size.w + 60, v.size.h + 60]]);
}
const covers = (v: View) => [[0, 0], [v.size.w, 0], [0, v.size.h], [v.size.w, v.size.h]].every(([x, y]) => Math.hypot(x! - v.cx, y! - v.cy) < v.cam.k);
const disc = (g: CanvasRenderingContext2D, x: number, y: number, r: number) => { g.beginPath(); g.arc(x, y, r, 0, TWO_PI); };

/** Space, the globe, land and the night side. */
export function paintGlobe(g: CanvasRenderingContext2D, v: View, land: Land | null, secs: number): void {
  const { size: { w, h }, cx, cy, cam: { k }, colours: c } = v, full = covers(v);
  g.clearRect(0, 0, w, h);
  if (!full) {
    if (v.dark) {
      g.fillStyle = c["rmap-star"];
      // Stars slide a little as the globe turns, so space feels far behind it.
      const slide = (((v.cam.lon * 0.8) % w) + w) % w;
      for (const s of STARS) { g.globalAlpha = s.a; disc(g, (((s.x * w - slide) % w) + w) % w, s.y * h, s.r); g.fill(); }
      g.globalAlpha = 1;
    }
    const air = Math.min(56, 12 + k * 0.1), glow = g.createRadialGradient(cx, cy + (v.dark ? 0 : air * 0.25), k * 0.96, cx, cy + (v.dark ? 0 : air * 0.25), k + air);
    glow.addColorStop(0, c["rmap-air"]); glow.addColorStop(0.45, c["rmap-air-mid"]); glow.addColorStop(1, c["rmap-air-end"]);
    g.fillStyle = glow; disc(g, cx, cy, k + air * 1.3); g.fill();
  }
  const lit = g.createRadialGradient(cx - k * 0.35, cy - k * 0.45, k * 0.05, cx, cy, k);
  lit.addColorStop(0, c["rmap-sea-lit"]); lit.addColorStop(1, c["rmap-sea"]);
  g.fillStyle = lit;
  if (full) g.fillRect(0, 0, w, h); else { disc(g, cx, cy, k); g.fill(); }

  const path = geoPath(projectionFor(v), g);
  const trace = (o: GeoPermissibleObjects) => { g.beginPath(); path(o); };
  g.lineJoin = "round"; g.lineWidth = 0.6; g.strokeStyle = c["rmap-grid"]; trace(GRID); g.stroke();
  if (land) {
    trace(land.land); g.fillStyle = c["rmap-land"]; g.fill(); g.lineWidth = 0.8; g.strokeStyle = c["rmap-coast"]; g.stroke();
    trace(land.borders); g.lineWidth = 0.7; g.strokeStyle = c["rmap-border"]; g.stroke();
  }
  // Small steps from sunset to full night give a soft edge without a filter.
  const sun = subsolarPoint(secs), night = geoCircle().center([sun.lon + 180, -sun.lat]);
  g.fillStyle = c["rmap-night"];
  for (let r = 91; r > 74; r -= 2.25) { trace(night.radius(r)()); g.fill(); }
  if (!full) {
    const shade = g.createRadialGradient(cx, cy, k * 0.82, cx, cy, k);
    shade.addColorStop(0, c["rmap-air-end"]); shade.addColorStop(1, c["rmap-rim"]);
    g.fillStyle = shade; disc(g, cx, cy, k); g.fill();
  }
}

export interface Painted {
  /** Each route's line on the canvas, for finding the one under a tap. Null where it passes behind the globe. */
  lines: { id: string; pts: ([number, number] | null)[] }[];
  planes: { id: string; x: number; y: number }[];
}
const LOOK = { active: { width: 3, glow: 10 }, flown: { width: 2.4, glow: 8 }, planned: { width: 2.2, glow: 6 }, quiet: { width: 1.5, glow: 0 } } as const;
let planeShape: Path2D | undefined;

/** Routes, airports, their names and the planes, on a canvas of their own above the globe. */
export function paintRoutes(g: CanvasRenderingContext2D, v: View, routes: MapRoute[], focus?: string): Painted {
  const { size: { w, h }, colours: c } = v, proj = projectionFor(v), path = geoPath(proj, g);
  g.clearRect(0, 0, w, h);
  g.lineCap = "round"; g.lineJoin = "round";
  const at = (p: Coord): [number, number] | null => {
    // Without an extent the projection still answers for places behind the globe, so ask the camera first.
    const f0 = (v.cam.lat * Math.PI) / 180, f = (p.lat * Math.PI) / 180, l = ((p.lon - v.cam.lon) * Math.PI) / 180;
    return Math.sin(f0) * Math.sin(f) + Math.cos(f0) * Math.cos(f) * Math.cos(l) > 0.01 ? (proj([p.lon, p.lat]) as [number, number] | null) : null;
  };
  const out: Painted = { lines: [], planes: [] };
  const focused = focus !== undefined && routes.some((r) => r.id === focus);
  const dim = (r: MapRoute) => (focused && r.id !== focus ? 0.38 : 1);
  const rank = (r: MapRoute) => (r.id === focus ? 9 : r.style === "active" ? 3 : r.style === "quiet" ? 0 : 1);
  const ordered = [...routes].sort((a, b) => rank(a) - rank(b));

  for (const r of ordered) {
    const { behind, ahead } = splitRoute(r.from, r.to, r.style, r.progress, r.plane?.at), look = LOOK[r.style];
    const stroke = (pts: Coord[], width: number, alpha: number, dash: number[] = []) => {
      if (pts.length < 2) return;
      g.beginPath(); path({ type: "LineString", coordinates: pts.map((p) => [p.lon, p.lat]) });
      g.setLineDash(dash); g.lineWidth = width; g.globalAlpha = alpha * dim(r); g.stroke();
    };
    g.strokeStyle = r.style === "quiet" ? c.muted : c.route;
    if (look.glow) { stroke(behind, look.glow, 0.2); stroke(ahead, look.glow, 0.09); }
    stroke(ahead, look.width, r.style === "quiet" ? 0.6 : 0.95, [look.width * 2.2, look.width * 2.6]);
    stroke(behind, look.width, r.style === "quiet" ? 0.6 : 1);
    out.lines.push({ id: r.id, pts: [...behind, ...ahead].map(at) });
  }
  g.setLineDash([]);

  // Airports: one ring each, however many routes use it.
  const dots = new Map<string, Dot & { quiet: boolean; alpha: number }>();
  for (const r of ordered) for (const a of [r.from, r.to]) {
    const id = code(a) || `${a.lat},${a.lon}`, xy = at(a);
    if (!xy || xy[0] < -20 || xy[1] < -20 || xy[0] > w + 20 || xy[1] > h + 20) continue;
    const d = dots.get(id), quiet = r.style === "quiet";
    if (!d) dots.set(id, { code: id, x: xy[0], y: xy[1], weight: 1 + rank(r) * 10, quiet, alpha: dim(r) });
    else { d.weight += 1 + rank(r) * 10; d.quiet &&= quiet; d.alpha = Math.max(d.alpha, dim(r)); }
  }
  for (const d of [...dots.values()].reverse()) {
    g.globalAlpha = d.alpha; disc(g, d.x, d.y, d.quiet ? 3.2 : 4.6);
    g.fillStyle = c["rmap-dot"]; g.fill(); g.lineWidth = d.quiet ? 1.6 : 2.6; g.strokeStyle = d.quiet ? c.muted : c.route; g.stroke();
  }

  for (const r of ordered) {
    const p = r.plane, xy = p && at(p.at);
    if (!p || !xy) continue;
    const next = at(destination(p.at, p.track, 30)) ?? [xy[0], xy[1] - 1];
    const turn = Math.atan2(next[0] - xy[0], xy[1] - next[1]);
    if (p.live) {
      const glow = g.createRadialGradient(xy[0], xy[1], 2, xy[0], xy[1], 24);
      glow.addColorStop(0, c.sky); glow.addColorStop(1, c["rmap-air-end"]);
      g.globalAlpha = 0.35 * dim(r); g.fillStyle = glow; disc(g, xy[0], xy[1], 24); g.fill();
      out.planes.push({ id: r.id, x: xy[0], y: xy[1] });
    }
    planeShape ??= new Path2D(PLANE_PATH);
    const s = r.id === focus || r.style === "active" ? 1.2 : 0.95;
    g.save(); g.globalAlpha = dim(r); g.translate(xy[0], xy[1]); g.rotate(turn); g.scale(s, s); g.translate(-12, -12);
    g.lineWidth = 3; g.strokeStyle = c["rmap-halo"]; g.stroke(planeShape);
    g.fillStyle = p.live ? c.sky : c.muted; g.fill(planeShape); g.restore();
  }

  g.font = `800 12.5px ${v.font}`; g.textAlign = "center"; g.textBaseline = "middle";
  const wide = (t: string) => { const m = g.measureText(t).width; return m ? m + 6 : labelWidth(t); };
  for (const l of groupLabels([...dots.values()], wide)) {
    g.globalAlpha = Math.max(...l.members.map((m) => dots.get(m)?.alpha ?? 1)) < 1 ? 0.55 : 1;
    g.lineWidth = 3.5; g.strokeStyle = c["rmap-halo"]; g.strokeText(l.text, l.x, l.y);
    g.fillStyle = c.ink; g.fillText(l.text, l.x, l.y);
  }
  g.globalAlpha = 1;
  return out;
}
