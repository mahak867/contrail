// Stripe Billing for the web app: hosted Checkout, the customer portal and signed webhooks. No SDK, five endpoints.

import type { Env } from "../env";
import { HttpError } from "../http";
import { ID } from "../photos";
import { call, hmacHex, httpsURL, parseJSON, sameSignature } from "./http";
import { DAY, GRACE_DAYS, type Offer, type Period, type Subscription, type SubState, type WebProvider, planMode } from "./types";

const API = "https://api.stripe.com/v1";
/** Seconds a webhook's signature stays valid: Stripe's own libraries use five minutes. */
export const STRIPE_TOLERANCE = 300;

function price(env: Env, period: Period): string | undefined {
  return (period === "monthly" ? env.STRIPE_PRICE_MONTHLY : env.STRIPE_PRICE_YEARLY)?.trim() || undefined;
}

function periodOf(env: Env, priceId: unknown): Period | null {
  if (typeof priceId !== "string" || !priceId) return null;
  if (priceId === price(env, "monthly")) return "monthly";
  if (priceId === price(env, "yearly")) return "yearly";
  return null;
}

/** A test server takes only test keys and a live server only live ones, so the two can't be mixed up. */
function keyFits(env: Env): boolean {
  const kind = /^(?:sk|rk)_(test|live)_/.exec(env.STRIPE_SECRET_KEY?.trim() ?? "")?.[1];
  return kind !== undefined && kind === planMode(env);
}

function api(env: Env, method: string, path: string, form?: Record<string, string>, headers: Record<string, string> = {}): Promise<any> {
  return call(API + path, {
    method,
    headers: {
      authorization: `Bearer ${env.STRIPE_SECRET_KEY!.trim()}`,
      ...(form ? { "content-type": "application/x-www-form-urlencoded" } : {}),
      ...headers,
    },
    body: form ? new URLSearchParams(form).toString() : undefined,
  });
}

/** Stripe-Signature: "t=<seconds>,v1=<hex>[,v1=<hex>...]"; the signed text is "<t>.<raw body>". */
export async function stripeSignatureOK(header: string | null, body: Uint8Array, secret: string, now: number): Promise<boolean> {
  if (!header) return false;
  let t = "";
  const given: string[] = [];
  for (const part of header.split(",")) {
    const eq = part.indexOf("=");
    const k = part.slice(0, eq).trim(), v = part.slice(eq + 1).trim();
    if (k === "t") t = v;
    else if (k === "v1") given.push(v);
  }
  if (!/^\d{1,12}$/.test(t) || given.length === 0 || given.length > 10) return false;
  const prefix = new TextEncoder().encode(`${t}.`);
  const signed = new Uint8Array(prefix.length + body.length);
  signed.set(prefix);
  signed.set(body, prefix.length);
  const expected = await hmacHex(secret, signed);
  let ok = false;
  for (const g of given) if (sameSignature(g, expected)) ok = true;
  return ok && Math.abs(now - Number(t)) <= STRIPE_TOLERANCE;
}

/** The subscription a snapshot event is about. */
function subscriptionId(event: any): string | null {
  const o = event?.data?.object;
  const type = typeof event?.type === "string" ? event.type : "";
  let id: unknown = null;
  if (type.startsWith("customer.subscription.")) id = o?.id;
  else if (type.startsWith("checkout.session.")) id = o?.subscription;
  else if (type.startsWith("invoice.")) id = o?.parent?.subscription_details?.subscription ?? o?.subscription;
  if (id && typeof id === "object") id = (id as any).id;
  return typeof id === "string" && /^sub_[A-Za-z0-9]{1,100}$/.test(id) ? id : null;
}

