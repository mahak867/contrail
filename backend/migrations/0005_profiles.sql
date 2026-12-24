-- Profiles and the follow graph. Additive only: earlier migrations are already applied on live servers.
--
-- A profile is one row per account with its bio, home airport, avatar photo, privacy choice and its counts. The counts are kept by
-- the triggers at the end of this file, so they change in the same statement (and the same batch) as the follow,
-- post or delete they count, whichever code path made it: the feed's own routes, moderation, the clean-up job or
-- deleting an account. Nothing ever counts with COUNT(*) on a page view.
--
-- Cost: a follow or unfollow writes two profile rows more (and moves one entry in profiles_popular); a post that
-- becomes visible, or stops being visible, writes its author's profile row (and its profiles_home entry when it is
-- newer) and up to three profile_places rows.

CREATE TABLE IF NOT EXISTS profiles (
  account_id TEXT PRIMARY KEY,
  bio TEXT NOT NULL DEFAULT '',
  home_airport TEXT,                             -- IATA, or NULL
  avatar_photo_id TEXT,                          -- a photo of the owner's (photos.photo_id), or NULL for the initial
  is_private INTEGER NOT NULL DEFAULT 0,         -- 1: lists, routes map and travel counts only for people they follow
  posts_count INTEGER NOT NULL DEFAULT 0,        -- visible posts
  flights_count INTEGER NOT NULL DEFAULT 0,      -- visible posts tagged with a flight
  followers_count INTEGER NOT NULL DEFAULT 0,
  following_count INTEGER NOT NULL DEFAULT 0,
  airports_count INTEGER NOT NULL DEFAULT 0,     -- distinct airports in visible flight posts
  routes_count INTEGER NOT NULL DEFAULT 0,       -- distinct routes (either direction) in visible flight posts
  places_rev INTEGER NOT NULL DEFAULT 0,         -- moves whenever the airports change
  countries_count INTEGER NOT NULL DEFAULT 0,    -- worked out by the Worker from the airports, when it is stale
  countries_rev INTEGER NOT NULL DEFAULT -1,     -- the places_rev countries_count was worked out at
  last_post_at INTEGER NOT NULL DEFAULT 0,       -- ms, newest post that became visible (suggestions: who is active)
  updated_at INTEGER NOT NULL DEFAULT 0          -- ms, last edit by the owner
);
-- "Most followed" for suggested accounts, read in index order and stopped after a few rows.
CREATE INDEX IF NOT EXISTS profiles_popular ON profiles (followers_count, account_id);
-- "People from your airport" for suggested accounts: one seek per home airport, newest poster first.
CREATE INDEX IF NOT EXISTS profiles_home ON profiles (home_airport, last_post_at);

-- Airports ('a', "LHR") and routes ('r', "DEL-LHR", codes in alphabetical order) in each account's visible flight
-- posts, with how many posts name them. A row goes when its count reaches 0.
CREATE TABLE IF NOT EXISTS profile_places (
  account_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  code TEXT NOT NULL,
  n INTEGER NOT NULL,
  PRIMARY KEY (account_id, kind, code)
);
-- Who flies a route: suggested accounts read a few rows per route.
CREATE INDEX IF NOT EXISTS profile_places_code ON profile_places (kind, code, account_id);

-- Followers and following lists, newest first, paged with a (created_at, account) cursor.
CREATE INDEX IF NOT EXISTS follows_follower_time ON follows (follower, created_at, followee);
CREATE INDEX IF NOT EXISTS follows_followee_time ON follows (followee, created_at, follower);

-- Backfill for accounts made before this migration. Safe to run again: every step sets the value outright.
INSERT INTO profiles (account_id) SELECT account_id FROM accounts WHERE true ON CONFLICT DO NOTHING;

INSERT INTO profile_places (account_id, kind, code, n)
  SELECT author, 'a', code, COUNT(*) FROM (
    SELECT author, dep AS code FROM posts WHERE status = 'visible' AND dep IS NOT NULL AND arr IS NOT NULL
    UNION ALL
    SELECT author, arr AS code FROM posts WHERE status = 'visible' AND dep IS NOT NULL AND arr IS NOT NULL
  ) WHERE true GROUP BY author, code
  ON CONFLICT (account_id, kind, code) DO UPDATE SET n = excluded.n;

