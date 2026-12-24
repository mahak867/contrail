// Background jobs for the optional helper that runs on an Oracle Cloud Always Free VM (see oracle/INSTALL.md).
//
// The Worker stays the only thing the app talks to. The helper never receives traffic: it polls these routes over
// HTTPS with "Authorization: Bearer <JOBS_TOKEN>", does the heavy work and sends the result back. If the VM is down,
// jobs simply wait (or expire) and the feed keeps working: the app shows full photos instead of thumbnails, and posts
// stay as they are until a check flags them.
//
//   POST /v1/jobs/claim            {kinds?, max?} → up to 10 jobs, each leased for 5 minutes
//   GET  /v1/jobs/<id>/photo       the photo a job is about
//   PUT  /v1/jobs/<id>/thumb       the finished thumbnail (image/jpeg)
//   POST /v1/jobs/<id>/result      {verdict: ok|flag, labels?} for a moderation check
//   POST /v1/jobs/<id>/fail        {error?}: put it back in the queue (given up after 5 tries)
//   GET  /v1/jobs/stats            counts by status, for the helper's health log
//
// A "moderate" job's target says what it checks (checkTarget below): a post's caption and full photo (the post id,
// as always), a post's thumbnail ("thumb:<post>"), an account's bio and avatar ("profile:<account>") or its avatar's
// thumbnail ("profile-thumb:<account>"). Each image gets its own job, so the helper, which fetches one photo per
// job, checks every image people see without changing. A flag holds the post, or for an account holds its avatar
// (no longer served) and files a report for the moderation queue.

import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { MAX_THUMB_BYTES, forgetCachedPhoto, getBytes, looksLike, newId, putBytes } from "./photos";

export const JOB_KINDS = ["thumbnail", "moderate"] as const;
export type JobKind = (typeof JOB_KINDS)[number];
export const LEASE_SECONDS = 300;
export const MAX_ATTEMPTS = 5;
/** Queued jobs older than this are dropped: the helper was away too long for them to matter. */
export const JOB_MAX_AGE = 3 * 86400;

/** Queues a job, but only when a helper is set up (JOBS_TOKEN): without one nothing would ever take it. */
export async function enqueue(env: Env, kind: JobKind, target: string, now: number): Promise<void> {
  if (!env.JOBS_TOKEN) return;
  await env.DB.prepare("INSERT INTO jobs (job_id, kind, target, status, created_at) VALUES (?1, ?2, ?3, 'queued', ?4)").bind(newId(), kind, target, now).run();
}

/** The reporter recorded on reports filed by the helper's check rather than by a person. */
export const CHECK_REPORTER = "check";

/** What a moderation job checks. */
export type CheckTarget =
  | { kind: "post"; id: string; variant: "full" | "thumb" }
  | { kind: "profile"; id: string; variant: "full" | "thumb" };

const CHECK_PREFIX = { post: { full: "", thumb: "thumb:" }, profile: { full: "profile:", thumb: "profile-thumb:" } } as const;

/** The job target for a check. */
export function checkJobTarget(t: CheckTarget): string {
  return CHECK_PREFIX[t.kind][t.variant] + t.id;
}

/** What a moderation job's target names; a bare id is a post (as every job queued before these kinds). */
export function checkTarget(target: string): CheckTarget {
  for (const kind of ["profile", "post"] as const) {
    for (const variant of ["thumb", "full"] as const) {
      const prefix = CHECK_PREFIX[kind][variant];
      if (prefix && target.startsWith(prefix)) return { kind, id: target.slice(prefix.length), variant };
    }
  }
  return { kind: "post", id: target, variant: "full" };
}

/** Queues the checks for a post: its caption and photo, and the thumbnail when the photo came with one. */
export async function enqueuePostChecks(env: Env, postId: string, hasThumb: boolean, now: number): Promise<void> {
  await enqueue(env, "moderate", postId, now);
  if (hasThumb) await enqueue(env, "moderate", checkJobTarget({ kind: "post", id: postId, variant: "thumb" }), now);
}

