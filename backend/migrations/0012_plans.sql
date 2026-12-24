-- Contrail Premium (docs/PREMIUM.md). Additive only: one new table and three columns with defaults.
-- Apply it before the Worker that needs it: the older Worker runs fine with it, the newer one can't run without it.
--
-- accounts.status gains a value, 'unnamed': an account made by a purchase on a device that has no feed account yet.
-- The feed treats it as no account until it gets a name; every feed query already asks for status = 'active'.

-- When Premium ends for this account, in unix seconds (0 = never had it). Worked out from subscriptions whenever one
-- changes, so a feed card can show the Premium mark from the account row it already reads.
ALTER TABLE accounts ADD COLUMN premium_until INTEGER NOT NULL DEFAULT 0;
-- 1 = show the Premium mark beside the name in the feed.
ALTER TABLE accounts ADD COLUMN show_badge INTEGER NOT NULL DEFAULT 1;
-- What the payment providers know the account as: random, so a payer's name there can't be tied to public posts here.
ALTER TABLE accounts ADD COLUMN billing_id TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS accounts_billing ON accounts (billing_id) WHERE billing_id IS NOT NULL;

-- One row per subscription at a payment provider. Rows are kept after the account is deleted (account_id NULL), so
-- a store purchase can be restored to a new account and a web plan can still be stopped.
CREATE TABLE IF NOT EXISTS subscriptions (
  provider TEXT NOT NULL,                       -- apple | google | stripe | razorpay
  external_id TEXT NOT NULL,                    -- the provider's id (Google: SHA-256 of the purchase token)
  account_id TEXT,                              -- who has it; NULL once that account is deleted
  period TEXT NOT NULL,                         -- monthly | yearly
  state TEXT NOT NULL,                          -- pending | active | grace | on_hold | cancelled | paused | expired | refunded
  expires_at INTEGER NOT NULL DEFAULT 0,        -- end of the paid (or grace) time, unix seconds
  purchased_at INTEGER NOT NULL DEFAULT 0,      -- Apple: when the newest transaction was made, unix ms
  access_until INTEGER NOT NULL DEFAULT 0,      -- when Premium stops; a day past expires_at while it renews
  renews INTEGER NOT NULL DEFAULT 0,
  may_charge INTEGER NOT NULL DEFAULT 0,        -- 1 while the provider may still take a payment, unlocked or not
  stop_requested INTEGER NOT NULL DEFAULT 0,    -- 1 once cancelled through Contrail (Razorpay doesn't report it back)
  duplicate INTEGER NOT NULL DEFAULT 0,         -- 1 when it was paid while another plan ran; stopped, and owed a refund
  moves INTEGER NOT NULL DEFAULT 0,             -- times it changed accounts since moves_since (unix seconds)
  moves_since INTEGER NOT NULL DEFAULT 0,
  test INTEGER NOT NULL DEFAULT 0,              -- 1 for sandbox and test-mode purchases
  handle TEXT,                                  -- what the provider needs later: purchase token, customer, page address
  as_of INTEGER NOT NULL,                       -- unix ms this state was true at; an older one never replaces a newer
  next_check INTEGER,                           -- unix seconds to read it again from the provider; NULL = no need
  created_at INTEGER NOT NULL,                  -- unix seconds
  PRIMARY KEY (provider, external_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS subscriptions_account ON subscriptions (account_id, access_until);
CREATE INDEX IF NOT EXISTS subscriptions_due ON subscriptions (next_check) WHERE next_check IS NOT NULL;
