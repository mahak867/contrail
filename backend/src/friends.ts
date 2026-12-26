// Friends, and two of them comparing how much they have flown (migrations/0014_friends.sql; README.md, "Friends").
//
//   GET    /v1/social/friends                       {friends, requests, invite, mayAsk, sharing}
//   POST   /v1/social/friends/invite                a new code; the one before stops working
//   GET    /v1/social/friends/invites/<code>        whose code it is: their name and picture
//   POST   /v1/social/friends/requests              {code, via: link|code}: ask its owner to connect
//   PUT    /v1/social/friends/requests/<account>    accept: the two follow each other from now on
//   DELETE /v1/social/friends/requests/<account>    not now; the other person isn't told
//   PUT    /v1/social/friends/card                  {card}: this person's new totals, only while they compare
//   GET    /v1/social/friends/<account>/compare     both people's totals and the countries both have flown to
//   PUT    /v1/social/friends/<account>/compare     {card}: ask to compare, or say yes to being asked
//   DELETE /v1/social/friends/<account>/compare     say no, take a question back, or stop comparing
//
// A friend is two people who follow each other, so there is no second graph: accepting a request writes both follows,
// and unfollowing or blocking ends the friendship.
//
// Privacy. Flights are only ever in the encrypted sync document, which this server can't read. Comparing sends totals
// that the person's device worked out, and only after they said yes for that friend. Until both have, neither sees a
// number. Anyone who isn't a friend, blocked or was blocked, never asked, or has stopped gets the same 404. The totals
// are deleted when a person compares with nobody any more (triggers in the migration).
//
// Guessing a code (8 characters of 31, 8.5 × 10^11 of them) would only show a name and picture and let someone ask to
// connect. Tries are limited per device and per network.

import { followActivity } from "./activity";
import type { Env } from "./env";
import { HttpError, json, readJSON } from "./http";
import { groupLinkCode, linkNetwork, newLinkCode, normalizeLinkCode } from "./links";
import { ID } from "./photos";
import { avatarJSON, type Signer } from "./profiles";
import { configured, enforce } from "./ratelimit";
import { type Account, MAX_FOLLOWS, accountFor } from "./social";

export const INVITE_TTL_MS = 7 * 86_400_000;
/** Friends one answer lists, people you compare with first. */
export const MAX_FRIENDS_LISTED = 200;
/** People who may wait for one person's yes. */
export const MAX_REQUESTS = 100;
const SMALL_BODY = 32_768;
const HOUR = 3600;

/** Each can be overridden with a Worker variable RATE_<NAME>, like the feed's other limits. */
export const FRIEND_LIMITS = {
  friendInvitesPerHour: 10,
  /** Codes looked up or used, right or wrong. */
  friendTriesPerHour: 30,
  friendTriesPerHourPerIp: 60,
  /** Accepting, declining, asking to compare, stopping and sending totals. */
  friendChangesPerHour: 120,
  friendChangesPerHourPerIp: 600,
};

async function requireAccount(env: Env, keyId: string): Promise<Account> {
  const a = await accountFor(env, keyId);
  if (!a) throw new HttpError(403, "no_account");
  if (a.status !== "active") throw new HttpError(403, "account_suspended");
  return a;
}