/** Queues the checks for an account's bio and avatar, and the avatar's thumbnail when it has one. */
export async function enqueueProfileChecks(env: Env, accountId: string, hasThumb: boolean, now: number): Promise<void> {
  await enqueue(env, "moderate", checkJobTarget({ kind: "profile", id: accountId, variant: "full" }), now);
  if (hasThumb) await enqueue(env, "moderate", checkJobTarget({ kind: "profile", id: accountId, variant: "thumb" }), now);
}

/** Every job target that checks this account's profile (for deleting the account). */
export function profileJobTargets(accountId: string): string[] {
  return (["full", "thumb"] as const).map((variant) => checkJobTarget({ kind: "profile", id: accountId, variant }));
}

/**
 * Stops serving an account's avatar until a moderator looks at it ("held"; GET /ph answers 404 and the app shows the
 * initial). One statement, no read first; nothing is deleted.
 */
export function holdAvatarStatement(env: Env, accountId: string): D1PreparedStatement {
  return env.DB.prepare(
    "UPDATE photos SET status = 'held' WHERE photo_id = (SELECT avatar_photo_id FROM profiles WHERE account_id = ?1) AND status = 'attached' RETURNING photo_id",
  ).bind(accountId);
}

/** The photo a check looks at, with its variant, or null when there is none any more. */
async function checkPhoto(env: Env, t: CheckTarget): Promise<{ photoId: string; variant: "full" | "thumb" } | null> {
  const row =
    t.kind === "post"
      ? await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(t.id).first<{ photo_id: string | null }>()
      : await env.DB.prepare("SELECT avatar_photo_id AS photo_id FROM profiles WHERE account_id = ?1").bind(t.id).first<{ photo_id: string | null }>();
  return row?.photo_id ? { photoId: row.photo_id, variant: t.variant } : null;
}

interface JobRow {
  job_id: string;
  kind: JobKind;
  target: string;
  attempts: number;
}

async function leased(env: Env, jobId: string, kind: JobKind | null, now: number): Promise<JobRow> {
  const row = await env.DB.prepare("SELECT job_id, kind, target, attempts FROM jobs WHERE job_id = ?1 AND status = 'leased' AND lease_until >= ?2")
    .bind(jobId, now)
    .first<JobRow>();
  if (!row || (kind !== null && row.kind !== kind)) throw new HttpError(404, "job_not_found");
  return row;
}

async function finish(env: Env, jobId: string, result: unknown): Promise<void> {
  await env.DB.prepare("UPDATE jobs SET status = 'done', result = ?2 WHERE job_id = ?1").bind(jobId, JSON.stringify(result)).run();
}

