import { env } from "cloudflare:test";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { handleFetch } from "../src/api";
import { toBase64, toHex } from "../src/crypto";
import type { Env } from "../src/env";
import { accountFromUUID, accountUUID } from "../src/pay/apple";
import { forgetGoogleToken } from "../src/pay/google";
import { hmacHex } from "../src/pay/http";
import { stripeSignatureOK } from "../src/pay/stripe";
import { FEATURES, forgetOffers, reconcilePlans } from "../src/plans";
import { INTERMEDIATE, LEAF, type Party, certificate, jws } from "./x509maker";

const BASE = "https://contrail.example.workers.dev";
const BUNDLE = "com.example.contrail";
const DAY = 86_400;
const OFF = env as unknown as Env;
const enc = new TextEncoder();
const now = () => Math.floor(Date.now() / 1000);

// Shapes the server checks, not real keys: joined here so no scanner mistakes them for one.
const FAKE = {
  stripe: ["sk", "test", "notreal"].join("_"),
  stripeLive: ["sk", "live", "notreal"].join("_"),
  razorpay: ["rzp", "test", "notreal"].join("_"),
};
const E: Env = {
  ...OFF,
  PLAN_MODE: "test",
  PLAN_RETURN_URL: "https://app.example.com/plan",
  APPLE_BUNDLE_ID: BUNDLE,
  GOOGLE_PACKAGE: BUNDLE,
  GOOGLE_HOOK_TOKEN: "test-google-hook-token-not-real-0123456789",
  STRIPE_SECRET_KEY: FAKE.stripe,
  STRIPE_WEBHOOK_SECRET: "stripe-hook-not-real",
  STRIPE_PRICE_MONTHLY: "price_m",
  STRIPE_PRICE_YEARLY: "price_y",
  RAZORPAY_KEY_ID: FAKE.razorpay,
  RAZORPAY_KEY_SECRET: "razorpay-secret-not-real",
  RAZORPAY_WEBHOOK_SECRET: "razorpay-hook-not-real",
  RAZORPAY_PLAN_MONTHLY: "plan_m",
  RAZORPAY_PLAN_YEARLY: "plan_y",
};

let n = 0;
const token = () => (++n + 0xabc000).toString(16).padStart(8, "0").repeat(8);
type Opts = { token?: string; body?: unknown; e?: Env; headers?: Record<string, string>; ip?: string };
function call(method: string, path: string, o: Opts = {}) {
  const headers: Record<string, string> = { "cf-connecting-ip": o.ip ?? `10.9.${n % 250}.${Math.floor(Math.random() * 250)}`, ...o.headers };
  if (o.token) headers.authorization = `Bearer ${o.token}`;
  let body: string | undefined;
  if (o.body !== undefined) {
    body = typeof o.body === "string" ? o.body : JSON.stringify(o.body);
    headers["content-type"] = "application/json";
  }
  return handleFetch(new Request(BASE + path, { method, headers, body }), o.e ?? E);
}
async function ok(r: Promise<Response>, status = 200): Promise<any> {
  const res = await r;
  const body = await res.json();
  if (res.status !== status) throw new Error(`${res.status} ${JSON.stringify(body)}`);
  return body;
}
const refused = async (r: Promise<Response>, status: number, error: string) => {
  const res = await r;
  expect([res.status, ((await res.json()) as any).error]).toEqual([status, error]);
};
const plan = (t: string, e: Env = E) => ok(call("GET", "/v1/plan", { token: t, e }));
/** The account behind a billing id. */
const accountOf = async (billing: string) =>
  (await E.DB.prepare("SELECT account_id FROM accounts WHERE billing_id = ?1").bind(billing).first<{ account_id: string }>())!.account_id;
const rowOf = (external: string) => E.DB.prepare("SELECT * FROM subscriptions WHERE external_id = ?1").bind(external).first<any>();
/** A device with an account (not named), and the account's billing id. */
async function buyer(e: Env = E): Promise<{ t: string; id: string; uuid: string }> {
  const t = token();
  const a = await ok(call("POST", "/v1/plan/account", { token: t, e }));
  return { t, id: a.googleAccountId, uuid: a.appleAccountToken };
}

// MARK: Fake provider APIs

type Handler = (url: URL, init: { method: string; headers: Headers; body: string }) => unknown;
let routes: Record<string, Handler> = {};
let calls: string[] = [];
beforeEach(() => {
  routes = {};
  calls = [];
  forgetOffers();
  forgetGoogleToken();
  vi.stubGlobal("fetch", async (input: string, init: RequestInit = {}) => {
    const url = new URL(input);
    const method = init.method ?? "GET";
    calls.push(`${method} ${url.pathname}`);
    for (const [k, h] of Object.entries(routes)) {
      const [m, prefix] = k.split(" ");
      if (m !== method || !(url.origin + url.pathname).startsWith(prefix)) continue;
      const out = await h(url, { method, headers: new Headers(init.headers), body: String(init.body ?? "") });
      return out instanceof Response ? out : Response.json(out);
    }
    return new Response("{}", { status: 404 });
  });
});
afterEach(() => vi.unstubAllGlobals());

// MARK: Plans off, and the free answer

describe("plans off (today's state)", () => {
  it("locks nothing, sells nothing and says so", async () => {
    const t = token();
    expect((await ok(call("GET", "/v1/info", { e: OFF }))).features).toMatchObject({ plans: "off", payments: [] });
    expect(await plan(t, OFF)).toMatchObject({ enabled: false, plan: "free", features: [...FEATURES], state: "none", source: null });
    for (const [m, p] of [["POST", "/v1/plan/account"], ["POST", "/v1/plan/apple"], ["GET", "/v1/plan/offers"], ["POST", "/v1/plan/checkout"], ["POST", "/v1/plan/cancel"]]) {
      await refused(call(m, p, { token: t, body: m === "GET" ? undefined : {}, e: OFF }), 501, "plans_off");
    }
    for (const p of ["apple", "google", "stripe", "razorpay"]) await refused(call("POST", `/v1/pay/${p}`, { body: {}, e: OFF }), 404, "not_found");
    expect(await reconcilePlans(OFF, now())).toBe(0);
  });
  it("treats any other PLAN_MODE as off", async () => {
    expect((await plan(token(), { ...E, PLAN_MODE: "yes" })).enabled).toBe(false);
  });
});

describe("the free answer and accounts", () => {
  it("gives a device without an account the free plan, and needs a token", async () => {
    expect(await plan(token())).toMatchObject({ enabled: true, plan: "free", features: [], state: "none", expiresAt: null, renews: false, badge: true, test: false });
    await refused(call("GET", "/v1/plan"), 401, "unauthorized");
  });
  it("makes an account without a name that the feed doesn't see until it is named", async () => {
    const { t, id, uuid } = await buyer();
    expect(accountFromUUID(uuid)).toBe(id);
    expect(accountUUID(id)).toBe(uuid);
    expect((await ok(call("POST", "/v1/plan/account", { token: t }))).googleAccountId).toBe(id);
    await refused(call("GET", "/v1/social/me", { token: t }), 404, "no_account");
    await refused(call("POST", "/v1/social/posts", { token: t, body: { caption: "hi" } }), 403, "no_account");
    await refused(call("GET", "/v1/social/activity", { token: t }), 403, "no_account");
    const me = await ok(call("PUT", "/v1/social/me", { token: t, body: { displayName: "Window Seat" } }));
    // The feed shows account ids to everyone, so what the payment providers know the account as is another one.
    expect(me.account).toMatchObject({ id: await accountOf(id), displayName: "Window Seat" });
    expect(JSON.stringify(me)).not.toContain(id);
    expect((await ok(call("GET", "/v1/social/me", { token: t }))).account.id).toBe(me.account.id);
  });
  it("makes one account when two requests race", async () => {
    const t = token();
    const [a, b] = await Promise.all([ok(call("POST", "/v1/plan/account", { token: t })), ok(call("POST", "/v1/plan/account", { token: t }))]);
    expect(a.googleAccountId).toBe(b.googleAccountId);
  });
  it("lists only providers that are fully set up, with keys that fit the mode", async () => {
    const payments = async (e: Env) => (await ok(call("GET", "/v1/info", { e }))).features.payments;
    expect(await payments(E)).toEqual(["apple", "stripe", "razorpay"]);
    expect(await payments({ ...E, PLAN_MODE: "live" })).toEqual(["apple"]);
    expect(await payments({ ...E, STRIPE_SECRET_KEY: FAKE.stripeLive })).toEqual(["apple", "razorpay"]);
    expect(await payments({ ...E, STRIPE_WEBHOOK_SECRET: "" })).toEqual(["apple", "razorpay"]);
    expect(await payments({ ...E, PLAN_RETURN_URL: "http://app.example.com" })).toEqual(["apple", "razorpay"]);
  });
  it("can stop selling without touching the plans people have", async () => {
    const closed = { ...E, PLAN_SALES: "off" };
    expect((await ok(call("GET", "/v1/info", { e: closed }))).features).toMatchObject({ plans: "test", payments: [] });
    const { t, id } = await buyer();
    expect((await ok(call("GET", "/v1/plan/offers", { token: t, e: closed }))).offers).toEqual([]);
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" }, e: closed }), 501, "provider_off");
    await E.DB.prepare("INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, may_charge, test, as_of, created_at) VALUES ('apple', 'test-sales', ?1, 'yearly', 'active', ?2, ?2, 1, 1, 1, 1, 1)").bind(await accountOf(id), now() + DAY).run();
    expect((await plan(t, closed)).plan).toBe("premium");
  });
  it("gives nothing for test-card and Xcode purchases once the server is live, but keeps Apple's sandbox for App Review", async () => {
    const live = { ...E, PLAN_MODE: "live" };
    for (const [provider, external, got] of [["stripe", "sub_T1", "free"], ["razorpay", "sub_T2", "free"], ["apple", "xcode-99", "free"], ["apple", "test-9", "premium"], ["google", "gt9", "premium"]]) {
      const { t, id } = await buyer();
      await E.DB.prepare("INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, may_charge, test, as_of, created_at) VALUES (?3, ?4, ?1, 'yearly', 'active', ?2, ?2, 1, 1, 1, 1, 1)").bind(await accountOf(id), now() + DAY, provider, external).run();
      expect([provider, external, (await plan(t, live)).plan]).toEqual([provider, external, got]);
    }
  });
});

