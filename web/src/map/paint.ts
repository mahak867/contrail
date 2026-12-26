// Draws the globe and the routes on a canvas. The page decides when; nothing here keeps state.
import { geoCircle, geoGraticule10, geoOrthographic, geoPath, type GeoContext, type GeoPermissibleObjects, type GeoProjection } from "d3-geo";
import { destination, subsolarPoint, type Coord } from "../core/geo";
import { code } from "../core/models";
import { PLANE_PATH } from "../ui/icons";
import { EXTENT, getTile, hasTile, names, widerTile, type Tile } from "./basemap";
import * as flat from "./flat";
import type { Me } from "./where";
import { groupLabels, labelWidth, onGlobe, splitRoute, starField, LABEL_DY, type Camera, type Dot, type Size } from "./logic";
import { writer, type Box } from "./names";
import type { MapRoute } from "./RouteMap";
import type { Name } from "./basemap";

export interface Borders { both: GeoPermissibleObjects; general: GeoPermissibleObjects; india: GeoPermissibleObjects }
export interface Land { land: GeoPermissibleObjects; borders: Borders | null }
/** Names of the colours in map.css and tokens.css that the canvas needs, resolved for the current appearance. */
export const COLOURS = ["route", "sky", "ink", "muted", "rmap-sea", "rmap-sea-lit", "rmap-sea-flat", "rmap-land", "rmap-land-flat", "rmap-coast", "rmap-border", "rmap-grid", "rmap-air", "rmap-air-mid", "rmap-air-end", "rmap-night", "rmap-dusk", "rmap-rim", "rmap-star", "rmap-halo", "rmap-dot", "rmap-ice", "rmap-lake", "rmap-urban", "rmap-road", "rmap-state", "rmap-name", "rmap-sea-name", "rmap-state-name", "rmap-city-name", "rmap-airport-name", "rmap-name-photo", "rmap-sea-photo", "rmap-border-photo", "rmap-me", "rmap-me-ring"] as const;
export type Colours = Record<(typeof COLOURS)[number], string>;
export interface View { size: Size; /** Middle of the globe on the canvas. */ cx: number; cy: number; cam: Camera; colours: Colours; dark: boolean; font: string; /** The flat, detailed map instead of the globe. */ flat?: boolean; /** Where the person is, once they have asked. */ me?: Me | null }

/** Maps shown in India have to draw its borders as India does. Elsewhere, lines in dispute are dashed. */
export const INDIA = /^Asia\/(Kolkata|Calcutta)$/.test(Intl.DateTimeFormat().resolvedOptions().timeZone);

const GRID = geoGraticule10(), STARS = starField(170), TWO_PI = Math.PI * 2;

export function projectionFor(v: View): GeoProjection {
  return geoOrthographic().rotate([-v.cam.lon, -v.cam.lat]).scale(v.cam.k).translate([v.cx, v.cy]).clipAngle(90)
    // Zoomed in, most of the world is off the canvas: don't trace it.
    .clipExtent([[-60, -60], [v.size.w + 60, v.size.h + 60]]);
}
const covers = (v: View) => [[0, 0], [v.size.w, 0], [0, v.size.h], [v.size.w, v.size.h]].every(([x, y]) => Math.hypot(x! - v.cx, y! - v.cy) < v.cam.k);
const disc = (g: CanvasRenderingContext2D, x: number, y: number, r: number) => { g.beginPath(); g.arc(x, y, r, 0, TWO_PI); };

function stars(g: CanvasRenderingContext2D, v: View): void {
  const { w, h } = v.size;
  g.fillStyle = v.colours["rmap-star"];
  // Stars slide a little as the globe turns, so space feels far behind it.
  const slide = (((v.cam.lon * 0.8) % w) + w) % w;
  for (const s of STARS) { const x = (((s.x * w - slide) % w) + w) % w, y = s.y * h; if (Math.hypot(x - v.cx, y - v.cy) < v.cam.k + 3) continue; g.globalAlpha = s.a; disc(g, x, y, s.r); g.fill(); }
  g.globalAlpha = 1;
}