export async function handleJobs(req: Request, env: Env, url: URL, now: number): Promise<Response> {
  const path = url.pathname.slice("/v1/jobs".length);
  const m = req.method;
  let r: RegExpExecArray | null;

  if (path === "/claim" && m === "POST") {
    const body = await readJSON(req, 4096);
    const kinds = Array.isArray(body.kinds) ? body.kinds.filter((k): k is JobKind => (JOB_KINDS as readonly unknown[]).includes(k)) : [...JOB_KINDS];
    if (kinds.length === 0) throw new HttpError(400, "bad_kinds");
    const max = typeof body.max === "number" && Number.isInteger(body.max) ? Math.min(10, Math.max(1, body.max)) : 5;
    // Old jobs first; a lease that ran out (the helper crashed mid-job) makes the job claimable again.
    const rows = await env.DB.prepare(
      `UPDATE jobs SET status = 'leased', lease_until = ?, attempts = attempts + 1
       WHERE job_id IN (
         SELECT job_id FROM jobs
         WHERE (status = 'queued' OR (status = 'leased' AND lease_until < ?)) AND attempts < ? AND created_at >= ?
           AND kind IN (${kinds.map(() => "?").join(", ")})
         ORDER BY created_at LIMIT ?)
       RETURNING job_id, kind, target, attempts`,
    )
      .bind(now + LEASE_SECONDS, now, MAX_ATTEMPTS, now - JOB_MAX_AGE, ...kinds, max)
      .all<JobRow>();
    const jobs = [];
    for (const j of rows.results) jobs.push({ id: j.job_id, kind: j.kind, attempt: j.attempts, leaseUntil: (now + LEASE_SECONDS) * 1000, input: await jobInput(env, j) });
    return json({ jobs });
  }

  if ((r = /^\/([^/]+)\/photo$/.exec(path)) && m === "GET") {
    // A thumbnail job's target is the photo; a moderation check's names the post or account whose image it looks at.
    const job = await leased(env, r[1], null, now);
    const pick = job.kind === "thumbnail" ? { photoId: job.target, variant: "full" as const } : await checkPhoto(env, checkTarget(job.target));
    const p = pick
      ? await env.DB.prepare("SELECT content_type, storage, has_thumb FROM photos WHERE photo_id = ?1 AND status <> 'pending'")
          .bind(pick.photoId)
          .first<{ content_type: string; storage: string; has_thumb: number }>()
      : null;
    const usable = p && pick && (pick.variant === "full" || p.has_thumb);
    const bytes = usable ? await getBytes(env, p.storage, pick.photoId, pick.variant) : null;
    if (!p || !pick || !bytes) throw new HttpError(404, "photo_gone");
    const type = pick.variant === "thumb" ? "image/jpeg" : p.content_type;
    return new Response(bytes, { headers: { "content-type": type, "cache-control": "no-store" } });
  }

  if ((r = /^\/([^/]+)\/thumb$/.exec(path)) && m === "PUT") {
    const job = await leased(env, r[1], "thumbnail", now);
    if ((req.headers.get("content-type") ?? "").toLowerCase().split(";")[0].trim() !== "image/jpeg") throw new HttpError(415, "jpeg_only");
    const bytes = await readBody(req, MAX_THUMB_BYTES);
    if (!looksLike("image/jpeg", bytes)) throw new HttpError(400, "not_an_image");
    const p = await env.DB.prepare("SELECT storage FROM photos WHERE photo_id = ?1").bind(job.target).first<{ storage: string }>();
    if (!p) {
      await finish(env, job.job_id, { skipped: "photo_gone" });
      return json({ done: true });
    }
    await putBytes(env, p.storage, job.target, "thumb", "image/jpeg", bytes);
    await env.DB.prepare("UPDATE photos SET has_thumb = 1 WHERE photo_id = ?1").bind(job.target).run();
    await finish(env, job.job_id, { bytes: bytes.byteLength });
    return json({ done: true });
  }

  if ((r = /^\/([^/]+)\/result$/.exec(path)) && m === "POST") {
    const job = await leased(env, r[1], "moderate", now);
    const body = await readJSON(req, 4096);
    const verdict = body.verdict;
    if (verdict !== "ok" && verdict !== "flag") throw new HttpError(400, "bad_verdict");
    const labels = Array.isArray(body.labels) ? body.labels.filter((l): l is string => typeof l === "string" && /^[a-z0-9_-]{1,32}$/.test(l)).slice(0, 10) : [];
    // A flag holds the post, or the account's avatar, for a moderator; it never deletes anything by itself.
    if (verdict === "flag") {
      const t = checkTarget(job.target);
      if (t.kind === "post") {
        await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'check' WHERE post_id = ?1 AND status = 'visible'").bind(t.id).run();
      } else {
        const note = `check${t.variant === "thumb" ? " (thumbnail)" : ""}: ${labels.join(", ") || "flagged"}`.slice(0, 200);
        const [held] = await env.DB.batch([
          holdAvatarStatement(env, t.id),
          // One open report from the check per account; a new flag after a moderator's review opens it again.
          env.DB.prepare(
            `INSERT INTO reports (kind, target, reporter, reason, note, created_at) SELECT 'account', ?1, ?2, 'other', ?3, ?4
             WHERE EXISTS (SELECT 1 FROM accounts WHERE account_id = ?1)
             ON CONFLICT (kind, target, reporter) DO UPDATE SET resolved = 0, note = excluded.note, created_at = excluded.created_at`,
          ).bind(t.id, CHECK_REPORTER, note, Date.now()),
        ]);
        for (const h of held.results as Array<{ photo_id: string }>) await forgetCachedPhoto(url.origin, h.photo_id);
      }
    }
    await finish(env, job.job_id, { verdict, labels });
    return json({ done: true });
  }

  if ((r = /^\/([^/]+)\/fail$/.exec(path)) && m === "POST") {
    const row = await env.DB.prepare("SELECT attempts FROM jobs WHERE job_id = ?1 AND status = 'leased'").bind(r[1]).first<{ attempts: number }>();
    if (!row) throw new HttpError(404, "job_not_found");
    const giveUp = row.attempts >= MAX_ATTEMPTS;
    await env.DB.prepare("UPDATE jobs SET status = ?2, lease_until = 0 WHERE job_id = ?1").bind(r[1], giveUp ? "failed" : "queued").run();
    return json({ requeued: !giveUp });
  }

  if (path === "/stats" && m === "GET") {
    const rows = await env.DB.prepare("SELECT kind, status, COUNT(*) AS n FROM jobs GROUP BY kind, status").all<{ kind: string; status: string; n: number }>();
    return json({ jobs: rows.results });
  }
  throw new HttpError(404, "not_found");
}

