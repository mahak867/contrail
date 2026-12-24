// Contrail Premium: who has it, what it unlocks, and how a purchase becomes a plan. See docs/PREMIUM.md for the
// contract the apps build on.
//
//   GET  /v1/plan                 the account's plan and unlocked features
//   POST /v1/plan/account         ids to attach to a store purchase (makes an unnamed account if there is none)
//   POST /v1/plan/apple           {transaction, restore?}    a StoreKit signed transaction
//   POST /v1/plan/google          {purchaseToken, restore?}  a Play Billing purchase token
//   GET  /v1/plan/offers          what the web app can sell, with the provider's own prices
//   POST /v1/plan/checkout        {provider, period}         web only: the provider's payment page
//   POST /v1/plan/manage          where to manage the plan
//   POST /v1/plan/cancel          stop a web plan from renewing
//   PUT  /v1/plan/badge           {show}                     the Premium mark in the feed
//   POST /v1/pay/<provider>       webhooks: signed by the provider, no device token
//
// Off until PLAN_MODE is "test" or "live": then nothing is locked and nothing can be bought.
//
// The plan belongs to the feed account, so linked devices share it. Subscriptions are filed per provider in one table
// (migrations/0010_plans.sql); accounts.premium_until is worked out from them in the same batch as every change.

import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { MAX_JWS, type AppleTransaction, accountUUID, appleReady, readNotification, readTransaction } from "./pay/apple";
import { type GooglePurchase, PURCHASE_TOKEN, acknowledge, googleId, googleReady, readPurchase, tokenFromPush } from "./pay/google";
import { parseJSON } from "./pay/http";
import { CHECKOUT_TTL, razorpay } from "./pay/razorpay";
import { stripe } from "./pay/stripe";
import { DAY, type Offer, type Period, type ProviderName, type Subscription, type SubState, type WebProvider, planMode } from "./pay/types";
import { newId, sameHex } from "./photos";
import { check } from "./ratelimit";
import { sha256Hex } from "./crypto";

export const FEATURES = ["early_warnings", "plane_history", "full_replays", "detailed_stats", "feed_extras"] as const;
export type Feature = (typeof FEATURES)[number];

/** Seconds a renewing plan stays unlocked past its end, for a renewal notice that arrives late. */
export const RENEWAL_LEEWAY = DAY;
/** How long an app may rely on its last answer without a connection. */
export const OFFLINE_SECONDS = 7 * DAY;
/** Subscriptions one cron run reads again. Each is one or two calls to a provider. */
export const CHECKS_PER_RUN = 10;
const SMALL_BODY = 16_384;
const HOOK_BODY = 262_144;

const WEB: Record<string, WebProvider> = { stripe, razorpay };

export function paymentsReady(env: Env): ProviderName[] {
  if (planMode(env) === "off") return [];
  const out: ProviderName[] = [];
  if (appleReady(env)) out.push("apple");
  if (googleReady(env)) out.push("google");
  if (stripe.ready(env)) out.push("stripe");
  if (razorpay.ready(env)) out.push("razorpay");
  return out;
}

/** For GET /v1/info. */
export function planFeatures(env: Env) {
  return { plans: planMode(env), payments: paymentsReady(env) };
}

/** True while an account row's premium_until says it has Premium and plans are on. */
export function isPremium(env: Env, premiumUntil: number | null | undefined, now: number): boolean {
  return planMode(env) !== "off" && (premiumUntil ?? 0) > now;
}

/** `premium: true` on an author with the mark, nothing on anyone else. */
export function premiumMark(until: number | null | undefined, now: number): { premium?: true } {
  return (until ?? 0) > now ? { premium: true } : {};
}

/** Accounts `x` in SQL: when their Premium mark ends, or 0 when they hide it. */
export const premiumColumn = (x: string) => `(CASE WHEN ${x}.show_badge = 1 THEN ${x}.premium_until ELSE 0 END)`;

// MARK: Accounts

export interface PlanAccount {
  account_id: string;
  status: string;
  premium_until: number;
  show_badge: number;
}

/** The account behind a device, also one a purchase made that has no feed name yet (status 'unnamed'). */
export function planAccountFor(env: Env, keyId: string): Promise<PlanAccount | null> {
  return env.DB.prepare(
    "SELECT a.account_id, a.status, a.premium_until, a.show_badge FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1",
  )
    .bind(keyId)
    .first<PlanAccount>();
}

