// Copies the data the pages load into public/data: the app's own airport list, and Natural Earth coastlines and
// borders (public domain, through the world-atlas package). Run by `npm run build`; the output is not committed.
import { copyFileSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";

const here = (p) => new URL(p, import.meta.url);
mkdirSync(here("../public/data"), { recursive: true });
copyFileSync(here("../../Contrail/Resources/airports.json"), here("../public/data/airports.json"));
for (const f of ["countries-110m", "countries-50m"]) {
  const topo = JSON.parse(readFileSync(here(`../node_modules/world-atlas/${f}.json`), "utf8"));
  // Names and ids aren't used, and dropping them keeps the download small.
  for (const g of topo.objects.countries.geometries) { delete g.properties; delete g.id; }
  writeFileSync(here(`../public/data/${f}.json`), JSON.stringify(topo));
}
console.log("data ready");
