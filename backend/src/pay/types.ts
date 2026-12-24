// What every payment provider gives the plan code (src/plans.ts), whatever its own API looks like.

import type { Env } from "../env";

export type Period = "monthly" | "yearly";
export type ProviderName = "apple" | "google" | "stripe" | "razorpay";
export type PlanMode = "off" | "test" | "live";

/**
 * A subscription's state at the provider.
 *   pending    not paid yet
 *   active     paid until expiresAt
 *   grace      a renewal payment failed and is being retried; still unlocked until expiresAt
 *   cancelled  won't renew; unlocked until expiresAt
 *   paused, expired, refunded  locked
 */
export type SubState = "pending" | "active" | "grace" | "cancelled" | "paused" | "expired" | "refunded";

export interface Subscription {
  provider: ProviderName;
  externalId: string;
  /** The Contrail account the provider was told about when it was bought, if any. */
  accountId: string | null;
  period: Period;
  state: SubState;
  /** Unix seconds. */
  expiresAt: number;
  renews: boolean;
  test: boolean;
  handle: string | null;
  /** Unix milliseconds this was true at the provider. */
  asOf: number;
}

export interface Offer {
  provider: ProviderName;
  period: Period;
  /** Smallest currency unit (paise, cents). */
  amount: number;
  currency: string;
}

/** A provider that sells on the web. Stripe and Razorpay both fit behind this, and nothing else knows which is which. */
export interface WebProvider {
  name: "stripe" | "razorpay";
  ready(env: Env): boolean;
  offer(env: Env, period: Period): Promise<Offer>;
  /** Starts a purchase and returns the provider's own payment page, plus a row to keep when it already has an id. */
  checkout(env: Env, accountId: string, period: Period, now: number): Promise<{ url: string; pending: Subscription | null }>;
  /** Checks a webhook's signature and returns the subscription it is about, or null when it is about something else. */
  webhook(env: Env, req: Request, body: Uint8Array, now: number): Promise<string | null>;
  /** The subscription as it is now, or null when it isn't a Contrail plan. */
  read(env: Env, id: string, now: number): Promise<Subscription | null>;
  /** Stops it from renewing; the paid time stays. */
  stop(env: Env, id: string): Promise<void>;
  /** A page of the provider's where the customer manages it, or null when it has none. */
  managePage(env: Env, sub: { handle: string | null }): Promise<string | null>;
}

/** Days a failed renewal keeps Premium while the provider retries the payment. */
export const GRACE_DAYS = 7;
export const DAY = 86_400;

export function planMode(env: Env): PlanMode {
  const m = env.PLAN_MODE?.trim().toLowerCase();
  return m === "test" || m === "live" ? m : "off";
}
