CREATE INDEX IF NOT EXISTS posts_feed ON posts (status, created_at, post_id);
CREATE INDEX IF NOT EXISTS posts_author_feed ON posts (author, status, created_at, post_id);
CREATE INDEX IF NOT EXISTS posts_route_feed ON posts (dep, arr, created_at, post_id);

CREATE INDEX IF NOT EXISTS comments_post_feed ON comments (post_id, created_at, comment_id);
CREATE INDEX IF NOT EXISTS comments_status ON comments (status, created_at, comment_id);

CREATE INDEX IF NOT EXISTS photos_status ON photos (status, created_at);
CREATE INDEX IF NOT EXISTS photos_owner_status ON photos (owner, status);

CREATE INDEX IF NOT EXISTS jobs_target ON jobs (target);
CREATE INDEX IF NOT EXISTS reports_reporter ON reports (reporter);

CREATE TABLE IF NOT EXISTS profiles (
  account_id TEXT PRIMARY KEY,
  bio TEXT NOT NULL DEFAULT '',
  home_airport TEXT,                            
  avatar_photo_id TEXT,                         
  is_private INTEGER NOT NULL DEFAULT 0,        
  posts_count INTEGER NOT NULL DEFAULT 0,       
  flights_count INTEGER NOT NULL DEFAULT 0,     
  followers_count INTEGER NOT NULL DEFAULT 0,
  following_count INTEGER NOT NULL DEFAULT 0,
  airports_count INTEGER NOT NULL DEFAULT 0,    
  routes_count INTEGER NOT NULL DEFAULT 0,      
  places_rev INTEGER NOT NULL DEFAULT 0,        
  countries_count INTEGER NOT NULL DEFAULT 0,   
  countries_rev INTEGER NOT NULL DEFAULT -1,    
  last_post_at INTEGER NOT NULL DEFAULT 0,      
  updated_at INTEGER NOT NULL DEFAULT 0         
);
CREATE INDEX IF NOT EXISTS profiles_popular ON profiles (followers_count, account_id);
CREATE INDEX IF NOT EXISTS profiles_home ON profiles (home_airport, last_post_at);

CREATE TABLE IF NOT EXISTS profile_places (
  account_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  code TEXT NOT NULL,
  n INTEGER NOT NULL,
  PRIMARY KEY (account_id, kind, code)
);
CREATE INDEX IF NOT EXISTS profile_places_code ON profile_places (kind, code, account_id);

CREATE INDEX IF NOT EXISTS follows_follower_time ON follows (follower, created_at, followee);
CREATE INDEX IF NOT EXISTS follows_followee_time ON follows (followee, created_at, follower);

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


CREATE TRIGGER IF NOT EXISTS profiles_account_insert AFTER INSERT ON accounts
BEGIN
  INSERT INTO profiles (account_id) VALUES (NEW.account_id) ON CONFLICT DO NOTHING;
END;

CREATE TRIGGER IF NOT EXISTS profiles_account_delete AFTER DELETE ON accounts
BEGIN
  DELETE FROM profiles WHERE account_id = OLD.account_id;
  DELETE FROM profile_places WHERE account_id = OLD.account_id;
END;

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

CREATE TABLE IF NOT EXISTS activity (
  activity_id INTEGER PRIMARY KEY AUTOINCREMENT,
  recipient TEXT NOT NULL,                      
  kind TEXT NOT NULL,                           
  actor TEXT NOT NULL,                          
  post_id TEXT NOT NULL DEFAULT '',             
  comment_id TEXT NOT NULL DEFAULT '',          
  created_at INTEGER NOT NULL                   
);
CREATE INDEX IF NOT EXISTS activity_inbox ON activity (recipient);
CREATE UNIQUE INDEX IF NOT EXISTS activity_once ON activity (actor, recipient, kind, post_id, comment_id);

CREATE TABLE IF NOT EXISTS activity_seen (
  account_id TEXT PRIMARY KEY,
  seen_id INTEGER NOT NULL DEFAULT 0,
  unread INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS push_tokens (
  account_id TEXT NOT NULL,
  token TEXT NOT NULL,                          
  created_at INTEGER NOT NULL,                  
  PRIMARY KEY (account_id, token)
);
CREATE TABLE IF NOT EXISTS push_outbox (
  outbox_id INTEGER PRIMARY KEY,
  activity_id INTEGER NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL                   
);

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

CREATE INDEX IF NOT EXISTS posts_hot ON posts (status, hot_score, post_id);

CREATE TABLE IF NOT EXISTS trending (
  kind TEXT NOT NULL,               
  rank INTEGER NOT NULL,            
  key TEXT NOT NULL,                
  posts INTEGER NOT NULL,
  authors INTEGER NOT NULL,         
  likes INTEGER NOT NULL,
  computed_at INTEGER NOT NULL,     
  PRIMARY KEY (kind, rank)
) WITHOUT ROWID;

ALTER TABLE photos ADD COLUMN tint TEXT;

CREATE TABLE IF NOT EXISTS idempotency (
  account_id TEXT NOT NULL,
  idem_key TEXT NOT NULL,                      
  route TEXT NOT NULL,                         
  state TEXT NOT NULL DEFAULT 'pending',       
  result TEXT,                                 
  created_at INTEGER NOT NULL,                 
  PRIMARY KEY (account_id, idem_key)
) WITHOUT ROWID;

INSERT INTO d1_migrations (name) VALUES ('0004_feed_scale.sql'),('0005_profiles.sql'),('0006_activity.sql'),('0007_ranking.sql'),('0008_media.sql'),('0009_idempotency.sql');
