// Cron Trigger: checks due flights with AeroDataBox and caches one copy of each status for every device
// that watches it. Kept small to stay inside the free plan's 10 ms CPU and 50 subrequests per run.
//
// Instant push would hook in here: where `changed` is true below, a later version could send an APNs
// notification to device tokens stored next to the watch rows. That needs a paid Apple Developer account,
// so it is not built; devices read the change feed on their next refresh instead.

import { unwrapSecret } from "./crypto";
import type { Env } from "./env";
import { lookupPath, nextPoll, statusSignature, utcDay } from "./schedule";

/** Provider calls per cron run: leaves room in the 50-subrequest limit for the D1 queries. */
export const MAX_POLLS_PER_RUN = 8;
const MAX_STATUS_BYTES = 96_000;
const HOST = "aerodatabox.p.rapidapi.com";

type Fetcher = (url: string, init: RequestInit) => Promise<Response>;

export async function cleanup(env: Env, now: number): Promise<void> {
  const nowMs = now * 1000;
  await env.DB.batch([
    env.DB.prepare("DELETE FROM watches WHERE arr < ?1").bind(now - 6 * 3600),
    env.DB.prepare("DELETE FROM statuses WHERE arr < ?1 OR fkey NOT IN (SELECT fkey FROM watches)").bind(now - 6 * 3600),
    env.DB.prepare("DELETE FROM inbox_items WHERE received_at < ?1").bind(nowMs - 30 * 86400_000),
    // Sync documents nobody has touched for over a year.
    env.DB.prepare("DELETE FROM sync_docs WHERE updated_at < ?1").bind(nowMs - 400 * 86400_000),
    env.DB.prepare("DELETE FROM rate WHERE win < ?1").bind(now - 2 * 86400),
    // Live pages past landing + 6 hours.
    env.DB.prepare("DELETE FROM shares WHERE expires_at <= ?1").bind(now),
    env.DB.prepare("DELETE FROM budgets WHERE day < ?1").bind(utcDay(now - 3 * 86400)),
  ]);
}

interface Due {
  fkey: string;
  dep: number;
  arr: number;
  signature: string | null;
  owner: string | null;
}

/** Counts one provider call against the owner's daily budget; false once it is spent. */
async function spend(env: Env, owner: string, now: number, budget: number): Promise<boolean> {
  const row = await env.DB.prepare(
    "INSERT INTO budgets (owner, day, used) VALUES (?1, ?2, 1) ON CONFLICT (owner, day) DO UPDATE SET used = used + 1 RETURNING used",
  )
    .bind(owner, utcDay(now))
    .first<{ used: number }>();
  return (row?.used ?? 1) <= budget;
}

export interface PollReport {
  checked: number;
  changed: number;
  skipped: number;
}

export async function pollDue(env: Env, now: number, fetcher: Fetcher = fetch): Promise<PollReport> {
  const report: PollReport = { checked: 0, changed: 0, skipped: 0 };
  if (!env.AERODATABOX_KEY && !env.KEY_WRAP_SECRET) return report;
  const near = Number(env.NEAR_POLL_MINUTES ?? "15") || 15;
  const budget = Number(env.DAILY_POLL_BUDGET ?? "25") || 25;
  const due = await env.DB.prepare(
    `SELECT s.fkey, s.dep, s.arr, s.signature,
       (SELECT w.id FROM watches w JOIN provider_keys k ON k.id = w.id WHERE w.fkey = s.fkey LIMIT 1) AS owner
     FROM statuses s WHERE s.next_poll <= ?1 ORDER BY s.next_poll LIMIT ?2`,
  )
    .bind(now, MAX_POLLS_PER_RUN)
    .all<Due>();

  const keys = new Map<string, string | null>();
  for (const row of due.results) {
    const next = nextPoll(row.dep, row.arr, now, { nearMinutes: near });
    if (next === null) {
      await env.DB.prepare("DELETE FROM statuses WHERE fkey = ?1").bind(row.fkey).run();
      continue;
    }
    // The owner's own key wins; otherwise the key one of the watchers chose to share.
    let apiKey: string | null = env.AERODATABOX_KEY ?? null;
    let owner = "env";
    if (!apiKey && row.owner && env.KEY_WRAP_SECRET) {
      owner = row.owner;
      if (!keys.has(owner)) {
        const w = await env.DB.prepare("SELECT wrapped FROM provider_keys WHERE id = ?1").bind(owner).first<{ wrapped: string }>();
        keys.set(owner, w ? await unwrapSecret(env.KEY_WRAP_SECRET, w.wrapped, owner) : null);
      }
      apiKey = keys.get(owner) ?? null;
    }
    if (!apiKey || !(await spend(env, owner, now, budget))) {
      // No key or budget today: look again in an hour.
      report.skipped++;
      await env.DB.prepare("UPDATE statuses SET next_poll = ?2 WHERE fkey = ?1").bind(row.fkey, now + 3600).run();
      continue;
    }

    const url = `https://${HOST}${lookupPath(row.fkey)}?withAircraftImage=false&withLocation=true&dateLocalRole=Departure`;
    let nextAt = next;
    try {
      const res = await fetcher(url, { headers: { "X-RapidAPI-Key": apiKey, "X-RapidAPI-Host": HOST } });
      report.checked++;
      if (res.status === 429) {
        nextAt = now + 1800;
      } else if (res.ok && res.status !== 204) {
        const text = await res.text();
        if (text.length <= MAX_STATUS_BYTES) {
          const parsed = JSON.parse(text);
          const sig = statusSignature(parsed);
          const changed = sig !== row.signature;
          if (changed) report.changed++;
          const nowMs = now * 1000;
          await env.DB.prepare(
            "UPDATE statuses SET data = ?2, signature = ?3, fetched_at = ?4, changed_at = CASE WHEN ?5 THEN ?4 ELSE changed_at END, next_poll = ?6 WHERE fkey = ?1",
          )
            .bind(row.fkey, text, sig, nowMs, changed ? 1 : 0, nextAt)
            .run();
          continue;
        }
      }
    } catch {
      // Network or JSON trouble: try again on the normal schedule.
    }
    await env.DB.prepare("UPDATE statuses SET next_poll = ?2 WHERE fkey = ?1").bind(row.fkey, nextAt).run();
  }
  return report;
}
