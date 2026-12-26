// Writes dist/sw.js with the list of files this build made. Run after `vite build`.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

const dist = fileURLToPath(new URL("../dist", import.meta.url));
const all = readdirSync(dist, { recursive: true, withFileTypes: true }).filter((d) => d.isFile()).map((d) => "/" + relative(dist, join(d.parentPath, d.name)).split(sep).join("/"));
// index.html is kept as "/": its own address redirects there, and a saved redirect can't open a page. The launch page is for newcomers and isn't kept. Font subsets for scripts a reader may never see are fetched when needed instead, and so are the 3D planes, the land under the sky view, the close-up map tiles and satellite pictures, which the worker keeps once seen.
const files = all.filter((f) => f !== "/index.html" && f !== "/sw.js" && f !== "/_headers" && !/^\/(planes|sky)\//.test(f) && !/^\/data\/(map\/[46]|satellite)\/|^\/data\/countries/.test(f) && !/^\/(early[-/]|move\.html)|^\/assets\/(early-access|story)-/.test(f) && !/(cyrillic|greek|vietnamese|latin-ext).*\.woff2$/.test(f)).sort();
const hash = createHash("sha256");
for (const f of ["/index.html", ...files]) hash.update(f).update(readFileSync(join(dist, f)));
// Close-up tiles and satellite pictures are kept apart from the app's own files, so a new version of the app doesn't throw them away.
const made = createHash("sha256"), basemap = fileURLToPath(new URL("../basemap", import.meta.url));
for (const f of ["map.pack.br", "countries.json", ...readdirSync(join(basemap, "satellite")).sort().map((x) => `satellite/${x}`)]) made.update(readFileSync(join(basemap, f)));
const tiles = made.digest("hex").slice(0, 12);
const script = readFileSync(new URL("./sw-template.js", import.meta.url), "utf8").replace("__VERSION__", hash.digest("hex").slice(0, 12)).replace("__TILES__", tiles).replace("__FILES__", JSON.stringify(["/", ...files]));
if (/__[A-Z]+__/.test(script)) throw new Error("sw-template.js has a blank that wasn't filled in");
writeFileSync(join(dist, "sw.js"), script);
console.log(`sw.js: ${files.length} files`);
