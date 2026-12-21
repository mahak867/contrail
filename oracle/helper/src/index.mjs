// Contrail helper: polls your Worker for background jobs (feed thumbnails, post checks) and runs them.
// It never listens on a port. Configure with environment variables (see ../.env.example):
//   CONTRAIL_URL   https address of your Worker
//   JOBS_TOKEN     the same long random string you stored with `npx wrangler secret put JOBS_TOKEN`
//   POLL_SECONDS   how often to ask for work when idle (default 20)
//   CONCURRENCY    jobs at a time (default 2)

import { backoffSeconds } from "./checks.mjs";
import { WorkerClient } from "./client.mjs";
import { runJob } from "./jobs.mjs";

const env = process.env;
const client = new WorkerClient(env.CONTRAIL_URL ?? "", env.JOBS_TOKEN ?? "");
const pollSeconds = Math.max(5, Number(env.POLL_SECONDS) || 20);
const concurrency = Math.min(8, Math.max(1, Number(env.CONCURRENCY) || 2));

let stopping = false;
for (const sig of ["SIGTERM", "SIGINT"]) process.on(sig, () => { stopping = true; });

const sleep = (s) => new Promise((r) => setTimeout(r, s * 1000));

async function main() {
  console.log(`contrail-helper: polling ${client.base} every ${pollSeconds} s, ${concurrency} at a time`);
  let failures = 0;
  let lastStats = 0;
  while (!stopping) {
    let jobs = [];
    try {
      jobs = await client.claim(["thumbnail", "moderate"], concurrency);
      failures = 0;
    } catch (e) {
      failures++;
      const wait = backoffSeconds(failures, pollSeconds);
      // 401: wrong JOBS_TOKEN. 404: the Worker has no JOBS_TOKEN or the feed is off. Either way, keep waiting quietly.
      console.warn(`claim failed (${e.message}); next try in ${wait} s`);
      await sleep(wait);
      continue;
    }
    await Promise.all(
      jobs.map(async (job) => {
        try {
          await runJob(client, job);
        } catch (e) {
          console.warn(`job ${job.id} (${job.kind}) failed: ${e.message}`);
          await client.fail(job.id, e.message).catch(() => {});
        }
      }),
    );
    if (Date.now() - lastStats > 3600_000) {
      lastStats = Date.now();
      client.stats().then((s) => console.log(`queue: ${JSON.stringify(s)}`)).catch(() => {});
    }
    // A full batch means more is probably waiting.
    if (jobs.length < concurrency) await sleep(pollSeconds);
  }
  console.log("contrail-helper: stopped");
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