/** Space, the globe, land and the night side. */
export function paintGlobe(g: CanvasRenderingContext2D, v: View, land: Land | null, secs: number): void {
  const { size: { w, h }, cx, cy, cam: { k }, colours: c } = v, full = covers(v);
  g.clearRect(0, 0, w, h);
  if (!full) {
    if (v.dark) {
      stars(g, v);
    }
    const air = Math.min(56, 12 + k * 0.1), glow = g.createRadialGradient(cx, cy + (v.dark ? 0 : air * 0.25), k * 0.96, cx, cy + (v.dark ? 0 : air * 0.25), k + air);
    glow.addColorStop(0, c["rmap-air"]); glow.addColorStop(0.45, c["rmap-air-mid"]); glow.addColorStop(1, c["rmap-air-end"]);
    g.fillStyle = glow; disc(g, cx, cy, k + air * 1.3); g.fill();
  }
  const lit = g.createRadialGradient(cx - k * 0.35, cy - k * 0.45, k * 0.05, cx, cy, k);
  lit.addColorStop(0, c["rmap-sea-lit"]); lit.addColorStop(1, c["rmap-sea"]);
  g.fillStyle = lit;
  if (full) g.fillRect(0, 0, w, h); else { disc(g, cx, cy, k); g.fill(); }

  const proj = projectionFor(v), path = geoPath(proj, g), shore = new Path2D();
  const trace = (o: GeoPermissibleObjects) => { g.beginPath(); path(o); };
  g.lineJoin = "round"; g.lineWidth = 0.6; g.strokeStyle = c["rmap-grid"]; trace(GRID); g.stroke();
  if (land) {
    geoPath(proj, shore as unknown as GeoContext)(land.land); g.fillStyle = c["rmap-land"]; g.fill(shore);
  }
  // Small steps from sunset to full night give a soft edge without a filter.
  const sun = subsolarPoint(secs), night = geoCircle().center([sun.lon + 180, -sun.lat]);
  g.fillStyle = c["rmap-night"];
  for (let r = 91; r > 74; r -= 0.9) { trace(night.radius(r)()); g.fill(); }
  // Shores and borders go over the night, so the dark side can be read too.
  if (land) {
    g.lineWidth = 0.8; g.strokeStyle = c["rmap-coast"]; g.stroke(shore);
    if (land.borders) {
      g.lineWidth = 0.9; g.strokeStyle = c["rmap-border"]; trace(land.borders.both); g.stroke();
      if (INDIA) { trace(land.borders.india); g.stroke(); } else { g.setLineDash([3, 3]); trace(land.borders.general); g.stroke(); g.setLineDash([]); }
    }
  }
  if (!full) {
    const shade = g.createRadialGradient(cx, cy, k * 0.82, cx, cy, k);
    shade.addColorStop(0, c["rmap-air-end"]); shade.addColorStop(1, c["rmap-rim"]);
    g.fillStyle = shade; disc(g, cx, cy, k); g.fill();
  }
}