export async function handleFriends(req: Request, env: Env, url: URL, path: string, keyId: string, ip: string, now: number): Promise<Response> {
  const m = req.method, me = await requireAccount(env, keyId), rest = path.slice("/friends".length);
  const s: Signer = { secret: env.FEED_SECRET ?? "", origin: url.origin, now };
  let r: RegExpExecArray | null;
  const wrong = () => new HttpError(405, "method_not_allowed");
  if (rest === "") { if (m === "GET") return list(env, s, me); throw wrong(); }
  if (rest === "/invite") { if (m === "POST") return makeInvite(env, me, now); throw wrong(); }
  if ((r = /^\/invites\/([^/]+)$/.exec(rest))) { if (m === "GET") return lookUp(env, s, me, r[1], keyId, ip, now); throw wrong(); }
  if (rest === "/requests") { if (m === "POST") return ask(env, me, await readJSON(req, SMALL_BODY), keyId, ip, now); throw wrong(); }
  if (rest === "/card") { if (m === "PUT") return refreshCard(env, me, await readJSON(req, SMALL_BODY), keyId, ip, now); throw wrong(); }
  if ((r = /^\/requests\/([^/]+)$/.exec(rest)) && ID.test(r[1])) {
    if (m !== "PUT" && m !== "DELETE") throw wrong();
    await changeLimit(env, me, ip, now);
    return m === "PUT" ? accept(env, me, r[1]) : decline(env, me, r[1]);
  }
  if ((r = /^\/([^/]+)\/compare$/.exec(rest)) && ID.test(r[1])) {
    if (m === "GET") return compare(env, s, me, r[1]);
    if (m !== "PUT" && m !== "DELETE") throw wrong();
    await changeLimit(env, me, ip, now);
    return m === "PUT" ? agree(env, me, r[1], await readJSON(req, SMALL_BODY), keyId) : stop(env, me, r[1]);
  }
  throw new HttpError(404, "not_found");
}

function changeLimit(env: Env, me: Account, ip: string, now: number): Promise<void> {
  const lim = configured(env, FRIEND_LIMITS);
  return enforce(env.DB, now, [[`friend:${me.account_id}`, lim.friendChangesPerHour, HOUR], [`friend:ip:${linkNetwork(ip)}`, lim.friendChangesPerHourPerIp, HOUR]]);
}

/**
 * Whether this person may start a comparison. It is a Premium feature ("compare_friends"); the friend who is asked
 * needs nothing. While plans are off (PLAN_MODE unset or "off") everyone may.
 *
 * SWITCH HERE: once plans.ts is in, use its isPremium() and add "compare_friends" to its FEATURES.
 */
export async function mayStartComparing(env: Env, accountId: string, now: number): Promise<boolean> {
  const mode = env.PLAN_MODE;
  if (mode !== "test" && mode !== "live") return true;
  const row = await env.DB.prepare("SELECT premium_until FROM accounts WHERE account_id = ?1").bind(accountId).first<{ premium_until: number | null }>();
  return (row?.premium_until ?? 0) > now;
}

// MARK: The list

const PERSON = "x.account_id, x.display_name, p.avatar_photo_id, ph.has_thumb";
const PERSON_JOIN = "LEFT JOIN profiles p ON p.account_id = x.account_id LEFT JOIN photos ph ON ph.photo_id = p.avatar_photo_id";
interface PersonRow { account_id: string; display_name: string; avatar_photo_id: string | null; has_thumb: number | null }
interface FriendRow extends PersonRow { agreed: number | null; asked_by: string | null; card: string | null }

const personJSON = async (s: Signer, r: PersonRow) => ({ id: r.account_id, displayName: r.display_name, avatar: await avatarJSON(s, r.avatar_photo_id, r.has_thumb) });
/** Neither blocked the other. ?1 is always me. */
const NOT_BLOCKED = (x: string) => `NOT EXISTS (SELECT 1 FROM blocks WHERE (blocker = ?1 AND blocked = ${x}) OR (blocker = ${x} AND blocked = ?1))`;

