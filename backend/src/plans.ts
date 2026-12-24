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
// (migrations/0012_plans.sql); accounts.premium_until is worked out from them in the same batch as every change.

import type { Env } from "./env";
import { HttpError, json, readBody, readJSON } from "./http";
import { MAX_JWS, type AppleTransaction, accountUUID, appleReady, readNotification, readTransaction } from "./pay/apple";
import { type GooglePurchase, PURCHASE_TOKEN, acknowledge, googleId, googleReady, readPurchase, tokenFromPush } from "./pay/google";
import { parseJSON } from "./pay/http";
import { razorpay } from "./pay/razorpay";
import { stripe } from "./pay/stripe";
import { DAY, type Offer, type Period, type ProviderName, type Subscription, type SubState, type WebProvider, planMode, selling } from "./pay/types";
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
export const CHECKS_PER_RUN = 3;
/** Seconds an unpaid payment page is handed out again before a new one is made (Stripe's close after 31 minutes). */
const PAGE_REUSE = 1500;
/** Times a purchase may change accounts in 30 days. */
export const MAX_MOVES = 3;
const SMALL_BODY = 16_384;
const HOOK_BODY = 262_144;

const WEB: Record<string, WebProvider> = { stripe, razorpay };

export function paymentsReady(env: Env): ProviderName[] {
  if (!selling(env)) return [];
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
  /** What the payment providers know the account as; null until it first buys something. */
  billing_id: string | null;
}

/** The account behind a device, also one a purchase made that has no feed name yet (status 'unnamed'). */
export function planAccountFor(env: Env, keyId: string): Promise<PlanAccount | null> {
  return env.DB.prepare(
    "SELECT a.account_id, a.status, a.premium_until, a.show_badge, a.billing_id FROM account_keys k JOIN accounts a ON a.account_id = k.account_id WHERE k.key_id = ?1",
  )
    .bind(keyId)
    .first<PlanAccount>();
}

type Buyer = PlanAccount & { billing_id: string };

/**
 * The device's account with a billing id. Made without a name when the device has none: Apple doesn't allow asking for
 * a sign-up to buy.
 */
async function ensureBuyer(env: Env, keyId: string, ip: string, now: number): Promise<Buyer> {
  let a = await planAccountFor(env, keyId);
  if (!a) {
    await check(env.DB, `pacct:${ip}`, 30, 3600, now);
    const id = newId(), at = Date.now();
    // Two requests at once: the key goes to one of them, and the other's account row is dropped again.
    await env.DB.batch([
      env.DB.prepare("INSERT INTO accounts (account_id, display_name, created_at, status) VALUES (?1, '', ?2, 'unnamed')").bind(id, at),
      env.DB.prepare("INSERT INTO account_keys (key_id, account_id, kind, created_at) VALUES (?1, ?2, 'device', ?3) ON CONFLICT (key_id) DO NOTHING").bind(keyId, id, at),
      env.DB.prepare("DELETE FROM accounts WHERE account_id = ?1 AND NOT EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?1)").bind(id),
    ]);
    a = (await planAccountFor(env, keyId))!;
  }
  if (!a.billing_id) {
    await env.DB.prepare("UPDATE accounts SET billing_id = ?2 WHERE account_id = ?1 AND billing_id IS NULL").bind(a.account_id, newId()).run();
    a = (await planAccountFor(env, keyId))!;
  }
  return a as Buyer;
}

// MARK: Subscriptions

interface Row {
  provider: ProviderName;
  external_id: string;
  account_id: string | null;
  period: Period;
  state: SubState;
  expires_at: number;
  purchased_at: number;
  access_until: number;
  renews: number;
  may_charge: number;
  stop_requested: number;
  duplicate: number;
  moves: number;
  moves_since: number;
  test: number;
  handle: string | null;
  as_of: number;
  created_at: number;
}

