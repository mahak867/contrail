// Writes dist/sw.js with the list of files this build made. Run after `vite build`.
import { createHash } from "node:crypto";
import { readdirSync, readFileSync, writeFileSync } from "node:fs";
import { join, relative, sep } from "node:path";
import { fileURLToPath } from "node:url";

const dist = fileURLToPath(new URL("../dist", import.meta.url));
const all = readdirSync(dist, { recursive: true, withFileTypes: true }).filter((d) => d.isFile()).map((d) => "/" + relative(dist, join(d.parentPath, d.name)).split(sep).join("/"));
// Font subsets for scripts a reader may never see are fetched when needed instead.
const files = all.filter((f) => f !== "/sw.js" && f !== "/_headers" && !/(cyrillic|greek|vietnamese|latin-ext).*\.woff2$/.test(f)).sort();
const hash = createHash("sha256");
for (const f of files) hash.update(f).update(readFileSync(join(dist, f)));
const template = readFileSync(new URL("./sw-template.js", import.meta.url), "utf8");
writeFileSync(join(dist, "sw.js"), template.replace("__VERSION__", hash.digest("hex").slice(0, 12)).replace("__FILES__", JSON.stringify(["/", ...files])));
console.log(`sw.js: ${files.length} files`);
