// Makes the files behind the web app's detailed map from Natural Earth (public domain, no credit required).
//   cd tools/basemap && npm install && node build.mjs [folder with the downloads]
// Writes web/basemap/map.pack.br (the tiles and place names, unpacked by web/scripts/build-data.mjs) and
// web/basemap/globe.json (borders and names for the globe) and countries.json (which country a place is in). All are committed, so building the site downloads nothing.
//
// A tile holds lines and shapes in whole numbers on a 4096 grid, each point written as the step from the last one.
// The coastline isn't stored: the page draws it along the land's edge, leaving out where a tile cuts the land.
import GeoJSONVT from "geojson-vt";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { brotliCompressSync, constants, gzipSync } from "node:zlib";

const VERSION = "v5.1.2", FROM = `https://raw.githubusercontent.com/nvkelso/natural-earth-vector/${VERSION}/geojson`;
const cache = process.argv[2] ?? fileURLToPath(new URL("./downloads", import.meta.url));
const out = new URL("../../web/basemap/", import.meta.url);
mkdirSync(cache, { recursive: true }); mkdirSync(out, { recursive: true });

async function get(name) {
  const file = `${cache}/${name}.geojson`;
  if (!existsSync(file)) {
    const r = await fetch(`${FROM}/${name}.geojson`);
    if (!r.ok) throw new Error(`${name}: ${r.status}`);
    writeFileSync(file, await r.text());
  }
  return JSON.parse(readFileSync(file, "utf8")).features.filter((f) => f.geometry).map((f) => ({ ...f, properties: Object.fromEntries(Object.entries(f.properties).map(([k, v]) => [k.toLowerCase(), v])) }));
}

// --- Borders ----------------------------------------------------------------------------------------------------
// Natural Earth says how each line is seen from a country. Two views are kept: the general one, with lines in dispute
// dashed, and India's, which is the one maps shown in India have to follow.
const SOLID = "International boundary (verify)";
function borders(lines, claims) {
  const both = [], general = [], india = [];
  for (const f of lines) {
    const p = f.properties, seen = p.fclass_in ?? p.featurecla, line = { type: "Feature", properties: {}, geometry: f.geometry };
    if (/Lease|Overlay|Unrecognized/.test(p.featurecla)) continue;
    const plain = p.featurecla === SOLID, forIndia = seen === SOLID || (p.fclass_in == null);
    if (plain && forIndia) both.push(line);
    else { general.push(line); if (forIndia || seen === "Map unit boundary") india.push(line); }
  }
  for (const f of claims) if (f.properties.fclass_in === SOLID) india.push({ type: "Feature", properties: {}, geometry: f.geometry });
  return { both, general, india };
}

// --- Tiles ------------------------------------------------------------------------------------------------------
const EXTENT = 4096;
const upTo = (z, key = "min_zoom") => (f) => (f.properties[key] ?? 0) <= z;
const [land10, islands, lakes10, rivers, urban, ice10, lines10, claims10, states, roads] = await Promise.all(["ne_10m_land", "ne_10m_minor_islands", "ne_10m_lakes", "ne_10m_rivers_lake_centerlines", "ne_10m_urban_areas", "ne_10m_glaciated_areas", "ne_10m_admin_0_boundary_lines_land", "ne_10m_admin_0_boundary_lines_disputed_areas", "ne_10m_admin_1_states_provinces_lines", "ne_10m_roads"].map(get));
const [land50, lakes50, ice50, lines50, claims50, lines110] = await Promise.all(["ne_50m_land", "ne_50m_lakes", "ne_50m_glaciated_areas", "ne_50m_admin_0_boundary_lines_land", "ne_50m_admin_0_boundary_lines_disputed_areas", "ne_110m_admin_0_boundary_lines_land"].map(get));
const b10 = borders(lines10, claims10), b50 = borders(lines50, claims50), b110 = borders(lines110, claims50);
const state = states.filter((f) => !/meta|statistical|indicator|Unrecognized/.test(f.properties.featurecla) || /^(US|CA|CN|AU)/.test(f.properties.adm0_a3));
const road = roads.filter((f) => !/Ferry|Track/.test(f.properties.type));