/** Room kept for the routes' own airports and codes, which are drawn above the names. */
function routeBoxes(v: View, routes: MapRoute[]): Box[] {
  const at = placer(v), copies = v.flat ? flat.copies(v.cam.k, v.cx, v.size.w) : [0];
  return routes.flatMap((r) => [r.from, r.to]).flatMap((a) => copies.map((dx): [number, number] | null => { const p = at(a); return p && [p[0] + dx, p[1]]; })).flatMap((p) => { return p ? [{ x0: p[0] - 24, y0: p[1] - 9, x1: p[0] + 24, y1: p[1] + LABEL_DY + 10 }] : []; });
}
/** What goes over the satellite pictures: stars behind, borders and names in front. Names wait until it stands still. */
export function paintOver(g: CanvasRenderingContext2D, v: View, land: Land | null, list: { country: Name[]; sea: Name[]; city: Name[] } | null, routes: MapRoute[], still: boolean): void {
  const { size: { w, h }, cx, cy, cam: { k }, colours: c } = v;
  g.clearRect(0, 0, w, h);
  if (!covers(v)) stars(g, v);
  if (land?.borders) {
    const path = geoPath(projectionFor(v), g), line = (o: GeoPermissibleObjects) => { g.beginPath(); path(o); g.stroke(); };
    g.lineJoin = "round"; g.lineWidth = 1; g.strokeStyle = c["rmap-border-photo"]; line(land.borders.both);
    if (INDIA) line(land.borders.india); else { g.setLineDash([3, 3]); line(land.borders.general); g.setLineDash([]); }
  }
  if (!still || !list) return;
  const zoom = flat.zoomOf(k), t = writer(g, v.size, zoom, v.font, c, routeBoxes(v, routes), true);
  const at = (lon: number, lat: number): [number, number] | null => { const p = onGlobe({ lat, lon }, v.cam); return p.z > 0.42 ? [cx + p.x * k, cy - p.y * k] : null; };
  t.write("sea", list.sea.slice(0, zoom > 3.4 ? undefined : 7), at); t.write("country", list.country, at);
  if (!names) { t.write("city", list.city, at, zoom - 0.6); return; }
  t.write("city", names.big, at, zoom - 0.6);
  if (zoom > 4.8) t.write("airport", names.airport, at, zoom);
  t.write("city", names.city, at, zoom - 0.6);
}
/** Countries, seas and, closer in, the largest cities. */
export function nameGlobe(g: CanvasRenderingContext2D, v: View, list: { country: Name[]; sea: Name[]; city: Name[] }, routes: MapRoute[]): void {
  const zoom = flat.zoomOf(v.cam.k), w = writer(g, v.size, zoom, v.font, v.colours, routeBoxes(v, routes));
  // Names near the rim would lie across it.
  const at = (lon: number, lat: number): [number, number] | null => { const p = onGlobe({ lat, lon }, v.cam); return p.z > 0.42 ? [v.cx + p.x * v.cam.k, v.cy - p.y * v.cam.k] : null; };
  g.globalAlpha = 0.9;
  w.write("sea", list.sea.slice(0, zoom > 3.4 ? undefined : 7), at); w.write("country", list.country, at); w.write("city", list.city, at, zoom - 0.9);
  g.globalAlpha = 1;
}

