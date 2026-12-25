// "Show where I am": the position stays in this page's memory, and the country is found here from the app's own
// outlines. Nothing about it is saved, sent, or put in a link.
import { distanceKm, type Coord } from "../core/geo";
import { createStore } from "../store/store";
import { wrapLon } from "./logic";

export type Trouble = "denied" | "unavailable" | "timeout" | "unsupported";
export const TROUBLE: Record<Trouble, string> = {
  denied: "Location is off for this site, so there's no dot. You can allow it in your browser's settings. The globe works without it.",
  unavailable: "Your browser couldn't work out where you are. You can try again.",
  timeout: "Finding you took too long. You can try again near a window.",
  unsupported: "This browser can't share a location here. The globe works without it.",
};
export interface Me extends Coord { /** Metres either way. */ within: number }
export const where = createStore<{ me: Me | null; finding: boolean; trouble: Trouble | null; /** "You're in India", null until looked up. */ place: string | null }>({ me: null, finding: false, trouble: null, place: null });

type Ring = [number, number][];
export interface Country { name: string; parts: Ring[][] }
interface Stored { step: number; countries: { name: string; parts: number[][][] }[]; india: { name: string; parts: number[][][] }[] }
/** The outlines as places. With `indian`, India and its neighbours are as India draws them. */
export function readCountries(d: Stored, indian: boolean): Country[] {
  const ring = (row: number[]): Ring => { let x = 0, y = 0; const out: Ring = []; for (let i = 0; i < row.length; i += 2) { x += row[i]!; y += row[i + 1]!; out.push([x * d.step, y * d.step]); } return out; };
  const own = new Set(indian ? d.india.map((c) => c.name) : []);
  return [...d.countries.filter((c) => !own.has(c.name)), ...(indian ? d.india : [])].map((c) => ({ name: c.name, parts: c.parts.map((p) => p.map(ring)) }));
}
const inside = (r: Ring, x: number, y: number): boolean => { let hit = false; for (let i = 0, j = r.length - 1; i < r.length; j = i++) { const [ax, ay] = r[i]!, [bx, by] = r[j]!; if (ay > y !== by > y && x < ((bx - ax) * (y - ay)) / (by - ay) + ax) hit = !hit; } return hit; };
/** Kilometres from a place to the nearest shore or border of a ring, flat enough for short distances. */
function toRing(r: Ring, p: Coord): number {
  const wide = Math.cos((p.lat * Math.PI) / 180) * 111.2; let best = Infinity;
  for (let i = 1; i < r.length; i++) {
    const ax = wrapLon(r[i - 1]![0] - p.lon) * wide, ay = (r[i - 1]![1] - p.lat) * 111.2, bx = wrapLon(r[i]![0] - p.lon) * wide, by = (r[i]![1] - p.lat) * 111.2;
    if (Math.abs(ax - bx) > 10_000) continue;
    const dx = bx - ax, dy = by - ay, len = dx * dx + dy * dy, t = len ? Math.max(0, Math.min(1, -(ax * dx + ay * dy) / len)) : 0;
    best = Math.min(best, Math.hypot(ax + t * dx, ay + t * dy));
  }
  return best;
}
const NEAR = 40;
export interface At { country: Country; part: number; /** Within the outline, not only close to it. */ inside: boolean }
/** The country a place is in, or the nearest one a little way off, and the part of it; null is out at sea. */
export function countryAt(p: Coord, all: Country[]): At | null {
  for (const country of all) for (let i = 0; i < country.parts.length; i++) { const [out, ...holes] = country.parts[i]!; if (inside(out!, p.lon, p.lat) && !holes.some((h) => inside(h, p.lon, p.lat))) return { country, part: i, inside: true }; }
  return nearest(p, all, NEAR);
}
/** The country whose outline comes closest, within so many kilometres. */
function nearest(p: Coord, all: Country[], near: number): At | null {
  let best: At | null = null;
  for (const country of all) for (let i = 0; i < country.parts.length; i++) {
    const ring = country.parts[i]![0]!;
    // Most outlines are nowhere near: a quick look at their first points and size settles that.
    if (!ring.some(([x, y], n) => n % 4 === 0 && Math.abs(y - p.lat) < 6 && Math.abs(wrapLon(x - p.lon)) < 12)) continue;
    const d = toRing(ring, p);
    if (d < near) { near = d; best = { country, part: i, inside: false }; }
  }
  return best;
}
interface Field { country: string; city: string; lat: number; lon: number }
/** Places with their own airport that the outlines leave out. */
const UNDRAWN = new Set(["Gibraltar"]);
/** What to tell the person. It names a country only when the position and the outlines are both good enough to. */
export function placeWords(p: Me, at: At | null, all: Country[], airports: Field[]): string {
  let field: Field | null = null, far = 60;
  for (const a of airports) { if (Math.abs(a.lat - p.lat) > 0.6) continue; const d = distanceKm(a, p); if (d < far) { far = d; field = a; } }
  if (field && far < 8 && UNDRAWN.has(field.country)) return `You're near ${field.country}`;
  if (at?.inside) return `You're ${nearest(p, all.filter((c) => c !== at.country), Math.min(200, Math.max(2, p.within / 1000))) ? "near" : "in"} ${at.country.name}`;
  if (field) return `You're near ${field.city}`;
  return at ? `You're near ${at.country.name}` : "You're at sea";
}
/** Places round the edge of a country to frame: the part someone is in, and every part within reach of those. Far
 *  territories stay out, so France isn't framed with Guiana. */