/** What the helper needs for one job. Photos are fetched through /v1/jobs/<id>/photo, never a public URL. */
async function jobInput(env: Env, j: JobRow): Promise<Record<string, unknown>> {
  if (j.kind === "thumbnail") {
    const p = await env.DB.prepare("SELECT content_type, width, height FROM photos WHERE photo_id = ?1").bind(j.target).first<{ content_type: string; width: number; height: number }>();
    return { photoId: j.target, contentType: p?.content_type ?? null, width: p?.width ?? null, height: p?.height ?? null };
  }
  const t = checkTarget(j.target);
  if (t.kind === "profile") {
    // The bio goes in as the caption, so the helper's text checks read it too; a thumbnail's check is the image alone.
    const pr = await env.DB.prepare("SELECT p.bio, p.avatar_photo_id, ph.has_thumb FROM profiles p LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id WHERE p.account_id = ?1")
      .bind(t.id)
      .first<{ bio: string | null; avatar_photo_id: string | null; has_thumb: number | null }>();
    const hasPhoto = Boolean(pr?.avatar_photo_id) && (t.variant === "full" || Boolean(pr?.has_thumb));
    return { accountId: t.id, check: t.variant === "thumb" ? "avatar_thumbnail" : "profile", caption: t.variant === "full" ? (pr?.bio ?? null) : null, hasPhoto, flight: null };
  }
  const post = await env.DB.prepare("SELECT p.caption, p.photo_id, p.dep, p.arr, p.flight_number, ph.has_thumb FROM posts p LEFT JOIN photos ph ON ph.photo_id = p.photo_id WHERE p.post_id = ?1")
    .bind(t.id)
    .first<{ caption: string; photo_id: string | null; dep: string | null; arr: string | null; flight_number: string | null; has_thumb: number | null }>();
  if (t.variant === "thumb") {
    return { postId: t.id, check: "thumbnail", caption: null, hasPhoto: Boolean(post?.photo_id && post.has_thumb), flight: null };
  }
  return { postId: t.id, caption: post?.caption ?? null, hasPhoto: Boolean(post?.photo_id), flight: post?.flight_number ? `${post.flight_number} ${post.dep}-${post.arr}` : null };
}
