-- Linked devices (src/links.ts): a second browser or phone joins the same feed account with a short code. Additive
-- only: one new column and one small table. (0010 is another change's file; the two don't depend on each other.)

-- What to call a device in the list of linked devices ("Chrome on Windows"). NULL for the keys that were there before
-- this, and for a device that gave no name: the server fills in a default. account_keys.kind = 'linked' for a device
-- that joined with a code; 'device' stays the one that made the account.
ALTER TABLE account_keys ADD COLUMN label TEXT;

-- Codes waiting to be typed in. The account is the primary key, so an account has one live code at most and a new one
-- replaces it. Only a keyed SHA-256 of the code is stored. A used code's row is deleted in the same transaction that
-- adds the device, and the cron deletes expired ones.
CREATE TABLE IF NOT EXISTS link_codes (
  account_id TEXT PRIMARY KEY,
  code_hash TEXT NOT NULL UNIQUE,
  expires_at INTEGER NOT NULL                    -- ms
) WITHOUT ROWID;
