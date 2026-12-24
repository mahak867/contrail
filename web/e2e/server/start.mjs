// Starts the built web app and the real server together on http://localhost:8787 with an empty local database.
import { spawn, spawnSync } from "node:child_process";
import { rmSync } from "node:fs";
import { fileURLToPath } from "node:url";

const web = fileURLToPath(new URL("../..", import.meta.url)), state = `${web}.wrangler/e2e`, backend = "e2e/server/backend.wrangler.toml";
const env = { ...process.env, WRANGLER_SEND_METRICS: "false", CI: "1" };
rmSync(state, { recursive: true, force: true });
const made = spawnSync("npx", ["wrangler", "d1", "migrations", "apply", "contrail", "--local", "-c", backend, "--persist-to", state], { cwd: web, env, stdio: "inherit" });
if (made.status) process.exit(made.status);
const dev = spawn("npx", ["wrangler", "dev", "-c", "wrangler.toml", "-c", backend, "--persist-to", state, "--port", "8787", "--ip", "127.0.0.1", "--show-interactive-dev-session=false"], { cwd: web, env, stdio: "inherit" });
for (const s of ["SIGINT", "SIGTERM"]) process.on(s, () => dev.kill(s));
dev.on("exit", (c) => process.exit(c ?? 0));
