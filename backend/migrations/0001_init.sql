-- Contrail backend schema (Cloudflare D1). Ids are hex SHA-256 of a device auth token, never the sync key.

-- One end-to-end encrypted document per sync key: the tracked flights and settings, sealed on the device.
CREATE TABLE IF NOT EXISTS sync_docs (
  id TEXT PRIMARY KEY,
  version INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  blob TEXT NOT NULL
);

-- Flights a sync key asked the server to check. key = "UA841|2025-01-15"; dep/arr in Unix seconds.
CREATE TABLE IF NOT EXISTS watches (
  id TEXT NOT NULL,
  fkey TEXT NOT NULL,
  dep INTEGER NOT NULL,
  arr INTEGER NOT NULL,
  PRIMARY KEY (id, fkey)
);
CREATE INDEX IF NOT EXISTS watches_fkey ON watches (fkey);

-- One cached status per flight, shared by every device that watches it. data is the provider's JSON answer.
CREATE TABLE IF NOT EXISTS statuses (
  fkey TEXT PRIMARY KEY,
  dep INTEGER NOT NULL,
  arr INTEGER NOT NULL,
  next_poll INTEGER NOT NULL,
  fetched_at INTEGER,
  changed_at INTEGER,
  signature TEXT,
  data TEXT
);
CREATE INDEX IF NOT EXISTS statuses_next ON statuses (next_poll);

-- A user's own provider key, only when they chose to share it, wrapped with the KEY_WRAP_SECRET Worker secret.
CREATE TABLE IF NOT EXISTS provider_keys (
  id TEXT PRIMARY KEY,
  wrapped TEXT NOT NULL
);

-- Email import: trips+<code>@domain delivers to the sync key that registered <code>.
CREATE TABLE IF NOT EXISTS inboxes (
  code TEXT PRIMARY KEY,
  id TEXT NOT NULL UNIQUE,
  public_key TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

-- Flights found in an email, sealed to the device's X25519 public key.
CREATE TABLE IF NOT EXISTS inbox_items (
  item_id TEXT PRIMARY KEY,
  id TEXT NOT NULL,
  received_at INTEGER NOT NULL,
  box TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS inbox_items_id ON inbox_items (id, received_at);

-- Fixed-window rate limit counters.
CREATE TABLE IF NOT EXISTS rate (
  bucket TEXT PRIMARY KEY,
  win INTEGER NOT NULL,
  count INTEGER NOT NULL
);

-- Provider lookups per owner ("env" or a sync id) per UTC day.
CREATE TABLE IF NOT EXISTS budgets (
  owner TEXT NOT NULL,
  day TEXT NOT NULL,
  used INTEGER NOT NULL,
  PRIMARY KEY (owner, day)
);