// MARK: Apple

describe("Apple", () => {
  let chain: Party[];
  let A: Env;
  beforeEach(async () => {
    const root = await certificate("Test Root", null, { curve: "P-384", ca: true });
    const mid = await certificate("Test Intermediate", root, { curve: "P-384", ca: true, marks: [INTERMEDIATE] });
    const leaf = await certificate("Test Leaf", mid, { marks: [LEAF] });
    chain = [leaf, mid, root];
    A = { ...E, APPLE_TEST_CERT_SHA256: toHex(await crypto.subtle.digest("SHA-256", root.der)) };
  });
  let txn = 1000;
  const tx = (over: Record<string, unknown> = {}) => {
    txn++;
    return {
      transactionId: String(txn), originalTransactionId: String(txn), bundleId: BUNDLE, productId: "contrail.premium.yearly", environment: "Sandbox",
      purchaseDate: Date.now(), expiresDate: Date.now() + 365 * DAY * 1000, signedDate: Date.now(), ...over,
    };
  };
  const send = async (t: string, payload: unknown, extra: object = {}, c = chain, e = A) =>
    call("POST", "/v1/plan/apple", { token: t, body: { transaction: await jws(payload, c), ...extra }, e });
  const notify = async (data: Record<string, unknown>, renewal: Record<string, unknown> | null, type = "DID_CHANGE_RENEWAL_STATUS") =>
    call("POST", "/v1/pay/apple", {
      e: A,
      body: {
        signedPayload: await jws({
          notificationType: type, signedDate: Date.now(),
          data: { bundleId: BUNDLE, environment: "Sandbox", signedTransactionInfo: await jws(data, chain), ...(renewal ? { signedRenewalInfo: await jws(renewal, chain) } : {}) },
        }, chain),
      },
    });

  it("unlocks Premium from a genuine transaction, on every device of the account", async () => {
    const { t, uuid } = await buyer(A);
    const r = await ok(send(t, tx({ appAccountToken: uuid })));
    expect(r).toMatchObject({ enabled: true, plan: "premium", features: [...FEATURES], state: "active", source: "apple", period: "yearly", renews: true, test: true });
    expect(r.offlineUntil).toBeLessThan(Date.now() + 7 * DAY * 1000 + 5000);
    expect(await plan(t, A)).toMatchObject({ plan: "premium" });
  });
  it("takes a transaction from a device with no account yet", async () => {
    expect((await ok(send(token(), tx({ productId: "contrail.premium.monthly" })))).period).toBe("monthly");
  });
  it("refuses forged, altered and foreign transactions", async () => {
    const { t } = await buyer(A);
    const bad = (r: Promise<Response>) => refused(r, 400, "bad_transaction");
    const good = await jws(tx(), chain);
    const [h, , s] = good.split(".");
    const other = toBase64(enc.encode(JSON.stringify(tx({ expiresDate: Date.now() + 9e11 })))).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
    for (const transaction of [`${h}.${other}.${s}`, "a.b.c", "", 7, null, `${good}.x`, good.slice(0, -4) + "AAAA"]) await bad(call("POST", "/v1/plan/apple", { token: t, body: { transaction }, e: A }));
    await bad(send(t, tx({ bundleId: "com.someone.else" })));
    await bad(send(t, tx({ productId: "contrail.tip" })));
    await bad(send(t, tx({ environment: "LocalTesting" })));
    await bad(send(t, tx({ signedDate: Date.now() + 2 * DAY * 1000 })));
    await bad(send(t, tx({ signedDate: undefined })));
    await bad(call("POST", "/v1/plan/apple", { token: t, body: { transaction: await jws(tx(), chain, { alg: "none" }) }, e: A }));
    expect((await plan(t, A)).plan).toBe("free");
  });
  it("refuses a chain that doesn't lead to the trusted root", async () => {
    const { t } = await buyer(A);
    const [leaf, mid, root] = chain;
    const evilRoot = await certificate("Test Root", null, { curve: "P-384", ca: true });
    const evilMid = await certificate("Test Intermediate", evilRoot, { curve: "P-384", ca: true, marks: [INTERMEDIATE] });
    const evilLeaf = await certificate("Test Leaf", evilMid, { marks: [LEAF] });
    const now1 = now();
    const chains: Record<string, Party[]> = {
      "own root": [evilLeaf, evilMid, evilRoot],
      "real root on a false chain": [evilLeaf, evilMid, root],
      "real root and intermediate on a false leaf": [evilLeaf, mid, root],
      "leaf without Apple's mark": [await certificate("Test Leaf", mid), mid, root],
      "intermediate without Apple's mark": await (async () => { const m = await certificate("M", root, { curve: "P-384", ca: true }); return [await certificate("L", m, { marks: [LEAF] }), m, root]; })(),
      "intermediate that is no CA": await (async () => { const m = await certificate("M", root, { curve: "P-384", marks: [INTERMEDIATE] }); return [await certificate("L", m, { marks: [LEAF] }), m, root]; })(),
      "a leaf signing another leaf": [await certificate("L2", leaf, { marks: [LEAF] }), leaf, root],
      "a broken signature": [await certificate("L", mid, { marks: [LEAF], broken: true }), mid, root],
      "an expired leaf": [await certificate("L", mid, { marks: [LEAF], from: now1 - 90 * DAY, to: now1 - DAY }), mid, root],
      "no root": [leaf, mid],
      "one certificate": [leaf],
      "four certificates": [leaf, mid, root, root],
    };
    for (const [what, c] of Object.entries(chains)) {
      const r = await send(t, tx(), {}, c);
      expect([what, r.status]).toEqual([what, 400]);
    }
    // The test root means nothing on a live server, nor on a test server that wasn't told of it.
    expect((await send(t, tx(), {}, chain, { ...A, PLAN_MODE: "live" })).status).toBe(400);
    expect((await send(t, tx(), {}, chain, E)).status).toBe(400);
  });
  it("takes Xcode's self-signed certificate only on a test server that names it", async () => {
    const xcode = await certificate("StoreKit Testing in Xcode", null);
    const e = { ...E, APPLE_TEST_CERT_SHA256: toHex(await crypto.subtle.digest("SHA-256", xcode.der)).toUpperCase() };
    const p = tx({ environment: "Xcode", originalTransactionId: "0" });
    expect((await ok(send(token(), p, {}, [xcode], e))).plan).toBe("premium");
    expect((await send(token(), p, {}, [xcode], { ...e, PLAN_MODE: "live" })).status).toBe(400);
    expect((await send(token(), p, {}, [xcode], E)).status).toBe(400);
  });
  it("ends when the time is up, with a day's leeway only while it renews", async () => {
    const lapsed = await buyer(A);
    expect(await ok(send(lapsed.t, tx({ expiresDate: Date.now() - 2 * DAY * 1000 })))).toMatchObject({ plan: "free", features: [], state: "expired", renews: false });
    const late = await buyer(A);
    expect(await ok(send(late.t, tx({ expiresDate: Date.now() - 3600_000 })))).toMatchObject({ plan: "premium" });
  });
  it("follows renewal notices: switched off, grace, lapsed, renewed", async () => {
    const { t, uuid } = await buyer(A);
    const p = tx({ appAccountToken: uuid });
    const renewal = (o: object) => ({ originalTransactionId: p.originalTransactionId, signedDate: Date.now(), ...o });
    // The notice can arrive before the app says anything: the account is in the transaction.
    await ok(notify(p, renewal({ autoRenewStatus: 1 }), "SUBSCRIBED"));
    expect(await plan(t, A)).toMatchObject({ plan: "premium", state: "active", renews: true });
    await ok(notify({ ...p, signedDate: Date.now() }, renewal({ autoRenewStatus: 0 })));
    expect(await plan(t, A)).toMatchObject({ plan: "premium", state: "cancelled", renews: false });
    // The app sending the same transaction again doesn't undo that.
    expect(await ok(send(t, { ...p, signedDate: Date.now() }))).toMatchObject({ state: "cancelled", renews: false });
    const second = tx({ originalTransactionId: "77001", appAccountToken: uuid, expiresDate: Date.now() - 1000 });
    const r2 = (o: object) => ({ originalTransactionId: "77001", signedDate: Date.now(), ...o });
    await ok(notify(second, r2({ autoRenewStatus: 1, isInBillingRetryPeriod: true, gracePeriodExpiresDate: Date.now() + 10 * DAY * 1000 }), "DID_FAIL_TO_RENEW"));
    const row = () => E.DB.prepare("SELECT state, access_until FROM subscriptions WHERE external_id = 'test-77001'").first<{ state: string; access_until: number }>();
    expect((await row())!.state).toBe("grace");
    await ok(notify({ ...second, signedDate: Date.now() }, r2({ autoRenewStatus: 1, isInBillingRetryPeriod: true }), "GRACE_PERIOD_EXPIRED"));
    // Locked, but Apple may still collect it, so a second plan isn't sold on the web meanwhile.
    expect(await row()).toMatchObject({ state: "on_hold", access_until: 0 });
    await ok(notify({ ...second, transactionId: "9", purchaseDate: Date.now(), expiresDate: Date.now() + 30 * DAY * 1000, signedDate: Date.now() }, r2({ autoRenewStatus: 1 }), "DID_RENEW"));
    expect((await row())!.state).toBe("active");
  });
  it("takes Premium back on a refund, and an old copy of the transaction can't return it", async () => {
    const { t, uuid } = await buyer(A);
    const p = tx({ appAccountToken: uuid, signedDate: Date.now() - 5000 });
    await ok(send(t, p));
    await ok(notify({ ...p, revocationDate: Date.now(), revocationReason: 0, signedDate: Date.now() - 1000 }, null, "REFUND"));
    expect(await plan(t, A)).toMatchObject({ plan: "free", state: "refunded", features: [] });
    expect(await ok(send(t, p))).toMatchObject({ plan: "free", state: "refunded" });
    // Refund reversed: Apple signs the transaction again without the revocation.
    await ok(notify({ ...p, signedDate: Date.now() }, null, "REFUND_REVERSED"));
    expect(await plan(t, A)).toMatchObject({ plan: "premium" });
  });
  it("ignores news about an earlier period", async () => {
    const { t, uuid } = await buyer(A);
    const p = tx({ appAccountToken: uuid, signedDate: Date.now() - 5000 });
    await ok(send(t, p));
    const older = { ...p, transactionId: "5", purchaseDate: p.purchaseDate - 30 * DAY * 1000, expiresDate: Date.now() - 1000, signedDate: Date.now() };
    await ok(send(t, older));
    await ok(notify({ ...older, revocationDate: Date.now() }, null, "REFUND"));
    expect(await plan(t, A)).toMatchObject({ plan: "premium", state: "active", expiresAt: Math.floor(p.expiresDate / 1000) * 1000 });
  });
  it("counts a renewal that is shorter than what it follows, as after a change to the monthly plan", async () => {
    const { t, uuid } = await buyer(A);
    const year = tx({ appAccountToken: uuid });
    await ok(send(t, year));
    const month = { ...year, transactionId: "6", productId: "contrail.premium.monthly", purchaseDate: Date.now() + 1000, expiresDate: Date.now() + 30 * DAY * 1000, signedDate: Date.now() };
    expect(await ok(send(t, month))).toMatchObject({ plan: "premium", period: "monthly", expiresAt: Math.floor(month.expiresDate / 1000) * 1000 });
  });
  it("answers an upgraded transaction with the plan instead of an error", async () => {
    const { t, uuid } = await buyer(A);
    const p = tx({ appAccountToken: uuid });
    await ok(send(t, p));
    expect(await ok(send(t, { ...p, isUpgraded: true }))).toMatchObject({ plan: "premium", state: "active" });
    expect((await ok(send((await buyer(A)).t, tx({ isUpgraded: true })))).plan).toBe("free");
  });
  it("gives a new purchase under the same Apple subscription to the account that made it", async () => {
    const one = await buyer(A), two = await buyer(A);
    const first = tx({ appAccountToken: one.uuid, expiresDate: Date.now() + 1000 });
    await ok(send(one.t, first));
    const again = { ...first, transactionId: "7", transactionReason: "PURCHASE", appAccountToken: two.uuid, purchaseDate: Date.now() + 1000, expiresDate: Date.now() + 365 * DAY * 1000, signedDate: Date.now() };
    expect((await ok(send(two.t, again))).plan).toBe("premium");
    expect((await plan(one.t, A)).plan).toBe("free");
    // The old transaction doesn't take it back.
    await refused(send(one.t, first), 409, "on_another_account");
  });
  it("gives it to that account also when Apple's notice comes before the app, and a renewal doesn't take it back", async () => {
    const one = await buyer(A), two = await buyer(A);
    const first = tx({ appAccountToken: one.uuid, purchaseDate: Date.now() - 40 * DAY * 1000, expiresDate: Date.now() - 10 * DAY * 1000, transactionReason: "PURCHASE" });
    await ok(send(one.t, first));
    const again = { ...first, transactionId: "7", appAccountToken: two.uuid, purchaseDate: Date.now(), expiresDate: Date.now() + 30 * DAY * 1000, signedDate: Date.now() };
    await ok(notify(again, { originalTransactionId: first.originalTransactionId, signedDate: Date.now(), autoRenewStatus: 1 }, "SUBSCRIBED"));
    expect((await ok(send(two.t, again))).plan).toBe("premium");
    expect((await plan(one.t, A)).plan).toBe("free");
    // Restored to the first account by choice: Apple's renewals go on naming the second one, and leave it there.
    await ok(send(one.t, again, { restore: true }));
    const renewed = { ...again, transactionId: "8", transactionReason: "RENEWAL", purchaseDate: again.expiresDate, expiresDate: again.expiresDate + 30 * DAY * 1000, signedDate: Date.now() };
    await ok(notify(renewed, { originalTransactionId: first.originalTransactionId, signedDate: Date.now(), autoRenewStatus: 1 }, "DID_RENEW"));
    await refused(send(two.t, renewed), 409, "on_another_account");
    expect((await plan(one.t, A)).plan).toBe("premium");
  });
  it("keeps the newest payment when two arrive at once", async () => {
    for (let i = 0; i < 5; i++) {
      const { t, uuid } = await buyer(A);
      const at = Date.now();
      const latest = tx({ appAccountToken: uuid, purchaseDate: at - DAY * 1000, expiresDate: at + 29 * DAY * 1000, signedDate: at });
      const earlier = { ...latest, transactionId: "1", purchaseDate: at - 31 * DAY * 1000, expiresDate: at - 36 * 3600_000 };
      await Promise.all([ok(send(t, latest)), ok(send(t, earlier))]);
      expect((await plan(t, A)).plan).toBe("premium");
    }
  });
  it("lets someone buy on the web when Apple's last notice about a failed payment never came", async () => {
    const { t, uuid } = await buyer(A);
    const failed = (days: number) => {
      const p = tx({ appAccountToken: uuid, purchaseDate: Date.now() - (days + 30) * DAY * 1000, expiresDate: Date.now() - days * DAY * 1000 });
      return notify(p, { originalTransactionId: p.originalTransactionId, signedDate: Date.now(), autoRenewStatus: 1, isInBillingRetryPeriod: true }, "DID_FAIL_TO_RENEW");
    };
    await ok(failed(61));
    routes["POST https://api.stripe.com/v1/checkout/sessions"] = () => ({ id: "cs_test_late", url: "https://checkout.stripe.com/late" });
    const buy = () => call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" }, e: A });
    await ok(buy());
    await ok(failed(30));
    await refused(buy(), 409, "payment_waiting");
  });
  it("still checks the dates of a certificate chain it has seen before", async () => {
    const { t } = await buyer(A);
    const [, mid, root] = chain;
    const short = [await certificate("Test Leaf", mid, { marks: [LEAF], from: now() - 10 * DAY, to: now() + DAY }), mid, root];
    await ok(send(t, tx(), {}, short));
    await refused(send(t, tx({ signedDate: Date.now() - 20 * DAY * 1000 }), {}, short), 400, "bad_transaction");
  });
  it("counts moves on the purchase, so deleting accounts doesn't reset them", async () => {
    const p = tx();
    for (let i = 0; i < 4; i++) {
      const { t } = await buyer(A);
      await ok(send(t, p));
      await ok(call("DELETE", "/v1/social/me", { token: t, e: A }));
    }
    await refused(send((await buyer(A)).t, p, { restore: true }), 429, "rate_limited");
  });
  it("moves to another account only on an explicit restore, a few times a month", async () => {
    const one = await buyer(A), two = await buyer(A);
    const p = tx({ appAccountToken: one.uuid });
    await ok(send(one.t, p));
    await refused(send(two.t, p), 409, "on_another_account");
    expect((await plan(two.t, A)).plan).toBe("free");
    expect((await ok(send(two.t, p, { restore: true }))).plan).toBe("premium");
    expect((await plan(one.t, A)).plan).toBe("free");
    await ok(send(one.t, p, { restore: true }));
    await ok(send(two.t, p, { restore: true }));
    await refused(send(one.t, p, { restore: true }), 429, "rate_limited");
  });
  it("won't give a stranger a purchase made for another account", async () => {
    const owner = await buyer(A), stranger = await buyer(A);
    await refused(send(stranger.t, tx({ appAccountToken: owner.uuid })), 409, "on_another_account");
    expect((await plan(owner.t, A)).plan).toBe("premium");
  });
  it("survives deleting the account: the purchase can be restored to a new one", async () => {
    const { t, uuid } = await buyer(A);
    const p = tx({ appAccountToken: uuid });
    await ok(send(t, p));
    expect((await ok(call("DELETE", "/v1/social/me", { token: t, e: A }))).deleted).toBe(true);
    expect((await plan(t, A)).plan).toBe("free");
    expect((await ok(send(t, p))).plan).toBe("premium");
  });
  it("refuses unsigned notices and ignores a test ping", async () => {
    await refused(call("POST", "/v1/pay/apple", { e: A, body: { signedPayload: "a.b.c" } }), 400, "bad_transaction");
    await ok(call("POST", "/v1/pay/apple", { e: A, body: { signedPayload: await jws({ notificationType: "TEST", signedDate: Date.now(), data: { bundleId: BUNDLE } }, chain) } }));
  });
});

