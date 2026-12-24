// Razorpay Subscriptions for the web app: a hosted payment page (UPI Autopay, cards) and signed webhooks.

import { toBase64 } from "../crypto";
import type { Env } from "../env";
import { HttpError } from "../http";
import { ID } from "../photos";
import { call, hmacHex, httpsURL, parseJSON, sameSignature } from "./http";
import { DAY, GRACE_DAYS, type Offer, type Period, type Subscription, type SubState, type WebProvider, planMode } from "./types";

const API = "https://api.razorpay.com/v1";
/** Razorpay needs a number of payments up front: ten years of them. */
const TOTAL_COUNT: Record<Period, number> = { monthly: 120, yearly: 10 };
/** An unpaid payment page stops working after this many seconds. */
export const CHECKOUT_TTL = 3600;

function plan(env: Env, period: Period): string | undefined {
  return (period === "monthly" ? env.RAZORPAY_PLAN_MONTHLY : env.RAZORPAY_PLAN_YEARLY)?.trim() || undefined;
}

function periodOf(env: Env, planId: unknown): Period | null {
  if (typeof planId !== "string" || !planId) return null;
  if (planId === plan(env, "monthly")) return "monthly";
  if (planId === plan(env, "yearly")) return "yearly";
  return null;
}

function keyFits(env: Env): boolean {
  const kind = /^rzp_(test|live)_/.exec(env.RAZORPAY_KEY_ID?.trim() ?? "")?.[1];
  return kind !== undefined && kind === planMode(env);
}

function api(env: Env, method: string, path: string, body?: unknown, on400?: () => null): Promise<any> {
  const auth = toBase64(new TextEncoder().encode(`${env.RAZORPAY_KEY_ID!.trim()}:${env.RAZORPAY_KEY_SECRET!.trim()}`));
  return call(API + path, {
    method,
    headers: { authorization: `Basic ${auth}`, ...(body === undefined ? {} : { "content-type": "application/json" }) },
    body: body === undefined ? undefined : JSON.stringify(body),
  }, on400);
}

const SUB_ID = /^sub_[A-Za-z0-9]{1,40}$/;

export const razorpay: WebProvider = {
  name: "razorpay",

  ready(env) {
    return keyFits(env) && Boolean(env.RAZORPAY_KEY_SECRET?.trim() && env.RAZORPAY_WEBHOOK_SECRET?.trim() && plan(env, "monthly") && plan(env, "yearly"));
  },

  async offer(env, period): Promise<Offer> {
    const p = await api(env, "GET", `/plans/${encodeURIComponent(plan(env, period)!)}`);
    if (!p || p.period !== period || (p.interval ?? 1) !== 1 || !Number.isInteger(p.item?.amount) || typeof p.item?.currency !== "string") throw new HttpError(502, "provider_unavailable");
    return { provider: "razorpay", period, amount: p.item.amount, currency: p.item.currency.toUpperCase() };
  },

  async checkout(env, accountId, period, now) {
    const asOf = Date.now();
    const s = await api(env, "POST", "/subscriptions", {
      plan_id: plan(env, period),
      total_count: TOTAL_COUNT[period],
      expire_by: now + CHECKOUT_TTL,
      customer_notify: true,
      notes: { contrail_account: accountId },
    });
    if (typeof s?.id !== "string" || !SUB_ID.test(s.id)) throw new HttpError(502, "provider_unavailable");
    const url = httpsURL(s.short_url);
    return {
      url,
      pending: { provider: "razorpay", externalId: s.id, accountId, period, state: "pending", expiresAt: 0, renews: false, test: planMode(env) === "test", handle: url, asOf },
    };
  },

  async webhook(env, req, body) {
    const given = req.headers.get("x-razorpay-signature") ?? "";
    if (!sameSignature(given, await hmacHex(env.RAZORPAY_WEBHOOK_SECRET!.trim(), body))) throw new HttpError(400, "bad_signature");
    const event = parseJSON(body);
    if (typeof event.event !== "string" || !event.event.startsWith("subscription.")) return null;
    const id = event.payload?.subscription?.entity?.id;
    return typeof id === "string" && SUB_ID.test(id) ? id : null;
  },

  async read(env, id, now): Promise<Subscription | null> {
    const asOf = Date.now();
    const s = await api(env, "GET", `/subscriptions/${encodeURIComponent(id)}`);
    const period = periodOf(env, s?.plan_id);
    if (!s || !period) return null;
    const start = Number(s.current_start ?? 0) || 0;
    const end = Number(s.current_end ?? 0) || 0;
    const paid = Number(s.paid_count ?? 0) > 0;
    let state: SubState;
    let expiresAt = end;
    switch (s.status) {
      case "active":
        state = paid ? "active" : "pending";
        break;
      case "pending":
        // A renewal failed and is being retried. If the first payment never came through there is nothing to extend.
        state = paid ? "grace" : "pending";
        expiresAt = (end && end <= now ? end : start) + GRACE_DAYS * DAY;
        break;
      case "completed":
        state = "cancelled";
        break;
      case "paused":
        state = "paused";
        break;
      case "created":
      case "authenticated":
        state = "pending";
        break;
      case "cancelled":
        // Stopped at the end of its time (ended_at is then that end), or cut short from the dashboard.
        state = "expired";
        expiresAt = Number(s.ended_at ?? 0) || Math.min(end, now);
        break;
      default: // halted, expired
        state = "expired";
        expiresAt = Math.min(end, now);
    }
    if (state === "pending" || state === "paused") expiresAt = 0;
    const account = s.notes?.contrail_account;
    return {
      provider: "razorpay", externalId: id, accountId: typeof account === "string" && ID.test(account) ? account : null, period, state, expiresAt,
      renews: state === "active" || state === "grace", test: planMode(env) === "test", handle: typeof s.short_url === "string" ? s.short_url : null, asOf,
    };
  },

  async stop(env, id) {
    const path = `/subscriptions/${encodeURIComponent(id)}/cancel`;
    // Razorpay refuses "at the end of the cycle" when no paid cycle is running or it is the last one; then stop it now.
    let refused = false;
    await api(env, "POST", path, { cancel_at_cycle_end: true }, () => { refused = true; return null; });
    if (!refused) return;
    const s = await this.read(env, id, Math.floor(Date.now() / 1000));
    // Active in its last cycle: it ends by itself, and cutting it short would take away paid time.
    if (!s || s.state === "active" || s.state === "cancelled" || s.state === "expired") return;
    await api(env, "POST", path, { cancel_at_cycle_end: false });
  },

  async managePage() {
    return null;
  },
};
