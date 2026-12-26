// Made-up friends for tests and pictures only. Nothing in src/ may import this file.
import type { Comparison, Friend, FriendsList, Side, Totals } from "../../src/friends/types";
import { ANA, JONAS, MEI, OMAR, PRIYA } from "./feed";

export const PRIYA_ID = PRIYA.id;
const t = (flights: number, km: number, hours: number, countries: number, airports: number, longestKm: number): Totals => ({ flights, km, hours, countries, airports, longestKm });
const ME: Side = { all: t(48, 61_480, 84, 16, 22, 6_731), year: t(19, 27_350, 37, 7, 11, 6_731) };
const THEM: Side = { all: t(62, 84_210, 118, 14, 27, 7_190), year: t(23, 24_900, 36, 5, 12, 5_940) };
const who = (a: typeof PRIYA) => ({ id: a.id, displayName: a.displayName, avatar: a.avatar ?? null });
const friend = (a: typeof PRIYA, comparing: Friend["comparing"], totals: Totals | null = null): Friend => ({ ...who(a), comparing, totals });

/** What the server answers under /v1/social/friends, for one person with some friends. */
export function friendsAnswer(path: string, now: number, method = "GET"): unknown {
  const invite = { code: "HR7M-2QXK", expiresAt: now + 7 * 86_400_000 };
  if (path.endsWith("/compare")) return method === "GET" ? { friend: who(PRIYA), year: 2026, me: ME, them: THEM, bothBeenTo: ["India", "Singapore", "Sri Lanka", "United Arab Emirates", "United Kingdom"] } satisfies Comparison : { comparing: method === "PUT" ? "on" : "off" };
  if (path.endsWith("/friends/invite")) return { invite };
  if (path.includes("/friends/invites/")) return { person: who(PRIYA), friends: false };
  if (path.endsWith("/friends/requests")) return { state: "asked" };
  if (path.includes("/friends/requests/")) return { friends: method === "PUT" };
  if (path.endsWith("/friends/card")) return { saved: true };
  return {
    friends: [friend(PRIYA, "on", THEM.all), friend(JONAS, "on", t(37, 49_300, 66, 9, 15, 5_610)), friend(ANA, "asks"), friend(MEI, "asked")],
    requests: [{ ...who(OMAR), via: "link" }], invite, mayAsk: true, sharing: true,
  } satisfies FriendsList;
}