// MARK: Stripe

describe("Stripe", () => {
  const subs: Record<string, any> = {};
  const sub = (id: string, account: string | null, over: Record<string, unknown> = {}, end = now() + 30 * DAY) => {
    subs[id] = {
      id, status: "active", livemode: false, customer: "cus_1", metadata: account ? { contrail_account: account } : {},
      items: { data: [{ price: { id: "price_m" }, current_period_start: end - 30 * DAY, current_period_end: end }] }, ...over,
    };
  };
  beforeEach(() => {
    routes["GET https://api.stripe.com/v1/subscriptions/"] = (u) => subs[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
  });
  const hook = async (event: unknown, o: { secret?: string; at?: number; e?: Env } = {}) => {
    const body = JSON.stringify(event), t = o.at ?? now();
    const sig = await hmacHex(o.secret ?? E.STRIPE_WEBHOOK_SECRET!, enc.encode(`${t}.${body}`));
    return call("POST", "/v1/pay/stripe", { body, headers: { "stripe-signature": `t=${t},v1=${"0".repeat(64)},v1=${sig},v0=x` }, e: o.e });
  };
  const changed = (id: string, type = "customer.subscription.updated") => ({ id: "evt_1", type, livemode: false, data: { object: { id } } });

  it("opens Stripe's own page for the account and never trusts a return address from the request", async () => {
    let sent = new URLSearchParams(), auth = "", idem = "";
    routes["POST https://api.stripe.com/v1/checkout/sessions"] = (_u, i) => {
      sent = new URLSearchParams(i.body);
      auth = i.headers.get("authorization")!;
      idem = i.headers.get("idempotency-key")!;
      return { id: "cs_test_first", livemode: false, url: "https://checkout.stripe.com/c/pay/x" };
    };
    const { t, id } = await buyer();
    const r = await ok(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "yearly", success_url: "https://evil.example" } }));
    expect(r).toEqual({ provider: "stripe", url: "https://checkout.stripe.com/c/pay/x" });
    expect(Object.fromEntries(sent)).toMatchObject({
      mode: "subscription", "line_items[0][price]": "price_y", "metadata[contrail_account]": id, "subscription_data[metadata][contrail_account]": id,
      success_url: "https://app.example.com/plan?plan=done", cancel_url: "https://app.example.com/plan?plan=cancelled",
    });
    expect(auth).toBe(`Bearer ${FAKE.stripe}`);
    expect(idem).toContain(id);
    expect((await plan(t)).plan).toBe("free");
  });
  it("unlocks only after a signed webhook, from what Stripe says now", async () => {
    const { t, id } = await buyer();
    sub("sub_A1", id);
    await ok(hook({ id: "evt", type: "checkout.session.completed", livemode: false, data: { object: { subscription: "sub_A1" } } }));
    expect(await plan(t)).toMatchObject({ plan: "premium", source: "stripe", period: "monthly", state: "active", renews: true, test: true });
  });
  it("refuses a wrong, missing or old signature", async () => {
    const { t, id } = await buyer();
    sub("sub_A2", id);
    await refused(hook(changed("sub_A2"), { secret: "wrong" }), 400, "bad_signature");
    await refused(hook(changed("sub_A2"), { at: now() - 600 }), 400, "bad_signature");
    await refused(hook(changed("sub_A2"), { at: now() + 600 }), 400, "bad_signature");
    await refused(call("POST", "/v1/pay/stripe", { body: changed("sub_A2") }), 400, "bad_signature");
    expect((await plan(t)).plan).toBe("free");
    expect(calls).toEqual([]);
    expect(await stripeSignatureOK("t=1,v1=", new Uint8Array(), "x", 1)).toBe(false);
    expect(await stripeSignatureOK("v1=" + "a".repeat(64), new Uint8Array(), "x", 1)).toBe(false);
  });
  it("ignores live events on a test server, other products and unknown subscriptions", async () => {
    const { t, id } = await buyer();
    sub("sub_A3", id);
    await ok(hook({ ...changed("sub_A3"), livemode: true }));
    sub("sub_A4", id, { items: { data: [{ price: { id: "price_mug" }, current_period_end: now() + DAY }] } });
    await ok(hook(changed("sub_A4")));
    await ok(hook(changed("sub_Unknown")));
    await ok(hook({ type: "charge.refunded", livemode: false, data: { object: { id: "ch_1" } } }));
    expect((await plan(t)).plan).toBe("free");
  });
  it("maps every state, and a failed renewal gets seven days from the period's start, not the new month", async () => {
    const { t, id } = await buyer();
    const start = now() - DAY, end = start + 30 * DAY;
    const states: Array<[Record<string, unknown>, string, string]> = [
      [{ cancel_at_period_end: true }, "premium", "cancelled"],
      [{ cancel_at: now() + 5 * DAY }, "premium", "cancelled"],
      [{ status: "past_due" }, "premium", "grace"],
      [{ status: "unpaid" }, "free", "on_hold"],
      [{ status: "past_due", items: { data: [{ price: { id: "price_m" }, current_period_start: now() - 8 * DAY, current_period_end: now() + 22 * DAY }] } }, "free", "on_hold"],
      [{ status: "active" }, "premium", "active"],
      [{ status: "paused" }, "free", "paused"],
      [{ status: "canceled", ended_at: now() - 5 }, "free", "expired"],
    ];
    for (const [over, p, state] of states) {
      sub("sub_A5", id, over, end);
      await ok(hook(changed("sub_A5")));
      const got = await plan(t);
      expect([over, got.plan, got.state]).toEqual([over, p, state]);
      if (state === "grace") expect(got.expiresAt).toBe((start + 7 * DAY) * 1000);
    }
    // Only a plan that waits for an older one's paid time to end is ever on trial: nothing is paid yet.
    sub("sub_A5b", id, { status: "trialing", trial_end: now() + 9 * DAY });
    await ok(hook(changed("sub_A5b")));
    expect((await plan(t)).plan).toBe("free");
    sub("sub_A6", id, { status: "incomplete" });
    await ok(hook(changed("sub_A6")));
    expect((await plan(t)).state).toBe("expired");
  });
  it("keeps the newest state when two webhooks overlap and the older read finishes last", async () => {
    const { t, id } = await buyer();
    sub("sub_A9", id);
    const old = structuredClone(subs.sub_A9);
    let release = () => {};
    const gate = new Promise<void>((r) => (release = r));
    let first = true;
    routes["GET https://api.stripe.com/v1/subscriptions/"] = async () => {
      if (!first) return subs.sub_A9;
      first = false;
      await gate;
      return old;
    };
    const slow = hook(changed("sub_A9"));
    await new Promise((r) => setTimeout(r, 20));
    sub("sub_A9", id, { status: "canceled", ended_at: now() - 5 });
    await ok(hook(changed("sub_A9")));
    release();
    await ok(slow);
    expect(await plan(t)).toMatchObject({ plan: "free", state: "expired" });
  });
  it("asks Stripe to try again when Stripe's API is down", async () => {
    routes = { "GET https://api.stripe.com/v1/subscriptions/": () => new Response("secret detail", { status: 500 }) };
    const r = await hook(changed("sub_A7"));
    expect(r.status).toBe(502);
    expect(await r.text()).toBe('{"error":"provider_unavailable"}');
  });
  it("doesn't sell twice, and cancels at the end of the paid time", async () => {
    const { t, id } = await buyer();
    sub("sub_A8", id);
    await ok(hook(changed("sub_A8")));
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" } }), 409, "already_premium");
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "razorpay", period: "monthly" } }), 409, "already_premium");
    routes["POST https://api.stripe.com/v1/billing_portal/sessions"] = () => ({ url: "https://billing.stripe.com/p/x" });
    expect(await ok(call("POST", "/v1/plan/manage", { token: t }))).toEqual({ source: "stripe", url: "https://billing.stripe.com/p/x", canCancel: true });
    routes["POST https://api.stripe.com/v1/subscriptions/sub_A8"] = (_u, i) => {
      expect(i.body).toBe("cancel_at_period_end=true");
      subs.sub_A8.cancel_at_period_end = true;
      return subs.sub_A8;
    };
    expect(await ok(call("POST", "/v1/plan/cancel", { token: t }))).toMatchObject({ plan: "premium", state: "cancelled", renews: false });
    await refused(call("POST", "/v1/plan/cancel", { token: t }), 409, "no_plan");
  });
});