/** The device's account, made without a name when there is none: Apple doesn't allow asking for a sign-up to buy. */
async function ensureAccount(env: Env, keyId: string, ip: string, now: number): Promise<PlanAccount> {
  const existing = await planAccountFor(env, keyId);
  if (existing) return existing;
  await check(env.DB, `pacct:${ip}`, 30, 3600, now);
  const id = newId(), at = Date.now();
  // Two requests at once: the key goes to one of them, and the other's account row is dropped again.
  await env.DB.batch([
    env.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, '', ?2, 'unnamed')").bind(id, at),
    env.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'device', ?3) ON CONFLICT (key_id) DO NOTHING").bind(keyId, id, at),
    env.DB.prepare("DELETE FROM accounts WHERE account_id = ?1 AND NOT EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?1)").bind(id),
  ]);
  return (await planAccountFor(env, keyId))!;
}

// MARK: Subscriptions

interface Row {
  provider: ProviderName;
  external_id: string;
  account_id: string | null;
  period: Period;
  state: SubState;
  expires_at: number;
  period_end: number;
  access_until: number;
  renews: number;
  stop_requested: number;
  test: number;
  handle: string | null;
  as_of: number;
  created_at: number;
}

const UNLOCKED: readonly SubState[] = ["active", "grace", "cancelled"];

export function accessUntil(s: Pick<Subscription, "state" | "expiresAt" | "renews">): number {
  if (!UNLOCKED.includes(s.state)) return 0;
  return s.expiresAt + (s.state === "active" && s.renews ? RENEWAL_LEEWAY : 0);
}

/** When to read it from the provider again, in case a webhook never came. Apple's can't be read, only sent to us. */
function nextCheck(s: Subscription, createdAt: number, now: number): number | null {
  if (s.provider === "apple") return null;
  if (s.state === "pending") return now - createdAt < 3 * DAY ? now + 1800 : null;
  if (s.state === "active" || s.state === "cancelled") return Math.max(s.expiresAt + 600, now + 3600);
  // A failed or held payment can still recover; a paused plan can resume.
  if (s.state === "grace") return now + 6 * 3600;
  if (s.state === "paused") return now + DAY;
  return null;
}

const recompute = (env: Env, accountId: string) =>
  env.DB.prepare(
    "UPDATE accounts SET premium_until = COALESCE((SELECT MAX(access_until) FROM subscriptions WHERE account_id = ?1), 0) WHERE account_id = ?1",
  ).bind(accountId);

function getRow(env: Env, provider: ProviderName, externalId: string): Promise<Row | null> {
  return env.DB.prepare("SELECT * FROM subscriptions WHERE provider = ?1 AND external_id = ?2").bind(provider, externalId).first<Row>();
}

/** Files what a provider said and updates the account's plan. An older state never replaces a newer one. */
async function save(env: Env, s: Subscription, now: number, prior: Row | null, periodEnd = s.expiresAt): Promise<void> {
  // Razorpay keeps saying "active" after a stop at the end of the cycle, so remember that we asked.
  const stopped = prior?.stop_requested === 1 && s.state === "active";
  const sub = stopped ? { ...s, state: "cancelled" as const, renews: false } : s;
  const createdAt = prior?.created_at ?? now;
  // Only a new row takes the account the provider names; a filed one changes hands through claim() alone.
  await env.DB.prepare(
    `INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, test, handle, as_of, next_check, created_at, period_end)
     VALUES (?1, ?2, (SELECT account_id FROM accounts WHERE account_id = ?3), ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14)
     ON CONFLICT (provider, external_id) DO UPDATE SET period = excluded.period, state = excluded.state, expires_at = excluded.expires_at,
       access_until = excluded.access_until, renews = excluded.renews, test = excluded.test, handle = COALESCE(excluded.handle, subscriptions.handle),
       as_of = excluded.as_of, next_check = excluded.next_check, period_end = excluded.period_end
     WHERE excluded.as_of >= subscriptions.as_of`,
  )
    .bind(sub.provider, sub.externalId, sub.accountId, sub.period, sub.state, sub.expiresAt, accessUntil(sub), sub.renews ? 1 : 0, sub.test ? 1 : 0,
      sub.handle, sub.asOf, nextCheck(sub, createdAt, now), createdAt, periodEnd)
    .run();
  const row = await getRow(env, sub.provider, sub.externalId);
  if (row?.account_id) await recompute(env, row.account_id).run();
  // Paid for by an account that has since been deleted: the next cron run stops it.
  else if (row && s.accountId && sub.renews && sub.provider in WEB) {
    await env.DB.prepare("UPDATE subscriptions SET next_check = 0 WHERE provider = ?1 AND external_id = ?2").bind(sub.provider, sub.externalId).run();
  }
}

