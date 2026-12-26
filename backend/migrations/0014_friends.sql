-- Friends and comparing totals (src/friends.ts). Additive only: four small tables and four triggers. A friend is not
-- stored: it is two people who follow each other. (0010 and 0012 are other changes' files; none depends on another.)

-- The one code an account hands out to its friends, until it expires or the owner makes a new one. It only lets someone
-- ask to connect, so it is kept as it is and can be shown to its owner again.
CREATE TABLE IF NOT EXISTS friend_invites (
  account_id TEXT PRIMARY KEY,
  code TEXT NOT NULL UNIQUE,
  expires_at INTEGER NOT NULL                    -- ms
) WITHOUT ROWID;

-- People who used a code and wait for its owner's yes.
CREATE TABLE IF NOT EXISTS friend_requests (
  owner TEXT NOT NULL,                           -- whose code it was, who answers
  asker TEXT NOT NULL,
  via TEXT NOT NULL,                             -- link | code
  created_at INTEGER NOT NULL,                   -- ms
  PRIMARY KEY (owner, asker)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS friend_requests_asker ON friend_requests (asker);

-- Two friends comparing: one row for the pair, a before b. agreed = 0 while the one who didn't ask has not answered.
CREATE TABLE IF NOT EXISTS comparisons (
  a TEXT NOT NULL,
  b TEXT NOT NULL,
  asked_by TEXT NOT NULL,
  agreed INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,                   -- ms
  PRIMARY KEY (a, b),
  CHECK (a < b)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS comparisons_b ON comparisons (b);

-- The totals an account shares while it compares with anyone: worked out by its own device, never the flights.
CREATE TABLE IF NOT EXISTS compare_cards (
  account_id TEXT PRIMARY KEY,
  card TEXT NOT NULL,                            -- JSON, checked in src/friends.ts
  sent_by TEXT NOT NULL,                         -- key_id of the device whose flights these are
  updated_at INTEGER NOT NULL                    -- ms
) WITHOUT ROWID;

-- No longer following each other, for whatever reason (a block deletes the follows too): the comparison ends.
CREATE TRIGGER IF NOT EXISTS friends_follow_delete AFTER DELETE ON follows
BEGIN
  DELETE FROM comparisons WHERE a = MIN(OLD.follower, OLD.followee) AND b = MAX(OLD.follower, OLD.followee);
END;

-- A person's totals go as soon as they compare with nobody.
CREATE TRIGGER IF NOT EXISTS friends_comparison_delete AFTER DELETE ON comparisons
BEGIN
  DELETE FROM compare_cards WHERE account_id IN (OLD.a, OLD.b)
    AND NOT EXISTS (SELECT 1 FROM comparisons c WHERE c.a = compare_cards.account_id)
    AND NOT EXISTS (SELECT 1 FROM comparisons c WHERE c.b = compare_cards.account_id);
END;

CREATE TRIGGER IF NOT EXISTS friends_block_insert AFTER INSERT ON blocks
BEGIN
  DELETE FROM friend_requests WHERE owner = NEW.blocker AND asker = NEW.blocked;
  DELETE FROM friend_requests WHERE owner = NEW.blocked AND asker = NEW.blocker;
  DELETE FROM comparisons WHERE a = MIN(NEW.blocker, NEW.blocked) AND b = MAX(NEW.blocker, NEW.blocked);
END;

CREATE TRIGGER IF NOT EXISTS friends_account_delete AFTER DELETE ON accounts
BEGIN
  DELETE FROM friend_invites WHERE account_id = OLD.account_id;
  DELETE FROM friend_requests WHERE owner = OLD.account_id;
  DELETE FROM friend_requests WHERE asker = OLD.account_id;
  DELETE FROM comparisons WHERE a = OLD.account_id;
  DELETE FROM comparisons WHERE b = OLD.account_id;
  DELETE FROM compare_cards WHERE account_id = OLD.account_id;
END;
