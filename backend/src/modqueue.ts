// The moderation queue, for whoever runs the server. Every route needs "Authorization: Bearer <MOD_TOKEN>"
// (a Worker secret); without MOD_TOKEN these routes answer 404 and only the automatic rules run.
//
// A post or comment lands in the queue ("held", hidden from everyone but its author) when REPORT_HIDE_THRESHOLD
// different people report it (default 3), or when the background helper's check flags it.
//
//   GET  /v1/mod/queue                 held posts and comments, with their open reports
//   POST /v1/mod/review                {kind: post|comment, id, action: approve|remove}
//   POST /v1/mod/suspend               {accountId, suspended: true|false}: hides everything they posted, stops new posts

import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { deletePhoto } from "./photos";
import { recountComments } from "./social";

export async function handleMod(req: Request, env: Env, url: URL): Promise<Response> {
  const path = url.pathname.slice("/v1/mod".length);
  if (path === "/queue" && req.method === "GET") return queue(env);
  if (path === "/review" && req.method === "POST") return review(env, await readJSON(req, 4096));
  if (path === "/suspend" && req.method === "POST") return suspend(env, await readJSON(req, 4096));
  throw new HttpError(404, "not_found");
}

async function reportsFor(env: Env, kind: string, target: string) {
  const rows = await env.DB.prepare("SELECT reason, note, created_at FROM reports WHERE kind = ?1 AND target = ?2 AND resolved = 0 ORDER BY created_at")
    .bind(kind, target)
    .all<{ reason: string; note: string | null; created_at: number }>();
  return rows.results.map((r) => ({ reason: r.reason, note: r.note, createdAt: r.created_at }));
}

async function queue(env: Env): Promise<Response> {
  const posts = await env.DB.prepare(
    `SELECT p.post_id, p.author, a.display_name, p.caption, p.photo_id, p.flight_number, p.dep, p.arr, p.held_reason, p.created_at
     FROM posts p JOIN accounts a ON a.account_id = p.author WHERE p.status = 'held' ORDER BY p.created_at LIMIT 100`,
  ).all<{ post_id: string; author: string; display_name: string; caption: string; photo_id: string | null; flight_number: string | null; dep: string | null; arr: string | null; held_reason: string | null; created_at: number }>();
  const comments = await env.DB.prepare(
    `SELECT c.comment_id, c.post_id, c.author, a.display_name, c.body, c.created_at
     FROM comments c JOIN accounts a ON a.account_id = c.author WHERE c.status = 'held' ORDER BY c.created_at LIMIT 100`,
  ).all<{ comment_id: string; post_id: string; author: string; display_name: string; body: string; created_at: number }>();
  const out = { posts: [] as unknown[], comments: [] as unknown[] };
  for (const p of posts.results) {
    out.posts.push({
      id: p.post_id,
      author: { id: p.author, displayName: p.display_name },
      caption: p.caption,
      hasPhoto: Boolean(p.photo_id),
      flight: p.flight_number ? `${p.flight_number} ${p.dep}-${p.arr}` : null,
      heldBecause: p.held_reason,
      createdAt: p.created_at,
      reports: await reportsFor(env, "post", p.post_id),
    });
  }
  for (const c of comments.results) {
    out.comments.push({
      id: c.comment_id,
      postId: c.post_id,
      author: { id: c.author, displayName: c.display_name },
      text: c.body,
      createdAt: c.created_at,
      reports: await reportsFor(env, "comment", c.comment_id),
    });
  }
  return json(out);
}

async function review(env: Env, body: Record<string, unknown>): Promise<Response> {
  const { kind, id, action } = body;
  if (kind !== "post" && kind !== "comment") throw new HttpError(400, "bad_kind");
  if (typeof id !== "string") throw new HttpError(400, "bad_id");
  if (action !== "approve" && action !== "remove") throw new HttpError(400, "bad_action");
  const resolve = env.DB.prepare("UPDATE reports SET resolved = 1 WHERE kind = ?1 AND target = ?2").bind(kind, id);
  if (kind === "post") {
    const p = await env.DB.prepare("SELECT photo_id FROM posts WHERE post_id = ?1").bind(id).first<{ photo_id: string | null }>();
    if (!p) throw new HttpError(404, "not_found");
    if (action === "approve") {
      await env.DB.batch([env.DB.prepare("UPDATE posts SET status = 'visible', held_reason = NULL WHERE post_id = ?1").bind(id), resolve]);
    } else {
      // The photo goes at once; the row stays 30 days (as "removed") so repeat reports can be traced, then the cron job deletes it.
      if (p.photo_id) await deletePhoto(env, p.photo_id);
      await env.DB.batch([env.DB.prepare("UPDATE posts SET status = 'removed', photo_id = NULL, held_reason = NULL WHERE post_id = ?1").bind(id), resolve]);
    }
  } else {
    const c = await env.DB.prepare("SELECT post_id FROM comments WHERE comment_id = ?1").bind(id).first<{ post_id: string }>();
    if (!c) throw new HttpError(404, "not_found");
    await env.DB.batch([
      env.DB.prepare("UPDATE comments SET status = ?2 WHERE comment_id = ?1").bind(id, action === "approve" ? "visible" : "removed"),
      resolve,
      recountComments(env, c.post_id),
    ]);
  }
  return json({ reviewed: true, action });
}

async function suspend(env: Env, body: Record<string, unknown>): Promise<Response> {
  const { accountId, suspended } = body;
  if (typeof accountId !== "string" || typeof suspended !== "boolean") throw new HttpError(400, "bad_request");
  const r = await env.DB.prepare("UPDATE accounts SET status = ?2 WHERE account_id = ?1").bind(accountId, suspended ? "banned" : "active").run();
  if ((r.meta.changes ?? 0) === 0) throw new HttpError(404, "not_found");
  // Their posts and comments disappear from every feed through the accounts.status check; nothing is deleted, so a
  // mistaken suspension can be undone.
  return json({ accountId, suspended });
}