/**
 * Gives a filed subscription to an account. One that nobody has is simply taken. One that another account has moves
 * only on an explicit restore, a few times a month at most, so a purchase can't be passed around.
 */
async function claim(env: Env, provider: ProviderName, externalId: string, accountId: string, restore: boolean, now: number): Promise<void> {
  const row = await getRow(env, provider, externalId);
  if (!row || row.account_id === accountId) return;
  if (row.account_id !== null) {
    if (!restore) throw new HttpError(409, "on_another_account");
    await check(env.DB, `planmove:${provider}:${externalId}`, 3, 30 * DAY, now);
  }
  const moved = await env.DB.prepare("UPDATE subscriptions SET account_id = ?3 WHERE provider = ?1 AND external_id = ?2 AND account_id IS ?4 RETURNING 1 AS ok")
    .bind(provider, externalId, accountId, row.account_id)
    .first();
  if (!moved) throw new HttpError(409, "on_another_account");
  await env.DB.batch([recompute(env, accountId), ...(row.account_id ? [recompute(env, row.account_id)] : [])]);
}

/**
 * Apple's transactions can arrive late, twice or out of order, and each only describes its own period. So one that
 * ends earlier than what is filed changes nothing, and neither does an older copy of the same one (a copy from before
 * a refund, say).
 */
async function saveApple(env: Env, t: AppleTransaction, now: number): Promise<void> {
  const prior = await getRow(env, "apple", t.sub.externalId);
  if (prior) {
    // An earlier period, refunded or not, says nothing about the current one.
    if (t.sub.asOf < prior.as_of || t.periodEnd < prior.period_end) return;
    // The same period again, without renewal details: what is filed knows more. (After a refund it is news: the
    // refund was taken back.)
    if (t.periodEnd === prior.period_end && !t.renewalKnown && prior.state !== "refunded") return;
  }
  await save(env, t.sub, now, prior, t.periodEnd);
}

/** Files a Play purchase, retires the one it replaced and tells Google it was recorded. */
async function saveGoogle(env: Env, p: GooglePurchase, now: number): Promise<void> {
  const prior = await getRow(env, "google", p.sub.externalId);
  const old = p.replaces ? await getRow(env, "google", await googleId(p.replaces)) : null;
  // A plan change made in the Play Store doesn't carry the account, but it says which purchase it continues.
  if (!prior && !p.sub.accountId && old) p.sub.accountId = old.account_id;
  await save(env, p.sub, now, prior);
  if (old && old.state !== "expired" && p.sub.state !== "pending") {
    await env.DB.batch([
      env.DB.prepare("UPDATE subscriptions SET state = 'expired', access_until = 0, renews = 0, next_check = NULL WHERE provider = 'google' AND external_id = ?1").bind(old.external_id),
      ...(old.account_id ? [recompute(env, old.account_id)] : []),
    ]);
  }
  if (!p.needsAck) return;
  try {
    await acknowledge(env, p.sub.handle!, p.sub.period, now);
  } catch {
    // Google refunds it after three days without this, so the cron tries again soon.
    await env.DB.prepare("UPDATE subscriptions SET next_check = ?2 WHERE provider = 'google' AND external_id = ?1").bind(p.sub.externalId, now + 600).run();
  }
}

async function saveWeb(env: Env, s: Subscription, now: number): Promise<void> {
  await save(env, s, now, await getRow(env, s.provider, s.externalId));
}

// MARK: The answer

/** The subscription that speaks for the account: the one that lasts longest, else the latest. */
function best(env: Env, accountId: string): Promise<Row | null> {
  return env.DB.prepare("SELECT * FROM subscriptions WHERE account_id = ?1 AND state <> 'pending' ORDER BY access_until DESC, expires_at DESC, created_at DESC LIMIT 1").bind(accountId).first<Row>();
}

