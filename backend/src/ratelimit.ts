// Fixed-window counters in D1. One row per bucket, so the table stays tiny; the cron job drops old rows.

export async function hit(db: D1Database, bucket: string, windowSeconds: number, now: number): Promise<number> {
  // Window start in seconds, so the cron cleanup can compare every bucket against one cutoff.
  const win = Math.floor(now / windowSeconds) * windowSeconds;
  const row = await db
    .prepare(
      `INSERT INTO rate (bucket, win, count) VALUES (?1, ?2, 1)
       ON CONFLICT (bucket) DO UPDATE SET
         count = CASE WHEN rate.win = excluded.win THEN rate.count + 1 ELSE 1 END,
         win = excluded.win
       RETURNING count`,
    )
    .bind(bucket, win)
    .first<{ count: number }>();
  return row?.count ?? 1;
}

/** True when the bucket is still under `limit` for this window. */
export async function allow(db: D1Database, bucket: string, limit: number, windowSeconds: number, now: number): Promise<boolean> {
  return (await hit(db, bucket, windowSeconds, now)) <= limit;
}

export const LIMITS = {
  /** Requests per minute from one IP address. */
  ipPerMinute: 120,
  /** Requests per minute for one sync key. */
  keyPerMinute: 60,
  /** Emails per day to one import address. */
  mailPerDay: 25,
  /** Inbox registrations per hour from one IP (stops code squatting). */
  inboxPerHour: 10,
  /** New live pages per hour from one IP. */
  sharesPerHour: 20,
};
