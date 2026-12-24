// Apple in-app purchases: checks the transactions StoreKit 2 and App Store Server Notifications V2 sign.
//
// Everything needed is inside the signed text itself (a JWS whose header carries its certificate chain), so no App
// Store key is needed and nothing is fetched. The chain must end at Apple Root CA - G3, whose SHA-256 is below.

import { fromBase64 } from "../crypto";
import type { Env } from "../env";
import { HttpError } from "../http";
import { type Certificate, fingerprint, parseCertificate, publicKey, signedBy } from "./x509";
import { DAY, type Period, type Subscription, planMode } from "./types";

/** SHA-256 of Apple Root CA - G3, as listed on https://support.apple.com/en-ae/149945 (read December 2026). */
export const APPLE_ROOT_G3 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179";
/** Marks Apple puts in the two certificates below its root that sign App Store data. */
const LEAF_MARK = "1.2.840.113635.100.6.11.1";
const INTERMEDIATE_MARK = "1.2.840.113635.100.6.2.1";
/** A signed transaction is 3 to 8 KB, a notification holds two of them. */
export const MAX_JWS = 65_536;

const BAD = () => new HttpError(400, "bad_transaction");

function b64url(s: string): Uint8Array {
  if (!/^[A-Za-z0-9_-]+$/.test(s)) throw BAD();
  const b = s.replace(/-/g, "+").replace(/_/g, "/");
  const out = fromBase64(b.padEnd(Math.ceil(b.length / 4) * 4, "="));
  if (!out) throw BAD();
  return out;
}

function object(bytes: Uint8Array): Record<string, unknown> {
  try {
    const v = JSON.parse(new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(bytes));
    if (v && typeof v === "object" && !Array.isArray(v)) return v;
  } catch {
    // falls through
  }
  throw BAD();
}

/** The extra certificate a test server trusts (Xcode's local StoreKit certificate); never read on a live server. */
function testAnchor(env: Env): string | null {
  const f = env.APPLE_TEST_CERT_SHA256?.replace(/[:\s]/g, "").toLowerCase() ?? "";
  return planMode(env) === "test" && /^[0-9a-f]{64}$/.test(f) ? f : null;
}

/**
 * Chains already checked, by their exact text and the extra anchor in force. Apple signs everything with the same few
 * chains, and a notice holds three signed parts: checking each chain once keeps a notice inside the free plan's CPU.
 */
const checked = new Map<string, Certificate[]>();

/** The certificate whose key signed this JWS, once its chain is checked. */
async function trustedLeaf(env: Env, x5c: unknown, at: number): Promise<Certificate> {
  if (!Array.isArray(x5c) || x5c.length < 1 || x5c.length > 3 || !x5c.every((c) => typeof c === "string" && c.length < 8192)) throw BAD();
  const key = `${testAnchor(env) ?? ""}|${x5c.join("|")}`;
  let chain = checked.get(key);
  if (!chain) {
    chain = await checkChain(env, x5c);
    if (checked.size >= 8) checked.clear();
    checked.set(key, chain);
  }
  for (const c of chain) if (at < c.notBefore || at > c.notAfter) throw BAD();
  return chain[0];
}

/** The chain from the signing certificate to the root, or 400 when it doesn't lead to a root this server trusts. */
async function checkChain(env: Env, x5c: string[]): Promise<Certificate[]> {
  const chain = x5c.map((c: string) => {
    const der = fromBase64(c);
    if (!der) throw BAD();
    return parseCertificate(der);
  });
  const anchor = await fingerprint(chain[chain.length - 1]);
  const extra = testAnchor(env);
  // Xcode signs with one self-made certificate and no chain.
  if (chain.length === 1) {
    if (extra && anchor === extra) return chain;
    throw BAD();
  }
  if (chain.length !== 3 || (anchor !== APPLE_ROOT_G3 && !(extra && anchor === extra))) throw BAD();
  const [leaf, intermediate, root] = chain;
  if (!leaf.extensions.has(LEAF_MARK) || !intermediate.extensions.has(INTERMEDIATE_MARK)) throw BAD();
  if (!(await signedBy(intermediate, root)) || !(await signedBy(leaf, intermediate))) throw BAD();
  return chain;
}

/** Checks an App Store JWS and returns its payload. Throws 400 bad_transaction for anything not signed by Apple. */
export async function verifyJWS(env: Env, jws: unknown): Promise<Record<string, unknown>> {
  if (typeof jws !== "string" || jws.length > MAX_JWS) throw BAD();
  const parts = jws.split(".");
  if (parts.length !== 3) throw BAD();
  const header = object(b64url(parts[0]));
  if (header.alg !== "ES256") throw BAD();
  const payload = object(b64url(parts[1]));
  // The chain must be valid when Apple signed, not now: a year-old transaction is still genuine. The date is inside
  // the signed payload, so it can't be changed without breaking the signature checked below.
  const signedAt = typeof payload.signedDate === "number" ? payload.signedDate / 1000 : NaN;
  if (!Number.isFinite(signedAt) || signedAt > Date.now() / 1000 + 3600) throw BAD();
  try {
    const leaf = await trustedLeaf(env, header.x5c, signedAt);
    const signature = b64url(parts[2]);
    if (leaf.curve.name !== "P-256" || signature.length !== 64) throw BAD();
    const signed = new TextEncoder().encode(`${parts[0]}.${parts[1]}`);
    if (!(await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, await publicKey(leaf), signature, signed))) throw BAD();
  } catch {
    throw BAD();
  }
  return payload;
}

export function appleReady(env: Env): boolean {
  return planMode(env) !== "off" && Boolean(env.APPLE_BUNDLE_ID?.trim());
}

