-- Idempotency keys for the feed's writes. Additive only: one new table, nothing else changes.
--
-- The app sends an Idempotency-Key header (its outbox item's id) on a new post, a comment and an upload ticket, and
-- repeats the request with the same key when an answer was lost. The first request claims the key here; a repeat
-- within 24 hours gets the first result back instead of a second post or comment.
--
-- WITHOUT ROWID with the key as the primary key: a claim is one row written and no index entry. There is no index on
-- created_at, which would cost a write on every claim; the hourly cron deletes old keys in batches by reading the
-- table, which stays about a day of keyed writes small.
CREATE TABLE IF NOT EXISTS idempotency (
  account_id TEXT NOT NULL,
  idem_key TEXT NOT NULL,                       -- the header, up to 64 letters, digits and dashes
  route TEXT NOT NULL,                          -- what the key was used for: post | upload | comment:<post id>
  state TEXT NOT NULL DEFAULT 'pending',        -- pending while the first request runs, then done
  result TEXT,                                  -- what a repeat needs to answer (JSON), once done
  created_at INTEGER NOT NULL,                  -- unix seconds
  PRIMARY KEY (account_id, idem_key)
) WITHOUT ROWID;
