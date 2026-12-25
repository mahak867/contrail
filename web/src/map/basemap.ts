// The detailed map's files, made from Natural Earth by tools/basemap and served with the app: no map service, no key.
// Tiles are fetched as they come into view and kept as ready-to-draw paths.
export const EXTENT = 4096;
/** Land, ice, lakes and towns are filled; the rest are lines. `coast` is the land's edge without the tile's own. */
export type Layer = "land" | "ice" | "lake" | "urban" | "river" | "road" | "state" | "border" | "general" | "india" | "coast";
export type Tile = Partial<Record<Layer, Path2D>>;
type Raw = Partial<Record<"l" | "i" | "w" | "u" | "r" | "d" | "s" | "b" | "g" | "n", number[][]>>;
const LAYERS: [keyof Raw, Layer][] = [["l", "land"], ["i", "ice"], ["w", "lake"], ["u", "urban"], ["r", "river"], ["d", "road"], ["s", "state"], ["b", "border"], ["g", "general"], ["n", "india"]];
const FILLED = new Set<Layer>(["land", "ice", "lake", "urban"]);

/** name, lon, lat, zoom it appears at, rank, and 1 for a capital. */
export type Name = [name: string, lon: number, lat: number, zoom: number, rank: number, capital?: number];
export interface Names { country: Name[]; sea: Name[]; state: Name[]; /** The largest cities, which come before states. */ big: Name[]; city: Name[]; airport: Name[] }

/** Whether the step between two points runs along a cut (the tile's edge, the date line or the bottom of the map)
 *  rather than along a shore. */
export function isCut(ax: number, ay: number, bx: number, by: number, z: number, x: number, y: number): boolean {
  const n = 2 ** z, same = (a: number, b: number, at: number) => a === at && b === at;
  return same(ax, bx, -48) || same(ax, bx, EXTENT + 48) || same(ay, by, -48) || same(ay, by, EXTENT + 48)
    || (x === 0 && same(ax, bx, 0)) || (x === n - 1 && same(ax, bx, EXTENT)) || (y === n - 1 && ay >= EXTENT && by >= EXTENT);
}
function toTile(raw: Raw, z: number, x: number, y: number): Tile {
  const tile: Tile = {};
  for (const [key, layer] of LAYERS) {
    const rows = raw[key];
    if (!rows) continue;
    const path = new Path2D(), coast = layer === "land" ? new Path2D() : null;
    for (const row of rows) {
      let px = 0, py = 0, open = false;
      for (let i = 0; i < row.length; i += 2) {
        const nx = px + row[i]!, ny = py + row[i + 1]!;
        if (i) path.lineTo(nx, ny); else path.moveTo(nx, ny);
        if (coast && i) { if (isCut(px, py, nx, ny, z, x, y)) open = false; else { if (!open) coast.moveTo(px, py); coast.lineTo(nx, ny); open = true; } }
        px = nx; py = ny;
      }
      if (FILLED.has(layer)) path.closePath();
    }
    tile[layer] = path;
    if (coast) tile.coast = coast;
  }
  return tile;
}

let index: Record<string, Uint8Array> | null = null, starting: Promise<void> | null = null;
export let names: Names | null = null;
const tiles = new Map<string, Tile | "asked">(), waiting = new Map<string, () => void>();
const misses = new Map<string, number>();
const MOST = 400;

async function json<T>(path: string): Promise<T> {
  const r = await fetch(`/data/map/${path}`);
  if (!r.ok) throw new Error(path);
  return r.json() as Promise<T>;
}
let naming = false;
/** Tries again by itself, less and less often, until the names are here. */
export function loadNames(drawn: () => void, wait = 5_000): void {
  if (names || (naming && wait === 5_000)) return;
  naming = true;
  json<Omit<Names, "big">>("names.json").then((n) => { names = { ...n, big: n.city.filter((c) => c[4] <= 1 || c[5]), city: n.city.filter((c) => c[4] > 1 && !c[5]) }; naming = false; drawn(); }, () => { setTimeout(() => loadNames(drawn, Math.min(wait * 2, 60_000)), wait); });
}
/** Loads what every view of the map needs, and calls `drawn` as each part arrives. Rejects when the map can't start. */
export function startMap(drawn: () => void): Promise<void> {
  starting ??= json<{ tiles: Record<string, string> }>("index.json").then((i) => { index = Object.fromEntries(Object.entries(i.tiles).map(([z, b]) => [z, Uint8Array.from(atob(b), (c) => c.charCodeAt(0))])); });
  starting.catch(() => { starting = null; });
  return starting.then(() => { loadNames(drawn); drawn(); });
}
/** Whether a tile has anything on it. Open sea has none, and is never asked for. */
export const hasTile = (z: number, x: number, y: number): boolean => { const i = y * 2 ** z + x; return Boolean(index?.[z] && index[z][i >> 3]! & (1 << (i & 7))); };
/** The tile if it is here. If not, it is asked for, and `drawn` is called when it arrives. */
export function getTile(z: number, x: number, y: number, drawn: () => void): Tile | null {
  const key = `${z}/${x}-${y}`, t = tiles.get(key);
  if (t && t !== "asked") { tiles.delete(key); tiles.set(key, t); return t; }
  waiting.set(key, drawn);
  if (!t) {
    tiles.set(key, "asked");
    json<Raw>(`${key}.json`).then((raw) => {
      tiles.set(key, toTile(raw, z, x, y)); misses.delete(key);
      // The ones seen longest ago go first; the whole-world ones stay.
      for (const [k, v] of tiles) { if (tiles.size <= MOST) break; if (v !== "asked" && !/^[02]\//.test(k)) tiles.delete(k); }
      waiting.get(key)?.(); waiting.delete(key);
    }, () => {
      // Drawn again after a moment, which asks again if the tile is still in view: less and less often while offline.
      const n = (misses.get(key) ?? 0) + 1; misses.set(key, n);
      setTimeout(() => { tiles.delete(key); waiting.get(key)?.(); waiting.delete(key); }, Math.min(60_000, 2_500 * 2 ** n));
    });
  }
  return null;
}
/** The nearest wider tile already here, to show until the right one arrives. */
export function widerTile(z: number, x: number, y: number): { z: number; x: number; y: number; tile: Tile } | null {
  for (let up = z - 2; up >= 0; up -= 2) { const s = 2 ** (z - up), px = Math.floor(x / s), py = Math.floor(y / s), t = tiles.get(`${up}/${px}-${py}`); if (t && t !== "asked") return { z: up, x: px, y: py, tile: t }; }
  return null;
}