async function planJSON(env: Env, a: PlanAccount | null, now: number) {
  const enabled = planMode(env) !== "off";
  const row = enabled && a ? await best(env, a.account_id) : null;
  const premium = row !== null && row.access_until > now;
  // An active row nobody updated after its end has lapsed.
  const state = !row ? "none" : premium ? row.state : row.state === "refunded" || row.state === "paused" ? row.state : "expired";
  const renews = premium && row!.renews === 1;
  return {
    enabled,
    plan: premium ? "premium" : "free",
    features: !enabled || premium ? [...FEATURES] : [],
    state,
    source: row?.provider ?? null,
    period: row?.period ?? null,
    expiresAt: row && row.expires_at ? row.expires_at * 1000 : null,
    renews,
    offlineUntil: (premium && !renews ? Math.min(row!.access_until, now + OFFLINE_SECONDS) : now + OFFLINE_SECONDS) * 1000,
    badge: a ? a.show_badge === 1 : true,
    test: row?.test === 1,
  };
}

// MARK: Routes

function period(raw: unknown): Period {
  if (raw !== "monthly" && raw !== "yearly") throw new HttpError(400, "bad_period");
  return raw;
}

function webProvider(env: Env, name: unknown): WebProvider {
  const p = typeof name === "string" && Object.hasOwn(WEB, name) ? WEB[name] : null;
  if (!p) throw new HttpError(400, "bad_provider");
  if (!p.ready(env)) throw new HttpError(501, "provider_off");
  return p;
}

export async function handlePlan(req: Request, env: Env, url: URL, keyId: string, ip: string, now: number): Promise<Response> {
  const route = `${req.method} ${url.pathname.slice("/v1/plan".length)}`;
  if (route === "GET ") return json(await planJSON(env, await planAccountFor(env, keyId), now));
  if (planMode(env) === "off") throw new HttpError(501, "plans_off");
  switch (route) {
    case "POST /account": {
      const a = await ensureAccount(env, keyId, ip, now);
      return json({ appleAccountToken: accountUUID(a.account_id), googleAccountId: a.account_id });
    }
    case "POST /apple": {
      if (!appleReady(env)) throw new HttpError(501, "provider_off");
      const body = await readJSON(req, MAX_JWS + 1024);
      // Checked before anything is written: a forged one costs no D1 work.
      const t = await readTransaction(env, body.transaction, now);
      const a = await ensureAccount(env, keyId, ip, now);
      if (!t.sub.accountId) t.sub.accountId = a.account_id;
      await saveApple(env, t, now);
      await claim(env, "apple", t.sub.externalId, a.account_id, body.restore === true, now);
      return json(await planJSON(env, await planAccountFor(env, keyId), now));
    }
    case "POST /google": {
      if (!googleReady(env)) throw new HttpError(501, "provider_off");
      const body = await readJSON(req, SMALL_BODY);
      const token = body.purchaseToken;
      if (typeof token !== "string" || !PURCHASE_TOKEN.test(token)) throw new HttpError(400, "bad_token");
      // Every try is a call to Google, so guessing is slowed down.
      await check(env.DB, `gplay:${keyId}`, 30, 3600, now);
      const p = await readPurchase(env, token, now);
      if (!p) throw new HttpError(400, "bad_token");
      const a = await ensureAccount(env, keyId, ip, now);
      if (!p.sub.accountId) p.sub.accountId = a.account_id;
      await saveGoogle(env, p, now);
      await claim(env, "google", p.sub.externalId, a.account_id, body.restore === true, now);
      if (p.sub.state === "pending") return json({ pending: true }, 202);
      return json(await planJSON(env, await planAccountFor(env, keyId), now));
    }
    case "GET /offers": return json({ offers: await offers(env, now) });
    case "POST /checkout": return checkout(env, await readJSON(req, SMALL_BODY), keyId, ip, now);
    case "POST /manage": {
      const a = await planAccountFor(env, keyId);
      const row = a ? await best(env, a.account_id) : null;
      if (!row) throw new HttpError(409, "no_plan");
      return json(await managePlace(env, row));
    }
    case "POST /cancel": return cancel(env, keyId, now);
    case "PUT /badge": {
      const show = (await readJSON(req, SMALL_BODY)).show;
      if (typeof show !== "boolean") throw new HttpError(400, "bad_badge");
      const a = await planAccountFor(env, keyId);
      if (!a) throw new HttpError(409, "no_plan");
      await env.DB.prepare("UPDATE accounts SET show_badge = ?2 WHERE account_id = ?1").bind(a.account_id, show ? 1 : 0).run();
      return json(await planJSON(env, { ...a, show_badge: show ? 1 : 0 }, now));
    }
    default: throw new HttpError(404, "not_found");
  }
}

