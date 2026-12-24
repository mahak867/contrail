// The feed's words and limits, kept pure (backend/src/moderation.ts and social.ts hold the server's side of them).
import { displayNumber } from "../core/number";
import { localDay, number, plural } from "../core/format";
import type { Flight, Secs } from "../core/models";
import type { ActivityGroup, FlightTag, ReportReason, Scope, Suggestion } from "./types";

export const MAX_CAPTION = 500, MAX_COMMENT = 300, MAX_NAME = 30, MAX_BIO = 160, MAX_BIO_LINES = 4, MAX_NOTE = 200;
/** Bump together with FeedAgreement.rulesVersion in the phone app. */
export const RULES_VERSION = 1;

/** Characters as a person counts them: an emoji is one, as on the server. */
export const length = (s: string): number => [...s].length;
/** What the server would keep of a text: same tidying, so the counter and the server agree. */
export function tidy(raw: string): string {
  return raw.normalize("NFC").replace(/\r\n?/g, "\n")
    .replace(/[\u0000-\u0009\u000B-\u001F\u007F-\u009F\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF]/g, (c) => (c === "\t" ? " " : ""))
    .replace(/[ \t]+/g, " ").replace(/ *\n */g, "\n").replace(/\n{3,}/g, "\n\n").trim();
}
export const okName = (raw: string): boolean => { const n = length(tidy(raw)); return n >= 2 && n <= MAX_NAME && !tidy(raw).includes("\n"); };
export const okComment = (raw: string): boolean => { const n = length(tidy(raw)); return n > 0 && n <= MAX_COMMENT; };
export const okBio = (raw: string): boolean => length(tidy(raw)) <= MAX_BIO && tidy(raw).split("\n").length <= MAX_BIO_LINES;
export const canPost = (caption: string, hasPhoto: boolean): boolean => { const n = length(tidy(caption)); return n <= MAX_CAPTION && (hasPhoto || n > 0); };

// --- Time -------------------------------------------------------------------------------------------------------

/** "now", "12m", "2h", "3d", then the date, with the year once it is another year. */
export function shortTime(at: number, now: number): string {
  const m = Math.floor((now - at) / 60_000);
  if (m < 1) return "now";
  if (m < 60) return `${m}m`;
  if (m < 1440) return `${Math.floor(m / 60)}h`;
  if (m < 7 * 1440) return `${Math.floor(m / 1440)}d`;
  const d = new Date(at), year = d.getFullYear() !== new Date(now).getFullYear();
  return d.toLocaleDateString(undefined, { month: "short", day: "numeric", ...(year ? { year: "numeric" } : {}) });
}
/** The same moment in full words. */
export function longTime(at: number, now: number): string {
  const m = Math.floor((now - at) / 60_000);
  if (m < 1) return "just now";
  if (m < 60) return `${plural(m, "minute")} ago`;
  if (m < 1440) return `${plural(Math.floor(m / 60), "hour")} ago`;
  if (m < 7 * 1440) return `${plural(Math.floor(m / 1440), "day")} ago`;
  return `on ${new Date(at).toLocaleDateString(undefined, { month: "long", day: "numeric", year: "numeric" })}`;
}
/** A flight's calendar day, "22 Dec 2026" in the reader's order. */
export function flightDay(date: string): string {
  const t = Date.parse(`${date}T00:00:00Z`);
  return Number.isNaN(t) ? date : new Date(t).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric", timeZone: "UTC" });
}

// --- People -----------------------------------------------------------------------------------------------------

export const initial = (name: string): string => [...name].find((c) => /[\p{L}\p{N}]/u.test(c))?.toUpperCase() ?? "?";
/** One of six colours, the same for a person on every device (FeedRules.avatarHue). */
export function hue(id: string): number {
  let h = 7;
  for (const c of id) h = (Math.imul(h, 31) + c.codePointAt(0)!) >>> 0;
  return h % 6;
}
export function why(s: Suggestion): string {
  if (s.reason === "home" && s.reasonCode) return `Based at ${s.reasonCode}`;
  if (s.reason === "airport" && s.reasonCode) return `Posts from ${s.reasonCode}`;
  if (s.reason === "route" && s.reasonCode) return `Flies ${s.reasonCode.replace("-", " to ")}`;
  return s.followers > 0 ? plural(s.followers, "follower") : plural(s.posts, "post");
}
export const REASONS: { id: ReportReason; label: string }[] = [
  { id: "spam", label: "Spam or a scam" },
  { id: "offensive", label: "Offensive or hateful" },
  { id: "unsafe", label: "Unsafe or private information" },
  { id: "other", label: "Something else" },
];

// --- Flights ----------------------------------------------------------------------------------------------------

