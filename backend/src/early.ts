// The early access list behind the coming-soon page (web/early-access.html). These routes take no device key: whoever
// signs up has no account.
//
//   POST /v1/early          {email, plan?, price?, currency?}   joins the list for "free" or "premium" (the early price;
//                                                        nobody pays here). A second call can add the price answer or
//                                                        move someone from free to premium
//   POST /v1/early/remove   {email}                      takes an email off the list
//   GET  /v1/early/list                                  the count, the answers and the emails, for the owner only
//                                                        ("Authorization: Bearer <EARLY_LIST_KEY>")
//
// Joining and removing always give the same answer, so nobody can use them to find out who is on the list.

import type { Env } from "./env";
import { HttpError, clientIP, json, readJSON } from "./http";
import { linkNetwork } from "./links";
import { configured, enforce } from "./ratelimit";
import { bearerMatches } from "./social";

/** RATE_EARLY_JOINS_PER_HOUR_PER_IP and so on change these. A college or an office can share one address. */
export const EARLY_LIMITS = {
  earlyJoinsPerHourPerIp: 40,
  earlyJoinsPerDayPerIp: 150,
  /** All addresses together, so a flood of junk can't use up the database's daily writes. */
  earlyJoinsPerHour: 2_000,
  earlyRemovesPerHourPerIp: 20,
};
/** What the page promises: an email is deleted a year after it was given, at the latest. */
export const EARLY_TTL = 365 * 86400;
/** The most emails one answer of the owner's list holds. The count is always the full one. */
export const EARLY_LIST_MAX = 5_000;

const PLANS = ["free", "premium"];
const PRICES = ["free", "low", "mid", "high"];
const CURRENCIES = ["INR", "USD"];
const HOUR = 3600;

/**
 * The address in lower case, or null when it can't be one. Stricter than the standard on purpose: it starts with a
 * letter, digit or underscore and has no quotes, commas or spaces, so the owner's spreadsheet can't read it as a formula.
 */
export function cleanEmail(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const email = raw.trim().toLowerCase();
  if (email.length > 254) return null;
  const m = /^([a-z0-9_][a-z0-9_.+'&=~-]{0,63})@((?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z][a-z0-9-]{0,61}[a-z0-9])$/.exec(email);
  return m && !m[1].includes("..") && !m[1].endsWith(".") ? email : null;
}

export async function handleEarly(req: Request, env: Env, url: URL, now: number): Promise<Response> {
  switch (`${req.method} ${url.pathname}`) {
    case "POST /v1/early": return await join(req, env, now);
    case "POST /v1/early/remove": return await remove(req, env, now);
    case "GET /v1/early/list": return await list(req, env);
    default: throw new HttpError(404, "not_found");
  }
}

async function join(req: Request, env: Env, now: number): Promise<Response> {
  const body = await readJSON(req, 2_048);
  // A field people can't see. Programs that fill in every field give themselves away, and are told it worked.
  if (body.nickname !== undefined && body.nickname !== "") return json({ ok: true });
  const email = cleanEmail(body.email);
  if (!email) throw new HttpError(400, "bad_email");
  const price = body.price ?? null, currency = body.currency ?? null;
  if (price !== null && !PRICES.includes(price as string)) throw new HttpError(400, "bad_price");
  if (price !== null && price !== "free" && !CURRENCIES.includes(currency as string)) throw new HttpError(400, "bad_price");
  const plan = body.plan ?? null;
  if (plan !== null && !PLANS.includes(plan as string)) throw new HttpError(400, "bad_plan");
  const lim = configured(env, EARLY_LIMITS), network = linkNetwork(clientIP(req));
  await enforce(env.DB, now, [
    [`early:ip:${network}`, lim.earlyJoinsPerHourPerIp, HOUR],
    [`early:day:${network}`, lim.earlyJoinsPerDayPerIp, 24 * HOUR],
    ["early:all", lim.earlyJoinsPerHour, HOUR],
  ]);
  // The first price answer stays, and the plan only ever goes from free to premium: someone who only knows an email
  // can't change what its owner said or lose them the early price. Going back is removing the email and joining again.
  await env.DB.prepare(
    `INSERT INTO early_access (email, price, currency, created_at, plan) VALUES (?1, ?2, ?3, ?4, ?5)
     ON CONFLICT (email) DO UPDATE SET price = COALESCE(early_access.price, excluded.price),
       currency = CASE WHEN early_access.price IS NULL THEN excluded.currency ELSE early_access.currency END,
       plan = CASE WHEN excluded.plan = 'premium' THEN 'premium' ELSE early_access.plan END
     WHERE (early_access.price IS NULL AND excluded.price IS NOT NULL) OR (early_access.plan = 'free' AND excluded.plan = 'premium')`,
  )
    .bind(email, price, price === null || price === "free" ? null : currency, now, plan ?? "free")
    .run();
  return json({ ok: true });
}

async function remove(req: Request, env: Env, now: number): Promise<Response> {
  const email = cleanEmail((await readJSON(req, 2_048)).email);
  if (!email) throw new HttpError(400, "bad_email");
  await enforce(env.DB, now, [[`early:rm:${linkNetwork(clientIP(req))}`, configured(env, EARLY_LIMITS).earlyRemovesPerHourPerIp, HOUR]]);
  await env.DB.prepare("DELETE FROM early_access WHERE email = ?1").bind(email).run();
  return json({ ok: true });
}

async function list(req: Request, env: Env): Promise<Response> {
  if (!env.EARLY_LIST_KEY) throw new HttpError(404, "not_found");
  if (!(await bearerMatches(req, env.EARLY_LIST_KEY))) throw new HttpError(401, "unauthorized");
  const [groups, people, plans] = await env.DB.batch([
    env.DB.prepare("SELECT price, currency, COUNT(*) AS people FROM early_access GROUP BY price, currency"),
    env.DB.prepare("SELECT email, plan, price, currency, created_at AS joinedAt FROM early_access ORDER BY created_at DESC, email LIMIT ?1").bind(EARLY_LIST_MAX),
    env.DB.prepare("SELECT plan, COUNT(*) AS people FROM early_access GROUP BY plan"),
  ]);
  const answers = groups.results as { price: string | null; currency: string | null; people: number }[];
  const on = (plan: string) => (plans.results as { plan: string; people: number }[]).find((p) => p.plan === plan)?.people ?? 0;
  return json({ count: answers.reduce((n, a) => n + a.people, 0), plans: { free: on("free"), premium: on("premium") }, answers, people: people.results });
}

/**
 * Deletes emails past their year. On its own, after the main clean-up, so a database without the table yet (the Worker
 * deployed before migration 0013) loses only this step.
 */
export async function cleanupEarly(env: Env, now: number): Promise<boolean> {
  try {
    await env.DB.prepare("DELETE FROM early_access WHERE created_at < ?1").bind(now - EARLY_TTL).run();
    return true;
  } catch (e) {
    console.warn("early access clean-up skipped:", e instanceof Error ? e.message : String(e));
    return false;
  }
}