const LINES: { layer: keyof Tile; colour: (typeof COLOURS)[number]; width: (z: number) => number; dash?: number[] }[] = [
  { layer: "river", colour: "rmap-lake", width: (z) => (z > 6 ? 1.3 : 0.9) },
  { layer: "road", colour: "rmap-road", width: (z) => (z > 7 ? 1.6 : 0.9) },
  { layer: "state", colour: "rmap-state", width: () => 0.9, dash: [5, 3] },
  { layer: "coast", colour: "rmap-coast", width: (z) => (z < 2 ? 0.7 : 0.9) },
  { layer: "border", colour: "rmap-border", width: (z) => (z > 5 ? 1.7 : z < 2 ? 0.8 : 1.2) },
  INDIA ? { layer: "india", colour: "rmap-border", width: (z) => (z > 5 ? 1.7 : z < 2 ? 0.8 : 1.2) } : { layer: "general", colour: "rmap-border", width: (z) => (z > 5 ? 1.5 : 1.1), dash: [4, 3] },
];
function paintTile(g: CanvasRenderingContext2D, v: View, t: Tile | null, left: number, top: number, side: number): void {
  const c = v.colours, x0 = Math.floor(left), y0 = Math.floor(top);
  g.fillStyle = c["rmap-sea-flat"]; g.fillRect(x0, y0, Math.ceil(left + side) - x0, Math.ceil(top + side) - y0);
  if (!t) return;
  const s = side / EXTENT;
  g.save(); g.translate(left, top); g.scale(s, s);
  for (const [layer, colour] of [["land", "rmap-land-flat"], ["ice", "rmap-ice"], ["urban", "rmap-urban"], ["lake", "rmap-lake"]] as const) if (t[layer]) { g.fillStyle = c[colour]; g.fill(t[layer]); }
  g.restore();
}
/** A tile's shores, borders, rivers and roads, inside the squares `into` only: neighbours overlap a little. */
function lineTile(g: CanvasRenderingContext2D, v: View, t: Tile, left: number, top: number, side: number, zoom: number, into: { left: number; top: number; side: number }[]): void {
  const s = side / EXTENT;
  g.save(); g.beginPath();
  for (const b of into) { const x = Math.floor(b.left), y = Math.floor(b.top); g.rect(x, y, Math.ceil(b.left + b.side) - x, Math.ceil(b.top + b.side) - y); }
  g.clip(); g.translate(left, top); g.scale(s, s);
  for (const l of LINES) { const path = t[l.layer]; if (!path) continue; g.lineWidth = l.width(zoom) / s; g.strokeStyle = v.colours[l.colour]; g.setLineDash(l.dash ? l.dash.map((d) => d / s) : []); g.stroke(path); }
  g.restore();
}
let shade: HTMLCanvasElement | null = null;
/** Night on the flat map: a quiet shade that deepens from sunset to the end of twilight. Worked out for one point in
 *  every eight (four where the world is small, and with it the band of twilight) and smoothed as it is stretched over the map, so it has no steps and costs little. */
