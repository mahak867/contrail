-- The early access list (src/early.ts): people who asked to hear when Contrail is ready. Additive only: one small
-- table, tied to nothing else. (0010 and 0012 are other changes' files; none of them depend on each other.)
--
-- The email in lower case is the key, so signing up twice is one row. price and currency are the answer to "what would
-- you pay a month", NULL when it was skipped. Nothing else about the person is kept, not even their network address.
CREATE TABLE IF NOT EXISTS early_access (
  email TEXT PRIMARY KEY,
  price TEXT,                                    -- 'free' | 'low' | 'mid' | 'high'
  currency TEXT,                                 -- 'INR' | 'USD', NULL with 'free'
  created_at INTEGER NOT NULL                    -- seconds
) WITHOUT ROWID;