/** What goes with a post about a flight, or null when the server wouldn't take it. Never the seat, booking or notes. */
export function tagOf(f: Flight): FlightTag | null {
  const from = f.departure.airport.iata.toUpperCase(), to = f.arrival.airport.iata.toUpperCase(), num = displayNumber(f.number);
  if (!/^[A-Z]{3}$/.test(from) || !/^[A-Z]{3}$/.test(to) || from === to || !/^[A-Z0-9]{2,3} ?\d{1,4}[A-Z]?$/.test(num)) return null;
  const reg = (f.aircraft?.registration ?? "").toUpperCase().replace(/[^A-Z0-9-]/g, "").slice(0, 10);
  return {
    number: num, airline: f.airlineName.trim().slice(0, 60) || null, from, to,
    date: localDay(f.departure.scheduled, f.departure.airport.tz),
    aircraft: f.aircraft?.model?.trim().slice(0, 60) || null, registration: reg.length >= 2 ? reg : null,
  };
}
/** The person's own flights a post can be about: the last year and the next day, newest first. */
export function postable(own: readonly Flight[], t: Secs): Flight[] {
  return own.filter((f) => !f.friendName && f.source !== "demo" && f.departure.scheduled < t + 86400 && f.departure.scheduled > t - 366 * 86400 && tagOf(f))
    .sort((a, b) => b.departure.scheduled - a.departure.scheduled).slice(0, 30);
}
/** "DEL-LHR" for each route flown, either direction once, newest first; at most the 40 the server takes. */
export function routesOf(own: readonly Flight[]): string[] {
  const out = new Set<string>();
  for (const f of [...own].sort((a, b) => b.departure.scheduled - a.departure.scheduled)) {
    if (f.friendName || f.source === "demo") continue;
    const a = f.departure.airport.iata.toUpperCase(), b = f.arrival.airport.iata.toUpperCase();
    if (/^[A-Z]{3}$/.test(a) && /^[A-Z]{3}$/.test(b) && a !== b) out.add(a < b ? `${a}-${b}` : `${b}-${a}`);
    if (out.size === 40) break;
  }
  return [...out];
}

// --- Scopes -----------------------------------------------------------------------------------------------------

export const SCOPE_LABEL: Record<Scope, string> = { foryou: "For you", following: "Following", all: "Everyone", routes: "Your routes", mine: "Yours" };
export function emptyText(scope: Scope, o: { account: boolean; routes: boolean; topic?: string }): { title: string; body: string } {
  if (o.topic) return { title: `No posts about ${o.topic} right now`, body: "Trending places change through the day. Go back to all posts to see the rest." };
  switch (scope) {
    case "foryou": return { title: "Nothing for you yet", body: "The best posts from the last few days show here, with more from the people and places you follow and fly." };
    case "all": return { title: "No posts yet", body: "Be the first: post a photo from one of your flights." };
    case "following": return { title: "Nothing from people you follow yet", body: "Follow someone from a post or their profile and what they post shows here." };
    case "routes": return o.routes ? { title: "Nothing on your routes yet", body: "Posts from people who flew the same routes as you show here." } : { title: "No routes to match yet", body: "Add a flight and posts on the same route show here." };
    case "mine": return { title: "You haven't posted yet", body: o.account ? "Post a photo from one of your flights and it shows here." : "Pick a name with your first post. There is nothing to sign up for." };
  }
}

// --- Activity ---------------------------------------------------------------------------------------------------

/** The line in two parts, so the name can be bold: "Ana Lima" and "and 12 others liked your post". */
export function headline(g: ActivityGroup): { who: string; rest: string } {
  const who = g.actors[0]?.displayName ?? "Someone", others = Math.max(0, g.count - 1);
  const also = others === 0 ? "" : others === 1 && g.actors[1] ? `and ${g.actors[1].displayName} ` : `and ${number(others)} ${others === 1 ? "other" : "others"} `;
  const did = g.kind === "like" ? "liked your post" : g.kind === "follow" ? "started following you" : g.kind === "comment" ? "commented on your post" : `mentioned you in a ${g.mentionIn === "comment" ? "comment" : "post"}`;
  return { who, rest: (g.kind === "like" || g.kind === "follow" ? also : "") + did };
}
/** Under New, Today, This week and Earlier, empty headings left out. */
export function sections(groups: readonly ActivityGroup[], now: number): { title: string; groups: ActivityGroup[] }[] {
  const day = new Date(now).toDateString();
  const titles = ["New", "Today", "This week", "Earlier"];
  const of = (g: ActivityGroup) => (g.unread ? 0 : new Date(g.createdAt).toDateString() === day ? 1 : now - g.createdAt < 7 * 86400_000 ? 2 : 3);
  return titles.map((title, i) => ({ title, groups: groups.filter((g) => of(g) === i) })).filter((s) => s.groups.length > 0);
}
/** Adds an older page. One post's likes split over two pages become one line. */
export function joinActivity(have: readonly ActivityGroup[], page: readonly ActivityGroup[]): ActivityGroup[] {
  const out = have.map((g) => ({ ...g }));
  for (const g of page) {
    const same = out.find((x) => x.key === g.key);
    if (!same) { out.push(g); continue; }
    for (const a of g.actors) if (same.actors.length < 3 && !same.actors.some((x) => x.id === a.id)) same.actors = [...same.actors, a];
    same.count = Math.max(same.count, g.count);
    same.unread ||= g.unread;
    same.oldestId = Math.min(same.oldestId, g.oldestId);
  }
  return out;
}