const UNLOCKED: readonly SubState[] = ["active", "grace", "cancelled"];
const isWeb = (provider: string): boolean => Object.hasOwn(WEB, provider);
/** An unpaid payment page. (Pending with may_charge is a plan that was agreed to and waits for its first payment.) */
const isOpenPage = (r: Row): boolean => isWeb(r.provider) && r.state === "pending" && r.may_charge === 0;
/** Anything but a payment page that is open, or closed without being paid. */
const wasBought = (r: Row): boolean => r.state !== "pending" && !(isWeb(r.provider) && r.state === "expired" && r.expires_at === 0);
/** It will charge again: it runs and renews, or was agreed to and starts when the running one ends. */
const goesOn = (r: Row, now: number): boolean => r.renews === 1 && (r.access_until > now || r.state === "pending");
/** A phone store may still collect a payment for it. Apple stops trying after 60 days, even if its last notice got lost. */
const heldByStore = (r: Row, now: number): boolean =>
  !isWeb(r.provider) && r.may_charge === 1 && (r.state === "paused" || (r.state === "on_hold" && r.expires_at > now - 60 * DAY));

export function accessUntil(s: Pick<Subscription, "state" | "expiresAt" | "renews">): number {
  if (!UNLOCKED.includes(s.state)) return 0;
  return s.expiresAt + (s.state === "active" && s.renews ? RENEWAL_LEEWAY : 0);
}

/** When to read it from the provider again, in case a webhook never came. Apple's can't be read, only sent to us. */
function nextCheck(s: Subscription, createdAt: number, now: number): number | null {
  if (s.provider === "apple") return null;
  switch (s.state) {
    case "pending":
      if (!s.mayCharge) return now - createdAt < DAY ? now + 2400 : null;
      if (!s.startsAt || s.startsAt < now - 2 * DAY) return now + DAY;
      // Watched closely around its first payment: the older plan has just ended.
      return s.startsAt + 300 > now ? Math.min(s.startsAt + 300, now + DAY) : now + 1800;
    case "active":
    case "cancelled": return Math.max(s.expiresAt + 600, now + 3600);
    // A failed or held payment can still recover; a paused plan can resume.
    case "grace": return now + 6 * 3600;
    case "on_hold": return s.expiresAt + 60 * DAY > now ? now + DAY : null;
    case "paused": return now + DAY;
    default: return null;
  }
}

/**
 * Which rows count. A live server ignores what was bought with test cards or in Xcode, so a database that was used for
 * testing gives nothing away. Apple's sandbox and Google's licence testers count: App Review buys there.
 */
function counted(env: Env): string {
  return planMode(env) === "live" ? "(test = 0 OR (provider IN ('apple', 'google') AND external_id NOT LIKE 'xcode-%'))" : "1";
}

const recompute = (env: Env, accountId: string) =>
  env.DB.prepare(
    `UPDATE accounts SET premium_until = COALESCE((SELECT MAX(access_until) FROM subscriptions WHERE account_id = ?1 AND ${counted(env)}), 0) WHERE account_id = ?1`,
  ).bind(accountId);

function getRow(env: Env, provider: ProviderName, externalId: string): Promise<Row | null> {
  return env.DB.prepare("SELECT * FROM subscriptions WHERE provider = ?1 AND external_id = ?2").bind(provider, externalId).first<Row>();
}

/** The account's subscriptions, the one that lasts longest first. */
async function rowsOf(env: Env, accountId: string): Promise<Row[]> {
  const r = await env.DB.prepare(`SELECT * FROM subscriptions WHERE account_id = ?1 AND ${counted(env)} ORDER BY access_until DESC, expires_at DESC, created_at DESC LIMIT 30`)
    .bind(accountId)
    .all<Row>();
  return r.results;
}

