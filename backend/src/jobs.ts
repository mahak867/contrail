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

import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { MAX_THUMB_BYTES, getBytes, looksLike, newId, putBytes } from "./photos";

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
    // A thumbnail job's target is the photo; a moderation check's is the post, whose photo it may look at.
    const job = await leased(env, r[1], null, now);
    const photoId =
      job.kind === "thumbnail"
        ? job.target
        : (await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(job.target).first<{ photo_id: string | null }>())?.photo_id ?? null;
    const p = photoId
      ? await env.DB.prepare("SELECT content_type, storage FROM photos WHERE photo_id = ?1 AND status <> 'pending'").bind(photoId).first<{ content_type: string; storage: string }>()
      : null;
    const bytes = p && photoId ? await getBytes(env, p.storage, photoId, "full") : null;
    if (!p || !bytes) throw new HttpError(404, "photo_gone");
    return new Response(bytes, { headers: { "content-type": p.content_type, "cache-control": "no-store" } });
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
    // A flag holds the post for a moderator; it never deletes anything by itself.
    if (verdict === "flag") await env.DB.prepare("UPDATE posts SET status = 'held', held_reason = 'check' WHERE post_id = ?1 AND status = 'visible'").bind(job.target).run();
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
  const post = await env.DB.prepare("SELECT caption, photo_id, dep, arr, flight_number FROM posts WHERE post_id = ?1")
    .bind(j.target)
    .first<{ caption: string; photo_id: string | null; dep: string | null; arr: string | null; flight_number: string | null }>();
  return { postId: j.target, caption: post?.caption ?? null, hasPhoto: Boolean(post?.photo_id), flight: post?.flight_number ? `${post.flight_number} ${post.dep}-${post.arr}` : null };
}