function paintNight(g: CanvasRenderingContext2D, v: View, secs: number): void {
  const step = v.cam.k < 150 ? 4 : 8, w = Math.ceil(v.size.w / step) + 1, h = Math.ceil(v.size.h / step) + 1;
  shade ??= document.createElement("canvas");
  if (shade.width !== w || shade.height !== h) { shade.width = w; shade.height = h; }
  const s = shade.getContext("2d");
  if (!s) return;
  const depths = flat.nightOver(v.cam, v.cx, v.cy, w, h, step, secs);
  s.clearRect(0, 0, w, h);
  if (!depths) return;
  const image = s.createImageData(w, h);
  for (let i = 0; i < depths.length; i++) image.data[i * 4 + 3] = depths[i]! * 255;
  s.putImageData(image, 0, 0);
  // The colour goes on after, so it comes from the page's own colours.
  s.globalCompositeOperation = "source-in"; s.fillStyle = v.colours["rmap-dusk"]; s.fillRect(0, 0, w, h); s.globalCompositeOperation = "source-over";
  g.save(); g.imageSmoothingEnabled = true; g.globalAlpha = flat.shadeFor(flat.zoomOf(v.cam.k));
  g.drawImage(shade, -step / 2, -step / 2, w * step, h * step); g.restore();
}
/** The detailed map. Asks for the tiles it lacks and calls `again` when one arrives. */
export function paintFlat(g: CanvasRenderingContext2D, v: View, routes: MapRoute[], secs: number, again: () => void): void {
  const { size: { w, h }, cam, colours: c, cx, cy } = v, zoom = flat.zoomOf(cam.k);
  g.fillStyle = c["rmap-sea-flat"]; g.fillRect(0, 0, w, h);
  g.lineJoin = "round"; g.lineCap = "butt";
  interface Spread { tile: Tile | null; left: number; top: number; side: number; into: flat.TileAt[] }
  const ready: Spread[] = [], wider = new Map<string, Spread>();
  for (const at of flat.tilesIn(cam, v.size, cx, cy)) {
    const tile = hasTile(at.z, at.x, at.y) ? getTile(at.z, at.x, at.y, again) : null;
    if (tile || !hasTile(at.z, at.x, at.y)) { ready.push({ tile, left: at.left, top: at.top, side: at.side, into: [at] }); continue; }
    const from = widerTile(at.z, at.x, at.y);
    if (!from) { if (at.z) getTile(0, 0, 0, again); continue; }
    const n = 2 ** (at.z - from.z), side = at.side * n, left = at.left - (at.x - from.x * n) * at.side, top = at.top - (at.y - from.y * n) * at.side;
    const id = `${from.z}/${Math.round(left)}/${Math.round(top)}`, had = wider.get(id);
    if (had) had.into.push(at); else wider.set(id, { tile: from.tile, left, top, side, into: [at] });
  }
  const tiles = [...wider.values(), ...ready];
  for (const t of tiles) paintTile(g, v, t.tile, t.left, t.top, t.side);
  // Zoomed far out, Antarctica goes on below the world's last row.
  const foot = cy + (flat.up(cam.lat) + Math.PI) * cam.k;
  if (foot < h) { g.fillStyle = c["rmap-ice"]; g.fillRect(0, Math.floor(foot) - 1, w, h - foot + 2); }
  paintNight(g, v, secs);
  // Shores and borders go over the night, so the dark side can be read too.
  for (const t of tiles) if (t.tile) lineTile(g, v, t.tile, t.left, t.top, t.side, zoom, t.into);
  if (!names) return;
  const y0 = flat.up(cam.lat), per = Math.PI / 180;
  const text = writer(g, v.size, zoom, v.font, c, routeBoxes(v, routes));
  for (const dx of flat.copies(cam.k, cx, w)) {
    const at = (lon: number, lat: number): [number, number] => { let d = lon - cam.lon; if (d > 180) d -= 360; else if (d < -180) d += 360; return [cx + dx + d * per * cam.k, cy - (flat.up(lat) - y0) * cam.k]; };
    if (zoom < 7.2) text.write("country", names.country, at);
    text.write("sea", names.sea, at);
    text.write("city", names.big, at);
    text.write("state", names.state, at);
    if (zoom >= 5.5) text.write("airport", names.airport, at);
    text.write("city", names.city, at);
  }
}

/** Where a place is on the canvas; null behind the globe. */
function placer(v: View, proj?: GeoProjection): (p: Coord) => [number, number] | null {
  if (v.flat) return (p) => flat.place(p, v.cam, v.cx, v.cy);
  const project = proj ?? projectionFor(v);
  return (p) => {
    // Without an extent the projection still answers for places behind the globe, so ask the camera first.
    const f0 = (v.cam.lat * Math.PI) / 180, f = (p.lat * Math.PI) / 180, l = ((p.lon - v.cam.lon) * Math.PI) / 180;
    return Math.sin(f0) * Math.sin(f) + Math.cos(f0) * Math.cos(f) * Math.cos(l) > 0.01 ? (project([p.lon, p.lat]) as [number, number] | null) : null;
  };
}

export interface Painted {
  /** Each route's line on the canvas, for finding the one under a tap. Null where it passes behind the globe. */
  lines: { id: string; pts: ([number, number] | null)[] }[];
  planes: { id: string; x: number; y: number }[];
  /** Where the solid plane goes, when it takes the place of the drawn one. */
  solid?: { id: string; x: number; y: number; turn: number };
}
const LOOK = { active: { width: 3, glow: 10 }, flown: { width: 2.4, glow: 8 }, planned: { width: 2.2, glow: 6 }, quiet: { width: 1.5, glow: 0 } } as const;
let planeShape: Path2D | undefined;

