// Makes web/pages: the built site with its Worker inside, ready to drop on Cloudflare Pages in the dashboard. Run
// after `npm run build`. The same code as `npm run deploy`, for people who would rather not use a terminal login.
import { execFileSync } from "node:child_process";
import { cpSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const web = fileURLToPath(new URL("..", import.meta.url)), out = join(web, "pages"), tmp = mkdtempSync(join(tmpdir(), "contrail-"));
execFileSync("npx", ["wrangler", "deploy", "--dry-run", "--outdir", tmp], { cwd: web, stdio: "ignore", shell: process.platform === "win32" });
rmSync(out, { recursive: true, force: true });
cpSync(join(web, "dist"), out, { recursive: true });
writeFileSync(join(out, "_worker.js"), readFileSync(join(tmp, "index.js"), "utf8").replace(/\n\/\/# sourceMappingURL=.*\s*$/, "\n"));
// Only these run the Worker; everything else is a file, free and without a limit.
writeFileSync(join(out, "_routes.json"), JSON.stringify({ version: 1, include: ["/v1/*", "/ph/*", "/s/*", "/session", "/session/*", "/data/live/*"], exclude: [] }));
rmSync(tmp, { recursive: true, force: true });
console.log("web/pages is ready to upload");