// MARK: Razorpay

describe("Razorpay", () => {
  const subs: Record<string, any> = {};
  const sub = (id: string, account: string, over: Record<string, unknown> = {}) => {
    subs[id] = { id, plan_id: "plan_y", status: "active", paid_count: 1, current_start: now() - DAY, current_end: now() + 364 * DAY, notes: { contrail_account: account }, short_url: `https://rzp.io/i/${id}`, ...over };
  };
  const hook = async (id: string, secret = E.RAZORPAY_WEBHOOK_SECRET!, event = "subscription.charged") => {
    const body = JSON.stringify({ entity: "event", event, payload: { subscription: { entity: { id, status: "active" } } } });
    return call("POST", "/v1/pay/razorpay", { body, headers: { "x-razorpay-signature": await hmacHex(secret, enc.encode(body)) } });
  };
  beforeEach(() => {
    routes["GET https://api.razorpay.com/v1/subscriptions/"] = (u) => subs[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
  });

  it("opens one payment page per account and period, and unlocks once it is paid", async () => {
    const { t, id } = await buyer();
    let made = 0;
    routes["POST https://api.razorpay.com/v1/subscriptions"] = (_u, i) => {
      made++;
      const b = JSON.parse(i.body);
      expect(b).toMatchObject({ plan_id: "plan_y", total_count: 10, notes: { contrail_account: id } });
      expect(i.headers.get("authorization")).toBe(`Basic ${toBase64(enc.encode(`${FAKE.razorpay}:razorpay-secret-not-real`))}`);
      sub("sub_R1", id, { status: "created", paid_count: 0, current_start: null, current_end: null });
      return subs.sub_R1;
    };
    const buy = () => ok(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "razorpay", period: "yearly" } }));
    expect(await buy()).toEqual({ provider: "razorpay", url: "https://rzp.io/i/sub_R1" });
    expect(await buy()).toEqual({ provider: "razorpay", url: "https://rzp.io/i/sub_R1" });
    expect(made).toBe(1);
    expect(await plan(t)).toMatchObject({ plan: "free", state: "none" });
    // "active" in the event itself counts for nothing while Razorpay still says "created".
    await ok(hook("sub_R1"));
    expect((await plan(t)).plan).toBe("free");
    sub("sub_R1", id);
    await ok(hook("sub_R1"));
    expect(await plan(t)).toMatchObject({ plan: "premium", source: "razorpay", period: "yearly", renews: true });
  });
  it("refuses a wrong signature before looking anything up", async () => {
    await refused(hook("sub_R2", "wrong"), 400, "bad_signature");
    await refused(call("POST", "/v1/pay/razorpay", { body: {} }), 400, "bad_signature");
    expect(calls).toEqual([]);
  });
  it("maps states: retrying, halted, cut short, completed", async () => {
    const { t, id } = await buyer();
    for (const [over, p, state] of [
      [{ status: "pending" }, "premium", "grace"], [{ status: "halted" }, "free", "on_hold"], [{ status: "active" }, "premium", "active"],
      [{ status: "completed" }, "premium", "cancelled"], [{ status: "cancelled", ended_at: now() - 5 }, "free", "expired"],
      [{ status: "pending", paid_count: 0 }, "free", "none"],
    ] as const) {
      sub("sub_R3", id, over);
      await ok(hook("sub_R3"));
      const got = await plan(t);
      expect([over, got.plan, got.state]).toEqual([over, p, state]);
    }
  });
  it("remembers a cancellation that Razorpay doesn't report back", async () => {
    const { t, id } = await buyer();
    sub("sub_R4", id);
    await ok(hook("sub_R4"));
    expect(await ok(call("POST", "/v1/plan/manage", { token: t }))).toEqual({ source: "razorpay", url: null, canCancel: true });
    const asked: unknown[] = [];
    routes["POST https://api.razorpay.com/v1/subscriptions/sub_R4/cancel"] = (_u, i) => (asked.push(JSON.parse(i.body)), subs.sub_R4);
    expect(await ok(call("POST", "/v1/plan/cancel", { token: t }))).toMatchObject({ plan: "premium", state: "cancelled", renews: false });
    await ok(hook("sub_R4"));
    expect(await plan(t)).toMatchObject({ state: "cancelled", renews: false });
    expect(asked).toEqual([{ cancel_at_cycle_end: true }]);
  });
  it("ends a plan whose payment failed at once, but never cuts paid time short", async () => {
    const { t, id } = await buyer();
    sub("sub_R5", id, { status: "pending" });
    await ok(hook("sub_R5"));
    const asked: unknown[] = [];
    routes["POST https://api.razorpay.com/v1/subscriptions/sub_R5/cancel"] = (_u, i) => {
      asked.push(JSON.parse(i.body).cancel_at_cycle_end);
      return (subs.sub_R5 = { ...subs.sub_R5, status: "cancelled", ended_at: now() });
    };
    expect((await ok(call("POST", "/v1/plan/cancel", { token: t }))).plan).toBe("free");
    expect(asked).toEqual([false]);
  });
  it("says a plan is stopped only when it is: Razorpay refuses in the last cycle, but also for other reasons", async () => {
    const { t, id } = await buyer();
    sub("sub_R6", id, { remaining_count: 5 });
    await ok(hook("sub_R6"));
    const asked: unknown[] = [];
    routes["POST https://api.razorpay.com/v1/subscriptions/sub_R6/cancel"] = (_u, i) => (asked.push(JSON.parse(i.body).cancel_at_cycle_end), new Response("{}", { status: 400 }));
    await refused(call("POST", "/v1/plan/cancel", { token: t }), 502, "provider_unavailable");
    expect(await plan(t)).toMatchObject({ state: "active", renews: true });
    subs.sub_R6.remaining_count = 0;
    expect(await ok(call("POST", "/v1/plan/cancel", { token: t }))).toMatchObject({ plan: "premium", state: "cancelled", renews: false });
    expect(asked).toEqual([true, true]);
  });
  it("keeps a plan bought before a price change", async () => {
    const { t, id } = await buyer();
    sub("sub_R9", id, { plan_id: "plan_old" });
    routes["GET https://api.razorpay.com/v1/plans/plan_old"] = () => ({ period: "monthly", interval: 1 });
    await ok(hook("sub_R9"));
    expect(await plan(t)).toMatchObject({ plan: "premium", period: "monthly" });
  });
  it("leaves a subscription made by hand in the dashboard alone", async () => {
    sub("sub_R10", "nobody", { notes: {} });
    await ok(hook("sub_R10"));
    expect(await rowOf("sub_R10")).toBeNull();
    await reconcilePlans(E, now() + 400 * DAY);
    expect(calls.some((c) => c.startsWith("POST"))).toBe(false);
  });
  it("stops a web plan whose account was deleted, from the cron", async () => {
    const { t, id } = await buyer();
    sub("sub_R7", id);
    await ok(hook("sub_R7"));
    let stopped = 0;
    routes["POST https://api.razorpay.com/v1/subscriptions/sub_R7/cancel"] = () => (stopped++, subs.sub_R7);
    await ok(call("DELETE", "/v1/social/me", { token: t }));
    await reconcilePlans(E, now());
    expect(stopped).toBe(1);
    await reconcilePlans(E, now() + 400 * DAY);
    expect(stopped).toBe(1);
  });
  it("catches a renewal whose webhook never came, and an outage doesn't lose it", async () => {
    const { t, id } = await buyer();
    sub("sub_R8", id, { current_end: now() - 2 * DAY });
    await ok(hook("sub_R8"));
    expect((await plan(t)).plan).toBe("free");
    routes["GET https://api.razorpay.com/v1/subscriptions/"] = () => new Response("", { status: 503 });
    await reconcilePlans(E, now() + 2 * 3600);
    sub("sub_R8", id);
    routes["GET https://api.razorpay.com/v1/subscriptions/"] = (u) => subs[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
    await reconcilePlans(E, now() + 4 * 3600);
    expect((await plan(t)).plan).toBe("premium");
  });
});

