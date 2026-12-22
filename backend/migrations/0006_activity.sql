-- Flight feed activity: "Ana and 12 others liked your post", new comments, new followers and @mentions, like the
-- activity tab of a photo app. Additive only.
--
-- One row per thing that happened to someone, written in the same D1 batch as the like, comment, follow or post
-- that caused it (src/activity.ts). Grouping ("and 12 others") happens when the list is read, from one capped,
-- keyset-paged read of this table, so a popular post never rewrites a summary row on every like.

CREATE TABLE IF NOT EXISTS activity (
  -- Grows with every insert and is never reused (AUTOINCREMENT), even after the clean-up empties the table, so it
  -- doubles as the time order, the page cursor and the last-seen mark.
  activity_id INTEGER PRIMARY KEY AUTOINCREMENT,
  recipient TEXT NOT NULL,                       -- account_id the activity is for
  kind TEXT NOT NULL,                            -- like | comment | follow | mention
  actor TEXT NOT NULL,                           -- account_id that did it
  post_id TEXT NOT NULL DEFAULT '',              -- '' for follows
  comment_id TEXT NOT NULL DEFAULT '',           -- the comment for comment and mention-in-comment, else ''
  created_at INTEGER NOT NULL                    -- ms
);
-- Someone's activity, newest first: (recipient, rowid) in index order, so a page (and a mark-read recount) reads only
-- the rows they return.
CREATE INDEX IF NOT EXISTS activity_inbox ON activity (recipient);
-- One row per like, follow, comment or mention, so liking, unliking and liking again never piles up rows (or pings
-- anyone twice). It starts with the actor, so deleting an account's or a block's activity reads through it too.
CREATE UNIQUE INDEX IF NOT EXISTS activity_once ON activity (actor, recipient, kind, post_id, comment_id);

-- The newest activity each person has seen, and the unread badge as a counter: one more for each new row in the same
-- batch that writes it, one less when an unread like or follow is undone, and set again (from at most 100 rows) when
-- the person marks things read or blocks someone. The badge is one primary-key read, never a COUNT(*).
CREATE TABLE IF NOT EXISTS activity_seen (
  account_id TEXT PRIMARY KEY,
  seen_id INTEGER NOT NULL DEFAULT 0,
  unread INTEGER NOT NULL DEFAULT 0
);

-- Push notifications. Only used once PUSH_ENABLED = "1" and the APNS_* secrets are set (Apple's paid developer
-- program); until then nothing is written to either table.
CREATE TABLE IF NOT EXISTS push_tokens (
  account_id TEXT NOT NULL,
  token TEXT NOT NULL,                           -- APNs device token, hex
  created_at INTEGER NOT NULL,                   -- ms
  PRIMARY KEY (account_id, token)
);
CREATE TABLE IF NOT EXISTS push_outbox (
  outbox_id INTEGER PRIMARY KEY,
  activity_id INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL                    -- ms
);
