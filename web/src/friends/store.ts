// The friends list on this browser, and everything a person can do in it.
import { yearOf, kmOf, pastFlights, totals } from "../passport/stats";
import { problem, type Problem } from "../feed/problems";
import { call } from "../feed/request";
import { account } from "../store/account";
import { flights, isSample } from "../store/flights";
import { createStore } from "../store/store";
import { toast } from "../ui";
import type { Flight, Secs } from "../core/models";
import type { Card, Comparing, Friend, FriendsList, Invite, Person, Totals } from "./types";

export const friends = createStore<{ list: FriendsList | null; bad: Problem | null; busy: boolean }>({ list: null, bad: null, busy: false });
const edit = (f: (l: FriendsList) => Partial<FriendsList>): void => friends.set((s) => (s.list ? { list: { ...s.list, ...f(s.list) } } : {}));
// Another account has other friends, so nothing of the last one stays.
let who = account.get().me?.id;
account.subscribe(() => { const id = account.get().me?.id; if (id !== who) { who = id; friends.set({ list: null, bad: null }); } });

// --- Totals -----------------------------------------------------------------------------------------------------

const sum = (past: Flight[]): Totals & { names: string[] } => {
  const t = totals(past), n = Math.round;
  return { flights: t.flights, km: n(t.km), hours: n(t.hours), countries: t.countries.length, airports: t.airports, longestKm: n(past.reduce((m, f) => Math.max(m, kmOf(f)), 0)), names: t.countries };
};
/** The person's own landed flights as totals: no samples, no friends' flights, nothing upcoming. */
export function cardOf(all: Flight[], t: Secs): Card {
  const past = pastFlights(all.filter((f) => !isSample(f)), t), year = new Date(t * 1000).getFullYear();
  const { names, ...whole } = sum(past), { names: _, ...part } = sum(past.filter((f) => yearOf(f) === year));
  return { all: whole, year: { year, ...part }, countries: names };
}
export const myCard = (): Card => cardOf(flights.get().own, Date.now() / 1000);

const SENT = "contrail.card";
const remember = (v: string | null): void => { try { if (v === null) localStorage.removeItem(SENT); else localStorage.setItem(SENT, v); } catch { /* private window */ } };
/** Sends new totals when they changed since the last time, only for someone who compares. */
export async function keepFresh(): Promise<void> {
  let last: string | null = null;
  try { last = localStorage.getItem(SENT); } catch { /* private window */ }
  if (last === null || !account.get().me) return;
  const card = myCard(), now = JSON.stringify(card);
  if (now === last) return;
  try { await call("PUT", "/friends/card", { card }); remember(now); } catch { /* the next visit tries again */ }
}

// --- The list ---------------------------------------------------------------------------------------------------

export async function loadFriends(): Promise<void> {
  if (!account.get().me) return;
  friends.set({ busy: true });
  try {
    const list = await call<FriendsList>("GET", "/friends");
    friends.set({ list, bad: null });
    // "" stands for: compares, and nothing sent from here yet.
    if (!list.sharing) remember(null);
    else { try { if (localStorage.getItem(SENT) === null) remember(""); } catch { /* private window */ } void keepFresh(); }
  } catch (e) { friends.set({ bad: problem(e) }); } finally { friends.set({ busy: false }); }
}
/** Runs a change and says what went wrong, when something did. */
async function attempt<T>(what: string, work: () => Promise<T>): Promise<T | null> {
  try { return await work(); } catch (e) { toast(`${what} ${problem(e).text}`); return null; }
}

export async function newInvite(): Promise<Invite | null> {
  const r = await attempt("A link couldn't be made.", () => call<{ invite: Invite }>("POST", "/friends/invite"));
  if (r) edit(() => ({ invite: r.invite }));
  return r?.invite ?? null;
}
export const inviteURL = (v: Invite): string => `${location.origin}/f/${v.code.replace(/[^A-Z0-9]/gi, "")}`;

export async function answer(p: Person, yes: boolean): Promise<void> {
  const first = firstName(p);
  const ok = await attempt(yes ? `${first} couldn't be added.` : "That didn't work.", () => call(yes ? "PUT" : "DELETE", `/friends/requests/${p.id}`));
  if (!ok) { void loadFriends(); return; }
  edit((l) => ({ requests: l.requests.filter((r) => r.id !== p.id), friends: yes && !l.friends.some((f) => f.id === p.id) ? [{ id: p.id, displayName: p.displayName, avatar: p.avatar, comparing: "off", totals: null } satisfies Friend, ...l.friends] : l.friends }));
  if (yes) toast(`You and ${first} are connected.`);
}
const setComparing = (id: string, comparing: Comparing): void => edit((l) => ({ friends: l.friends.map((f) => (f.id === id ? { ...f, comparing, totals: comparing === "on" ? f.totals : null } : f)) }));

/** Asks a friend to compare, or says yes to one who asked. */
export async function agree(f: Person): Promise<Comparing | null> {
  const card = myCard(), r = await attempt("That didn't work.", () => call<{ comparing: Comparing }>("PUT", `/friends/${f.id}/compare`, { card }));
  if (!r) return null;
  remember(JSON.stringify(card));
  setComparing(f.id, r.comparing);
  if (r.comparing === "on") void loadFriends(); else toast(`Asked. You'll see it here once ${firstName(f)} says yes.`);
  return r.comparing;
}
/** Says no, takes the question back, or stops. */
export async function stop(f: Person): Promise<boolean> {
  const ok = await attempt("That didn't work.", () => call("DELETE", `/friends/${f.id}/compare`));
  if (ok) { setComparing(f.id, "off"); void loadFriends(); }
  return Boolean(ok);
}
export const firstName = (p: { displayName: string }): string => p.displayName.trim().split(/\s+/)[0] || p.displayName;
/** "HR7M-2QXK" from whatever was typed or pasted, a whole link included; null when it can't be a code. */
export function readCode(raw: string): string | null {
  const tail = /\/f\/([^/?#\s]+)/i.exec(raw)?.[1] ?? raw, c = tail.normalize("NFKC").toUpperCase().replace(/[\s\p{Pd}\u2212]/gu, "");
  return /^[2-9A-HJKMNP-Z]{8}$/.test(c) ? `${c.slice(0, 4)}-${c.slice(4)}` : null;
}