function periodOf(env: Env, product: unknown): Period | null {
  if (product === (env.APPLE_PRODUCT_MONTHLY?.trim() || "contrail.premium.monthly")) return "monthly";
  if (product === (env.APPLE_PRODUCT_YEARLY?.trim() || "contrail.premium.yearly")) return "yearly";
  return null;
}

/** A billing id (16 random bytes) written as the UUID StoreKit's appAccountToken needs, and back. */
export function accountUUID(billingId: string): string {
  const hex = Array.from(b64url(billingId), (b) => b.toString(16).padStart(2, "0")).join("");
  return hex.replace(/^(.{8})(.{4})(.{4})(.{4})(.{12})$/, "$1-$2-$3-$4-$5");
}
export function accountFromUUID(uuid: unknown): string | null {
  if (typeof uuid !== "string" || !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(uuid)) return null;
  const bytes = uuid.replace(/-/g, "").match(/../g)!.map((h) => parseInt(h, 16));
  return btoa(String.fromCharCode(...bytes)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

const seconds = (ms: unknown): number => (typeof ms === "number" && ms > 0 ? Math.floor(ms / 1000) : 0);

/** One verified transaction, with the renewal facts a notification adds. */
export interface AppleTransaction {
  sub: Subscription;
  /** The renewal details came along (notifications only), so `renews` and grace are known, not assumed. */
  renewalKnown: boolean;
  /** When this transaction was made, unix ms: the newest one speaks for the subscription. */
  purchasedAt: number;
  /** Someone bought it, as opposed to it renewing by itself. (A renewal goes on naming the account that first bought.) */
  bought: boolean;
}

/**
 * Turns a verified transaction into a subscription. "upgraded" is one that a change of plan replaced (its successor
 * says everything); null is something other than a Contrail plan.
 */
export function subscriptionFrom(env: Env, tx: Record<string, unknown>, renewal: Record<string, unknown> | null, now: number): AppleTransaction | "upgraded" | null {
  if (tx.bundleId !== env.APPLE_BUNDLE_ID?.trim()) throw BAD();
  const environment = tx.environment;
  // A live server also takes the sandbox: App Review and TestFlight buy there, and only testers the owner's App Store
  // account lets in can. Xcode's local purchases are for test servers only.
  if (environment !== "Production" && environment !== "Sandbox" && !(environment === "Xcode" && planMode(env) === "test")) throw BAD();
  const period = periodOf(env, tx.productId);
  const original = tx.originalTransactionId;
  const expires = seconds(tx.expiresDate);
  const purchasedAt = tx.purchaseDate;
  if (!period || typeof original !== "string" || !/^\d{1,30}$/.test(original) || !expires || typeof purchasedAt !== "number") return null;
  if (tx.isUpgraded === true) return "upgraded";
  const prefix = environment === "Production" ? "" : environment === "Sandbox" ? "test-" : "xcode-";
  const sub: Subscription = {
    provider: "apple", externalId: prefix + original, billingId: accountFromUUID(tx.appAccountToken), period, state: "active",
    expiresAt: expires, renews: true, mayCharge: true, test: prefix !== "", handle: null, asOf: Number(tx.signedDate),
  };
  const locked = (state: "refunded" | "expired" | "on_hold", more: Partial<Subscription> = {}) => Object.assign(sub, { state, renews: false, mayCharge: false }, more);
  const revoked = seconds(tx.revocationDate);
  if (revoked) locked("refunded", { expiresAt: revoked });
  else if (renewal) {
    sub.asOf = Math.max(sub.asOf, Number(renewal.signedDate) || 0);
    sub.renews = sub.mayCharge = renewal.autoRenewStatus === 1;
    const grace = seconds(renewal.gracePeriodExpiresDate);
    if (expires > now) sub.state = sub.renews ? "active" : "cancelled";
    else if (grace > now) Object.assign(sub, { state: "grace", expiresAt: grace, mayCharge: true });
    // Apple may still collect a failed renewal for up to 60 days.
    else locked(renewal.isInBillingRetryPeriod === true ? "on_hold" : "expired", { mayCharge: renewal.isInBillingRetryPeriod === true });
    // A transaction alone doesn't say whether it renews; one that ended over a day ago clearly didn't.
  } else if (expires + DAY <= now) locked("expired");
  return { sub, renewalKnown: Boolean(revoked || renewal), purchasedAt, bought: tx.transactionReason === "PURCHASE" };
}

/** POST /v1/plan/apple: the transaction the app sent. */
export async function readTransaction(env: Env, jws: unknown, now: number): Promise<AppleTransaction | "upgraded"> {
  const t = subscriptionFrom(env, await verifyJWS(env, jws), null, now);
  if (!t) throw BAD();
  return t;
}

/** App Store Server Notifications V2: {signedPayload}. Null when it is a test ping or not about a plan. */
export async function readNotification(env: Env, body: Record<string, unknown>, now: number): Promise<AppleTransaction | null> {
  const note = await verifyJWS(env, body.signedPayload);
  const data = note.data as Record<string, unknown> | undefined;
  if (!data || typeof data !== "object" || typeof data.signedTransactionInfo !== "string") return null;
  if (data.bundleId !== env.APPLE_BUNDLE_ID?.trim()) throw BAD();
  const tx = await verifyJWS(env, data.signedTransactionInfo);
  const renewal = typeof data.signedRenewalInfo === "string" ? await verifyJWS(env, data.signedRenewalInfo) : null;
  if (renewal && renewal.originalTransactionId !== tx.originalTransactionId) throw BAD();
  const t = subscriptionFrom(env, tx, renewal, now);
  return t === "upgraded" ? null : t;
}