async function list(env: Env, s: Signer, me: Account): Promise<Response> {
  const [friends, requests, invite, sharing] = await env.DB.batch([
    env.DB.prepare(
      `SELECT ${PERSON}, c.agreed, c.asked_by, k.card FROM follows f
         JOIN follows g ON g.follower = f.followee AND g.followee = f.follower
         JOIN accounts x ON x.account_id = f.followee ${PERSON_JOIN}
         LEFT JOIN comparisons c ON c.a = MIN(?1, x.account_id) AND c.b = MAX(?1, x.account_id)
         LEFT JOIN compare_cards k ON k.account_id = x.account_id AND c.agreed = 1
       WHERE f.follower = ?1 AND x.status = 'active' AND ${NOT_BLOCKED("x.account_id")}
       ORDER BY c.agreed IS NULL, c.agreed DESC, MAX(f.created_at, g.created_at) DESC, x.account_id LIMIT ?2`,
    ).bind(me.account_id, MAX_FRIENDS_LISTED),
    env.DB.prepare(
      `SELECT ${PERSON}, r.via FROM friend_requests r JOIN accounts x ON x.account_id = r.asker ${PERSON_JOIN}
       WHERE r.owner = ?1 AND x.status = 'active' AND ${NOT_BLOCKED("x.account_id")} ORDER BY r.created_at DESC LIMIT ?2`,
    ).bind(me.account_id, MAX_REQUESTS),
    env.DB.prepare("SELECT code, expires_at FROM friend_invites WHERE account_id = ?1 AND expires_at > ?2").bind(me.account_id, Date.now()),
    env.DB.prepare("SELECT 1 AS x FROM comparisons WHERE a = ?1 UNION ALL SELECT 1 FROM comparisons WHERE b = ?1 LIMIT 1").bind(me.account_id),
  ]);
  const live = (invite.results as Array<{ code: string; expires_at: number }>)[0];
  return json({
    friends: await Promise.all((friends.results as FriendRow[]).map(async (r) => ({
      ...(await personJSON(s, r)),
      comparing: r.agreed === null ? "off" : r.agreed === 1 ? "on" : r.asked_by === me.account_id ? "asked" : "asks",
      totals: r.card ? (JSON.parse(r.card) as Card).all : null,
    }))),
    requests: await Promise.all((requests.results as Array<PersonRow & { via: string }>).map(async (r) => ({ ...(await personJSON(s, r)), via: r.via }))),
    invite: live ? inviteJSON(env, live.code, live.expires_at) : null,
    mayAsk: await mayStartComparing(env, me.account_id, s.now),
    sharing: sharing.results.length > 0,
  });
}

// MARK: Connecting

/** `url` opens the invite in the web app. The iPhone app needs it, as it only knows this server's address. */
const inviteJSON = (env: Env, code: string, expiresAt: number) => {
  const app = (env.WEB_APP_URL ?? "").replace(/\/+$/, "");
  return { code: groupLinkCode(code), expiresAt, ...(app.startsWith("https://") ? { url: `${app}/f/${code}` } : {}) };
};

async function makeInvite(env: Env, me: Account, now: number): Promise<Response> {
  await enforce(env.DB, now, [[`friend:new:${me.account_id}`, configured(env, FRIEND_LIMITS).friendInvitesPerHour, HOUR]]);
  const code = newLinkCode(), expiresAt = Date.now() + INVITE_TTL_MS;
  await env.DB.prepare(
    "INSERT INTO friend_invites (account_id, code, expires_at) VALUES (?1, ?2, ?3) ON CONFLICT (account_id) DO UPDATE SET code = excluded.code, expires_at = excluded.expires_at",
  ).bind(me.account_id, code, expiresAt).run();
  return json({ invite: inviteJSON(env, code, expiresAt) });
}

/** The owner of a live code, or the one 404 for every other case, a block included. */
async function ownerOf(env: Env, me: Account, raw: unknown, keyId: string, ip: string, now: number): Promise<PersonRow> {
  const code = normalizeLinkCode(raw), gone = new HttpError(404, "invite_invalid");
  if (!code) throw gone;
  const lim = configured(env, FRIEND_LIMITS);
  await enforce(env.DB, now, [[`friend:try:${keyId}`, lim.friendTriesPerHour, HOUR], [`friend:try:ip:${linkNetwork(ip)}`, lim.friendTriesPerHourPerIp, HOUR]]);
  const row = await env.DB.prepare(
    `SELECT ${PERSON} FROM friend_invites i JOIN accounts x ON x.account_id = i.account_id ${PERSON_JOIN}
     WHERE i.code = ?2 AND i.expires_at > ?3 AND x.status = 'active' AND ${NOT_BLOCKED("x.account_id")}`,
  ).bind(me.account_id, code, Date.now()).first<PersonRow>();
  if (!row) throw gone;
  if (row.account_id === me.account_id) throw new HttpError(400, "own_invite");
  return row;
}

