export interface Env {
  DB: D1Database;
  /** Domain whose Email Routing sends trips+<code>@domain to this Worker. Unset: email import is off. */
  EMAIL_DOMAIN?: string;
  /** Local part before the "+", default "trips". */
  EMAIL_LOCAL?: string;
  /** Optional comma-separated list of sender addresses allowed to import (default: anyone who knows the address). */
  ALLOWED_SENDERS?: string;
  /** "DMY" (default) or "MDY": how to read 03/04/2025 in emails. */
  DATE_ORDER?: string;
  /** Secret. The owner's own AeroDataBox key, used for every watched flight. */
  AERODATABOX_KEY?: string;
  /** Secret. Lets devices share their own AeroDataBox key, stored wrapped with this. */
  KEY_WRAP_SECRET?: string;
  /** Minutes between checks near departure and in flight. Default 15. */
  NEAR_POLL_MINUTES?: string;
  /** Provider lookups per key per UTC day. Default 25. */
  DAILY_POLL_BUDGET?: string;
}