/** Prices change rarely and the paywall is opened often: kept for ten minutes per isolate. */
let offerCache: { key: string; until: number; offers: Offer[] } | null = null;
export function forgetOffers(): void {
  offerCache = null;
}

async function offers(env: Env, now: number): Promise<Offer[]> {
  const ready = Object.values(WEB).filter((p) => p.ready(env));
  const key = [planMode(env), ...ready.map((p) => p.name), env.STRIPE_PRICE_MONTHLY, env.STRIPE_PRICE_YEARLY, env.RAZORPAY_PLAN_MONTHLY, env.RAZORPAY_PLAN_YEARLY].join("|");
  if (offerCache && offerCache.key === key && offerCache.until > now) return offerCache.offers;
  const asked = await Promise.allSettled(ready.flatMap((p) => (["monthly", "yearly"] as const).map((x) => p.offer(env, x))));
  const found = asked.flatMap((r) => (r.status === "fulfilled" ? [r.value] : []));
  // One provider being down must not hide the other; none answering is an error, not "nothing for sale".
  if (ready.length && !found.length) throw new HttpError(502, "provider_unavailable");
  if (found.length === asked.length) offerCache = { key, until: now + 600, offers: found };
  return found;
}

async function checkout(env: Env, body: Record<string, unknown>, keyId: string, ip: string, now: number): Promise<Response> {
  const p = webProvider(env, body.provider);
  const per = period(body.period);
  const a = await ensureAccount(env, keyId, ip, now);
  const live = await env.DB.prepare("SELECT 1 AS n FROM subscriptions WHERE account_id = ?1 AND access_until > ?2 AND renews = 1 LIMIT 1").bind(a.account_id, now).first();
  if (live) throw new HttpError(409, "already_premium");
  // The same unpaid page again rather than a second subscription that could be paid as well.
  const open = await env.DB.prepare(
    "SELECT handle FROM subscriptions WHERE account_id = ?1 AND provider = ?2 AND period = ?3 AND state = 'pending' AND created_at > ?4 ORDER BY created_at DESC LIMIT 1",
  )
    .bind(a.account_id, p.name, per, now - CHECKOUT_TTL + 600)
    .first<{ handle: string | null }>();
  if (open?.handle?.startsWith("https://")) return json({ provider: p.name, url: open.handle });
  await check(env.DB, `checkout:${a.account_id}`, 10, 3600, now);
  const { url, pending } = await p.checkout(env, a.account_id, per, now);
  if (pending) await save(env, pending, now, null);
  return json({ provider: p.name, url });
}

async function managePlace(env: Env, row: Row): Promise<{ source: ProviderName; url: string | null; canCancel: boolean }> {
  if (row.provider === "apple") return { source: "apple", url: "https://apps.apple.com/account/subscriptions", canCancel: false };
  if (row.provider === "google") {
    return { source: "google", url: `https://play.google.com/store/account/subscriptions?package=${encodeURIComponent(env.GOOGLE_PACKAGE?.trim() ?? "")}`, canCancel: false };
  }
  const p = WEB[row.provider];
  const url = p.ready(env) ? await p.managePage(env, row).catch(() => null) : null;
  return { source: row.provider, url, canCancel: row.renews === 1 };
}

/** Stops every web plan of the account that still renews (there is normally one). */
async function cancel(env: Env, keyId: string, now: number): Promise<Response> {
  const a = await planAccountFor(env, keyId);
  if (!a) throw new HttpError(409, "no_plan");
  const rows = await env.DB.prepare("SELECT * FROM subscriptions WHERE account_id = ?1 AND renews = 1 AND state <> 'pending'").bind(a.account_id).all<Row>();
  const web = rows.results.filter((r) => r.provider in WEB);
  if (!web.length) throw new HttpError(409, rows.results.length ? "managed_by_store" : "no_plan");
  for (const row of web) await stopRow(env, row, now);
  return json(await planJSON(env, a, now));
}

