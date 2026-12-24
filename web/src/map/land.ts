// Country outlines from Natural Earth (public domain), served with the app. The small file draws while the globe
// moves and until the detailed one is here.
import { feature, mesh } from "topojson-client";
import type { GeometryCollection, Topology } from "topojson-specification";
import type { Land } from "./paint";

export const land: { low: Land | null; high: Land | null } = { low: null, high: null };
const asked = new Map<string, Promise<void>>();

function load(which: "low" | "high"): Promise<void> {
  const url = `/data/countries-${which === "low" ? "110m" : "50m"}.json`;
  let p = asked.get(url);
  if (!p) {
    p = fetch(url).then((r) => { if (!r.ok) throw new Error("land"); return r.json() as Promise<Topology<{ countries: GeometryCollection; land: GeometryCollection }>>; })
      .then((t) => { land[which] = { land: feature(t, t.objects.land), borders: mesh(t, t.objects.countries, (a, b) => a !== b) }; });
    asked.set(url, p);
    // Forget a failure, so the next map on screen asks again.
    p.catch(() => asked.delete(url));
  }
  return p;
}
/** Loads both outlines and calls `drawn` as each arrives. The map draws without them if they don't. */
export async function loadLand(drawn: () => void): Promise<void> {
  await load("low").then(drawn, () => undefined);
  const saving = (navigator as { connection?: { saveData?: boolean } }).connection?.saveData;
  if (!saving) await load("high").then(drawn, () => undefined);
}
/** Starts the outlines loading before a map is on screen. */
export function prefetchMap(): void { void loadLand(() => undefined); }