async function areFriends(env: Env, a: string, b: string): Promise<boolean> {
  const r = await env.DB.prepare(
    "SELECT (SELECT COUNT(*) FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)) AS n",
  ).bind(a, b).first<{ n: number }>();
  return r?.n === 2;
}

async function lookUp(env: Env, s: Signer, me: Account, code: string, keyId: string, ip: string, now: number): Promise<Response> {
  let raw: string;
  try { raw = decodeURIComponent(code); } catch { throw new HttpError(404, "invite_invalid"); }
  const owner = await ownerOf(env, me, raw, keyId, ip, now);
  return json({ person: await personJSON(s, owner), friends: await areFriends(env, me.account_id, owner.account_id) });
}

async function ask(env: Env, me: Account, body: Record<string, unknown>, keyId: string, ip: string, now: number): Promise<Response> {
  const owner = (await ownerOf(env, me, body.code, keyId, ip, now)).account_id;
  if (await areFriends(env, me.account_id, owner)) return json({ state: "friends" });
  // Each used the other's code: both have said yes.
  const theirs = await env.DB.prepare("SELECT 1 AS x FROM friend_requests WHERE owner = ?1 AND asker = ?2").bind(me.account_id, owner).first();
  if (theirs) { await connect(env, me.account_id, owner); return json({ state: "friends" }); }
  const made = await env.DB.prepare(
    `INSERT INTO friend_requests (owner, asker, via, created_at)
     SELECT ?2, ?1, ?3, ?4 WHERE ${NOT_BLOCKED("?2")} AND (SELECT COUNT(*) FROM friend_requests WHERE owner = ?2) < ?5
     ON CONFLICT (owner, asker) DO UPDATE SET created_at = excluded.created_at RETURNING 1 AS made`,
  ).bind(me.account_id, owner, body.via === "link" ? "link" : "code", Date.now(), MAX_REQUESTS).first();
  if (!made) throw new HttpError(429, "too_many_requests_waiting");
  return json({ state: "asked" });
}

/** Both follows and the end of the request, in one transaction. Written only while the request is still there. */
async function connect(env: Env, owner: string, asker: string): Promise<void> {
  const counts = await env.DB.prepare(
    "SELECT (SELECT COUNT(*) FROM follows WHERE follower = ?1) AS mine, (SELECT COUNT(*) FROM follows WHERE follower = ?2) AS theirs",
  ).bind(owner, asker).first<{ mine: number; theirs: number }>();
  if ((counts?.mine ?? 0) >= MAX_FOLLOWS || (counts?.theirs ?? 0) >= MAX_FOLLOWS) throw new HttpError(429, "too_many_follows");
  const follow = (from: string, to: string) => env.DB.prepare(
    `INSERT INTO follows (follower, followee, created_at) SELECT ?1, ?2, ?3
     WHERE EXISTS (SELECT 1 FROM friend_requests WHERE owner = ?4 AND asker = ?5)
       AND EXISTS (SELECT 1 FROM accounts WHERE account_id = ?5 AND status = 'active') AND ${NOT_BLOCKED("?2")}
     ON CONFLICT DO NOTHING RETURNING 1 AS made`,
  ).bind(from, to, Date.now(), owner, asker);
  await env.DB.batch([
    follow(owner, asker),
    follow(asker, owner),
    env.DB.prepare("DELETE FROM friend_requests WHERE (owner = ?1 AND asker = ?2) OR (owner = ?2 AND asker = ?1)").bind(owner, asker),
  ]);
  if (!(await areFriends(env, owner, asker))) throw new HttpError(404, "request_not_found");
  // The asker hears that the owner follows them now; the owner just pressed the button.
  await env.DB.batch(followActivity(env, asker, owner, true));
}

