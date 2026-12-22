-- Flight feed: a public feed of flight photos with captions, likes and comments.
--
-- Accounts are separate from sync keys. Each device makes its own random feed key; the server stores only
-- SHA-256 of its bearer token (account_keys.key_id), the same way it handles sync tokens and live-page tokens.
-- account_keys.kind leaves room for Sign in with Apple later ("apple", subject = SHA-256 of Apple's user id),
-- without changing posts or anything that points at an account.
CREATE TABLE IF NOT EXISTS accounts (
  account_id TEXT PRIMARY KEY,
  display_name TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  status TEXT NOT NULL DEFAULT 'active'          -- active | banned
);

CREATE TABLE IF NOT EXISTS account_keys (
  key_id TEXT PRIMARY KEY,                       -- SHA-256 of the device's bearer token (or of an Apple subject later)
  account_id TEXT NOT NULL,
  kind TEXT NOT NULL DEFAULT 'device',           -- device | apple (later)
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS account_keys_account ON account_keys (account_id);

-- One uploaded photo. Bytes live in R2 when the PHOTOS bucket is bound, otherwise in photo_blobs (D1).
CREATE TABLE IF NOT EXISTS photos (
  photo_id TEXT PRIMARY KEY,
  owner TEXT NOT NULL,                           -- account_id
  status TEXT NOT NULL,                          -- pending | uploaded | attached
  content_type TEXT NOT NULL,
  bytes INTEGER NOT NULL,
  width INTEGER NOT NULL,
  height INTEGER NOT NULL,
  has_thumb INTEGER NOT NULL DEFAULT 0,
  storage TEXT NOT NULL,                         -- r2 | d1
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS photos_owner ON photos (owner);

-- Photo bytes when there is no R2 bucket. variant = full | thumb.
CREATE TABLE IF NOT EXISTS photo_blobs (
  photo_id TEXT NOT NULL,
  variant TEXT NOT NULL,
  data BLOB NOT NULL,
  PRIMARY KEY (photo_id, variant)
);

CREATE TABLE IF NOT EXISTS posts (
  post_id TEXT PRIMARY KEY,
  author TEXT NOT NULL,                          -- account_id
  caption TEXT NOT NULL,
  photo_id TEXT,
  flight_number TEXT,
  airline TEXT,
  dep TEXT,                                      -- IATA
  arr TEXT,                                      -- IATA
  flight_date TEXT,                              -- YYYY-MM-DD, local departure day
  aircraft TEXT,
  registration TEXT,
  status TEXT NOT NULL DEFAULT 'visible',        -- visible | held | removed
  held_reason TEXT,                              -- reports | check
  like_count INTEGER NOT NULL DEFAULT 0,
  comment_count INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL                    -- ms
);
CREATE INDEX IF NOT EXISTS posts_time ON posts (status, created_at);
CREATE INDEX IF NOT EXISTS posts_author ON posts (author, created_at);
CREATE INDEX IF NOT EXISTS posts_route ON posts (dep, arr, created_at);

CREATE TABLE IF NOT EXISTS likes (
  post_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (post_id, account_id)
);
CREATE INDEX IF NOT EXISTS likes_account ON likes (account_id);

CREATE TABLE IF NOT EXISTS comments (
  comment_id TEXT PRIMARY KEY,
  post_id TEXT NOT NULL,
  author TEXT NOT NULL,
  body TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'visible',        -- visible | held | removed
  created_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS comments_post ON comments (post_id, created_at);
CREATE INDEX IF NOT EXISTS comments_author ON comments (author);

CREATE TABLE IF NOT EXISTS follows (
  follower TEXT NOT NULL,
  followee TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (follower, followee)
);
CREATE INDEX IF NOT EXISTS follows_followee ON follows (followee);

-- A block hides both people's posts and comments from each other.
CREATE TABLE IF NOT EXISTS blocks (
  blocker TEXT NOT NULL,
  blocked TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (blocker, blocked)
);
CREATE INDEX IF NOT EXISTS blocks_blocked ON blocks (blocked);

-- One report per person per post or comment. resolved = 1 once a moderator reviewed it.
CREATE TABLE IF NOT EXISTS reports (
  kind TEXT NOT NULL,                            -- post | comment
  target TEXT NOT NULL,
  reporter TEXT NOT NULL,
  reason TEXT NOT NULL,                          -- spam | offensive | unsafe | other
  note TEXT,
  resolved INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (kind, target, reporter)
);
CREATE INDEX IF NOT EXISTS reports_open ON reports (resolved, kind, target);

-- Background work for the optional helper on an Oracle Cloud VM (oracle/). Nothing depends on it finishing:
-- without a thumbnail the app shows the full photo, and an unchecked post stays as it is.
CREATE TABLE IF NOT EXISTS jobs (
  job_id TEXT PRIMARY KEY,
  kind TEXT NOT NULL,                            -- thumbnail | moderate
  target TEXT NOT NULL,                          -- photo_id or post_id
  status TEXT NOT NULL DEFAULT 'queued',         -- queued | leased | done | failed
  attempts INTEGER NOT NULL DEFAULT 0,
  lease_until INTEGER NOT NULL DEFAULT 0,        -- Unix seconds
  result TEXT,
  created_at INTEGER NOT NULL                    -- Unix seconds
);
CREATE INDEX IF NOT EXISTS jobs_queue ON jobs (status, created_at);