export const stripe: WebProvider = {
  name: "stripe",

  ready(env) {
    return keyFits(env) && Boolean(env.STRIPE_WEBHOOK_SECRET?.trim() && price(env, "monthly") && price(env, "yearly") && returnURL(env));
  },

  async offer(env, period): Promise<Offer> {
    const p = await api(env, "GET", `/prices/${encodeURIComponent(price(env, period)!)}`);
    const interval = period === "monthly" ? "month" : "year";
    // A price set up wrongly must not be shown as something else.
    if (!p || p.active === false || p.recurring?.interval !== interval || (p.recurring?.interval_count ?? 1) !== 1 || !Number.isInteger(p.unit_amount) || typeof p.currency !== "string") {
      throw new HttpError(502, "provider_unavailable");
    }
    return { provider: "stripe", period, amount: p.unit_amount, currency: p.currency.toUpperCase() };
  },

  async checkout(env, accountId, period, now) {
    const back = returnURL(env)!;
    const page = (outcome: string) => {
      const u = new URL(back);
      u.searchParams.set("plan", outcome);
      return u.toString();
    };
    const s = await api(env, "POST", "/checkout/sessions", {
      mode: "subscription",
      "line_items[0][price]": price(env, period)!,
      "line_items[0][quantity]": "1",
      client_reference_id: accountId,
      "subscription_data[metadata][contrail_account]": accountId,
      success_url: page("done"),
      cancel_url: page("cancelled"),
      // Two taps within ten minutes open the same payment page instead of two purchases.
    }, { "idempotency-key": `contrail-${accountId}-${period}-${Math.floor(now / 600)}` });
    return { url: httpsURL(s?.url), pending: null };
  },

  async webhook(env, req, body, now) {
    if (!(await stripeSignatureOK(req.headers.get("stripe-signature"), body, env.STRIPE_WEBHOOK_SECRET!.trim(), now))) throw new HttpError(400, "bad_signature");
    const event = parseJSON(body);
    if (typeof event.livemode === "boolean" && event.livemode !== (planMode(env) === "live")) return null;
    return subscriptionId(event);
  },

  async read(env, id, now): Promise<Subscription | null> {
    const asOf = Date.now();
    const s = await api(env, "GET", `/subscriptions/${encodeURIComponent(id)}`);
    if (!s) return null;
    const item = s.items?.data?.[0];
    const period = periodOf(env, item?.price?.id);
    // Something else sold from the same Stripe account.
    if (!period) return null;
    // Newer API versions keep the period on the item, older ones on the subscription.
    const end = Number(item?.current_period_end ?? s.current_period_end ?? 0) || 0;
    const start = Number(item?.current_period_start ?? s.current_period_start ?? 0) || 0;
    const ending = s.cancel_at_period_end === true || typeof s.cancel_at === "number";
    const lastDay = typeof s.cancel_at === "number" ? Math.min(end || s.cancel_at, s.cancel_at) : end;
    let state: SubState;
    let expiresAt = end;
    switch (s.status) {
      case "trialing":
      case "active":
        state = ending ? "cancelled" : "active";
        if (ending) expiresAt = lastDay;
        break;
      case "past_due":
        // The period has already moved on although the new one isn't paid: grace runs from its start.
        state = "grace";
        expiresAt = (end && end <= now ? end : start) + GRACE_DAYS * DAY;
        break;
      case "incomplete":
        state = "pending";
        expiresAt = 0;
        break;
      case "paused":
        state = "paused";
        expiresAt = 0;
        break;
      default: // canceled, unpaid, incomplete_expired
        state = "expired";
        expiresAt = Number(s.ended_at ?? 0) || Math.min(end, now);
    }
    const account = s.metadata?.contrail_account;
    const customer = typeof s.customer === "string" ? s.customer : s.customer?.id;
    return {
      provider: "stripe", externalId: id, accountId: typeof account === "string" && ID.test(account) ? account : null, period, state, expiresAt,
      renews: state === "active" || (state === "grace" && !ending), test: s.livemode !== true, handle: typeof customer === "string" ? customer : null, asOf,
    };
  },

  async stop(env, id) {
    await api(env, "POST", `/subscriptions/${encodeURIComponent(id)}`, { cancel_at_period_end: "true" });
  },

  async managePage(env, sub) {
    if (!sub.handle) return null;
    const s = await api(env, "POST", "/billing_portal/sessions", { customer: sub.handle, return_url: returnURL(env)! });
    return httpsURL(s?.url);
  },
};

/** Where Stripe sends the browser back to: always the owner's own setting, never something a request says. */
function returnURL(env: Env): string | null {
  try {
    const u = new URL(env.PLAN_RETURN_URL?.trim() ?? "");
    return u.protocol === "https:" ? u.toString() : null;
  } catch {
    return null;
  }
}
