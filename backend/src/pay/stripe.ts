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

const SUB_ID = /^sub_[A-Za-z0-9]{1,100}$/;
/** A Checkout page, kept until it is paid or closed. */
const SESSION = /^cs_[A-Za-z0-9_]{1,200}$/;

/** The subscription a snapshot event is about. */
function subscriptionId(event: any): string | null {
  const o = event?.data?.object;
  const type = typeof event?.type === "string" ? event.type : "";
  let id: unknown = null;
  if (type.startsWith("customer.subscription.")) id = o?.id;
  else if (type.startsWith("checkout.session.")) id = o?.subscription;
  else if (type.startsWith("invoice.")) id = o?.parent?.subscription_details?.subscription ?? o?.subscription;
  if (id && typeof id === "object") id = (id as any).id;
  return typeof id === "string" && SUB_ID.test(id) ? id : null;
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

  async checkout(env, billingId, period, now, startAt, attempt) {
    const asOf = Date.now();
    const back = returnURL(env)!;
    const page = (outcome: string) => {
      const u = new URL(back);
      u.searchParams.set("plan", outcome);
      return u.toString();
    };
    // Two taps within ten minutes open the same page: everything sent must then be the same too, the expiry included.
    const slot = Math.floor(now / 600) * 600;
    const s = await api(env, "POST", "/checkout/sessions", {
      mode: "subscription",
      "line_items[0][price]": price(env, period)!,
      "line_items[0][quantity]": "1",
      "subscription_data[metadata][contrail_account]": billingId,
      "metadata[contrail_account]": billingId,
      "metadata[contrail_period]": period,
      // Stripe takes a trial end only two days or more ahead.
      ...(startAt && startAt > now + 2 * DAY + 600 ? { "subscription_data[trial_end]": String(startAt) } : {}),
      success_url: page("done"),
      cancel_url: page("cancelled"),
      expires_at: String(slot + 600 + 1860),
    }, { "idempotency-key": `contrail-${billingId}-${period}-${slot}-${startAt ?? 0}-${attempt}` });
    if (typeof s?.id !== "string" || !SESSION.test(s.id)) throw new HttpError(502, "provider_unavailable");
    const url = httpsURL(s.url);
    return { url, pending: openPage(s.id, billingId, period, url, s.livemode !== true, asOf) };
  },

  async webhook(env, req, body, now) {
    if (!(await stripeSignatureOK(req.headers.get("stripe-signature"), body, env.STRIPE_WEBHOOK_SECRET!.trim(), now))) throw new HttpError(400, "bad_signature");
    const event = parseJSON(body);
    if (typeof event.livemode === "boolean" && event.livemode !== (planMode(env) === "live")) return null;
    return subscriptionId(event);
  },

  async read(env, id, now): Promise<Subscription | null> {
    const asOf = Date.now();
    if (SESSION.test(id)) {
      const page = await api(env, "GET", `/checkout/sessions/${encodeURIComponent(id)}`);
      const period = page?.metadata?.contrail_period, owner = page?.metadata?.contrail_account;
      if (!page || (period !== "monthly" && period !== "yearly") || typeof owner !== "string" || !ID.test(owner)) return null;
      const sub = typeof page.subscription === "string" ? page.subscription : page.subscription?.id;
      if (page.status === "complete" && typeof sub === "string" && SUB_ID.test(sub)) return stripe.read(env, sub, now);
      const row = openPage(id, owner, period, typeof page.url === "string" ? page.url : null, page.livemode !== true, asOf);
      return page.status === "open" ? row : { ...row, state: "expired", handle: null };
    }
    const s = await api(env, "GET", `/subscriptions/${encodeURIComponent(id)}`);
    if (!s) return null;
    const item = s.items?.data?.[0];
    const owner = s.metadata?.contrail_account;
    const billingId = typeof owner === "string" && ID.test(owner) ? owner : null;
    // A plan bought before a price change has another price id, but still carries our mark. Without either, it is
    // something else sold from the same Stripe account.
    const interval = item?.price?.recurring?.interval;
    const period = periodOf(env, item?.price?.id) ?? (billingId ? (interval === "month" ? "monthly" : interval === "year" ? "yearly" : null) : null);
    if (!period) return null;
    // Newer API versions keep the period on the item, older ones on the subscription.
    const end = Number(item?.current_period_end ?? s.current_period_end ?? 0) || 0;
    const start = Number(item?.current_period_start ?? s.current_period_start ?? 0) || 0;
    const ending = s.cancel_at_period_end === true || typeof s.cancel_at === "number";
    let state: SubState;
    let expiresAt = end;
    let mayCharge = !ending;
    switch (s.status) {
      case "trialing":
        // Bought while an older plan's paid time was still running: nothing is paid until that ends, so nothing is
        // unlocked by this one. (If the older plan is refunded, Premium ends with it.)
        state = ending ? "expired" : "pending";
        expiresAt = 0;
        break;
      case "active":
        state = ending ? "cancelled" : "active";
        if (typeof s.cancel_at === "number") expiresAt = Math.min(end || s.cancel_at, s.cancel_at);
        break;
      case "past_due": {
        // The period has already moved on although the new one isn't paid: grace runs from its start. Stripe may go on
        // trying for weeks after that, whether or not the plan was cancelled meanwhile.
        const unpaidSince = end && end <= now ? end : start;
        expiresAt = unpaidSince + GRACE_DAYS * DAY;
        state = expiresAt > now ? "grace" : "on_hold";
        mayCharge = true;
        break;
      }
      case "unpaid":
        state = "on_hold";
        expiresAt = start;
        mayCharge = true;
        break;
      case "incomplete":
        state = "pending";
        expiresAt = 0;
        mayCharge = true;
        break;
      case "paused":
        state = "paused";
        expiresAt = 0;
        break;
      case "incomplete_expired": // never paid
        state = "expired";
        expiresAt = 0;
        mayCharge = false;
        break;
      default: // canceled
        state = "expired";
        expiresAt = Number(s.ended_at ?? 0) || Math.min(end, now);
        mayCharge = false;
    }
    const customer = typeof s.customer === "string" ? s.customer : s.customer?.id;
    return {
      provider: "stripe", externalId: id, billingId, period, state, expiresAt, renews: state === "active" || (state === "grace" && !ending) || (s.status === "trialing" && !ending), mayCharge,
      startsAt: s.status === "trialing" ? Number(s.trial_end) || undefined : undefined,
      test: s.livemode !== true, handle: typeof customer === "string" ? customer : null, asOf,
    };
  },

  async stop(env, id) {
    const s = await api(env, "POST", `/subscriptions/${encodeURIComponent(id)}`, { cancel_at_period_end: "true" });
    if (s?.cancel_at_period_end !== true && s?.status !== "canceled") throw new HttpError(502, "provider_unavailable");
  },

  async end(env, id) {
    // Cancelling at once also stops Stripe from collecting its open invoices.
    if (SESSION.test(id)) await api(env, "POST", `/checkout/sessions/${encodeURIComponent(id)}/expire`, {});
    else await api(env, "DELETE", `/subscriptions/${encodeURIComponent(id)}`);
  },

  async managePage(env, sub) {
    if (!sub.handle?.startsWith("cus_")) return null;
    const s = await api(env, "POST", "/billing_portal/sessions", { customer: sub.handle, return_url: returnURL(env)! });
    return httpsURL(s?.url);
  },
};

function openPage(id: string, billingId: string, period: Period, url: string | null, test: boolean, asOf: number): Subscription {
  return { provider: "stripe", externalId: id, billingId, period, state: "pending", expiresAt: 0, renews: false, mayCharge: false, test, handle: url, asOf };
}

/** Where Stripe sends the browser back to: always the owner's own setting, never something a request says. */
function returnURL(env: Env): string | null {
  try {
    const u = new URL(env.PLAN_RETURN_URL?.trim() ?? "");
    return u.protocol === "https:" ? u.toString() : null;
  } catch {
    return null;
  }
}