function setCheck(env: Env, row: Pick<Row, "provider" | "external_id">, at: number | null) {
  return env.DB.prepare("UPDATE subscriptions SET next_check = ?3 WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id, at).run();
}

/** Files what a provider said and updates the account's plan. An older state never replaces a newer one. */
async function save(env: Env, s: Subscription, now: number, prior: Row | null, purchasedAt = 0): Promise<Row> {
  // Razorpay goes on saying "active" after a stop at the end of the cycle, so what it confirmed then is remembered.
  // Stripe reports it back (and a customer can resume there), so its own word counts.
  const stopped = s.provider === "razorpay" && prior?.stop_requested === 1 && s.state === "active";
  const sub = stopped ? { ...s, state: "cancelled" as const, renews: false, mayCharge: false } : s;
  const createdAt = prior?.created_at ?? now;
  // Only a new row takes the account the provider names; a filed one changes hands through claim() alone.
  await env.DB.prepare(
    `INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, may_charge, test, handle, as_of, next_check, created_at, purchased_at)
     VALUES (?1, ?2, (SELECT account_id FROM accounts WHERE billing_id = ?3), ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)
     ON CONFLICT (provider, external_id) DO UPDATE SET period = excluded.period, state = excluded.state, expires_at = excluded.expires_at,
       access_until = excluded.access_until, renews = excluded.renews, may_charge = excluded.may_charge, test = excluded.test,
       handle = COALESCE(excluded.handle, subscriptions.handle), as_of = excluded.as_of, next_check = excluded.next_check,
       purchased_at = excluded.purchased_at
     WHERE excluded.purchased_at > subscriptions.purchased_at OR (excluded.purchased_at = subscriptions.purchased_at AND excluded.as_of >= subscriptions.as_of)`,
  )
    .bind(sub.provider, sub.externalId, sub.billingId, sub.period, sub.state, sub.expiresAt, accessUntil(sub), sub.renews ? 1 : 0, sub.mayCharge ? 1 : 0,
      sub.test ? 1 : 0, sub.handle, sub.asOf, nextCheck(sub, createdAt, now), createdAt, purchasedAt)
    .run();
  const row = (await getRow(env, sub.provider, sub.externalId))!;
  if (row.account_id) await recompute(env, row.account_id).run();
  // Bought for an account that has since been deleted: the next cron run stops it.
  else if (isWeb(row.provider) && s.billingId && (row.may_charge || row.state === "pending")) await setCheck(env, row, 0);
  // Nobody's and over: the customer id or purchase token has no more use.
  else if (row.state === "expired" && !row.may_charge) await env.DB.prepare("UPDATE subscriptions SET handle = NULL WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id).run();
  return row;
}

/**
 * Gives a filed purchase to an account. One that another account has moves only on an explicit restore, or when it was
 * just bought by this one (`own`). Moves are counted on the row itself, so a purchase can't be passed around by
 * restoring, or by deleting accounts.
 */
async function claim(env: Env, provider: ProviderName, externalId: string, accountId: string, o: { restore: boolean; own: boolean }, now: number): Promise<void> {
  const row = await getRow(env, provider, externalId);
  if (!row || row.account_id === accountId) return;
  if (row.account_id !== null && !o.restore && !o.own) throw new HttpError(409, "on_another_account");
  const recent = row.moves_since > now - 30 * DAY;
  if (!o.own && recent && row.moves >= MAX_MOVES) throw new HttpError(429, "rate_limited", row.moves_since + 30 * DAY - now);
  const moved = await env.DB.prepare(
    "UPDATE subscriptions SET account_id = ?3, moves = ?5, moves_since = ?6 WHERE provider = ?1 AND external_id = ?2 AND account_id IS ?4 RETURNING 1 AS ok",
  )
    .bind(provider, externalId, accountId, row.account_id, recent ? row.moves + 1 : 1, recent ? row.moves_since : now)
    .first();
  if (!moved) throw new HttpError(409, "on_another_account");
  await env.DB.batch([recompute(env, accountId), ...(row.account_id ? [recompute(env, row.account_id)] : [])]);
}

/**
 * Apple's transactions can arrive late, twice or out of order, and each only describes its own payment. The newest one
 * speaks: news about an earlier one changes nothing, and neither does an older copy of the same one (a copy from
 * before a refund, say).
 */
async function saveApple(env: Env, t: AppleTransaction, now: number): Promise<Row> {
  const prior = await getRow(env, "apple", t.sub.externalId);
  if (prior) {
    if (t.purchasedAt < prior.purchased_at) return prior;
    if (t.purchasedAt === prior.purchased_at) {
      if (t.sub.asOf < prior.as_of) return prior;
      // The same payment again, without renewal details: what is filed knows more. (After a refund it is news: the
      // refund was taken back.)
      if (!t.renewalKnown && prior.state !== "refunded") return prior;
    }
    // A new payment counts even if a notice about the old one was signed after it.
    t.sub.asOf = Math.max(t.sub.asOf, prior.as_of);
  }
  const row = await save(env, t.sub, now, prior, t.purchasedAt);
  // Someone who signs up again from another account buys under the same Apple subscription: Apple's signed text names
  // the account that made the new purchase, so it gets it, whether the app or Apple's notice says so first. A renewal
  // moves nothing: it still names the first buyer, also after a restore to another account.
  if (prior && t.bought && t.purchasedAt > prior.purchased_at && t.sub.billingId) {
    const buyer = await env.DB.prepare("SELECT account_id FROM accounts WHERE billing_id = ?1").bind(t.sub.billingId).first<{ account_id: string }>();
    if (buyer && buyer.account_id !== row.account_id) {
      await claim(env, "apple", t.sub.externalId, buyer.account_id, { restore: false, own: true }, now);
      return (await getRow(env, "apple", t.sub.externalId))!;
    }
  }
  return row;
}

/** Files a Play purchase, retires the one it replaced and tells Google it was recorded. */
async function saveGoogle(env: Env, p: GooglePurchase, now: number): Promise<Row> {
  const prior = await getRow(env, "google", p.sub.externalId);
  const old = p.replaces ? await getRow(env, "google", await googleId(p.replaces)) : null;
  // A plan change made in the Play Store doesn't carry the account, but it says which purchase it continues.
  if (!prior && !p.sub.billingId && old?.account_id) {
    p.sub.billingId = (await env.DB.prepare("SELECT billing_id FROM accounts WHERE account_id = ?1").bind(old.account_id).first<{ billing_id: string | null }>())?.billing_id ?? null;
  }
  const row = await save(env, p.sub, now, prior);
  // The old one goes only once the new one is paid: an upgrade that was never paid leaves it running.
  if (old && old.state !== "expired" && UNLOCKED.includes(p.sub.state)) {
    await env.DB.batch([
      env.DB.prepare("UPDATE subscriptions SET state = 'expired', access_until = 0, renews = 0, may_charge = 0, next_check = NULL WHERE provider = 'google' AND external_id = ?1").bind(old.external_id),
      ...(old.account_id ? [recompute(env, old.account_id)] : []),
    ]);
  }
  if (p.needsAck) {
    try {
      await acknowledge(env, p.sub.handle!, p.sub.period, now);
    } catch {
      // Google refunds it after three days without this, so the cron tries again soon.
      await setCheck(env, row, now + 600);
    }
  }
  return row;
}

/** Reads a web subscription from its provider and files it. Null when it knows none, or one that isn't from Contrail. */
async function readWeb(env: Env, p: WebProvider, id: string, now: number): Promise<Row | null> {
  const s = await p.read(env, id, now);
  if (!s) return null;
  const prior = await getRow(env, s.provider, s.externalId);
  // Made by hand in the provider's dashboard, say: not bought in Contrail, so not ours to file, stop or end.
  if (!s.billingId && !prior) return null;
  const row = await save(env, s, now, prior);
  // An unpaid page that turned out to be paid: its subscription has taken its place.
  if (s.externalId !== id) await env.DB.prepare("DELETE FROM subscriptions WHERE provider = ?1 AND external_id = ?2").bind(p.name, id).run();
  return row;
}

/**
 * Makes sure nothing more is collected for a web plan: a running one keeps its paid time and doesn't renew, anything
 * else (a failed payment, one not paid yet) ends at once. It is read first, since a payment may just have gone through.
 * Throws unless the provider confirmed it.
 */
async function stopWeb(env: Env, row: Row, now: number): Promise<void> {
  const p = webProvider(env, row.provider);
  const fresh = await readWeb(env, p, row.external_id, now);
  if (!fresh || fresh.may_charge === 0) return;
  if (fresh.state === "active") {
    await p.stop(env, fresh.external_id);
    await env.DB.prepare("UPDATE subscriptions SET stop_requested = 1 WHERE provider = ?1 AND external_id = ?2").bind(fresh.provider, fresh.external_id).run();
  } else {
    await p.end(env, fresh.external_id);
  }
  await readWeb(env, p, fresh.external_id, now);
}

/** Closes unpaid payment pages, so an old tab can't be paid as well. One that was just paid is filed instead. */
async function closePages(env: Env, rows: Row[], now: number): Promise<void> {
  for (const row of rows.filter(isOpenPage)) {
    try {
      const p = webProvider(env, row.provider);
      const fresh = await readWeb(env, p, row.external_id, now);
      if (!fresh || !isOpenPage(fresh)) continue;
      await p.end(env, fresh.external_id);
      await readWeb(env, p, fresh.external_id, now);
    } catch {
      // It closes by itself within the hour, and the cron looks again.
    }
  }
}

/**
 * After a purchase: closes the other payment pages, and if two plans now renew, stops a web one at the end of its paid
 * time and marks it, so it is charged once at most and can be refunded.
 */
async function settle(env: Env, accountId: string, now: number): Promise<void> {
  let rows = await rowsOf(env, accountId);
  // A payment still going through (Stripe's "incomplete", while the bank asks for a code) isn't a purchase yet: closing
  // its page now would break it off.
  if (!rows.some((r) => r.access_until > now || goesOn(r, now))) return;
  if (rows.some(isOpenPage)) {
    await closePages(env, rows, now);
    rows = await rowsOf(env, accountId);
  }
  const renewing = rows.filter((r) => goesOn(r, now));
  if (renewing.length < 2) return;
  const web = renewing.filter((r) => isWeb(r.provider)).sort((a, b) => a.created_at - b.created_at);
  // A store plan can only be stopped by its owner, so it is the one that stays; otherwise the first one bought.
  for (const row of web.length === renewing.length ? web.slice(1) : web) {
    try {
      // One that hasn't been charged yet has nothing to refund.
      if (row.state !== "pending") await env.DB.prepare("UPDATE subscriptions SET duplicate = 1 WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id).run();
      await stopWeb(env, row, now);
    } catch {
      await setCheck(env, row, now + 600);
    }
  }
}

// MARK: The answer

async function planJSON(env: Env, a: PlanAccount | null, now: number) {
  const enabled = planMode(env) !== "off";
  const rows = enabled && a ? await rowsOf(env, a.account_id) : [];
  // The one that lasts longest speaks for the account, else the latest that was ever paid.
  const row = rows.find(wasBought) ?? null;
  const premium = row !== null && row.access_until > now;
  // Also when the running one ends and another, already agreed to, takes over.
  const renews = premium && rows.some((r) => goesOn(r, now));
  const lapsed = (r: Row): SubState => (UNLOCKED.includes(r.state) ? "expired" : r.state);
  return {
    enabled,
    plan: premium ? "premium" : "free",
    features: !enabled || premium ? [...FEATURES] : [],
    state: !row ? "none" : !premium ? lapsed(row) : renews && row.state === "cancelled" ? "active" : row.state,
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
      const a = await ensureBuyer(env, keyId, ip, now);
      return json({ appleAccountToken: accountUUID(a.billing_id), googleAccountId: a.billing_id });
    }
    case "POST /apple": {
      if (!appleReady(env)) throw new HttpError(501, "provider_off");
      const body = await readJSON(req, MAX_JWS + 1024);
      // Checked before anything is written: a forged one costs no D1 work.
      const t = await readTransaction(env, body.transaction, now);
      if (t === "upgraded") return json(await planJSON(env, await planAccountFor(env, keyId), now));
      const a = await ensureBuyer(env, keyId, ip, now);
      if (!t.sub.billingId) t.sub.billingId = a.billing_id;
      await saveApple(env, t, now);
      await claim(env, "apple", t.sub.externalId, a.account_id, { restore: body.restore === true, own: false }, now);
      await settle(env, a.account_id, now);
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
      const a = await ensureBuyer(env, keyId, ip, now);
      if (!p.sub.billingId) p.sub.billingId = a.billing_id;
      await saveGoogle(env, p, now);
      await claim(env, "google", p.sub.externalId, a.account_id, { restore: body.restore === true, own: false }, now);
      if (p.sub.state === "pending") return json({ pending: true }, 202);
      await settle(env, a.account_id, now);
      return json(await planJSON(env, await planAccountFor(env, keyId), now));
    }
    case "GET /offers": return json({ offers: await offers(env, now) });
    case "POST /checkout": return checkout(env, await readJSON(req, SMALL_BODY), keyId, ip, now);
    case "POST /manage": {
      const a = await planAccountFor(env, keyId);
      const rows = a ? (await rowsOf(env, a.account_id)).filter((x) => wasBought(x) || x.may_charge === 1) : [];
      // The one that will charge again is the one to manage.
      const row = rows.find((x) => x.renews === 1) ?? rows.find((x) => x.may_charge === 1) ?? rows[0];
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
  if (!selling(env)) return [];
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
  if (!selling(env)) throw new HttpError(501, "provider_off");
  const a = await ensureBuyer(env, keyId, ip, now);
  let rows = await rowsOf(env, a.account_id);
  if (rows.some((r) => goesOn(r, now))) throw new HttpError(409, "already_premium");
  // An older plan whose payment failed can still be collected weeks later. In a phone store only its owner can end it;
  // a web one is ended here, before a new one is sold.
  if (rows.some((r) => heldByStore(r, now))) throw new HttpError(409, "payment_waiting");
  await check(env.DB, `checkout:${a.account_id}`, 10, 3600, now);
  await check(env.DB, `checkout:ip:${ip}`, 40, 3600, now);
  const unpaid = rows.filter((r) => r.may_charge === 1 && isWeb(r.provider));
  if (unpaid.length) {
    for (const row of unpaid) {
      const fresh = await readWeb(env, webProvider(env, row.provider), row.external_id, now);
      // The payment came through after all.
      if (fresh && goesOn(fresh, now)) throw new HttpError(409, "already_premium");
      if (fresh) await stopWeb(env, fresh, now);
    }
    rows = await rowsOf(env, a.account_id);
  }

  const open = rows.filter(isOpenPage);
  const same = open.find((r) => r.provider === p.name && r.period === per && r.created_at > now - PAGE_REUSE && r.handle?.startsWith("https://"));
  if (same) return json({ provider: p.name, url: same.handle });
  if (open.length) {
    await closePages(env, open, now);
    rows = await rowsOf(env, a.account_id);
    if (rows.some((r) => goesOn(r, now))) throw new HttpError(409, "already_premium");
  }
  // Time already paid for isn't sold twice: the new plan's first payment waits until it ends.
  const paidUntil = Math.max(0, ...rows.filter((r) => r.access_until > now && r.state === "cancelled").map((r) => r.expires_at));
  const pages = rows.filter((r) => r.provider === p.name).length;
  const { url, pending } = await p.checkout(env, a.billing_id, per, now, paidUntil || null, pages);
  await save(env, pending, now, await getRow(env, p.name, pending.externalId));
  return json({ provider: p.name, url });
}

async function managePlace(env: Env, row: Row): Promise<{ source: ProviderName; url: string | null; canCancel: boolean }> {
  if (row.provider === "apple") return { source: "apple", url: "https://apps.apple.com/account/subscriptions", canCancel: false };
  if (row.provider === "google") {
    return { source: "google", url: `https://play.google.com/store/account/subscriptions?package=${encodeURIComponent(env.GOOGLE_PACKAGE?.trim() ?? "")}`, canCancel: false };
  }
  const p = WEB[row.provider];
  const url = p.ready(env) ? await p.managePage(env, row).catch(() => null) : null;
  return { source: row.provider, url, canCancel: row.renews === 1 || row.may_charge === 1 };
}

/** Stops every web plan of the account that may still charge (there is normally one). */
async function cancel(env: Env, keyId: string, now: number): Promise<Response> {
  const a = await planAccountFor(env, keyId);
  if (!a) throw new HttpError(409, "no_plan");
  const rows = (await rowsOf(env, a.account_id)).filter((r) => r.may_charge === 1);
  const web = rows.filter((r) => isWeb(r.provider));
  if (!web.length) throw new HttpError(409, rows.some((r) => r.access_until > now || heldByStore(r, now)) ? "managed_by_store" : "no_plan");
  for (const row of web) await stopWeb(env, row, now);
  return json(await planJSON(env, await planAccountFor(env, keyId), now));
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
    const row = t ? await saveApple(env, t, now) : null;
    if (row?.account_id) await settle(env, row.account_id, now);
    return done;
  }
  if (name === "google") {
    const secret = env.GOOGLE_HOOK_TOKEN?.trim() ?? "";
    if (!googleReady(env) || secret.length < 32) throw new HttpError(404, "not_found");
    if (!sameHex(await sha256Hex(url.searchParams.get("token") ?? ""), await sha256Hex(secret))) throw new HttpError(401, "unauthorized");
    const token = tokenFromPush(env, parseJSON(await readBody(req, HOOK_BODY)));
    const p = token ? await readPurchase(env, token, now) : null;
    const row = p ? await saveGoogle(env, p, now) : null;
    if (row?.account_id) await settle(env, row.account_id, now);
    return done;
  }
  const p = Object.hasOwn(WEB, name) ? WEB[name] : null;
  if (!p?.ready(env)) throw new HttpError(404, "not_found");
  const id = await p.webhook(env, req, await readBody(req, HOOK_BODY), now);
  const row = id ? await readWeb(env, p, id, now) : null;
  if (row?.account_id) await settle(env, row.account_id, now);
  return done;
}

// MARK: Housekeeping

/** Statements for deleteAccount: the account lets go of its subscriptions, and web ones are stopped by the cron. */
export function planDeletes(env: Env, accountId: string): D1PreparedStatement[] {
  return [
    env.DB.prepare(
      `UPDATE subscriptions SET account_id = NULL,
         next_check = CASE WHEN provider IN ('stripe', 'razorpay') AND (may_charge = 1 OR state = 'pending') THEN 0 ELSE next_check END
       WHERE account_id = ?1`,
    ).bind(accountId),
  ];
}

// MARK: Joining another account (src/links.ts)

/**
 * A device that opened the Premium page or bought there has an account without a name. When it joins another one with a
 * link code, that account gets what it bought. First its payment pages close, so none is paid for an account that has
 * gone.
 */
export async function closePagesOf(env: Env, accountId: string, now: number): Promise<void> {
  if (planMode(env) !== "off") await closePages(env, await rowsOf(env, accountId), now);
}

/** For the transaction that has just moved the unnamed account's only key: its plans follow the key, and it goes. */
export function planFollows(env: Env, from: string, keyId: string): D1PreparedStatement[] {
  const moved = "NOT EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?1)";
  const target = "(SELECT account_id FROM account_keys WHERE key_id = ?2)";
  return [
    env.DB.prepare(`UPDATE subscriptions SET account_id = ${target} WHERE account_id = ?1 AND ${moved}`).bind(from, keyId),
    env.DB.prepare(
      `UPDATE accounts SET premium_until = COALESCE((SELECT MAX(access_until) FROM subscriptions WHERE account_id = ${target} AND ${counted(env)}), 0)
       WHERE account_id = ${target} AND ${moved}`,
    ).bind(from, keyId),
    env.DB.prepare(`DELETE FROM accounts WHERE account_id = ?1 AND status = 'unnamed' AND ${moved}`).bind(from),
  ];
}

/** Two plans may renew on the joined account now: see settle. */
export async function planJoined(env: Env, accountId: string, now: number): Promise<void> {
  if (planMode(env) !== "off") await settle(env, accountId, now);
}

/** Stops a web plan, or closes a page, whose account is gone. If the provider won't stop it, it ends before it renews. */
async function dropWeb(env: Env, p: WebProvider, row: Row, now: number): Promise<void> {
  if (isOpenPage(row)) return closePages(env, [row], now);
  try {
    await stopWeb(env, row, now);
  } catch (e) {
    if (row.expires_at > now + 2 * DAY) throw e;
    await p.end(env, row.external_id);
    await readWeb(env, p, row.external_id, now);
  }
}

/**
 * Reads again the subscriptions whose time has come: a renewal whose webhook never arrived, an unpaid page, a Google
 * purchase still to acknowledge, a web plan whose account was deleted and which must not charge again. Never throws:
 * the rest of the cron run doesn't depend on it.
 */
export async function reconcilePlans(env: Env, now: number): Promise<number> {
  if (planMode(env) === "off") return 0;
  let due: Row[] = [];
  try {
    due = (await env.DB.prepare("SELECT * FROM subscriptions WHERE next_check <= ?1 ORDER BY next_check LIMIT ?2").bind(now, CHECKS_PER_RUN).all<Row>()).results;
  } catch {
    return 0;
  }
  for (const row of due) {
    try {
      // Pushed back first, so one that keeps failing can't hold up the rest.
      await setCheck(env, row, now + 3600);
      let fresh: Row | null = null;
      if (row.provider === "google") {
        if (!googleReady(env) || !row.handle) continue;
        const p = await readPurchase(env, row.handle, now);
        fresh = p ? await saveGoogle(env, p, now) : null;
      } else {
        const p = WEB[row.provider];
        if (!p?.ready(env)) continue;
        fresh = await readWeb(env, p, row.external_id, now);
        if (fresh && !fresh.account_id) await dropWeb(env, p, fresh, now);
      }
      if (!fresh) {
        // The provider no longer knows it: nothing more to read or collect. What was paid for runs to its end.
        await env.DB.prepare("UPDATE subscriptions SET next_check = NULL, may_charge = 0, renews = 0 WHERE provider = ?1 AND external_id = ?2").bind(row.provider, row.external_id).run();
      } else if (fresh.account_id) await settle(env, fresh.account_id, now);
    } catch {
      // Said again, because filing what was read may have asked for another look at once: one that keeps failing must
      // not hold up the rest.
      await setCheck(env, row, now + 3600).catch(() => {});
    }
  }
  return due.length;
}