async function stopRow(env: Env, row: Row, now: number): Promise<void> {
  const p = webProvider(env, row.provider);
  await p.stop(env, row.external_id);
  await env.DB.prepare("UPDATE subscriptions SET stop_requested = 1 WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id).run();
  const s = await p.read(env, row.external_id, now);
  if (s) await save(env, s, now, { ...row, stop_requested: 1 });
}

// MARK: Webhooks

/**
 * POST /v1/pay/<provider>. The signature is checked before D1 is touched, and what the event says beyond "look at
 * this subscription" is ignored for every provider that can be asked. 200 once filed; 502 has the provider try again.
 */
export async function handlePay(req: Request, env: Env, url: URL, now: number): Promise<Response> {
  if (planMode(env) === "off") throw new HttpError(404, "not_found");
  if (req.method !== "POST") throw new HttpError(405, "method_not_allowed");
  const name = url.pathname.slice("/v1/pay/".length);
  const done = json({ ok: true });
  if (name === "apple") {
    if (!appleReady(env)) throw new HttpError(404, "not_found");
    const t = await readNotification(env, parseJSON(await readBody(req, HOOK_BODY)), now);
    if (t) await saveApple(env, t, now);
    return done;
  }
  if (name === "google") {
    const secret = env.GOOGLE_HOOK_TOKEN?.trim() ?? "";
    if (!googleReady(env) || secret.length < 32) throw new HttpError(404, "not_found");
    if (!sameHex(await sha256Hex(url.searchParams.get("token") ?? ""), await sha256Hex(secret))) throw new HttpError(401, "unauthorized");
    const token = tokenFromPush(env, parseJSON(await readBody(req, HOOK_BODY)));
    const p = token ? await readPurchase(env, token, now) : null;
    if (p) await saveGoogle(env, p, now);
    return done;
  }
  const p = Object.hasOwn(WEB, name) ? WEB[name] : null;
  if (!p?.ready(env)) throw new HttpError(404, "not_found");
  const id = await p.webhook(env, req, await readBody(req, HOOK_BODY), now);
  const s = id ? await p.read(env, id, now) : null;
  if (s) await saveWeb(env, s, now);
  return done;
}

// MARK: Housekeeping

/** Statements for deleteAccount: the account lets go of its subscriptions, and web ones are stopped by the cron. */
export function planDeletes(env: Env, accountId: string): D1PreparedStatement[] {
  return [
    env.DB.prepare("UPDATE subscriptions SET account_id = NULL, next_check = CASE WHEN provider IN ('stripe', 'razorpay') AND state <> 'expired' THEN 0 ELSE next_check END WHERE account_id = ?1").bind(accountId),
  ];
}

/**
 * Reads again the subscriptions whose time has come: a renewal whose webhook never arrived, an unpaid checkout, a
 * Google purchase still to acknowledge, a web plan whose account was deleted and which must stop renewing.
 */
export async function reconcilePlans(env: Env, now: number): Promise<number> {
  if (planMode(env) === "off") return 0;
  const due = await env.DB.prepare("SELECT * FROM subscriptions WHERE next_check <= ?1 ORDER BY next_check LIMIT ?2").bind(now, CHECKS_PER_RUN).all<Row>();
  for (const row of due.results) {
    // Pushed back first, so one that keeps failing can't hold up the rest.
    await env.DB.prepare("UPDATE subscriptions SET next_check = ?3 WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id, now + 3600).run();
    try {
      if (row.provider === "google") {
        if (!googleReady(env) || !row.handle) continue;
        const p = await readPurchase(env, row.handle, now);
        if (p) await saveGoogle(env, p, now);
        else await forget(env, row);
        continue;
      }
      const p = WEB[row.provider];
      if (!p?.ready(env)) continue;
      const s = await p.read(env, row.external_id, now);
      if (!s) {
        await forget(env, row);
        continue;
      }
      await save(env, s, now, row);
      if (!row.account_id && s.accountId && s.renews && !row.stop_requested) await stopRow(env, row, now);
    } catch {
      // Tried again in an hour.
    }
  }
  return due.results.length;
}

/** The provider no longer knows it: nothing more to read. What was paid for runs to its end. */
async function forget(env: Env, row: Row): Promise<void> {
  await env.DB.prepare("UPDATE subscriptions SET next_check = NULL WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id).run();
}
