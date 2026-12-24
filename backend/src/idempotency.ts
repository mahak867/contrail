// Idempotency keys for the feed's writes (migrations/0009_idempotency.sql).
//
// The app's outbox sends each new post, comment and upload ticket with an Idempotency-Key header (the outbox item's
// id) and repeats the request with the same key when an answer was lost on a bad connection. The first request with a
// key claims it; a repeat within 24 hours gets the first result back instead of a second post or comment. Likes need
// no key: PUT and DELETE on a like set its state, so a repeat already changes nothing, and storing keys for them
// would add writes to the most common write in the app.
//
// Cost: a claim is one row written, marking it done is one more in the same batch as the write it guards, and the
// hourly clean-up deletes it a day later. A repeat costs a couple of reads and no write.

import type { Env } from "./env";
import { HttpError } from "./http";

/** How long a key is remembered, in seconds. */
export const IDEMPOTENCY_TTL = 86_400;
/** A claim still pending after this many seconds belongs to a request that died; a repeat may take it over. */
export const IDEMPOTENCY_STALE = 60;

const KEY = /^[A-Za-z0-9-]{1,64}$/;

/** The request's Idempotency-Key, or null without one. A malformed key is refused rather than ignored. */
export function idempotencyKey(req: Request): string | null {
  const raw = req.headers.get("idempotency-key");
  if (raw === null) return null;
  const key = raw.trim();
  if (!KEY.test(key)) throw new HttpError(400, "bad_idempotency_key");
  return key;
}

/** A claimed key. */
export interface Claim {
  /**
   * Marks the key done with what a repeat needs to answer: put these in the same batch as the write they guard. The
   * second statement fails the whole batch when the claim is no longer this request's (a repeat took it over after
   * IDEMPOTENCY_STALE), so a slow first request can't make a second post after its repeat made one.
   */
  done(result: unknown): D1PreparedStatement[];
}

/** Raised by the guard in Claim.done when the claim was taken over: json() refuses this text. */
const TAKEN_OVER = "claim_taken_over";

type Claimed = { kind: "mine" } | { kind: "replay"; result: string };

async function claim(env: Env, accountId: string, key: string, route: string, now: number): Promise<Claimed> {
  // Insert the claim, or take over one that expired or whose request died; then read whatever is there.
  const [taken, row] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO idempotency (account_id, idem_key, route, state, created_at) VALUES (?1, ?2, ?3, 'pending', ?4)
       ON CONFLICT (account_id, idem_key) DO UPDATE SET route = excluded.route, state = 'pending', result = NULL, created_at = excluded.created_at
       WHERE idempotency.created_at < ?5 OR (idempotency.state = 'pending' AND idempotency.created_at < ?6)
       RETURNING 1 AS mine`,
    ).bind(accountId, key, route, now, now - IDEMPOTENCY_TTL, now - IDEMPOTENCY_STALE),
    env.DB.prepare("SELECT route, state, result FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(accountId, key),
  ]);
  if (taken.results.length) return { kind: "mine" };
  const r = (row.results as Array<{ route: string; state: string; result: string | null }>)[0];
  if (r && r.route !== route) throw new HttpError(422, "idempotency_key_reused");
  if (r && r.state === "done" && r.result !== null) return { kind: "replay", result: r.result };
  // The first request with this key is still running: answering now could only be a guess.
  throw new HttpError(409, "request_in_progress");
}

/**
 * Runs `work` once per key and account. Without a key it simply runs. A repeat is answered by `replay` from the
 * first request's stored result; `replay` returns null when that result can't serve any more (an upload ticket whose
 * photo has since been uploaded), and the request then runs again under the same key. If `work` fails before its
 * write, the claim is dropped so the next repeat runs it again.
 */
export async function once<R>(
  env: Env,
  accountId: string,
  key: string | null,
  route: string,
  now: number,
  work: (claim: Claim | null) => Promise<Response>,
  replay: (result: R) => Promise<Response | null>,
): Promise<Response> {
  if (!key) return work(null);
  const claimed = await claim(env, accountId, key, route, now);
  if (claimed.kind === "replay") {
    const answer = await replay(JSON.parse(claimed.result) as R);
    if (answer) {
      answer.headers.set("idempotent-replayed", "true");
      return answer;
    }
    await env.DB.prepare("UPDATE idempotency SET state = 'pending', result = NULL, created_at = ?3 WHERE account_id = ?1 AND idem_key = ?2")
      .bind(accountId, key, now)
      .run();
  }
  // The claim's created_at is its token: a takeover always sets a later one (it needs IDEMPOTENCY_STALE seconds).
  const claimedAt = now;
  const c: Claim = {
    done: (result) => [
      env.DB.prepare("UPDATE idempotency SET state = 'done', result = ?3 WHERE account_id = ?1 AND idem_key = ?2 AND created_at = ?4 AND state = 'pending'").bind(
        accountId, key, JSON.stringify(result), claimedAt),
      // No row changed: the claim is someone else's now. json() of text that isn't JSON fails, and the batch with it.
      env.DB.prepare("SELECT json(CASE WHEN changes() = 1 THEN '1' ELSE ?1 END) AS ok").bind(TAKEN_OVER),
    ],
  };
  try {
    return await work(c);
  } catch (e) {
    // A claim still pending means the write never committed (a done claim is written in the write's own batch). Only
    // this request's own claim is dropped: one a repeat took over belongs to that repeat.
    const after = await env.DB.batch([
      env.DB.prepare("DELETE FROM idempotency WHERE account_id = ?1 AND idem_key = ?2 AND state = 'pending' AND created_at = ?3").bind(accountId, key, claimedAt),
      env.DB.prepare("SELECT created_at FROM idempotency WHERE account_id = ?1 AND idem_key = ?2").bind(accountId, key),
    ]).catch(() => null);
    const row = (after?.[1].results as Array<{ created_at: number }> | undefined)?.[0];
    // Taken over: the repeat answers (or has answered) for this key, so this request says so instead of failing.
    if (row && row.created_at !== claimedAt && !(e instanceof HttpError)) throw new HttpError(409, "request_in_progress");
    throw e;
  }
}
