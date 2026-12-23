// Fixed-window counters in D1. One row per bucket, so the table stays tiny; the cron job drops old rows.
//
// Every counter hit is one row written, and the free D1 plan allows 100,000 rows written a day. So an action that
// checks several limits (per account and per IP, per hour and per day) sends them in one batch: one round trip,
// one row each, and a refused hit writes none. The per-minute request limits can move off D1 entirely with the
// optional Workers Rate Limiting bindings (IP_LIMITER, KEY_LIMITER, PHOTO_LIMITER; see wrangler.toml), which write
// nothing to D1.
//
// Every limit can be changed without a code change through a Worker variable named RATE_<NAME>, for example
// RATE_POSTS_PER_HOUR = "20" for postsPerHour. Anything that isn't a whole number from 1 to 1,000,000 is ignored.

import { HttpError } from "./http";

/** Start of the window `now` falls in, in seconds, so the cron cleanup can compare every bucket against one cutoff. */
export function windowStart(now: number, windowSeconds: number): number {
  return Math.floor(now / windowSeconds) * windowSeconds;
}

/** Seconds until the window ends, at least 1: what Retry-After says. */
export function retryAfter(now: number, windowSeconds: number): number {
  return Math.max(1, windowStart(now, windowSeconds) + windowSeconds - now);
}

/** True when the bucket is still under `limit` for this window. A refused hit writes nothing. */
export async function allow(db: D1Database, bucket: string, limit: number, windowSeconds: number, now: number): Promise<boolean> {
  return (await count(db, now, [[bucket, limit, windowSeconds]])) === 0;
}

/** Like allow(), but throws 429 with Retry-After set to the end of the window. */
export async function check(db: D1Database, bucket: string, limit: number, windowSeconds: number, now: number): Promise<void> {
  await enforce(db, now, [[bucket, limit, windowSeconds]]);
}

/** One limit to check: a bucket name, the most hits allowed and the window length in seconds. */
export type Rule = readonly [bucket: string, max: number, windowSeconds: number];

/**
 * The counting statement for rule `i` of `rules`. The first counts its hit only when no bucket of the set is already
 * at its limit: its own bucket is checked on the row the upsert finds anyway, the others with one lookup each. Each
 * statement after it counts only when the one before it did (changes() is that statement's row count, and a batch
 * runs as one transaction). So either every bucket gets its hit or none does.
 */
function guardedUpsert(db: D1Database, now: number, rules: readonly Rule[], i: number): D1PreparedStatement {
  const [bucket, max, w] = rules[i];
  const params: unknown[] = [bucket, windowStart(now, w)];
  let guard = "changes() = 1";
  let own = "";
  if (i === 0) {
    params.push(max);
    own = " WHERE NOT (rate.win = excluded.win AND rate.count >= ?3)";
    const others = rules.slice(1).map(([b, m, wo]) => {
      params.push(b, windowStart(now, wo), m);
      const n = params.length;
      return `NOT EXISTS (SELECT 1 FROM rate r WHERE r.bucket = ?${n - 2} AND r.win = ?${n - 1} AND r.count >= ?${n})`;
    });
    guard = others.length ? others.join(" AND ") : "?3 >= 1";
  }
  const sql = `INSERT INTO rate (bucket, win, count) SELECT ?1, ?2, 1 WHERE ${guard}
  ON CONFLICT (bucket) DO UPDATE SET
    count = CASE WHEN rate.win = excluded.win THEN rate.count + 1 ELSE 1 END,
    win = excluded.win${own}
  RETURNING count`;
  return db.prepare(sql).bind(...params);
}

/**
 * Counts one hit against every rule, all or nothing, in one batch. Returns 0 when the hit was allowed, or the seconds
 * until the longest window that refused it ends. A refused hit writes no row: a client that keeps knocking after a 429
 * costs one read per bucket, not a write, so a flood can't use up the day's D1 writes.
 */
async function count(db: D1Database, now: number, rules: readonly Rule[]): Promise<number> {
  if (rules.length === 0) return 0;
  const results = await db.batch<{ count: number }>(rules.map((_, i) => guardedUpsert(db, now, rules, i)));
  if (results[0]?.results.length) return 0;
  // Refused: find which buckets are at their limit, for Retry-After. Only refusals pay for this read.
  const rows = await db
    .prepare("SELECT bucket, win, count FROM rate WHERE bucket IN (SELECT value FROM json_each(?1))")
    .bind(JSON.stringify(rules.map(([b]) => b)))
    .all<{ bucket: string; win: number; count: number }>();
  let wait = 0;
  for (const [bucket, max, w] of rules) {
    const row = rows.results.find((r) => r.bucket === bucket);
    if (row && row.win === windowStart(now, w) && row.count >= max) wait = Math.max(wait, retryAfter(now, w));
  }
  return Math.max(1, wait);
}

/**
 * Counts one hit against every rule in a single batch and throws 429 (Retry-After: the longest wait) when any of
 * them is at its limit. All or nothing: a refused request is counted in no bucket, so it writes nothing.
 */
export async function enforce(db: D1Database, now: number, rules: readonly Rule[]): Promise<void> {
  const wait = await count(db, now, rules);
  if (wait > 0) throw new HttpError(429, "rate_limited", wait);
}

/** A per-minute limit for one bucket; see minuteLimits. */
export function minuteLimit(db: D1Database, binding: RateLimit | undefined, bucket: string, max: number, now: number): Promise<void> {
  return minuteLimits(db, now, [[binding, bucket, max]]);
}

/**
 * Per-minute limits: each through its Workers Rate Limiting binding when one is bound (no D1 write; its limit and
 * period come from wrangler.toml), the rest as D1 counters allowing `max` a minute, counted together in one batch,
 * all or nothing.
 */
export async function minuteLimits(db: D1Database, now: number, rules: ReadonlyArray<readonly [binding: RateLimit | undefined, bucket: string, max: number]>): Promise<void> {
  const inD1: Rule[] = [];
  for (const [binding, bucket, max] of rules) {
    if (!binding) {
      inD1.push([bucket, max, 60]);
      continue;
    }
    const { success } = await binding.limit({ key: bucket });
    if (!success) throw new HttpError(429, "rate_limited", 60);
  }
  await enforce(db, now, inD1);
}

/**
 * Adds `amount` to a bucket for this window (a budget counted in rows, say) and returns the new total. Unlike the
 * limits above it always writes: call it only after work that was worth counting.
 */
export async function add(db: D1Database, bucket: string, amount: number, windowSeconds: number, now: number): Promise<number> {
  const row = await db
    .prepare(
      `INSERT INTO rate (bucket, win, count) VALUES (?1, ?2, ?3)
  ON CONFLICT (bucket) DO UPDATE SET
    count = CASE WHEN rate.win = excluded.win THEN rate.count + excluded.count ELSE excluded.count END,
    win = excluded.win
  RETURNING count`,
    )
    .bind(bucket, windowStart(now, windowSeconds), Math.max(0, Math.round(amount)))
    .first<{ count: number }>();
  return row?.count ?? 0;
}

/** What a bucket holds in this window (0 if nothing yet). One primary-key read, no write. */
export async function current(db: D1Database, bucket: string, windowSeconds: number, now: number): Promise<number> {
  const row = await db.prepare("SELECT win, count FROM rate WHERE bucket = ?1").bind(bucket).first<{ win: number; count: number }>();
  return row && row.win === windowStart(now, windowSeconds) ? row.count : 0;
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
