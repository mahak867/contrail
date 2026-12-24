// What each cron run does. The cron fires every ten minutes, and on the Workers free plan each run gets 10 ms of CPU.
// Waiting on D1, R2 or the flight provider doesn't count; parsing their answers and counting in JavaScript does.
//
// Measured locally on Node (backend/README.md, "Cron CPU"), first call in a fresh process, which is closest to a
// cron run in a cold isolate:
//   trending recount, 2,000 posts read and tallied       about 6.5 ms
//   eight flight answers of 95 KB each parsed             about 5.5 ms (a usual answer is a few KB: well under 1 ms)
//   clean-up batches                                      well under 1 ms (the deletes run inside D1)
// So a recount and a run of large flight answers together could pass 10 ms, and a run that hits the limit stops
// before its later steps. Each run therefore does the flight poll and the light clean-up, plus at most one of the
// heavier feed steps, chosen by its ten-minute slot of the hour:
//   slot 0 (xx:00)          hourly clean-up of the slow tables, then the feed and activity clean-ups
//   slots 1 and 4 (:10 :40) trending recount (skipped when the poll parsed more than POLL_BYTES_BEFORE_TRENDING)
//   slots 2, 3, 5           the feed and activity clean-ups (with the push drain)
// A recount that was skipped or missed is made up in a later run (see trendingDue in src/ranking.ts), and that run
// leaves its clean-ups to the next one.

import { cleanupActivity } from "./activity";
import type { Env } from "./env";
import { cleanup, pollDue, type PollReport } from "./poller";
import { TRENDING_SLOTS, refreshTrendingIfDue } from "./ranking";
import { reconcilePlans } from "./plans";
import { cleanupSocial } from "./social";

/** Flight answers parsed in a run past which that run leaves the trending recount to a later one (about 2 ms). */
export const POLL_BYTES_BEFORE_TRENDING = 150_000;

/** The run's ten-minute slot of the hour, 0 to 5. `now` in seconds. */
export function cronSlot(now: number): number {
  return Math.floor((((now % 3600) + 3600) % 3600) / 600);
}

export interface CronRun {
  slot: number;
  poll: PollReport;
  hourly: boolean;
  trending: boolean;
  cleanups: boolean;
}

export async function runScheduled(env: Env, now: number): Promise<CronRun> {
  const slot = cronSlot(now);
  const poll = await pollDue(env, now);
  const hourly = slot === 0;
  // The slow-moving clean-ups (rate rows, old sync data) run once an hour; they read whole tables.
  await cleanup(env, now, hourly);
  const run: CronRun = { slot, poll, hourly, trending: false, cleanups: false };
  if (env.FEED_SECRET) await feedStep(env, now, run);
  // Last, and three plans at most: each costs several of the 50 D1 queries a free-plan run may make. Mostly waiting on
  // the payment providers. Does nothing while plans are off.
  await reconcilePlans(env, now);
  return run;
}

async function feedStep(env: Env, now: number, run: CronRun): Promise<void> {
  const { slot, poll } = run;
  run.trending = await refreshTrendingIfDue(env, now, { slot, busy: poll.bytes > POLL_BYTES_BEFORE_TRENDING });
  if (!run.trending && !TRENDING_SLOTS.includes(slot)) {
    await cleanupSocial(env, now);
    await cleanupActivity(env, now);
    run.cleanups = true;
  }
}
