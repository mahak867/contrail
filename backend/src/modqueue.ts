// The moderation queue, for whoever runs the server. Every route needs "Authorization: Bearer <MOD_TOKEN>"
// (a Worker secret); without MOD_TOKEN these routes answer 404 and only the automatic rules run.
//
// A post or comment lands in the queue ("held", hidden from everyone but its author) when REPORT_HIDE_THRESHOLD
// different people report it (default 3), or when the background helper's check flags it.
//
//   GET  /v1/mod/queue                 held posts and comments with their open reports, oldest first, paged
//                                      (?limit=, ?postsAfter=, ?commentsAfter=; see nextPosts and nextComments)
//   POST /v1/mod/review                {kind: post|comment, id, action: approve|remove}
//   POST /v1/mod/suspend               {accountId, suspended: true|false}: hides everything they posted, stops new posts

import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { deletePhoto } from "./photos";
import { parseCursor, recountComments } from "./social";

export async function handleMod(req: Request, env: Env, url: URL): Promise<Response> {
  const path = url.pathname.slice("/v1/mod".length);
  if (path === "/queue" && req.method === "GET") return queue(env, url);
  if (path === "/review" && req.method === "POST") return review(env, await readJSON(req, 4096));
  if (path === "/suspend" && req.method === "POST") return suspend(env, await readJSON(req, 4096));
  throw new HttpError(404, "not_found");
}

export const QUEUE_PAGE = 50;
export const MAX_QUEUE_PAGE = 100;

type Report = { reason: string; note: string | null; createdAt: number };

/** Open reports for a page of posts or comments, in one query (never one per item: the free plan allows 50 a run). */
async function reportsFor(env: Env, kind: "post" | "comment", targets: string[]): Promise<Map<string, Report[]>> {
  const out = new Map<string, Report[]>();
  if (targets.length === 0) return out;
  const rows = await env.DB.prepare(
    "SELECT target, reason, note, created_at FROM reports WHERE resolved = 0 AND kind = ?1 AND target IN (SELECT value FROM json_each(?2)) ORDER BY created_at LIMIT 2000",
  )
    .bind(kind, JSON.stringify(targets))
    .all<{ target: string; reason: string; note: string | null; created_at: number }>();
  for (const r of rows.results) {
    const list = out.get(r.target) ?? [];
    list.push({ reason: r.reason, note: r.note, createdAt: r.created_at });
    out.set(r.target, list);
  }
  return out;
}

/**
 * Held posts and comments, oldest first, a page at a time. ?limit= (default 50, at most 100) applies to each list;
 * ?postsAfter= and ?commentsAfter= take the nextPosts and nextComments cursors of the page before. Both lists read
 * through the status indexes (posts_feed, comments_status) from the cursor on.
 */
async function queue(env: Env, url: URL): Promise<Response> {
  const q = url.searchParams;
  const n = Math.min(MAX_QUEUE_PAGE, Math.max(1, Math.floor(Number(q.get("limit") ?? QUEUE_PAGE)) || QUEUE_PAGE));
  const postsAfter = parseCursor(q.get("postsAfter"));
  const commentsAfter = parseCursor(q.get("commentsAfter"));
  if ((q.get("postsAfter") && !postsAfter) || (q.get("commentsAfter") && !commentsAfter)) throw new HttpError(400, "bad_cursor");
  const [posts, comments] = await env.DB.batch([
    env.DB.prepare(
      `SELECT p.post_id, p.author, a.display_name, p.caption, p.photo_id, p.flight_number, p.dep, p.arr, p.held_reason, p.created_at
       FROM posts p JOIN accounts a ON a.account_id = p.author
       WHERE p.status = 'held' AND (p.created_at, p.post_id) > (?1, ?2) ORDER BY p.created_at, p.post_id LIMIT ?3`,
    ).bind(postsAfter?.t ?? -1, postsAfter?.id ?? "", n),
    env.DB.prepare(
      `SELECT c.comment_id, c.post_id, c.author, a.display_name, c.body, c.created_at
       FROM comments c JOIN accounts a ON a.account_id = c.author
       WHERE c.status = 'held' AND (c.created_at, c.comment_id) > (?1, ?2) ORDER BY c.created_at, c.comment_id LIMIT ?3`,
    ).bind(commentsAfter?.t ?? -1, commentsAfter?.id ?? "", n),
  ]);
  const postRows = posts.results as Array<{ post_id: string; author: string; display_name: string; caption: string; photo_id: string | null; flight_number: string | null; dep: string | null; arr: string | null; held_reason: string | null; created_at: number }>;
  const commentRows = comments.results as Array<{ comment_id: string; post_id: string; author: string; display_name: string; body: string; created_at: number }>;
  const postReports = await reportsFor(env, "post", postRows.map((p) => p.post_id));
  const commentReports = await reportsFor(env, "comment", commentRows.map((c) => c.comment_id));
  const lastPost = postRows[postRows.length - 1];
  const lastComment = commentRows[commentRows.length - 1];
  return json({
    posts: postRows.map((p) => ({
      id: p.post_id,
      author: { id: p.author, displayName: p.display_name },
      caption: p.caption,
      hasPhoto: Boolean(p.photo_id),
      flight: p.flight_number ? `${p.flight_number} ${p.dep}-${p.arr}` : null,
      heldBecause: p.held_reason,
      createdAt: p.created_at,
      reports: postReports.get(p.post_id) ?? [],
    })),
    comments: commentRows.map((c) => ({
      id: c.comment_id,
      postId: c.post_id,
      author: { id: c.author, displayName: c.display_name },
      text: c.body,
      createdAt: c.created_at,
      reports: commentReports.get(c.comment_id) ?? [],
    })),
    nextPosts: postRows.length === n && lastPost ? `${lastPost.created_at}_${lastPost.post_id}` : null,
    nextComments: commentRows.length === n && lastComment ? `${lastComment.created_at}_${lastComment.comment_id}` : null,
  });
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
