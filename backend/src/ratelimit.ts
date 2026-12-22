// Fixed-window counters in D1. One row per bucket, so the table stays tiny; the cron job drops old rows.
//
// Every counter hit is one row written, and the free D1 plan allows 100,000 rows written a day. So an action that
// checks several limits (per account and per IP, per hour and per day) sends them in one batch: one round trip,
// one row each. The per-minute request limits can move off D1 entirely with the optional Workers Rate Limiting
// bindings (IP_LIMITER, KEY_LIMITER, PHOTO_LIMITER; see wrangler.toml), which write nothing to D1.
//
// Every limit can be changed without a code change through a Worker variable named RATE_<NAME>, for example
// RATE_POSTS_PER_HOUR = "20" for postsPerHour. Anything that isn't a whole number from 1 to 1,000,000 is ignored.

import { HttpError } from "./http";

const UPSERT = `INSERT INTO rate (bucket, win, count) VALUES (?1, ?2, 1)
  ON CONFLICT (bucket) DO UPDATE SET
    count = CASE WHEN rate.win = excluded.win THEN rate.count + 1 ELSE 1 END,
    win = excluded.win
  RETURNING count`;

/** Start of the window `now` falls in, in seconds, so the cron cleanup can compare every bucket against one cutoff. */
export function windowStart(now: number, windowSeconds: number): number {
  return Math.floor(now / windowSeconds) * windowSeconds;
}

/** Seconds until the window ends, at least 1: what Retry-After says. */
export function retryAfter(now: number, windowSeconds: number): number {
  return Math.max(1, windowStart(now, windowSeconds) + windowSeconds - now);
}

export async function hit(db: D1Database, bucket: string, windowSeconds: number, now: number): Promise<number> {
  const row = await db.prepare(UPSERT).bind(bucket, windowStart(now, windowSeconds)).first<{ count: number }>();
  return row?.count ?? 1;
}

/** True when the bucket is still under `limit` for this window. */
export async function allow(db: D1Database, bucket: string, limit: number, windowSeconds: number, now: number): Promise<boolean> {
  return (await hit(db, bucket, windowSeconds, now)) <= limit;
}

/** Like allow(), but throws 429 with Retry-After set to the end of the window. */
export async function check(db: D1Database, bucket: string, limit: number, windowSeconds: number, now: number): Promise<void> {
  if (!(await allow(db, bucket, limit, windowSeconds, now))) throw new HttpError(429, "rate_limited", retryAfter(now, windowSeconds));
}

/** One limit to check: a bucket name, the most hits allowed and the window length in seconds. */
export type Rule = readonly [bucket: string, max: number, windowSeconds: number];

/**
 * Counts one hit against every rule in a single batch and throws 429 (Retry-After: the longest wait) when any of
 * them is over. Every bucket is counted even when another is already over, the same as separate checks would.
 */
export async function enforce(db: D1Database, now: number, rules: readonly Rule[]): Promise<void> {
  if (rules.length === 0) return;
  const results = await db.batch<{ count: number }>(rules.map(([bucket, , w]) => db.prepare(UPSERT).bind(bucket, windowStart(now, w))));
  let wait = 0;
  rules.forEach(([, max, w], i) => {
    const count = results[i]?.results[0]?.count ?? 1;
    if (count > max) wait = Math.max(wait, retryAfter(now, w));
  });
  if (wait > 0) throw new HttpError(429, "rate_limited", wait);
}

/**
 * A per-minute limit: through a Workers Rate Limiting binding when one is bound (no D1 write; its limit and period
 * come from wrangler.toml), otherwise a D1 counter allowing `max` a minute.
 */
export async function minuteLimit(db: D1Database, binding: RateLimit | undefined, bucket: string, max: number, now: number): Promise<void> {
  if (binding) {
    const { success } = await binding.limit({ key: bucket });
    if (!success) throw new HttpError(429, "rate_limited", 60);
    return;
  }
  await check(db, bucket, max, 60, now);
}

/** postsPerHourPerIp → RATE_POSTS_PER_HOUR_PER_IP */
export function envName(key: string): string {
  return "RATE_" + key.replace(/([a-z0-9])([A-Z])/g, "$1_$2").toUpperCase();
}

/** `defaults` with any RATE_<NAME> overrides from the Worker's variables. */
export function configured<T extends Record<string, number>>(env: object, defaults: T): T {
  const vars = env as Record<string, unknown>;
  const out: Record<string, number> = { ...defaults };
  for (const key of Object.keys(defaults)) {
    const raw = vars[envName(key)];
    if (typeof raw !== "string" || !/^\d{1,7}$/.test(raw.trim())) continue;
    const n = Number(raw.trim());
    if (n >= 1 && n <= 1_000_000) out[key] = n;
  }
  return out as T;
}

export const LIMITS = {
  /** Requests per minute from one IP address. */
  ipPerMinute: 120,
  /** Requests per minute for one sync key (or feed key). */
  keyPerMinute: 60,
  /** Emails per day to one import address. */
  mailPerDay: 25,
  /** Inbox registrations per hour from one IP (stops code squatting). */
  inboxPerHour: 10,
  /** New live pages per hour from one IP. */
  sharesPerHour: 20,
};

/** LIMITS with the Worker's RATE_* overrides. */
export function limits(env: object): typeof LIMITS {
  return configured(env, LIMITS);
}
