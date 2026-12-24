// Google Play purchases: every token is looked up with the Google Play Developer API (purchases.subscriptionsv2),
// never trusted as sent. Pub/Sub notifications only say which token to look up again.

import { fromBase64, sha256Hex, toBase64 } from "../crypto";
import type { Env } from "../env";
import { HttpError } from "../http";
import { ID } from "../photos";
import { call } from "./http";
import { type Period, type Subscription, type SubState, planMode } from "./types";

const API = "https://androidpublisher.googleapis.com/androidpublisher/v3/applications";
const TOKEN_URL = "https://oauth2.googleapis.com/token";
const SCOPE = "https://www.googleapis.com/auth/androidpublisher";

interface ServiceAccount {
  client_email: string;
  private_key: string;
}

function account(env: Env): ServiceAccount | null {
  try {
    const v = JSON.parse(env.GOOGLE_SERVICE_ACCOUNT ?? "");
    return typeof v?.client_email === "string" && typeof v?.private_key === "string" ? v : null;
  } catch {
    return null;
  }
}

export function googleReady(env: Env): boolean {
  return planMode(env) !== "off" && Boolean(env.GOOGLE_PACKAGE?.trim()) && account(env) !== null;
}

const b64url = (b: Uint8Array): string => toBase64(b).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");

/** The access token lasts an hour; one per isolate is kept until five minutes before it ends. */
let cached: { email: string; token: string; until: number } | null = null;
export function forgetGoogleToken(): void {
  cached = null;
}

async function accessToken(env: Env, now: number): Promise<string> {
  const sa = account(env)!;
  if (cached && cached.email === sa.client_email && cached.until > now) return cached.token;
  const enc = new TextEncoder();
  const claims = { iss: sa.client_email, scope: SCOPE, aud: TOKEN_URL, iat: now, exp: now + 3600 };
  const text = `${b64url(enc.encode(JSON.stringify({ alg: "RS256", typ: "JWT" })))}.${b64url(enc.encode(JSON.stringify(claims)))}`;
  const der = fromBase64(sa.private_key.replace(/-----[A-Z ]+-----/g, "").replace(/\s+/g, ""));
  if (!der) throw new HttpError(501, "provider_off");
  const key = await crypto.subtle.importKey("pkcs8", der, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["sign"]);
  const sig = new Uint8Array(await crypto.subtle.sign("RSASSA-PKCS1-v1_5", key, enc.encode(text)));
  const r = await call(TOKEN_URL, {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: new URLSearchParams({ grant_type: "urn:ietf:params:oauth:grant-type:jwt-bearer", assertion: `${text}.${b64url(sig)}` }).toString(),
  });
  if (typeof r?.access_token !== "string") throw new HttpError(502, "provider_unavailable");
  cached = { email: sa.client_email, token: r.access_token, until: now + Math.max(0, Number(r.expires_in ?? 0) - 300) };
  return cached.token;
}

function periodOf(env: Env, product: unknown): Period | null {
  if (product === (env.GOOGLE_PRODUCT_MONTHLY?.trim() || "contrail.premium.monthly")) return "monthly";
  if (product === (env.GOOGLE_PRODUCT_YEARLY?.trim() || "contrail.premium.yearly")) return "yearly";
  return null;
}

export const PURCHASE_TOKEN = /^[A-Za-z0-9._-]{20,1000}$/;

export interface GooglePurchase {
  sub: Subscription;
  /** Google refunds a purchase nobody acknowledges within three days. */
  needsAck: boolean;
  /** The purchase this one replaced (a change of plan, or signing up again before the old one ran out). */
  replaces: string | null;
}

const STATES: Record<string, SubState> = {
  SUBSCRIPTION_STATE_PENDING: "pending",
  SUBSCRIPTION_STATE_ACTIVE: "active",
  SUBSCRIPTION_STATE_IN_GRACE_PERIOD: "grace",
  SUBSCRIPTION_STATE_CANCELED: "cancelled",
  SUBSCRIPTION_STATE_PAUSED: "paused",
  SUBSCRIPTION_STATE_ON_HOLD: "on_hold",
};