/** Routes, airports, their names and the planes, on a canvas of their own above the globe. */
export function paintRoutes(g: CanvasRenderingContext2D, v: View, routes: MapRoute[], focus?: string, solid?: string): Painted {
  const { size: { w, h }, colours: c } = v, proj = projectionFor(v), path = geoPath(proj, g);
  g.clearRect(0, 0, w, h);
  g.lineCap = "round"; g.lineJoin = "round";
  const spot = placer(v, proj);
  const out: Painted = { lines: [], planes: [] };
  const focused = focus !== undefined && routes.some((r) => r.id === focus);
  const dim = (r: MapRoute) => (focused && r.id !== focus ? 0.38 : 1);
  const rank = (r: MapRoute) => (r.id === focus ? 9 : r.style === "active" ? 3 : r.style === "quiet" ? 0 : 1);
  const ordered = [...routes].sort((a, b) => rank(a) - rank(b));

  for (const r of ordered) {
    const { behind, ahead } = splitRoute(r.from, r.to, r.style, r.progress, r.plane?.at, v.flat ? 0.75 : 3), look = LOOK[r.style];
    const stroke = (pts: Coord[], width: number, alpha: number, dash: number[] = []) => {
      if (pts.length < 2) return;
      g.beginPath();
      if (v.flat) for (const line of flat.unrolled(pts, v.cam, v.cx, v.cy, w)) line.forEach(([x, y], i) => { if (i) g.lineTo(x, y); else g.moveTo(x, y); });
      else path({ type: "LineString", coordinates: pts.map((p) => [p.lon, p.lat]) });
      g.setLineDash(dash); g.lineWidth = width; g.globalAlpha = alpha * dim(r); g.stroke();
    };
    g.strokeStyle = r.style === "quiet" ? c.muted : c.route;
    if (look.glow) { stroke(behind, look.glow, 0.2); stroke(ahead, look.glow, 0.09); }
    stroke(ahead, look.width, r.style === "quiet" ? 0.6 : 0.95, [look.width * 2.2, look.width * 2.6]);
    stroke(behind, look.width, r.style === "quiet" ? 0.6 : 1);
    if (v.flat) for (const pts of flat.unrolled([...behind, ...ahead], v.cam, v.cx, v.cy, w)) out.lines.push({ id: r.id, pts });
    else out.lines.push({ id: r.id, pts: [...behind, ...ahead].map(spot) });
  }
  g.setLineDash([]);

  // On a flat map zoomed far out the world repeats, and so do its airports and planes.
  for (const dx of v.flat ? flat.copies(v.cam.k, v.cx, w) : [0]) {
    const at = (p: Coord): [number, number] | null => { const xy = spot(p); return xy && [xy[0] + dx, xy[1]]; };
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
      if (r.id === solid && !dx) { out.solid = { id: r.id, x: xy[0], y: xy[1], turn }; continue; }
      if (p.live) {
        const glow = g.createRadialGradient(xy[0], xy[1], 2, xy[0], xy[1], 24);
        glow.addColorStop(0, c.sky); glow.addColorStop(1, c["rmap-air-end"]);
        g.globalAlpha = 0.35 * dim(r); g.fillStyle = glow; disc(g, xy[0], xy[1], 24); g.fill();
        if (!dx) out.planes.push({ id: r.id, x: xy[0], y: xy[1] });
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
  }
  g.globalAlpha = 1;
  const here = v.me && spot(v.me);
  if (v.me && here) {
    // The ring is how sure the browser is; it only shows when that is wider than the dot.
    const [x, y] = here, ring = Math.min(600, (v.me.within / 6_371_000) * v.cam.k / (v.flat ? Math.cos((v.me.lat * Math.PI) / 180) : 1));
    g.fillStyle = c["rmap-me-ring"]; disc(g, x, y, Math.max(16, ring)); g.fill();
    if (ring > 16) { g.lineWidth = 1.5; g.strokeStyle = c["rmap-me"]; g.stroke(); }
    disc(g, x, y, 8); g.fillStyle = "#fff"; g.fill(); disc(g, x, y, 5.8); g.fillStyle = c["rmap-me"]; g.fill();
  }
  return out;
}
