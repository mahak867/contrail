// Linked devices: a browser, an Android phone or another iPhone joins an existing feed account
// (migrations/0011_links.sql; README.md, "Linked devices").
//
//   POST   /v1/social/links            {code, expiresAt}: a code to type on the other device
//   POST   /v1/social/links/claim      {code, name} with the NEW device's own key → {account}
//   GET    /v1/social/links            {devices: [{id, name, kind, createdAt, current}]}
//   DELETE /v1/social/links/<id>       signs another device out
//   DELETE /v1/social/links/current    signs this device out, unless it is the account's only one
//
// The new device makes its own random key, as every device does, and the code only adds that key to the account
// (account_keys, kind 'linked'). No key ever travels between devices, and each one can be signed out on its own.
// A linked device can post, link and delete the account, but only the account's first device (kind 'device') can sign
// other devices out, so a code that leaks can't be used to lock the owner out. Any device can sign itself out; when
// the first device does, the oldest remaining device takes its place. The code is shown with a warning, lives for five
// minutes and works once.
//
// Why guessing a code is hopeless. A code is 8 characters from an alphabet of 31, so there are 31^8 = 8.5 × 10^11 of
// them. One key and one network get 10 tries an hour, but keys are free and networks are cheap, so the bound that
// counts is the server's own ceiling: 1,000 failed tries an hour from everyone together (LINK_LIMITS). Against one
// code, alive for 5 minutes, that is at most 2,000 tries (two windows meet), a chance of 1 in 400 million. Against
// the whole server, even with 1,000 accounts holding a live code at every moment of the year, it is 1,000 × 1,000 /
// 8.5 × 10^11 an hour, about 1% in a year of guessing without pause; with a more likely 10 live codes, 1 in 10,000.
// The price is that someone with many networks can use the ceiling up and keep others from linking until the hour
// ends. Nothing else stops working then, and RATE_LINK_FAILURES_PER_HOUR can move it.

import { sha256Hex } from "./crypto";
import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { cleanText } from "./moderation";
import { configured, enforce, windowStart } from "./ratelimit";
import { type Account, accountFor, accountJSON } from "./social";

/** No 0, O, 1, I or L, which are easy to mix up when read off another screen. */
export const LINK_ALPHABET = "23456789ABCDEFGHJKMNPQRSTUVWXYZ";
export const LINK_CODE_LENGTH = 8;
export const LINK_TTL_MS = 5 * 60_000;
/** Keys one account may have, the first device included. */
export const MAX_DEVICES = 10;
export const MAX_DEVICE_NAME = 40;
const SMALL_BODY = 4_096;
const HOUR = 3600;

/** Each can be overridden with a Worker variable RATE_<NAME>, like the feed's other limits. */
export const LINK_LIMITS = {
  /** New codes per hour, per account and per network. */
  linkCodesPerHour: 10,
  linkCodesPerHourPerIp: 30,
  /** Codes tried per hour, right or wrong, per device key and per network. */
  linkTriesPerHour: 10,
  linkTriesPerHourPerIp: 10,
  /** Failed tries per hour from everyone together: what makes guessing hopeless (see the top of this file). */
  linkFailuresPerHour: 1000,
};
const FAILURES = "link:fail";

/**
 * The account a device key opens. Every route here finds its account through this one function and nowhere else.
 *
 * SWITCH HERE: once Premium is in, call planAccountFor() from plans.ts instead of accountFor(). It also finds an
 * account made by a purchase, which has no feed name yet (status "unnamed"). Nothing else here has to change.
 */
function linkAccountFor(env: Env, keyId: string): Promise<Account | null> {
  return accountFor(env, keyId);
}

async function requireLinkAccount(env: Env, keyId: string): Promise<Account> {
  const a = await linkAccountFor(env, keyId);
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active" && a.status !== "unnamed") throw new HttpError(403, "account_suspended");
  return a;
}