// MARK: Buying on the web, when something is already there

describe("one plan at a time", () => {
  /** Both providers, answering from what these hold. */
  const pages: Record<string, any> = {};
  const stripeSubs: Record<string, any> = {};
  const rzp: Record<string, any> = {};
  let sent: string[] = [];
  let made = 0;
  beforeEach(() => {
    sent = [];
    routes["POST https://api.stripe.com/v1/checkout/sessions/"] = (u) => {
      const id = u.pathname.split("/")[4];
      sent.push(`expire ${id}`);
      pages[id].status = "expired";
      return pages[id];
    };
    routes["POST https://api.stripe.com/v1/checkout/sessions"] = (_u, i) => {
      const f = new URLSearchParams(i.body), id = `cs_test_${++made}`;
      sent.push(`open ${id}${f.get("subscription_data[trial_end]") ? ` from ${f.get("subscription_data[trial_end]")}` : ""}`);
      pages[id] = { id, status: "open", livemode: false, url: `https://checkout.stripe.com/${id}`, metadata: { contrail_account: f.get("metadata[contrail_account]"), contrail_period: f.get("metadata[contrail_period]") } };
      return pages[id];
    };
    routes["GET https://api.stripe.com/v1/checkout/sessions/"] = (u) => pages[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
    routes["GET https://api.stripe.com/v1/subscriptions/"] = (u) => stripeSubs[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
    routes["POST https://api.stripe.com/v1/subscriptions/"] = (u) => {
      const id = u.pathname.split("/").pop()!;
      sent.push(`stop ${id}`);
      stripeSubs[id].cancel_at_period_end = true;
      return stripeSubs[id];
    };
    routes["DELETE https://api.stripe.com/v1/subscriptions/"] = (u) => {
      const id = u.pathname.split("/").pop()!;
      sent.push(`end ${id}`);
      Object.assign(stripeSubs[id], { status: "canceled", ended_at: now() });
      return stripeSubs[id];
    };
    routes["POST https://api.razorpay.com/v1/subscriptions/"] = (u, i) => {
      const id = u.pathname.split("/")[3];
      sent.push(`${JSON.parse(i.body).cancel_at_cycle_end ? "stop" : "end"} ${id}`);
      if (!JSON.parse(i.body).cancel_at_cycle_end) Object.assign(rzp[id], { status: "cancelled", ended_at: now() });
      return rzp[id];
    };
    routes["POST https://api.razorpay.com/v1/subscriptions"] = (_u, i) => {
      const b = JSON.parse(i.body), id = `sub_P${++made}`;
      sent.push(`open ${id}${b.start_at ? ` from ${b.start_at}` : ""}`);
      rzp[id] = { id, plan_id: b.plan_id, status: "created", paid_count: 0, notes: b.notes, short_url: `https://rzp.io/i/${id}` };
      return rzp[id];
    };
    routes["GET https://api.razorpay.com/v1/subscriptions/"] = (u) => rzp[u.pathname.split("/").pop()!] ?? new Response("{}", { status: 404 });
  });
  const buy = (t: string, provider = "stripe", period = "monthly") => call("POST", "/v1/plan/checkout", { token: t, body: { provider, period } });
  const stripeSub = (id: string, account: string, over: Record<string, unknown> = {}, start = now() - 60) => {
    stripeSubs[id] = { id, status: "active", livemode: false, customer: "cus_1", metadata: { contrail_account: account }, items: { data: [{ price: { id: "price_m" }, current_period_start: start, current_period_end: start + 30 * DAY }] }, ...over };
  };
  const stripeHook = async (type: string, object: unknown) => {
    const body = JSON.stringify({ type, livemode: false, data: { object } }), t = now();
    return call("POST", "/v1/pay/stripe", { body, headers: { "stripe-signature": `t=${t},v1=${await hmacHex(E.STRIPE_WEBHOOK_SECRET!, enc.encode(`${t}.${body}`))}` } });
  };
  const rzpHook = async (id: string) => {
    const body = JSON.stringify({ event: "subscription.charged", payload: { subscription: { entity: { id } } } });
    return call("POST", "/v1/pay/razorpay", { body, headers: { "x-razorpay-signature": await hmacHex(E.RAZORPAY_WEBHOOK_SECRET!, enc.encode(body)) } });
  };
  const paid = (id: string) => Object.assign(rzp[id], { status: "active", paid_count: 1, current_start: now() - 5, current_end: now() + 365 * DAY });
  const last = () => sent.at(-1)!.split(" ")[1];

  it("closes the page left open when another one is opened, and reuses it for the same plan", async () => {
    const { t } = await buyer();
    const a = await ok(buy(t));
    expect((await ok(buy(t))).url).toBe(a.url);
    const first = last();
    const b = await ok(buy(t, "razorpay", "yearly"));
    expect(b.url).toMatch(/^https:\/\/rzp\.io/);
    expect(sent).toEqual([`open ${first}`, `expire ${first}`, `open ${b.url.split("/").pop()}`]);
    const again = await ok(buy(t));
    expect(again.url).not.toBe(a.url);
  });
  it("doesn't open a second page when the first was just paid", async () => {
    const { t, id } = await buyer();
    await ok(buy(t));
    const page = last();
    stripeSub("sub_W1", id);
    Object.assign(pages[page], { status: "complete", subscription: "sub_W1" });
    await refused(buy(t, "razorpay", "yearly"), 409, "already_premium");
    expect(await plan(t)).toMatchObject({ plan: "premium", source: "stripe" });
    expect(await rowOf(page)).toBeNull();
    expect(sent).toEqual([`open ${page}`]);
  });
  it("stops the newer of two web plans that were both paid, and marks it for a refund", async () => {
    const { t, id } = await buyer();
    stripeSub("sub_W2", id);
    await ok(stripeHook("customer.subscription.created", { id: "sub_W2" }));
    await E.DB.prepare("UPDATE subscriptions SET created_at = created_at - 60 WHERE external_id = 'sub_W2'").run();
    rzp.sub_W3 = { id: "sub_W3", plan_id: "plan_y", notes: { contrail_account: id }, short_url: "https://rzp.io/i/sub_W3" };
    paid("sub_W3");
    await ok(rzpHook("sub_W3"));
    expect(sent).toEqual(["stop sub_W3"]);
    expect(await rowOf("sub_W3")).toMatchObject({ duplicate: 1, renews: 0, state: "cancelled" });
    expect(await rowOf("sub_W2")).toMatchObject({ duplicate: 0, renews: 1 });
    expect(await plan(t)).toMatchObject({ plan: "premium", renews: true });
    await ok(rzpHook("sub_W3"));
    expect(sent).toEqual(["stop sub_W3"]);
  });
  it("stops a web plan when one from a phone store renews too", async () => {
    const { t, id } = await buyer();
    await E.DB.prepare("INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, may_charge, test, as_of, created_at) VALUES ('apple', 'test-W4', ?1, 'yearly', 'active', ?2, ?2, 1, 1, 1, 1, ?3)").bind(await accountOf(id), now() + 300 * DAY, now()).run();
    stripeSub("sub_W4", id);
    await ok(stripeHook("customer.subscription.created", { id: "sub_W4" }));
    expect(sent).toEqual(["stop sub_W4"]);
    expect(await plan(t)).toMatchObject({ source: "apple", renews: true });
  });
  it("tries again from the cron when stopping the second plan failed", async () => {
    const { id } = await buyer();
    stripeSub("sub_W5", id);
    await ok(stripeHook("customer.subscription.created", { id: "sub_W5" }));
    await E.DB.prepare("UPDATE subscriptions SET created_at = created_at - 60 WHERE external_id = 'sub_W5'").run();
    stripeSub("sub_W6", id);
    const fine = routes["POST https://api.stripe.com/v1/subscriptions/"];
    routes["POST https://api.stripe.com/v1/subscriptions/"] = () => new Response("", { status: 500 });
    await ok(stripeHook("customer.subscription.created", { id: "sub_W6" }));
    expect(await rowOf("sub_W6")).toMatchObject({ renews: 1, duplicate: 1 });
    routes["POST https://api.stripe.com/v1/subscriptions/"] = fine;
    await reconcilePlans(E, now() + 700);
    expect(sent).toEqual(["stop sub_W6"]);
    expect(await rowOf("sub_W6")).toMatchObject({ renews: 0 });
  });
  it("starts a new plan when the paid time of the old one ends", async () => {
    const { t, id } = await buyer();
    const start = now() - 60;
    stripeSub("sub_W7", id, { cancel_at_period_end: true }, start);
    await ok(stripeHook("customer.subscription.updated", { id: "sub_W7" }));
    await ok(buy(t));
    await ok(buy(t, "razorpay", "yearly"));
    expect(sent[0]).toMatch(new RegExp(` from ${start + 30 * DAY}$`));
    expect(sent[2]).toMatch(new RegExp(` from ${start + 30 * DAY}$`));
    // Agreed to and waiting for that day: it counts as the plan that goes on, and can be called off.
    const next = last();
    rzp[next].status = "authenticated";
    await ok(rzpHook(next));
    expect(await plan(t)).toMatchObject({ plan: "premium", state: "active", renews: true, expiresAt: (start + 30 * DAY) * 1000 });
    await refused(buy(t), 409, "already_premium");
    expect(await ok(call("POST", "/v1/plan/cancel", { token: t }))).toMatchObject({ plan: "premium", state: "cancelled", renews: false });
    expect(sent.at(-1)).toBe(`end ${next}`);
  });
  it("ends a web plan whose payment failed before selling a new one, unless it was paid after all", async () => {
    const { t, id } = await buyer();
    stripeSub("sub_W8", id, { status: "unpaid" }, now() - 20 * DAY);
    await ok(stripeHook("customer.subscription.updated", { id: "sub_W8" }));
    expect(await plan(t)).toMatchObject({ plan: "free", state: "on_hold" });
    await ok(buy(t));
    expect(sent[0]).toBe("end sub_W8");
    expect(sent[1]).toMatch(/^open cs_test_\d+$/);
    const two = await buyer();
    stripeSub("sub_W9", two.id, { status: "unpaid" }, now() - 20 * DAY);
    await ok(stripeHook("customer.subscription.updated", { id: "sub_W9" }));
    stripeSubs.sub_W9.status = "active";
    sent = [];
    await refused(buy(two.t), 409, "already_premium");
    expect(sent).toEqual([]);
  });
  it("doesn't sell beside a store plan whose payment is still being collected", async () => {
    const { t, id } = await buyer();
    await E.DB.prepare("INSERT INTO subscriptions (provider, external_id, account_id, period, state, expires_at, access_until, renews, may_charge, test, as_of, created_at) VALUES ('google', 'gW', ?1, 'yearly', 'on_hold', ?2, 0, 0, 1, 1, 1, 1)").bind(await accountOf(id), now() - DAY).run();
    await refused(buy(t), 409, "payment_waiting");
    await refused(call("POST", "/v1/plan/cancel", { token: t }), 409, "managed_by_store");
  });
  it("closes an open page, and stops what it became, when the account is deleted", async () => {
    const one = await buyer(), two = await buyer();
    await ok(buy(one.t));
    const page = last();
    await ok(call("DELETE", "/v1/social/me", { token: one.t }));
    await reconcilePlans(E, now());
    expect(sent.at(-1)).toBe(`expire ${page}`);
    await ok(buy(two.t));
    const other = last();
    await ok(call("DELETE", "/v1/social/me", { token: two.t }));
    stripeSub("sub_W10", two.id);
    Object.assign(pages[other], { status: "complete", subscription: "sub_W10" });
    await ok(stripeHook("checkout.session.completed", { subscription: "sub_W10" }));
    await reconcilePlans(E, now());
    expect(sent.at(-1)).toBe("stop sub_W10");
  });
  it("lets go of the customer id once a plan is nobody's and over", async () => {
    const { t, id } = await buyer();
    stripeSub("sub_W11", id);
    await ok(stripeHook("customer.subscription.created", { id: "sub_W11" }));
    await ok(call("DELETE", "/v1/social/me", { token: t }));
    Object.assign(stripeSubs.sub_W11, { status: "canceled", ended_at: now() });
    await ok(stripeHook("customer.subscription.deleted", { id: "sub_W11" }));
    expect(await rowOf("sub_W11")).toMatchObject({ handle: null, account_id: null });
  });
  it("leaves the page alone while the bank is asking for a code", async () => {
    const { t, id } = await buyer();
    await ok(buy(t));
    const page = last();
    stripeSub("sub_X1", id, { status: "incomplete" });
    await ok(stripeHook("customer.subscription.created", { id: "sub_X1" }));
    expect(sent).toEqual([`open ${page}`]);
  });
  it("won't open a second page once one was agreed to, even before its webhook", async () => {
    const { t, id } = await buyer();
    stripeSub("sub_X2", id, { cancel_at_period_end: true }, now() - 29 * DAY);
    await ok(stripeHook("customer.subscription.updated", { id: "sub_X2" }));
    await ok(buy(t, "razorpay", "yearly"));
    rzp[last()].status = "authenticated";
    await refused(buy(t), 409, "already_premium");
    expect(sent.length).toBe(1);
  });
  it("ends Premium with a refunded plan, although the next one was already agreed to, and unlocks when that one is paid", async () => {
    await E.DB.prepare("UPDATE subscriptions SET next_check = NULL").run();
    const { t, id } = await buyer();
    stripeSub("sub_X3", id, { cancel_at_period_end: true });
    await ok(stripeHook("customer.subscription.updated", { id: "sub_X3" }));
    stripeSub("sub_X4", id, { status: "trialing", trial_end: now() + 30 * DAY });
    await ok(stripeHook("customer.subscription.created", { id: "sub_X4" }));
    expect(await plan(t)).toMatchObject({ plan: "premium", renews: true });
    // Looked at soon after its first payment is due, should the webhook get lost.
    expect((await rowOf("sub_X4")).next_check).toBeLessThanOrEqual(now() + DAY);
    Object.assign(stripeSubs.sub_X3, { status: "canceled", ended_at: now() });
    await ok(stripeHook("customer.subscription.deleted", { id: "sub_X3" }));
    expect((await plan(t)).plan).toBe("free");
    stripeSubs.sub_X4.status = "active";
    await reconcilePlans(E, now() + DAY + 1);
    expect((await plan(t)).plan).toBe("premium");
  });
  it("can sell again within minutes of a purchase that was cancelled", async () => {
    const seen: Record<string, string> = {};
    const open = routes["POST https://api.stripe.com/v1/checkout/sessions"];
    // Stripe refuses a used key with another request.
    routes["POST https://api.stripe.com/v1/checkout/sessions"] = (u, i) => {
      const k = i.headers.get("idempotency-key")!;
      if (seen[k] && seen[k] !== i.body) return Response.json({ error: { type: "idempotency_error" } }, { status: 400 });
      seen[k] = i.body;
      return open(u, i);
    };
    const { t, id } = await buyer();
    await ok(buy(t));
    stripeSub("sub_X5", id);
    Object.assign(pages[last()], { status: "complete", subscription: "sub_X5" });
    await ok(stripeHook("checkout.session.completed", { subscription: "sub_X5" }));
    await ok(call("POST", "/v1/plan/cancel", { token: t }));
    await ok(buy(t));
  });
  it("doesn't call a closed payment page a plan that ended", async () => {
    const { t } = await buyer();
    await ok(buy(t));
    await ok(buy(t, "razorpay", "yearly"));
    expect(await plan(t)).toMatchObject({ state: "none", source: null });
    await refused(call("POST", "/v1/plan/manage", { token: t }), 409, "no_plan");
  });
  it("doesn't let plans that can't be stopped hold up everyone else, and ends them before they renew", async () => {
    await E.DB.prepare("UPDATE subscriptions SET next_check = NULL").run();
    for (let i = 0; i < 4; i++) {
      const { t, id } = await buyer();
      rzp[`sub_H${i}`] = { id: `sub_H${i}`, plan_id: "plan_m", notes: { contrail_account: id }, remaining_count: 5, short_url: "https://rzp.io/i/x" };
      Object.assign(paid(`sub_H${i}`), { current_end: now() + 5 * DAY });
      await ok(rzpHook(`sub_H${i}`));
      await ok(call("DELETE", "/v1/social/me", { token: t }));
    }
    const { t, id } = await buyer();
    stripeSub("sub_X6", id, {}, now() - 31 * DAY);
    await ok(stripeHook("customer.subscription.updated", { id: "sub_X6" }));
    stripeSub("sub_X6", id, {}, now() - DAY);
    const cancel = routes["POST https://api.razorpay.com/v1/subscriptions/"];
    routes["POST https://api.razorpay.com/v1/subscriptions/"] = (u, i) => (JSON.parse(i.body).cancel_at_cycle_end ? new Response("{}", { status: 400 }) : cancel(u, i));
    for (let k = 1; k <= 3; k++) await reconcilePlans(E, now() + 3600 + k * 600);
    expect((await plan(t)).plan).toBe("premium");
    expect(sent).toEqual([]);
    for (let k = 0; k < 3; k++) await reconcilePlans(E, now() + 4 * DAY + k * 600);
    expect(sent.sort()).toEqual(["end sub_H0", "end sub_H1", "end sub_H2", "end sub_H3"]);
  });
  it("stays well inside the 50 database queries a free-plan cron run may make", async () => {
    await E.DB.prepare("UPDATE subscriptions SET next_check = NULL").run();
    for (let i = 0; i < 10; i++) {
      const { t, id } = await buyer();
      rzp[`sub_Q${i}`] = { id: `sub_Q${i}`, plan_id: "plan_y", notes: { contrail_account: id }, short_url: "https://rzp.io/i/x" };
      paid(`sub_Q${i}`);
      await ok(rzpHook(`sub_Q${i}`));
      await ok(call("DELETE", "/v1/social/me", { token: t }));
    }
    let queries = 0;
    const count = (st: any): any => new Proxy(st, {
      get: (o, k) => {
        if (k === "bind") return (...a: unknown[]) => count(o.bind(...a));
        if (k === "run" || k === "all" || k === "first") queries++;
        return typeof o[k] === "function" ? o[k].bind(o) : o[k];
      },
    });
    const DB = { prepare: (q: string) => count(E.DB.prepare(q)) } as unknown as D1Database;
    await reconcilePlans({ ...E, DB }, now() + 5);
    expect(sent.length).toBe(3);
    expect(queries).toBeLessThan(45);
  });
  it("brings what a phone without a feed name bought into the account it joins", async () => {
    const owner = token(), phone = await buyer();
    await ok(call("PUT", "/v1/social/me", { token: owner, body: { displayName: "Gate Watcher" } }));
    const code = async () => (await ok(call("POST", "/v1/social/links", { token: owner }))).code;
    const from = await accountOf(phone.id);
    stripeSub("sub_J1", phone.id);
    await ok(stripeHook("customer.subscription.created", { id: "sub_J1" }));
    // A wrong code changes nothing.
    await refused(call("POST", "/v1/social/links/claim", { token: phone.t, body: { code: "2222-2222" } }), 404, "link_code_invalid");
    expect((await plan(phone.t)).plan).toBe("premium");
    const joined = await ok(call("POST", "/v1/social/links/claim", { token: phone.t, body: { code: await code(), name: "Phone" } }));
    expect(joined.account.displayName).toBe("Gate Watcher");
    expect((await plan(owner)).plan).toBe("premium");
    expect((await plan(phone.t)).plan).toBe("premium");
    expect(await E.DB.prepare("SELECT 1 FROM accounts WHERE account_id = ?1").bind(from).first()).toBeNull();
    // News about it still finds its way: the row keeps its account although the old billing id is gone.
    Object.assign(stripeSubs.sub_J1, { status: "canceled", ended_at: now() });
    await ok(stripeHook("customer.subscription.deleted", { id: "sub_J1" }));
    expect((await plan(owner)).plan).toBe("free");
    // One that only looked at the Premium page joins like a new device, and its open page closes.
    const looked = await buyer();
    await ok(buy(looked.t));
    const page = last();
    await ok(call("POST", "/v1/social/links/claim", { token: looked.t, body: { code: await code() } }));
    expect(sent.at(-1)).toBe(`expire ${page}`);
    expect((await ok(call("GET", "/v1/social/links", { token: owner }))).devices.length).toBe(3);
  });
  it("doesn't link others to an account that has no name yet", async () => {
    const { t } = await buyer();
    await refused(call("POST", "/v1/social/links", { token: t }), 403, "no_account");
  });
  it("limits how many pages one address can open", async () => {
    let last = 200;
    for (let i = 0; i < 41 && last === 200; i++) {
      const { t } = await buyer();
      last = (await call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" }, ip: "10.77.0.1" })).status;
    }
    expect(last).toBe(429);
  });
});

// MARK: Google

describe("Google Play", () => {
  const bought: Record<string, any> = {};
  let G: Env;
  let acked: string[] = [];
  const T = (s: string) => `${s}.`.padEnd(40, "x");
  const purchase = (s: string, over: Record<string, unknown> = {}, days = 30) => {
    bought[T(s)] = {
      subscriptionState: "SUBSCRIPTION_STATE_ACTIVE", acknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
      lineItems: [{ productId: "contrail.premium.monthly", expiryTime: new Date(Date.now() + days * DAY * 1000).toISOString(), autoRenewingPlan: { autoRenewEnabled: true } }], ...over,
    };
    return T(s);
  };
  beforeEach(async () => {
    const pair = (await crypto.subtle.generateKey({ name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
    const der = new Uint8Array((await crypto.subtle.exportKey("pkcs8", pair.privateKey)) as ArrayBuffer);
    const label = "PRIVATE KEY";
    G = { ...E, GOOGLE_SERVICE_ACCOUNT: JSON.stringify({ client_email: "a@b.example", private_key: `-----BEGIN ${label}-----\n${toBase64(der)}\n-----END ${label}-----\n` }) };
    acked = [];
    routes["POST https://oauth2.googleapis.com/token"] = () => ({ access_token: "at", expires_in: 3600 });
    routes["GET https://androidpublisher.googleapis.com/"] = (u, i) => {
      expect(i.headers.get("authorization")).toBe("Bearer at");
      return bought[decodeURIComponent(u.pathname.split("/").pop()!)] ?? new Response("{}", { status: 400 });
    };
    routes["POST https://androidpublisher.googleapis.com/"] = (u) => {
      const t = decodeURIComponent(u.pathname.split("/").pop()!).replace(/:acknowledge$/, "");
      acked.push(t);
      bought[t].acknowledgementState = "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED";
      return new Response(null, { status: 200 });
    };
  });
  const send = (t: string, purchaseToken: string, restore?: boolean) => call("POST", "/v1/plan/google", { token: t, body: { purchaseToken, restore }, e: G });
  const push = (purchaseToken: string, tok = E.GOOGLE_HOOK_TOKEN!, pkg = BUNDLE) =>
    call("POST", `/v1/pay/google?token=${tok}`, { e: G, body: { message: { data: toBase64(enc.encode(JSON.stringify({ version: "1.0", packageName: pkg, subscriptionNotification: { notificationType: 4, purchaseToken } }))), messageId: "1" } } });

  it("looks the token up, unlocks, and acknowledges once", async () => {
    const { t, id } = await buyer(G);
    const p = purchase("g1", { externalAccountIdentifiers: { obfuscatedExternalAccountId: id }, testPurchase: {} });
    expect(await ok(send(t, p))).toMatchObject({ plan: "premium", source: "google", period: "monthly", renews: true, test: true });
    await ok(send(t, p));
    expect(acked).toEqual([p]);
    expect(calls.filter((c) => c === "POST /token").length).toBe(1);
  });
  it("refuses unknown and malformed tokens", async () => {
    const { t } = await buyer(G);
    await refused(send(t, T("nope")), 400, "bad_token");
    await refused(send(t, "../../x"), 400, "bad_token");
    await refused(send(t, purchase("g2", { lineItems: [{ productId: "other.app", expiryTime: new Date(Date.now() + 9e8).toISOString() }] })), 400, "bad_token");
    expect((await plan(t, G)).plan).toBe("free");
  });
  it("answers 202 while a payment is pending, then unlocks on Google's notice", async () => {
    const { t, id } = await buyer(G);
    const p = purchase("g3", { subscriptionState: "SUBSCRIPTION_STATE_PENDING", externalAccountIdentifiers: { obfuscatedExternalAccountId: id } });
    expect(await ok(send(t, p), 202)).toEqual({ pending: true });
    expect(acked).toEqual([]);
    bought[p].subscriptionState = "SUBSCRIPTION_STATE_ACTIVE";
    await ok(push(p));
    expect((await plan(t, G)).plan).toBe("premium");
    expect(acked).toEqual([p]);
  });
  it("checks the notice's address token and package", async () => {
    const { t, id } = await buyer(G);
    const p = purchase("g4", { externalAccountIdentifiers: { obfuscatedExternalAccountId: id } });
    await refused(push(p, "wrong"), 401, "unauthorized");
    await ok(push(p, undefined, "com.other"));
    expect((await plan(t, G)).plan).toBe("free");
  });
  it("retries a failed acknowledgement from the cron", async () => {
    await E.DB.prepare("UPDATE subscriptions SET next_check = NULL").run();
    const { t } = await buyer(G);
    const fine = routes["POST https://androidpublisher.googleapis.com/"];
    routes["POST https://androidpublisher.googleapis.com/"] = () => new Response("", { status: 500 });
    const p = purchase("g5");
    expect((await ok(send(t, p))).plan).toBe("premium");
    routes["POST https://androidpublisher.googleapis.com/"] = fine;
    await reconcilePlans(G, now() + 700);
    expect(acked).toEqual([p]);
  });
  it("hands the plan over when a new purchase replaces an old one", async () => {
    const { t, id } = await buyer(G);
    const old = purchase("g6", { externalAccountIdentifiers: { obfuscatedExternalAccountId: id } }, 90);
    await ok(send(t, old));
    const next = purchase("g7", { linkedPurchaseToken: old, lineItems: [{ productId: "contrail.premium.yearly", expiryTime: new Date(Date.now() + 365 * DAY * 1000).toISOString(), autoRenewingPlan: { autoRenewEnabled: true } }] });
    await ok(push(next));
    expect(await plan(t, G)).toMatchObject({ plan: "premium", period: "yearly" });
    const rows = await E.DB.prepare("SELECT COUNT(*) AS n FROM subscriptions WHERE account_id = ?1 AND access_until > 0").bind(await accountOf(id)).first<{ n: number }>();
    expect(rows!.n).toBe(1);
  });
  it("keeps the old plan while the one replacing it isn't paid", async () => {
    const { t, id } = await buyer(G);
    const old = purchase("g9", { externalAccountIdentifiers: { obfuscatedExternalAccountId: id } });
    await ok(send(t, old));
    const next = purchase("g10", { linkedPurchaseToken: old, subscriptionState: "SUBSCRIPTION_STATE_PENDING" });
    await ok(push(next));
    expect((await plan(t, G)).plan).toBe("premium");
    bought[next].subscriptionState = "SUBSCRIPTION_STATE_EXPIRED";
    await ok(push(next));
    expect((await plan(t, G)).plan).toBe("premium");
  });
  it("maps on hold, paused, cancelled and grace", async () => {
    const { t, id } = await buyer(G);
    for (const [state, p, mine] of [["ON_HOLD", "free", "on_hold"], ["PAUSED", "free", "paused"], ["CANCELED", "premium", "cancelled"], ["IN_GRACE_PERIOD", "premium", "grace"], ["EXPIRED", "free", "expired"]]) {
      const tok = purchase("g8", { subscriptionState: `SUBSCRIPTION_STATE_${state}`, externalAccountIdentifiers: { obfuscatedExternalAccountId: id } });
      await ok(push(tok));
      const got = await plan(t, G);
      expect([state, got.plan, got.state]).toEqual([state, p, mine]);
    }
  });
});

// MARK: Offers, the feed and the mark

describe("offers", () => {
  it("shows the providers' own prices, and one that is down doesn't hide the other", async () => {
    routes["GET https://api.stripe.com/v1/prices/"] = (u) => ({ active: true, unit_amount: u.pathname.endsWith("price_m") ? 299 : 1999, currency: "usd", recurring: { interval: u.pathname.endsWith("price_m") ? "month" : "year", interval_count: 1 } });
    const t = token();
    expect((await ok(call("GET", "/v1/plan/offers", { token: t }))).offers).toEqual([
      { provider: "stripe", period: "monthly", amount: 299, currency: "USD" }, { provider: "stripe", period: "yearly", amount: 1999, currency: "USD" },
    ]);
    routes["GET https://api.razorpay.com/v1/plans/"] = (u) => ({ period: u.pathname.endsWith("plan_m") ? "monthly" : "yearly", interval: 1, item: { amount: u.pathname.endsWith("plan_m") ? 14900 : 99900, currency: "INR" } });
    expect((await ok(call("GET", "/v1/plan/offers", { token: t }))).offers.length).toBe(4);
    const before = calls.length;
    await ok(call("GET", "/v1/plan/offers", { token: t }));
    expect(calls.length).toBe(before);
  });
  it("refuses a price set up for the wrong period, and says when nobody answers", async () => {
    routes["GET https://api.stripe.com/v1/prices/"] = () => ({ active: true, unit_amount: 299, currency: "usd", recurring: { interval: "week" } });
    await refused(call("GET", "/v1/plan/offers", { token: token() }), 502, "provider_unavailable");
  });
  it("checks what a checkout asks for", async () => {
    const t = token();
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "paypal", period: "monthly" } }), 400, "bad_provider");
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "constructor", period: "monthly" } }), 400, "bad_provider");
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "weekly" } }), 400, "bad_period");
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" }, e: { ...E, STRIPE_SECRET_KEY: "" } }), 501, "provider_off");
    routes["POST https://api.stripe.com/v1/checkout/sessions"] = () => ({ url: "javascript:alert(1)" });
    await refused(call("POST", "/v1/plan/checkout", { token: t, body: { provider: "stripe", period: "monthly" } }), 502, "provider_unavailable");
  });
});