INSERT INTO profile_places (account_id, kind, code, n)
  SELECT author, 'r', CASE WHEN dep < arr THEN dep || '-' || arr ELSE arr || '-' || dep END AS code, COUNT(*)
  FROM posts WHERE status = 'visible' AND dep IS NOT NULL AND arr IS NOT NULL
  GROUP BY author, code
  ON CONFLICT (account_id, kind, code) DO UPDATE SET n = excluded.n;

UPDATE profiles SET
  posts_count = (SELECT COUNT(*) FROM posts p WHERE p.author = profiles.account_id AND p.status = 'visible'),
  flights_count = (SELECT COUNT(*) FROM posts p WHERE p.author = profiles.account_id AND p.status = 'visible' AND p.flight_number IS NOT NULL),
  followers_count = (SELECT COUNT(*) FROM follows f WHERE f.followee = profiles.account_id),
  following_count = (SELECT COUNT(*) FROM follows f WHERE f.follower = profiles.account_id),
  airports_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = profiles.account_id AND x.kind = 'a'),
  routes_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = profiles.account_id AND x.kind = 'r'),
  last_post_at = COALESCE((SELECT MAX(created_at) FROM posts p WHERE p.author = profiles.account_id AND p.status = 'visible'), 0),
  places_rev = places_rev + 1;

-- Triggers. Each one touches only the rows of the accounts involved, through their primary keys.

-- Every account has a profile row from the start, so the counters below are plain UPDATEs.
CREATE TRIGGER IF NOT EXISTS profiles_account_insert AFTER INSERT ON accounts
BEGIN
  INSERT INTO profiles (account_id) VALUES (NEW.account_id) ON CONFLICT DO NOTHING;
END;

CREATE TRIGGER IF NOT EXISTS profiles_account_delete AFTER DELETE ON accounts
BEGIN
  DELETE FROM profiles WHERE account_id = OLD.account_id;
  DELETE FROM profile_places WHERE account_id = OLD.account_id;
END;

-- Follows. INSERT ... ON CONFLICT DO NOTHING fires nothing for a repeat, so a second follow counts nothing.
CREATE TRIGGER IF NOT EXISTS profiles_follow_insert AFTER INSERT ON follows
BEGIN
  UPDATE profiles SET following_count = following_count + 1 WHERE account_id = NEW.follower;
  UPDATE profiles SET followers_count = followers_count + 1 WHERE account_id = NEW.followee;
END;

CREATE TRIGGER IF NOT EXISTS profiles_follow_delete AFTER DELETE ON follows
BEGIN
  UPDATE profiles SET following_count = MAX(0, following_count - 1) WHERE account_id = OLD.follower;
  UPDATE profiles SET followers_count = MAX(0, followers_count - 1) WHERE account_id = OLD.followee;
END;

-- Posts count while they are visible: added when one is posted visible or approved, taken off when it is deleted,
-- held or removed.
CREATE TRIGGER IF NOT EXISTS profiles_post_insert AFTER INSERT ON posts WHEN NEW.status = 'visible'
BEGIN
  UPDATE profiles SET posts_count = posts_count + 1, flights_count = flights_count + (NEW.flight_number IS NOT NULL),
      last_post_at = MAX(last_post_at, NEW.created_at)
    WHERE account_id = NEW.author;
  INSERT INTO profile_places (account_id, kind, code, n)
    SELECT NEW.author, 'a', c.code, 1 FROM (SELECT NEW.dep AS code UNION ALL SELECT NEW.arr) c
    WHERE NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL
    ON CONFLICT (account_id, kind, code) DO UPDATE SET n = n + 1;
  INSERT INTO profile_places (account_id, kind, code, n)
    SELECT NEW.author, 'r', CASE WHEN NEW.dep < NEW.arr THEN NEW.dep || '-' || NEW.arr ELSE NEW.arr || '-' || NEW.dep END, 1
    WHERE NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL
    ON CONFLICT (account_id, kind, code) DO UPDATE SET n = n + 1;
  UPDATE profiles SET
      airports_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = NEW.author AND x.kind = 'a'),
      routes_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = NEW.author AND x.kind = 'r'),
      places_rev = places_rev + 1
    WHERE account_id = NEW.author AND NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL;