export async function handleLinks(req: Request, env: Env, secret: string, path: string, keyId: string, ip: string, now: number): Promise<Response> {
  const m = req.method;
  if (path === "/links") {
    if (m === "POST") return makeCode(env, secret, keyId, ip, now);
    if (m === "GET") return listDevices(env, keyId);
    throw new HttpError(405, "method_not_allowed");
  }
  if (path === "/links/claim") {
    if (m === "POST") return claimCode(env, secret, keyId, await readJSON(req, SMALL_BODY), ip, now);
    throw new HttpError(405, "method_not_allowed");
  }
  if (m !== "DELETE") throw new HttpError(405, "method_not_allowed");
  const id = path.slice("/links/".length);
  return id === "current" ? signOutHere(env, keyId) : signOutOther(env, keyId, id);
}

// MARK: Codes

/** Eight characters, each equally likely: bytes past the last whole multiple of 31 are thrown away, not wrapped. */
export function newLinkCode(): string {
  const n = LINK_ALPHABET.length;
  const usable = 256 - (256 % n);
  let out = "";
  while (out.length < LINK_CODE_LENGTH) {
    for (const b of crypto.getRandomValues(new Uint8Array(16))) {
      if (b < usable && out.length < LINK_CODE_LENGTH) out += LINK_ALPHABET[b % n];
    }
  }
  return out;
}

/** "ABCD2345" → "ABCD-2345", as people see it. */
export function groupLinkCode(code: string): string {
  return `${code.slice(0, 4)}-${code.slice(4)}`;
}

/** A typed code without its case, spaces, dashes and full-width letters, or null when it can't be a code at all. */
export function normalizeLinkCode(raw: unknown): string | null {
  if (typeof raw !== "string" || raw.length > 64) return null;
  const code = raw.normalize("NFKC").toUpperCase().replace(/[\s\p{Pd}\u2212]/gu, "");
  return code.length === LINK_CODE_LENGTH && [...code].every((c) => LINK_ALPHABET.includes(c)) ? code : null;
}

/**
 * What is stored for a code. Plain SHA-256 of eight characters could be tried back in minutes by someone who can read
 * the database, so FEED_SECRET, which isn't in the database, goes into the hash too.
 */
export function linkCodeHash(secret: string, code: string): Promise<string> {
  return sha256Hex(`contrail-link:${secret}:${code}`);
}

/** The network an address counts as: IPv4 as it is, IPv6 by its /64, since one line usually gets a whole /64. */
export function linkNetwork(ip: string): string {
  if (!ip.includes(":") || ip.includes(".")) return ip;
  const [head, tail] = ip.toLowerCase().split("::");
  const groups = head ? head.split(":") : [];
  if (tail !== undefined) {
    const end = tail ? tail.split(":") : [];
    while (groups.length + end.length < 8) groups.push("0");
    groups.push(...end);
  }
  return groups.slice(0, 4).join(":") + "::/64";
}

async function makeCode(env: Env, secret: string, keyId: string, ip: string, now: number): Promise<Response> {
  const a = await requireLinkAccount(env, keyId);
  // Said now rather than after the code was typed on the other device; claimCode checks it again.
  const keys = await env.DB.prepare("SELECT COUNT(*) AS n FROM account_keys WHERE account_id = ?1").bind(a.account_id).first<{ n: number }>();
  if ((keys?.n ?? 0) >= MAX_DEVICES) throw new HttpError(409, "too_many_devices");
  const lim = configured(env, LINK_LIMITS);
  await enforce(env.DB, now, [
    [`link:new:${a.account_id}`, lim.linkCodesPerHour, HOUR],
    [`link:new:ip:${linkNetwork(ip)}`, lim.linkCodesPerHourPerIp, HOUR],
  ]);
  const code = newLinkCode();
  const expiresAt = Date.now() + LINK_TTL_MS;
  // Reads the key again as it writes: a device being signed out right now can't leave a code behind.
  const made = await env.DB.prepare(
    `INSERT INTO link_codes (account_id, code_hash, expires_at) SELECT account_id, ?3, ?4 FROM account_keys WHERE key_id = ?1 AND account_id = ?2
     ON CONFLICT (account_id) DO UPDATE SET code_hash = excluded.code_hash, expires_at = excluded.expires_at
     RETURNING 1 AS made`,
  )
    .bind(keyId, a.account_id, await linkCodeHash(secret, code), expiresAt)
    .first<{ made: number }>();
  if (!made) throw new HttpError(403, "no_account");
  return json({ code: groupLinkCode(code), expiresAt });
}

