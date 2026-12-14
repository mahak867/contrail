-- Live pages: one flight shared as a web page at /s/<sid>. blob is AES-256-GCM ciphertext made on the device;
-- the key stays in the link's #fragment, so the server never has it. owner is SHA-256 of the share's own write
-- token (not a sync id), so a share isn't linked to anyone's synced data. expires_at (Unix seconds) is landing
-- plus 6 hours; reads stop then and the cron job deletes the row.
CREATE TABLE IF NOT EXISTS shares (
  sid TEXT PRIMARY KEY,
  owner TEXT NOT NULL,
  blob TEXT NOT NULL,
  updated_at INTEGER NOT NULL,
  expires_at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS shares_expires ON shares (expires_at);