END;

CREATE TRIGGER IF NOT EXISTS profiles_post_shown AFTER UPDATE OF status ON posts
  WHEN NEW.status = 'visible' AND OLD.status <> 'visible'
BEGIN
  UPDATE profiles SET posts_count = posts_count + 1, flights_count = flights_count + (NEW.flight_number IS NOT NULL),
      last_post_at = MAX(last_post_at, NEW.created_at)
    WHERE account_id = NEW.author;
  INSERT INTO profile_places (account_id, kind, code, n)
    SELECT NEW.author, 'a', c.code, 1 FROM (SELECT NEW.dep AS code UNION ALL SELECT NEW.arr) c
    WHERE NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL
    ON CONFLICT (account_id, kind, code) DO UPDATE SET n = n + 1;
  INSERT INTO profile_places (account_id, kind, code, n)
    SELECT NEW.author, 'r', CASE WHEN NEW.dep < NEW.arr THEN NEW.dep || '-' || NEW.arr ELSE NEW.arr || '-' || NEW.dep END, 1
    WHERE NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL
    ON CONFLICT (account_id, kind, code) DO UPDATE SET n = n + 1;
  UPDATE profiles SET
      airports_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = NEW.author AND x.kind = 'a'),
      routes_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = NEW.author AND x.kind = 'r'),
      places_rev = places_rev + 1
    WHERE account_id = NEW.author AND NEW.dep IS NOT NULL AND NEW.arr IS NOT NULL;
END;

CREATE TRIGGER IF NOT EXISTS profiles_post_hidden AFTER UPDATE OF status ON posts
  WHEN OLD.status = 'visible' AND NEW.status <> 'visible'
BEGIN
  UPDATE profiles SET posts_count = MAX(0, posts_count - 1), flights_count = MAX(0, flights_count - (OLD.flight_number IS NOT NULL))
    WHERE account_id = OLD.author;
  UPDATE profile_places SET n = n - 1
    WHERE OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL AND account_id = OLD.author
      AND ((kind = 'a' AND code IN (OLD.dep, OLD.arr))
        OR (kind = 'r' AND code = CASE WHEN OLD.dep < OLD.arr THEN OLD.dep || '-' || OLD.arr ELSE OLD.arr || '-' || OLD.dep END));
  DELETE FROM profile_places WHERE OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL AND account_id = OLD.author AND n <= 0;
  UPDATE profiles SET
      airports_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = OLD.author AND x.kind = 'a'),
      routes_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = OLD.author AND x.kind = 'r'),
      places_rev = places_rev + 1
    WHERE account_id = OLD.author AND OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL;
END;

CREATE TRIGGER IF NOT EXISTS profiles_post_delete AFTER DELETE ON posts WHEN OLD.status = 'visible'
BEGIN
  UPDATE profiles SET posts_count = MAX(0, posts_count - 1), flights_count = MAX(0, flights_count - (OLD.flight_number IS NOT NULL))
    WHERE account_id = OLD.author;
  UPDATE profile_places SET n = n - 1
    WHERE OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL AND account_id = OLD.author
      AND ((kind = 'a' AND code IN (OLD.dep, OLD.arr))
        OR (kind = 'r' AND code = CASE WHEN OLD.dep < OLD.arr THEN OLD.dep || '-' || OLD.arr ELSE OLD.arr || '-' || OLD.dep END));
  DELETE FROM profile_places WHERE OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL AND account_id = OLD.author AND n <= 0;
  UPDATE profiles SET
      airports_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = OLD.author AND x.kind = 'a'),
      routes_count = (SELECT COUNT(*) FROM profile_places x WHERE x.account_id = OLD.author AND x.kind = 'r'),
      places_rev = places_rev + 1
    WHERE account_id = OLD.author AND OLD.dep IS NOT NULL AND OLD.arr IS NOT NULL;
END;