export function framePoints(c: Country, part: number, reach = 500): Coord[] {
  const rough = c.parts.map(([r]) => r!.filter((_, i) => i % Math.max(1, Math.floor(r!.length / 40)) === 0).map(([lon, lat]) => ({ lat, lon })));
  const taken = new Set([part]), queue = [part];
  while (queue.length) {
    const from = rough[queue.pop()!]!;
    rough.forEach((to, i) => { if (!taken.has(i) && to.some((a) => from.some((b) => Math.abs(a.lat - b.lat) < reach / 111 && distanceKm(a, b) < reach))) { taken.add(i); queue.push(i); } });
  }
  return [...taken].flatMap((i) => rough[i]!);
}
let asked: Promise<Stored> | null = null;
export function loadCountries(): Promise<Stored> {
  asked ??= fetch("/data/countries.json").then((r) => { if (!r.ok) throw new Error("countries"); return r.json() as Promise<Stored>; });
  asked.catch(() => { asked = null; });
  return asked;
}

let turn = 0;
/** Asks the browser where the person is. Only ever called by their press of the button. */
export function find(): Promise<Me | null> {
  return new Promise((done) => {
    const mine = ++turn, no = (trouble: Trouble) => { if (mine === turn) where.set({ finding: false, trouble }); done(null); };
    if (!navigator.geolocation) { no("unsupported"); return; }
    where.set({ finding: true, trouble: null });
    // Some browsers never answer when their question is ignored: the button comes back, and a late yes still counts.
    setTimeout(() => { if (mine === turn && where.get().finding) where.set({ finding: false }); }, 60_000);
    navigator.geolocation.getCurrentPosition(
      ({ coords: c }) => { if (mine !== turn) { done(null); return; } const me = { lat: c.latitude, lon: c.longitude, within: c.accuracy }; where.set({ me, finding: false, trouble: null, place: null }); done(me); },
      (e) => no(e.code === 1 ? "denied" : e.code === 3 ? "timeout" : "unavailable"),
      { enableHighAccuracy: false, timeout: 15_000, maximumAge: 120_000 },
    );
  });
}
/** Takes the dot away, and an answer still on its way with it. */
export const forget = (): void => { turn++; where.set({ me: null, finding: false, trouble: null, place: null }); };

const OLD_NAMES: Record<string, string> = { "Asia/Calcutta": "Asia/Kolkata", "Asia/Katmandu": "Asia/Kathmandu", "Asia/Rangoon": "Asia/Yangon", "Asia/Saigon": "Asia/Ho_Chi_Minh", "Europe/Kiev": "Europe/Kyiv", "America/Buenos_Aires": "America/Argentina/Buenos_Aires" };
const plain = (z: string) => OLD_NAMES[z] ?? z;
/** The longitude to face before anyone says where they are: the middle of the airports that keep this device's time. */
export function facing(zone: string, airports: { tz: string; lat: number; lon: number }[]): number {
  let x = 0, y = 0;
  for (const a of airports) if (plain(a.tz) === plain(zone)) { x += Math.cos((a.lon * Math.PI) / 180); y += Math.sin((a.lon * Math.PI) / 180); }
  return x || y ? (Math.atan2(y, x) * 180) / Math.PI : 15;
}
