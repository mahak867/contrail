-- "For you": a ranked feed (src/ranking.ts). Additive only: one generated column and one index on posts, and a small
-- table the cron fills with what is trending.
--
-- hot_score is a Reddit-style "hot" score that never needs recomputing: engagement on a log scale plus the post's
-- age, where every 12.5 hours newer counts as much as ten times the engagement. Because time enters as the post's own
-- creation time (not "now"), the order between two posts only changes when one gets a like or a comment.
--
-- It is a VIRTUAL generated column, so nothing in the app writes it: SQLite works it out from like_count,
-- comment_count and created_at, and keeps the index entry in step in the same statement that moves a counter (a
-- like, an unlike, a comment, a moderator's recount, an account deletion). No trigger, no cron pass, no backfill:
-- CREATE INDEX computes it for every existing post once. Recency needs no refresh either: a post's age is counted
-- from its own creation time, so every post decays at the same rate and the order only moves on a like or comment.
--
-- D1 doesn't allow log10() in a schema, so engagement uses a piecewise-linear log10(1 + likes + 2 x comments)
-- through 1, 2, 4, 10, 30, 100, 300, ... (within 0.08 of the real curve), capped at 5. The same curve is
-- engagementScore() in src/ranking.ts and FeedRanking.engagement in the app; test/ranking.test.ts checks they match.
-- Epoch 2026-01-01T00:00:00Z (1767225600000 ms); 45000000 ms = 12.5 hours.
ALTER TABLE posts ADD COLUMN hot_score REAL GENERATED ALWAYS AS (
  (CASE
      WHEN (like_count + 2 * comment_count) <= 0 THEN 0.0
      WHEN (like_count + 2 * comment_count) <= 1 THEN 0.00000 + ((like_count + 2 * comment_count) - 0) * 0.30103 / 1.0
      WHEN (like_count + 2 * comment_count) <= 3 THEN 0.30103 + ((like_count + 2 * comment_count) - 1) * 0.30103 / 2.0
      WHEN (like_count + 2 * comment_count) <= 9 THEN 0.60206 + ((like_count + 2 * comment_count) - 3) * 0.39794 / 6.0
      WHEN (like_count + 2 * comment_count) <= 29 THEN 1.00000 + ((like_count + 2 * comment_count) - 9) * 0.47712 / 20.0
      WHEN (like_count + 2 * comment_count) <= 99 THEN 1.47712 + ((like_count + 2 * comment_count) - 29) * 0.52288 / 70.0
      WHEN (like_count + 2 * comment_count) <= 299 THEN 2.00000 + ((like_count + 2 * comment_count) - 99) * 0.47712 / 200.0
      WHEN (like_count + 2 * comment_count) <= 999 THEN 2.47712 + ((like_count + 2 * comment_count) - 299) * 0.52288 / 700.0
      WHEN (like_count + 2 * comment_count) <= 2999 THEN 3.00000 + ((like_count + 2 * comment_count) - 999) * 0.47712 / 2000.0
      WHEN (like_count + 2 * comment_count) <= 9999 THEN 3.47712 + ((like_count + 2 * comment_count) - 2999) * 0.52288 / 7000.0
      WHEN (like_count + 2 * comment_count) <= 29999 THEN 4.00000 + ((like_count + 2 * comment_count) - 9999) * 0.47712 / 20000.0
      WHEN (like_count + 2 * comment_count) <= 99999 THEN 4.47712 + ((like_count + 2 * comment_count) - 29999) * 0.52288 / 70000.0
      ELSE 5.0
  END) + (created_at - 1767225600000) / 45000000.0
) VIRTUAL;

-- The candidate set for "For you": the top visible posts by hot_score, read in index order and stopped after a few
-- hundred rows. One extra index entry is written when a post's counters change (likes, comments) or it is made.
CREATE INDEX IF NOT EXISTS posts_hot ON posts (status, hot_score, post_id);

-- Trending in the last day: the top airports and aircraft families, recounted by the cron every 30 minutes
-- (refreshTrending), at most 8 of each kind. The endpoint reads only this table.
CREATE TABLE IF NOT EXISTS trending (
  kind TEXT NOT NULL,                -- 'airport' | 'aircraft'
  rank INTEGER NOT NULL,             -- 1 = top
  key TEXT NOT NULL,                 -- 'DEL', 'A350', '787' …
  posts INTEGER NOT NULL,
  authors INTEGER NOT NULL,          -- different people who posted it, the first ranking key
  likes INTEGER NOT NULL,
  computed_at INTEGER NOT NULL,      -- ms
  PRIMARY KEY (kind, rank)
) WITHOUT ROWID;
