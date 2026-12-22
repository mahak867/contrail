-- Flight feed at scale. Additive only: 0003 is already applied on the live server, so this adds indexes and
-- nothing else. Every list query reads in index order and pages with a (created_at, id) row-value cursor, so a
-- page costs about as many rows as it returns, however deep the reader has scrolled.
--
-- Each index costs one extra row written when a row it covers is inserted or its columns change. The ones below
-- sit on tables written at human speed (posts, comments, photos, reports, jobs), never on likes or the rate table.

-- "Everyone" (status = 'visible'), the moderation queue (status = 'held') and the clean-up of removed posts.
CREATE INDEX IF NOT EXISTS posts_feed ON posts (status, created_at, post_id);
-- "Mine", one author's profile, "Following" (read per followed account) and your own held posts.
CREATE INDEX IF NOT EXISTS posts_author_feed ON posts (author, status, created_at, post_id);
-- "Your routes" (read per route and direction).
CREATE INDEX IF NOT EXISTS posts_route_feed ON posts (dep, arr, created_at, post_id);

-- A post's comments, oldest first, with the id as tie-breaker for the cursor.
CREATE INDEX IF NOT EXISTS comments_post_feed ON comments (post_id, created_at, comment_id);
-- Held comments for the moderation queue, and the clean-up of removed ones (both scanned the whole table before).
CREATE INDEX IF NOT EXISTS comments_status ON comments (status, created_at, comment_id);

-- The cron's clean-up of uploads never posted, and the per-account cap on unposted uploads.
CREATE INDEX IF NOT EXISTS photos_status ON photos (status, created_at);
CREATE INDEX IF NOT EXISTS photos_owner_status ON photos (owner, status);

-- Deleting a post or photo drops its jobs by target.
CREATE INDEX IF NOT EXISTS jobs_target ON jobs (target);
-- Deleting an account drops the reports it filed.
CREATE INDEX IF NOT EXISTS reports_reporter ON reports (reporter);
