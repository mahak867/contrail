// Copies the data the pages load into public/data: the app's own airport list, Natural Earth coastlines (public domain,
// through the world-atlas package), and the globe's borders and the detailed map's tiles, which tools/basemap makes
// from Natural Earth, and NASA's pictures for the satellite view. Run by `npm run build`; the output is not committed.
import { copyFileSync, cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { brotliDecompressSync } from "node:zlib";

const here = (p) => new URL(p, import.meta.url);
rmSync(here("../public/data"), { recursive: true, force: true });
mkdirSync(here("../public/data"), { recursive: true });
copyFileSync(here("../../Contrail/Resources/airports.json"), here("../public/data/airports.json"));
for (const f of ["land-110m", "land-50m"]) copyFileSync(here(`../node_modules/world-atlas/${f}.json`), here(`../public/data/${f}.json`));
copyFileSync(here("../basemap/globe.json"), here("../public/data/globe.json"));
copyFileSync(here("../basemap/countries.json"), here("../public/data/countries.json"));
cpSync(here("../basemap/satellite"), here("../public/data/satellite"), { recursive: true });
const pack = JSON.parse(brotliDecompressSync(readFileSync(here("../basemap/map.pack.br"))).toString("utf8"));
for (const level of [0, 2, 4, 6]) mkdirSync(here(`../public/data/map/${level}`), { recursive: true });
for (const [name, content] of Object.entries(pack)) writeFileSync(here(`../public/data/map/${name}`), JSON.stringify(content));
console.log("data ready");
