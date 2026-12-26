-- Which version someone on the early access list signed up for: 'free' or 'premium' (at the early price). Additive only.
-- Everyone already on the list counts as 'free'. Nobody has paid anything: it is a choice, not a purchase.
-- Apply it before deploying the server that uses it; the server before it keeps working with the new column.
-- (0014 is another change's file; neither depends on the other.)
ALTER TABLE early_access ADD COLUMN plan TEXT NOT NULL DEFAULT 'free';
