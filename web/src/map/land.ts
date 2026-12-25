// Coastlines, borders and names for the globe, from Natural Earth (public domain) and served with the app. The small
// outlines draw while the globe moves and until the detailed ones are here.
import type { MultiLineString } from "geojson";
import { feature } from "topojson-client";
import type { GeometryCollection, Topology } from "topojson-specification";
import type { Name } from "./basemap";
import type { Borders, Land } from "./paint";

export interface GlobeNames { country: Name[]; sea: Name[]; city: Name[] }
export const land: { low: Land | null; high: Land | null; names: GlobeNames | null } = { low: null, high: null, names: null };
type Which = "low" | "high";
interface Lines { step: number; both: number[][]; general: number[][]; india: number[][] }
const asked = new Map<string, Promise<unknown>>();
let borders: Record<Which, Borders> | null = null;

/** Lines are stored as whole steps from one point to the next. */
export function unpack(rows: number[][], step: number): MultiLineString {
  return { type: "MultiLineString", coordinates: rows.map((row) => { let x = 0, y = 0; const line: [number, number][] = []; for (let i = 0; i < row.length; i += 2) { x += row[i]!; y += row[i + 1]!; line.push([x * step, y * step]); } return line; }) };
}
function once(url: string, use: (body: never) => void): Promise<unknown> {
  let p = asked.get(url);
  if (!p) {
    p = fetch(url).then((r) => { if (!r.ok) throw new Error(url); return r.json(); }).then((body) => use(body as never));
    asked.set(url, p);
    // Forget a failure, so the next map on screen asks again.
    p.catch(() => asked.delete(url));
  }
  return p;
}
const outline = (which: Which) => once(`/data/land-${which === "low" ? "110m" : "50m"}.json`, (t: Topology<{ land: GeometryCollection }>) => { land[which] = { land: feature(t, t.objects.land), borders: borders?.[which] ?? null }; });
const rest = () => once("/data/globe.json", (g: Record<Which, Lines> & { names: GlobeNames }) => {
  const read = (l: Lines): Borders => ({ both: unpack(l.both, l.step), general: unpack(l.general, l.step), india: unpack(l.india, l.step) });
  borders = { low: read(g.low), high: read(g.high) }; land.names = g.names;
  for (const w of ["low", "high"] as const) if (land[w]) land[w].borders = borders[w];
});
/** Loads it all and calls `drawn` as each part arrives. The map draws without any that don't. */
export async function loadLand(drawn: () => void): Promise<void> {
  const more = rest().then(drawn, () => undefined);
  await outline("low").then(drawn, () => undefined);
  await more;
  const saving = (navigator as { connection?: { saveData?: boolean } }).connection?.saveData;
  if (!saving) await outline("high").then(drawn, () => undefined);
}
/** Starts the outlines loading before a map is on screen. */
export function prefetchMap(): void { void loadLand(() => undefined); }