/** The layers of each tile level, and how much a line may be simplified (in steps of the 4096 grid). */
const LEVELS = [
  { z: 0, tolerance: 3, layers: { land: land50, ice: ice50, lake: lakes50.filter(upTo(2)), border: b50.both, general: b50.general, india: b50.india } },
  { z: 2, tolerance: 4, layers: { land: land10, ice: ice10.filter(upTo(4)), lake: lakes10.filter(upTo(4)), river: rivers.filter(upTo(4)), state: state.filter(upTo(4)), border: b10.both, general: b10.general, india: b10.india } },
  { z: 4, tolerance: 4, layers: { land: [...land10, ...islands], ice: ice10, lake: lakes10.filter(upTo(6)), urban: urban.filter(upTo(6)), river: rivers.filter(upTo(6)), road: road.filter((f) => upTo(4)(f) && /Highway|Beltway/.test(f.properties.type)), state: state.filter(upTo(8)), border: b10.both, general: b10.general, india: b10.india } },
  { z: 6, tolerance: 3, layers: { land: [...land10, ...islands], ice: ice10, lake: lakes10, urban, river: rivers, road: road.filter(upTo(7)), state, border: b10.both, general: b10.general, india: b10.india } },
];
const KEY = { land: "l", ice: "i", lake: "w", urban: "u", river: "r", road: "d", state: "s", border: "b", general: "g", india: "n" };
const FILLED = new Set(["land", "ice", "lake", "urban"]);

function steps(ring) {
  const o = []; let px = 0, py = 0;
  for (const [x, y] of ring) { const a = Math.round(x), b = Math.round(y); if (o.length && a === px && b === py) continue; o.push(a - px, b - py); px = a; py = b; }
  return o;
}
const files = {}, have = {};
for (const { z, tolerance, layers } of LEVELS) {
  const n = 2 ** z, index = {};
  for (const [name, features] of Object.entries(layers)) index[name] = new GeoJSONVT({ type: "FeatureCollection", features: features.map((f) => ({ type: "Feature", properties: {}, geometry: f.geometry })) }, { maxZoom: z + 1 /* the last level isn't simplified */, indexMaxZoom: z, indexMaxPoints: 0, tolerance, extent: EXTENT, buffer: 48 });
  have[z] = []; let bytes = 0; const by = {};
  for (let y = 0; y < n; y++) for (let x = 0; x < n; x++) {
    const tile = {};
    for (const name of Object.keys(layers)) {
      const t = index[name].getTile(z, x, y), rows = [];
      for (const f of t?.features ?? []) for (const ring of f.geometry) { const s = steps(ring); if (s.length >= (FILLED.has(name) ? 6 : 4)) rows.push(s); }
      if (rows.length) { tile[KEY[name]] = rows; by[name] = (by[name] ?? 0) + JSON.stringify(rows).length; }
    }
    if (!Object.keys(tile).length) continue;
    have[z].push(y * n + x); files[`${z}/${x}-${y}.json`] = tile; bytes += JSON.stringify(tile).length;
  }
  console.log(`level ${z}: ${have[z].length} tiles, ${(bytes / 1e6).toFixed(2)} MB`, Object.entries(by).map(([k, v]) => `${k} ${(v / 1e6).toFixed(2)}`).join(", "));
}