/** The name a new device gave itself, fit to show in the list: one line, no hidden characters, 40 at most. */
export function cleanDeviceName(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const t = cleanText(raw.slice(0, 400).replace(/\s+/g, " "), 400);
  return t && [...t].slice(0, MAX_DEVICE_NAME).join("").trim();
}

async function claimCode(env: Env, secret: string, keyId: string, body: Record<string, unknown>, ip: string, now: number): Promise<Response> {
  const own = await linkAccountFor(env, keyId);
  if (own) throw own.status === "active" ? new HttpError(409, "already_has_account") : new HttpError(403, "account_suspended");
  const code = normalizeLinkCode(body.code);
  // Not a code whatever the database holds, so it isn't a guess either: the same answer, and no try used up.
  if (!code) throw new HttpError(404, "link_code_invalid");

  // Every try is counted before the code is looked at, as a failure too, so tries sent all at once can't slip past
  // the ceiling. A right one takes itself off the failures again below.
  const lim = configured(env, LINK_LIMITS);
  await enforce(env.DB, now, [
    [`link:try:${keyId}`, lim.linkTriesPerHour, HOUR],
    [`link:try:ip:${linkNetwork(ip)}`, lim.linkTriesPerHourPerIp, HOUR],
    [FAILURES, lim.linkFailuresPerHour, HOUR],
  ]);

  const hash = await linkCodeHash(secret, code);
  const at = Date.now();
  // One transaction: the device is added only while the code is still there, and the code goes only when the device was
  // added. Of two claims at the same moment, the second finds no code. changes() is the row count of the statement
  // just before.
  const [added, , , live] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO account_keys (key_id, account_id, kind, label, created_at)
       SELECT ?1, c.account_id, 'linked', ?2, ?3 FROM link_codes c JOIN accounts a ON a.account_id = c.account_id
       WHERE c.code_hash = ?4 AND c.expires_at > ?3 AND a.status = 'active'
         AND NOT EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?1)
         AND (SELECT COUNT(*) FROM account_keys k WHERE k.account_id = c.account_id) < ?5
       RETURNING account_id`,
    ).bind(keyId, cleanDeviceName(body.name), at, hash, MAX_DEVICES),
    env.DB.prepare("DELETE FROM link_codes WHERE code_hash = ?1 AND changes() = 1").bind(hash),
    env.DB.prepare("UPDATE rate SET count = MAX(0, count - 1) WHERE bucket = ?1 AND win = ?2 AND changes() = 1").bind(FAILURES, windowStart(now, HOUR)),
    env.DB.prepare(
      "SELECT 1 AS live FROM link_codes c JOIN accounts a ON a.account_id = c.account_id WHERE c.code_hash = ?1 AND c.expires_at > ?2 AND a.status = 'active'",
    ).bind(hash, at),
  ]);
  const account = await linkAccountFor(env, keyId);
  if (added.results.length && account) return json({ account: accountJSON(account) });
  // The same device sent the claim twice and the other one won.
  if (account) throw new HttpError(409, "already_has_account");
  // The right code, but the account is full. It stays good until it expires, so a device can be signed out first.
  if (live.results.length) throw new HttpError(409, "too_many_devices");
  throw new HttpError(404, "link_code_invalid");
}

// MARK: Devices

interface KeyRow {
  key_id: string;
  kind: string;
  label: string | null;
  created_at: number;
}

/** What the outside sees of a key: enough to pick it from ten, no way back to the stored hash. */
export async function deviceId(keyId: string): Promise<string> {
  return (await sha256Hex(`contrail-device:${keyId}`)).slice(0, 16);
}

function deviceName(k: KeyRow): string {
  return k.label ?? (k.kind === "device" ? "First device" : "Linked device");
}

async function keysOf(env: Env, accountId: string): Promise<Array<KeyRow & { id: string }>> {
  const rows = await env.DB.prepare("SELECT key_id, kind, label, created_at FROM account_keys WHERE account_id = ?1 ORDER BY created_at, key_id LIMIT 50")
    .bind(accountId)
    .all<KeyRow>();
  return Promise.all(rows.results.map(async (k) => ({ ...k, id: await deviceId(k.key_id) })));
}

async function listDevices(env: Env, keyId: string): Promise<Response> {
  const a = await requireLinkAccount(env, keyId);
  const keys = await keysOf(env, a.account_id);
  return json({ devices: keys.map((k) => ({ id: k.id, name: deviceName(k), kind: k.kind, createdAt: k.created_at, current: k.key_id === keyId })) });
}

/**
 * What goes with a device's key once it is signed out, in the same transaction: a code it may have made just before (it
 * could join again with that one), and the account's push tokens, which don't say whose they are. The devices still
 * signed in have to send theirs again (push is off by default).
 */
function afterSignOut(env: Env, accountId: string, goneKey: string): D1PreparedStatement[] {
  const gone = "NOT EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?2)";
  return [
    env.DB.prepare(`DELETE FROM link_codes WHERE account_id = ?1 AND ${gone}`).bind(accountId, goneKey),
    env.DB.prepare(`DELETE FROM push_tokens WHERE account_id = ?1 AND ${gone}`).bind(accountId, goneKey),
  ];
}

async function signOutOther(env: Env, keyId: string, id: string): Promise<Response> {
  const a = await requireLinkAccount(env, keyId);
  const target = (await keysOf(env, a.account_id)).find((k) => k.id === id);
  if (!target) throw new HttpError(404, "device_not_found");
  // Not by its id, so a tap on the wrong row can't lock the person out: this device leaves through /links/current.
  if (target.key_id === keyId) throw new HttpError(400, "use_sign_out");
  // Only the first device signs others out (see the top of this file).
  const asker = (await keysOf(env, a.account_id)).find((k) => k.key_id === keyId);
  if (asker?.kind !== "device") throw new HttpError(403, "first_device_only");
  // Only while the asking device is still signed in: of two that sign each other out at once, one stays.
  const [gone] = await env.DB.batch([
    env.DB.prepare(
      "DELETE FROM account_keys WHERE key_id = ?1 AND account_id = ?2 AND EXISTS (SELECT 1 FROM account_keys WHERE key_id = ?3 AND account_id = ?2)",
    ).bind(target.key_id, a.account_id, keyId),
    ...afterSignOut(env, a.account_id, target.key_id),
  ]);
  if (!gone.meta.changes) throw new HttpError(404, "device_not_found");
  return json({ signedOut: true });
}

async function signOutHere(env: Env, keyId: string): Promise<Response> {
  const a = await requireLinkAccount(env, keyId);
  // The last key is the only way back in: signing it out would leave posts up that nobody can delete any more.
  const [gone] = await env.DB.batch([
    env.DB.prepare(
      "DELETE FROM account_keys WHERE key_id = ?1 AND account_id = ?2 AND EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?2 AND key_id <> ?1)",
    ).bind(keyId, a.account_id),
    // When the first device leaves, the oldest device left takes over signing others out.
    env.DB.prepare(
      "UPDATE account_keys SET kind = 'device' WHERE key_id = (SELECT key_id FROM account_keys WHERE account_id = ?1 ORDER BY created_at, key_id LIMIT 1) AND NOT EXISTS (SELECT 1 FROM account_keys WHERE account_id = ?1 AND kind = 'device')",
    ).bind(a.account_id),
    ...afterSignOut(env, a.account_id, keyId),
  ]);
  if (!gone.meta.changes) throw new HttpError(409, "last_device");
  return json({ signedOut: true });
}

// MARK: Clean-up

/** For deleting an account (its keys go with it in social.ts). */
export function accountLinkDeletes(env: Env, accountId: string): D1PreparedStatement[] {
  return [env.DB.prepare("DELETE FROM link_codes WHERE account_id = ?1").bind(accountId)];
}

/** For the cron: expired codes, `max` a run. The table only holds codes made since the last run, so it is read whole. */
export function expiredLinkCodes(env: Env, now: number, max: number): D1PreparedStatement {
  return env.DB.prepare("DELETE FROM link_codes WHERE account_id IN (SELECT account_id FROM link_codes WHERE expires_at <= ?1 LIMIT ?2)").bind(now * 1000, max);
}
