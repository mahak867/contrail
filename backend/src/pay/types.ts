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
 *   on_hold    the grace is over but the provider may still collect the payment; locked
 *   cancelled  won't renew; unlocked until expiresAt
 *   paused, expired, refunded  locked
 */
export type SubState = "pending" | "active" | "grace" | "on_hold" | "cancelled" | "paused" | "expired" | "refunded";

export interface Subscription {
  provider: ProviderName;
  externalId: string;
  /** The Contrail account's billing id, as given to the provider when it was bought; null when it has none. */
  billingId: string | null;
  period: Period;
  state: SubState;
  /** Unix seconds. */
  expiresAt: number;
  renews: boolean;
  /** The provider may still take a payment for it, now or at the next renewal. */
  mayCharge: boolean;
  test: boolean;
  handle: string | null;
  /** For one agreed to that hasn't begun: when its first payment is due, unix seconds. */
  startsAt?: number;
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
  /**
   * Opens the provider's own payment page and returns it with a row to keep while it is unpaid. `startAt` puts off the
   * first payment to the end of time already paid for. `attempt` tells a new page from a repeat of the last request.
   */
  checkout(env: Env, billingId: string, period: Period, now: number, startAt: number | null, attempt: number): Promise<{ url: string; pending: Subscription }>;
  /** Checks a webhook's signature and returns the subscription it is about, or null when it is about something else. */
  webhook(env: Env, req: Request, body: Uint8Array, now: number): Promise<string | null>;
  /**
   * The subscription as it is now, or null when it isn't a Contrail plan. For an unpaid page that has since been paid,
   * the answer has the new subscription's id.
   */
  read(env: Env, id: string, now: number): Promise<Subscription | null>;
  /** Stops it from renewing; the paid time stays. Throws unless the provider confirmed it. */
  stop(env: Env, id: string): Promise<void>;
  /** Ends an unpaid page or a plan with a failed payment at once, so nothing more is collected. */
  end(env: Env, id: string): Promise<void>;
  /** A page of the provider's where the customer manages it, or null when it has none. */
  managePage(env: Env, sub: { handle: string | null }): Promise<string | null>;
}

/** Days a failed renewal keeps Premium while the provider retries the payment. */
export const GRACE_DAYS = 7;
export const DAY = 86_400;

/** Selling can be paused without touching the plans people have: PLAN_SALES = "off". */
export function selling(env: Env): boolean {
  return planMode(env) !== "off" && env.PLAN_SALES?.trim().toLowerCase() !== "off";
}

export function planMode(env: Env): PlanMode {
  const m = env.PLAN_MODE?.trim().toLowerCase();
  return m === "test" || m === "live" ? m : "off";
}