// --- Names ------------------------------------------------------------------------------------------------------
// [name, lon, lat, zoom it appears at, rank]: the lower the rank, the sooner it wins its place.
const round = (n, d = 3) => Number(n.toFixed(d));
const [countries, marine, admin1, cities] = await Promise.all(["ne_10m_admin_0_countries", "ne_10m_geography_marine_polys", "ne_10m_admin_1_label_points_details", "ne_10m_populated_places"].map(get));
const title = (s) => (s === s.toUpperCase() ? s.toLowerCase().replace(/(^|[\s-])\p{L}/gu, (c) => c.toUpperCase()) : s);
const middle = (g) => {
  // The middle of the largest part, by the box around it: good enough for the name of a sea.
  const parts = (g.type === "Polygon" ? [g.coordinates] : g.coordinates).map(([ring]) => { const xs = ring.map((c) => c[0]), ys = ring.map((c) => c[1]); return [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)]; });
  const [a, b, c, d] = parts.sort((p, q) => (q[1] - q[0]) * (q[3] - q[2]) - (p[1] - p[0]) * (p[3] - p[2]))[0];
  return [(a + b) / 2, (c + d) / 2];
};
const OCEANS = { "North Atlantic Ocean": [-40, 32], "South Atlantic Ocean": [-15, -25], "North Pacific Ocean": [-165, 28], "South Pacific Ocean": [-130, -28], "Indian Ocean": [78, -22], "Arctic Ocean": [-160, 78], "Southern Ocean": [60, -62] };
/** Rough square kilometres of a shape, holes and all: only to decide how soon a state is named. */
const area = (g) => (g.type === "Polygon" ? [g.coordinates] : g.coordinates).reduce((sum, [ring]) => { let a = 0; for (let i = 1; i < ring.length; i++) { const [x0, y0] = ring[i - 1], [x1, y1] = ring[i]; a += (x1 - x0) * Math.cos(((y0 + y1) / 2) * Math.PI / 180) * ((y0 + y1) / 2); } return sum + Math.abs(a) * 111.2 ** 2; }, 0);
const areas = new Map((await get("ne_10m_admin_1_states_provinces")).map((f) => [f.properties.adm1_code, area(f.geometry)]));
/** The zoom at which a state is about 90 pixels across. */
const stateZoom = (p) => { const a = areas.get(p.adm1_code); return a ? round(Math.max(4, Math.min(9, Math.log2((90 * 40075) / (256 * Math.sqrt(a))))), 1) : 8; };
const names = {
  country: countries.filter((f) => !/Siachen|Baikonur|Baykonur|Akrotiri|Dhekelia|USNB|Bir Tawil|Glacier|Is\.? \(|Bank|Reef|Scarborough|Spratly|Southern Patagonian|Brazilian Island/.test(f.properties.name)).map(({ properties: p }) => [/\./.test(p.name) ? p.name_long : p.name, round(p.label_x), round(p.label_y), round(Math.max(1, p.min_label), 1), p.labelrank]),
  sea: marine.filter((f) => f.properties.name && f.properties.scalerank <= 5).map(({ properties: p, geometry }) => { const name = title(p.name), at = OCEANS[name] ?? middle(geometry); return [name, round(at[0], 2), round(at[1], 2), OCEANS[name] ? 1 : round(Math.max(2.4, p.min_label ?? 3), 1), p.scalerank]; }),
  // Two parts of Kashmir are left unnamed, since whose they are is in dispute.
  state: admin1.filter((f) => f.properties.name && !/Azad Kashmir|Gilgit|Northern Areas|F\.?A\.?T\.?A|^Daman and Diu$/i.test(f.properties.name)).map(({ properties: p, geometry: g }) => [p.name_en ?? p.name, round(g.coordinates[0], 2), round(g.coordinates[1], 2), stateZoom(p), p.labelrank]),
  city: cities.map(({ properties: p, geometry: g }) => [(p.name_en ?? p.name).replace(/\s+/g, " "), round(g.coordinates[0]), round(g.coordinates[1]), round(p.min_zoom, 1), p.scalerank, p.adm0cap ? 1 : 0]),
};
// The app's own airports. Natural Earth ranks the large ones, which appear first.
const ranked = new Map((await get("ne_10m_airports")).map((f) => [f.properties.iata_code, f.properties.scalerank]));
names.airport = JSON.parse(readFileSync(new URL("../../Contrail/Resources/airports.json", import.meta.url), "utf8")).filter((a) => a.i).map((a) => { const r = ranked.get(a.i); return [a.i, round(a.lo), round(a.la), r === undefined ? 8 : round(4.8 + Math.max(0, r - 2) * 0.35, 1), r ?? 10]; });
for (const k of Object.keys(names)) names[k].sort((a, b) => a[3] - b[3] || a[4] - b[4]);
files["names.json"] = names;

/** Which tiles there are, a bit each, so the page never asks for a stretch of open sea. */
const bits = Object.fromEntries(Object.entries(have).map(([z, ids]) => { const b = new Uint8Array(Math.max(1, 4 ** z / 8)); for (const i of ids) b[i >> 3] |= 1 << (i & 7); return [z, Buffer.from(b).toString("base64")]; }));
files["index.json"] = { from: `Natural Earth ${VERSION}, public domain`, extent: EXTENT, tiles: bits };

// --- The globe --------------------------------------------------------------------------------------------------
const lines = (features, step) => features.flatMap((f) => (f.geometry.type === "LineString" ? [f.geometry.coordinates] : f.geometry.coordinates)).map((l) => steps(l.map(([x, y]) => [x / step, y / step]))).filter((l) => l.length >= 4);
const set = (b, step) => ({ step, both: lines(b.both, step), general: lines(b.general, step), india: lines(b.india, step) });
const globe = { low: set(b110, 0.05), high: set(b50, 0.01), names: { country: names.country.filter((c) => c[3] <= 5), sea: names.sea.filter((c) => c[3] <= 3), city: names.city.filter((c) => c[3] <= 4.7) } };

// --- Countries, for "Show where I am" --------------------------------------------------------------------------
// The page finds the country itself, so a position never leaves the device. India's own view of India, Pakistan and
// China goes with its borders above.
/** Douglas and Peucker: keeps the points that matter. A closed ring is split at its far side first. */
function thin(ring, tolerance) {
  const keep = new Uint8Array(ring.length), last = ring.length - 1;
  let far = 0, best = -1;
  ring.forEach(([x, y], i) => { const d = Math.hypot(x - ring[0][0], y - ring[0][1]); if (d > best) { best = d; far = i; } });
  keep[0] = keep[far] = keep[last] = 1;
  const stack = [[0, far], [far, last]];
  while (stack.length) {
    const [a, b] = stack.pop(), [ax, ay] = ring[a], [bx, by] = ring[b], dx = bx - ax, dy = by - ay, len = dx * dx + dy * dy;
    let worst = tolerance, at = -1;
    for (let i = a + 1; i < b; i++) { const [x, y] = ring[i], t = len ? Math.max(0, Math.min(1, ((x - ax) * dx + (y - ay) * dy) / len)) : 0, d = Math.hypot(x - ax - t * dx, y - ay - t * dy); if (d > worst) { worst = d; at = i; } }
    if (at > 0) { keep[at] = 1; stack.push([a, at], [at, b]); }
  }
  return ring.filter((_, i) => keep[i]);
}
const outline = (f) => ({ name: /\./.test(f.properties.name) ? f.properties.name_long : f.properties.name, parts: (f.geometry.type === "Polygon" ? [f.geometry.coordinates] : f.geometry.coordinates).map((rings) => rings.map((r) => { const t = thin(r, 0.02); /* An island too small to thin keeps every point. */ return t.length > 3 ? t : r; }).map((r) => steps(r.map(([x, y]) => [x / 0.01, y / 0.01]))).filter((r) => r.length >= 8)).filter((rings) => rings.length) });
const [world, seenFromIndia] = await Promise.all(["ne_50m_admin_0_countries", "ne_10m_admin_0_countries_ind"].map(get));
const land = { step: 0.01, countries: world.filter((f) => !/Siachen/.test(f.properties.name)).map(outline), india: seenFromIndia.filter((f) => /^(India|Pakistan|China)$/.test(f.properties.name)).map(outline) };
writeFileSync(new URL("countries.json", out), JSON.stringify(land));
console.log(`countries ${land.countries.length}, ${JSON.stringify(land).length}, gz ${gzipSync(JSON.stringify(land)).length}`);

const text = Buffer.from(JSON.stringify(files)), pack = brotliCompressSync(text, { params: { [constants.BROTLI_PARAM_QUALITY]: 11, [constants.BROTLI_PARAM_LGWIN]: 24, [constants.BROTLI_PARAM_SIZE_HINT]: text.length } });
writeFileSync(new URL("map.pack.br", out), pack);
writeFileSync(new URL("globe.json", out), JSON.stringify(globe));
const big = Object.entries(files).map(([k, v]) => [k, JSON.stringify(v).length, gzipSync(JSON.stringify(v)).length]).sort((a, b) => b[2] - a[2]).slice(0, 8);
console.log(`pack ${(pack.length / 1e6).toFixed(2)} MB, globe.json ${JSON.stringify(globe).length}, gz ${gzipSync(JSON.stringify(globe)).length}`, Object.entries(names).map(([k, v]) => `${k} ${v.length}`).join(", "), "\nlargest", big);
