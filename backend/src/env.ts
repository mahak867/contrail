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

  // Flight feed (src/social.ts). Off until FEED_SECRET is set.
  /** Secret. Signs photo upload and read URLs; setting it turns the flight feed on. */
  FEED_SECRET?: string;
  /** Optional R2 bucket for feed photos. Without it, photos are stored in D1. */
  PHOTOS?: R2Bucket;
  /** Secret. Bearer token of the optional background helper (oracle/). Unset: no background jobs are queued. */
  JOBS_TOKEN?: string;
  /** Secret. Bearer token for the moderation routes (/v1/mod/...). Unset: only the automatic rules run. */
  MOD_TOKEN?: string;
  /** Distinct reports that hide a post or comment until it is reviewed. Default 3. */
  REPORT_HIDE_THRESHOLD?: string;
  /** Seconds the first page of the public "Everyone" feed is kept in the edge cache. Default 30, "0" turns it off. */
  FEED_CACHE_SECONDS?: string;

  // Contrail Premium (docs/PREMIUM.md). Off until PLAN_MODE is "test" or "live".
  PLAN_MODE?: string;
  /** "off" stops new sales; existing plans, cancelling and webhooks go on. */
  PLAN_SALES?: string;
  /** Where Stripe sends the browser after paying: the web app's plan page (https). */
  PLAN_RETURN_URL?: string;
  APPLE_BUNDLE_ID?: string;
  APPLE_PRODUCT_MONTHLY?: string;
  APPLE_PRODUCT_YEARLY?: string;
  /** SHA-256 of Xcode's local StoreKit certificate. Read only when PLAN_MODE is "test". */
  APPLE_TEST_CERT_SHA256?: string;
  GOOGLE_PACKAGE?: string;
  GOOGLE_PRODUCT_MONTHLY?: string;
  GOOGLE_PRODUCT_YEARLY?: string;
  /** Secret. The JSON key of a Google service account that may read this app's orders. */
  GOOGLE_SERVICE_ACCOUNT?: string;
  /** Secret. 32 characters or more, in the address given to Pub/Sub. */
  GOOGLE_HOOK_TOKEN?: string;
  /** Secret. */
  STRIPE_SECRET_KEY?: string;
  /** Secret. */
  STRIPE_WEBHOOK_SECRET?: string;
  STRIPE_PRICE_MONTHLY?: string;
  STRIPE_PRICE_YEARLY?: string;
  RAZORPAY_KEY_ID?: string;
  /** Secret. */
  RAZORPAY_KEY_SECRET?: string;
  /** Secret. */
  RAZORPAY_WEBHOOK_SECRET?: string;
  RAZORPAY_PLAN_MONTHLY?: string;
  RAZORPAY_PLAN_YEARLY?: string;

  // Optional Workers Rate Limiting bindings (see wrangler.toml). When bound, the per-minute limits use them instead
  // of a D1 counter, so ordinary requests write nothing to D1.
  /** Requests per minute per IP. */
  IP_LIMITER?: RateLimit;
  /** Requests per minute per device key. */
  KEY_LIMITER?: RateLimit;
  /** Photo reads per minute per IP (edge-cache misses only). */
  PHOTO_LIMITER?: RateLimit;

  // Every limit in src/ratelimit.ts (LIMITS), src/social.ts (SOCIAL_LIMITS) and src/links.ts (LINK_LIMITS) can be
  // overridden with a variable named RATE_<NAME>, e.g. RATE_POSTS_PER_HOUR = "20". They are read by name, so they
  // aren't listed here.
}