describe("feed extras", () => {
  const premium = async (id: string) => E.DB.prepare("UPDATE accounts SET premium_until = ?2 WHERE account_id = ?1").bind(id, now() + DAY).run();
  async function author(): Promise<{ t: string; id: string }> {
    const t = token();
    return { t, id: (await ok(call("PUT", "/v1/social/me", { token: t, body: { displayName: "Night Owl" } }))).account.id };
  }
  const post = (t: string, i: number, e: Env = E) => call("POST", "/v1/social/posts", { token: t, body: { caption: `Post ${i}` }, e });

  it("raises the posting limits for Premium only, and only while plans are on", async () => {
    const free = await author(), paid = await author();
    await premium(paid.id);
    for (let i = 0; i < 10; i++) await ok(post(free.t, i));
    expect((await post(free.t, 10)).status).toBe(429);
    for (let i = 0; i < 10; i++) await ok(post(paid.t, i));
    expect((await post(paid.t, 98, OFF)).status).toBe(429);
    await ok(post(paid.t, 11));
  });
  it("marks a Premium author on posts, comments and the profile, unless they hide it", async () => {
    const a = await author();
    const shown = async () => {
      const posts = (await ok(call("GET", `/v1/social/posts?author=${a.id}`, { token: a.t }))).posts;
      const comments = (await ok(call("GET", `/v1/social/posts/${posts[0].id}/comments`, { token: a.t }))).comments;
      const profile = (await ok(call("GET", `/v1/social/profiles/${a.id}`, { token: a.t }))).profile;
      return [posts[0].author.premium, comments[0].author.premium, profile.premium];
    };
    const p = (await ok(post(a.t, 1))).post;
    await ok(call("POST", `/v1/social/posts/${p.id}/comments`, { token: a.t, body: { text: "Nice light" } }));
    expect(await shown()).toEqual([undefined, undefined, undefined]);
    await premium(a.id);
    expect(await shown()).toEqual([true, true, true]);
    expect((await ok(call("PUT", "/v1/plan/badge", { token: a.t, body: { show: false } }))).badge).toBe(false);
    expect(await shown()).toEqual([undefined, undefined, undefined]);
    await refused(call("PUT", "/v1/plan/badge", { token: a.t, body: { show: "no" } }), 400, "bad_badge");
  });
});