async function accept(env: Env, me: Account, asker: string): Promise<Response> {
  await connect(env, me.account_id, asker);
  return json({ friends: true });
}

async function decline(env: Env, me: Account, asker: string): Promise<Response> {
  await env.DB.prepare("DELETE FROM friend_requests WHERE owner = ?1 AND asker = ?2").bind(me.account_id, asker).run();
  return json({ friends: false });
}

// MARK: Totals

export interface Totals { flights: number; km: number; hours: number; countries: number; airports: number; longestKm: number }
export interface Card { all: Totals; year: { year: number } & Totals; countries: string[] }
const CAPS: Totals = { flights: 100_000, km: 500_000_000, hours: 1_000_000, countries: 300, airports: 10_000, longestKm: 21_000 };
const KEYS = Object.keys(CAPS) as Array<keyof Totals>;

function cleanTotals(raw: unknown): Totals {
  const o = (typeof raw === "object" && raw !== null ? raw : {}) as Record<string, unknown>, out = {} as Totals;
  for (const k of KEYS) {
    const v = o[k];
    if (typeof v !== "number" || !Number.isFinite(v) || v < 0 || v > CAPS[k]) throw new HttpError(400, "bad_card");
    out[k] = Math.round(v);
  }
  return out;
}

/** Only the known numbers and country names pass, so nothing else about a person can end up here. */
export function cleanCard(raw: unknown): Card {
  const o = (typeof raw === "object" && raw !== null ? raw : {}) as Record<string, unknown>;
  const all = cleanTotals(o.all), year = cleanTotals(o.year), y = (o.year as Record<string, unknown>).year;
  if (typeof y !== "number" || !Number.isInteger(y) || y < 2000 || y > 2200) throw new HttpError(400, "bad_card");
  if (KEYS.some((k) => year[k] > all[k] + 1)) throw new HttpError(400, "bad_card");
  if (!Array.isArray(o.countries) || o.countries.length > CAPS.countries || !o.countries.every((c) => typeof c === "string" && /^[\p{L}\p{M}][\p{L}\p{M} .,'’()&-]{1,59}$/u.test(c))) throw new HttpError(400, "bad_card");
  const countries = [...new Set(o.countries as string[])].sort();
  // Naming every country in the world would show which of them a friend has been to. Then the friend sees that number too.
  if (countries.length !== all.countries) throw new HttpError(400, "bad_card");
  return { all, year: { year: y, ...year }, countries };
}

const pair = (x: string, y: string): [string, string] => (x < y ? [x, y] : [y, x]);
const saveCard = (env: Env, me: string, card: Card, keyId: string) => env.DB.prepare(
  `INSERT INTO compare_cards (account_id, card, sent_by, updated_at) SELECT ?1, ?2, ?3, ?4
     WHERE EXISTS (SELECT 1 FROM comparisons WHERE a = ?1 UNION ALL SELECT 1 FROM comparisons WHERE b = ?1)
   ON CONFLICT (account_id) DO UPDATE SET card = excluded.card, sent_by = excluded.sent_by, updated_at = excluded.updated_at`,
).bind(me, JSON.stringify(card), keyId, Date.now());

/** Asks a friend to compare, or says yes to a friend who asked. The totals come along, so nobody waits for a device. */
async function agree(env: Env, me: Account, other: string, body: Record<string, unknown>, keyId: string): Promise<Response> {
  const card = cleanCard(body.card), [a, b] = pair(me.account_id, other), at = Date.now();
  const row = await env.DB.prepare("SELECT agreed, asked_by FROM comparisons WHERE a = ?1 AND b = ?2").bind(a, b).first<{ agreed: number; asked_by: string }>();
  // Being asked is free; starting it needs Premium once plans are on.
  if (!row && !(await mayStartComparing(env, me.account_id, Math.floor(at / 1000)))) throw new HttpError(402, "premium_needed");
  const friends = `(SELECT COUNT(*) FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)) = 2`;
  await env.DB.batch([
    // The other person's question is there: this is the second yes.
    env.DB.prepare(`UPDATE comparisons SET agreed = 1 WHERE a = MIN(?1, ?2) AND b = MAX(?1, ?2) AND asked_by = ?2 AND ${friends}`).bind(me.account_id, other),
    env.DB.prepare(
      `INSERT INTO comparisons (a, b, asked_by, agreed, created_at) SELECT MIN(?1, ?2), MAX(?1, ?2), ?1, 0, ?3
       WHERE ${friends} AND EXISTS (SELECT 1 FROM accounts WHERE account_id = ?2 AND status = 'active') AND ${NOT_BLOCKED("?2")} ON CONFLICT DO NOTHING`,
    ).bind(me.account_id, other, at),
    saveCard(env, me.account_id, card, keyId),
  ]);
  const now = await env.DB.prepare("SELECT agreed FROM comparisons WHERE a = ?1 AND b = ?2").bind(a, b).first<{ agreed: number }>();
  if (!now) throw new HttpError(404, "friend_not_found");
  return json({ comparing: now.agreed ? "on" : "asked" });
}

async function stop(env: Env, me: Account, other: string): Promise<Response> {
  const [a, b] = pair(me.account_id, other);
  await env.DB.prepare("DELETE FROM comparisons WHERE a = ?1 AND b = ?2").bind(a, b).run();
  return json({ comparing: "off" });
}

/**
 * New totals after a flight. Kept only while the person compares with someone, and only from the device whose flights
 * they are, so opening an empty browser doesn't set everything to zero. Another device takes over once that one has
 * signed out, or by saying yes to a comparison itself.
 */
async function refreshCard(env: Env, me: Account, body: Record<string, unknown>, keyId: string, ip: string, now: number): Promise<Response> {
  await changeLimit(env, me, ip, now);
  const card = cleanCard(body.card);
  const r = await env.DB.prepare(
    `UPDATE compare_cards SET card = ?2, sent_by = ?3, updated_at = ?4
     WHERE account_id = ?1 AND (sent_by = ?3 OR NOT EXISTS (SELECT 1 FROM account_keys WHERE key_id = compare_cards.sent_by AND account_id = ?1))`,
  ).bind(me.account_id, JSON.stringify(card), keyId, Date.now()).run();
  return json({ saved: r.meta.changes > 0 });
}

async function compare(env: Env, s: Signer, me: Account, other: string): Promise<Response> {
  const row = await env.DB.prepare(
    `SELECT ${PERSON}, mine.card AS my_card, theirs.card AS their_card FROM comparisons c
       JOIN accounts x ON x.account_id = ?2 ${PERSON_JOIN}
       JOIN compare_cards mine ON mine.account_id = ?1 JOIN compare_cards theirs ON theirs.account_id = ?2
     WHERE c.a = MIN(?1, ?2) AND c.b = MAX(?1, ?2) AND c.agreed = 1 AND x.status = 'active' AND ${NOT_BLOCKED("?2")}
       AND (SELECT COUNT(*) FROM follows WHERE (follower = ?1 AND followee = ?2) OR (follower = ?2 AND followee = ?1)) = 2`,
  ).bind(me.account_id, other).first<PersonRow & { my_card: string; their_card: string }>();
  if (!row) throw new HttpError(404, "not_comparing");
  const mine = JSON.parse(row.my_card) as Card, theirs = JSON.parse(row.their_card) as Card, year = Math.max(mine.year.year, theirs.year.year);
  // Someone who hasn't opened the app since New Year has no totals for the new year yet.
  const side = (c: Card) => { const { year: y, ...t } = c.year; return { all: c.all, year: y === year ? t : null }; };
  const known = new Set(theirs.countries);
  return json({ friend: await personJSON(s, row), year, me: side(mine), them: side(theirs), bothBeenTo: mine.countries.filter((c) => known.has(c)) });
}