export function googleId(purchaseToken: string): Promise<string> {
  return sha256Hex(purchaseToken);
}

async function request(env: Env, now: number, method: string, path: string, on400?: () => null): Promise<any> {
  return call(`${API}/${encodeURIComponent(env.GOOGLE_PACKAGE!.trim())}/purchases/${path}`, {
    method,
    headers: { authorization: `Bearer ${await accessToken(env, now)}`, ...(method === "POST" ? { "content-type": "application/json" } : {}) },
    body: method === "POST" ? "{}" : undefined,
  }, on400);
}

/** The purchase as Google has it now, or null when Google doesn't know the token or it isn't a Contrail plan. */
export async function readPurchase(env: Env, purchaseToken: string, now: number): Promise<GooglePurchase | null> {
  const asOf = Date.now();
  const p = await request(env, now, "GET", `subscriptionsv2/tokens/${encodeURIComponent(purchaseToken)}`, () => null);
  if (!p) return null;
  // The line that lasts longest: while a plan change is under way there can be two.
  let period: Period | null = null, expiresAt = 0, autoRenew = false;
  for (const item of Array.isArray(p.lineItems) ? p.lineItems : []) {
    const kind = periodOf(env, item?.productId);
    const end = Math.floor(Date.parse(item?.expiryTime ?? "") / 1000) || 0;
    if (!kind || (period && end < expiresAt)) continue;
    period = kind;
    expiresAt = end;
    autoRenew = item?.autoRenewingPlan?.autoRenewEnabled === true;
  }
  if (!period) return null;
  let state: SubState = STATES[p.subscriptionState as string] ?? "expired"; // expired, or a pending purchase that was cancelled
  if (state === "active" && !autoRenew) state = "cancelled";
  if (state === "pending" || state === "paused") expiresAt = 0;
  const owner = p.externalAccountIdentifiers?.obfuscatedExternalAccountId;
  const replaces = typeof p.linkedPurchaseToken === "string" && PURCHASE_TOKEN.test(p.linkedPurchaseToken) ? p.linkedPurchaseToken : null;
  return {
    sub: {
      provider: "google", externalId: await googleId(purchaseToken), billingId: typeof owner === "string" && ID.test(owner) ? owner : null, period, state,
      expiresAt: state === "expired" || state === "on_hold" ? Math.min(expiresAt, now) : expiresAt, renews: state === "active" || (state === "grace" && autoRenew),
      mayCharge: state === "active" || state === "grace" || state === "on_hold" || state === "paused",
      test: p.testPurchase !== undefined, handle: purchaseToken, asOf,
    },
    needsAck: p.acknowledgementState === "ACKNOWLEDGEMENT_STATE_PENDING" && (state === "active" || state === "cancelled"),
    replaces,
  };
}

export async function acknowledge(env: Env, purchaseToken: string, period: Period, now: number): Promise<void> {
  const product = period === "monthly" ? env.GOOGLE_PRODUCT_MONTHLY?.trim() || "contrail.premium.monthly" : env.GOOGLE_PRODUCT_YEARLY?.trim() || "contrail.premium.yearly";
  await request(env, now, "POST", `subscriptions/${encodeURIComponent(product)}/tokens/${encodeURIComponent(purchaseToken)}:acknowledge`);
}

/** The purchase token in a Pub/Sub push, or null for a test message or one about something else. */
export function tokenFromPush(env: Env, body: any): string | null {
  const raw = body?.message?.data;
  if (typeof raw !== "string" || raw.length > 16_384) return null;
  const bytes = fromBase64(raw);
  if (!bytes) return null;
  let note: any;
  try {
    note = JSON.parse(new TextDecoder().decode(bytes));
  } catch {
    return null;
  }
  if (note?.packageName !== env.GOOGLE_PACKAGE?.trim()) return null;
  const t = note?.subscriptionNotification?.purchaseToken ?? note?.voidedPurchaseNotification?.purchaseToken;
  return typeof t === "string" && PURCHASE_TOKEN.test(t) ? t : null;
}
