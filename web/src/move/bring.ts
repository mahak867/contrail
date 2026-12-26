// On the new address: takes over what this browser saved under the old one (shared.ts).
import { now, readable, type Flight } from "../core/models";
import { ApiError, claimLink } from "../data/api";
import { loadPlan } from "../premium/plan";
import { browserName } from "../settings/links";
import { loadMe, setMe, type Me } from "../store/account";
import { sameTrip, savedFlights } from "../store/flights";
import { readJSON, writeJSON } from "../store/store";
import { syncNow } from "../sync/sync";
import { ACCOUNT, COPIED, FLIGHTS, NEW_ADDRESS, OLD_ADDRESS, SYNC_KEY, SYNC_STATE, type Ask, type Given, type SignedOut } from "./shared";

const DONE = "keepsky.moved", DAY = 86400;
export interface Done {
  /** First answer from the old address. Asked for 90 days after it when something was there, otherwise for a week. */
  since: number;
  had: boolean;
  /** Old flights already taken. One deleted here afterwards must not come back. */
  taken: string[];
  /** "here": joined at this address, but the old one hasn't signed out yet. */
  account: "no" | "here" | "done";
}
const FRESH: Done = { since: 0, had: false, taken: [], account: "no" };
export const finished = (d: Done, t: number): boolean => d.since > 0 && t - d.since > (d.had ? 90 : 7) * DAY;

/**
 * Adds what the old address gave to what is here. Nothing already here is replaced. Null when it couldn't be saved.
 * One step without a pause, so nothing the person does meanwhile can fall between reading and writing.
 */
export function take(saved: Record<string, string>, done: Done): { taken: string[]; changed: boolean } | null {
  let list: unknown[] = [];
  try { const v = JSON.parse(saved[FLIGHTS] ?? "[]") as unknown; if (Array.isArray(v)) list = v; } catch { /* damaged: nothing to add */ }
  const old = list.filter(readable), here = savedFlights(), all: Flight[] = [...here];
  for (const f of old) if (!done.taken.includes(f.id) && !all.some((x) => x.id === f.id || sameTrip(x, f))) all.push(f);
  let changed = all.length > here.length;
  // Flights first: without room for them, the sync key must not come over either.
  if (changed && !writeJSON(FLIGHTS, all)) return null;
  try {
    // The record of the last sync belongs to exactly that list. With it, edits and deletions made offline still reach
    // the other devices; beside any other list, sync would read the difference as deletions, so it starts afresh.
    if (saved[SYNC_KEY] !== undefined && saved[SYNC_STATE] !== undefined && !here.length && !done.taken.length && all.length === list.length && localStorage.getItem(SYNC_KEY) === null) localStorage.setItem(SYNC_STATE, saved[SYNC_STATE]);
    for (const k of COPIED) {
      const v = saved[k];
      if (!done.since && v !== undefined && localStorage.getItem(k) === null) { localStorage.setItem(k, v); changed = true; }
    }
  } catch { return null; }
  // The stores read what is saved again, as they do when another tab saves.
  if (changed) dispatchEvent(new StorageEvent("storage", { key: null }));
  return { taken: [...new Set([...done.taken, ...old.map((f) => f.id)])], changed };
}

function openOld(ms: number) {
  const f = document.createElement("iframe");
  f.hidden = true; f.title = "Moving your flights from the old address"; f.src = `${OLD_ADDRESS}/move`;
  const loaded = new Promise<void>((r) => f.addEventListener("load", () => r(), { once: true }));
  document.body.append(f);
  return {
    /** Sends a message and waits for the answer; null when none comes in time. */
    ask: <T extends Given | SignedOut>(a: Ask, answer: T["move"]) => new Promise<T | null>((r) => {
      const stop = (g: T | null) => { clearTimeout(t); removeEventListener("message", hear); r(g); };
      const hear = (e: MessageEvent<T>) => { if (e.origin === OLD_ADDRESS && e.source === f.contentWindow && e.data?.move === answer) stop(e.data); };
      const t = setTimeout(() => stop(null), ms);
      addEventListener("message", hear);
      void loaded.then(() => f.contentWindow?.postMessage(a, OLD_ADDRESS));
    }),
    close: () => f.remove(),
  };
}

const hasAccount = () => readJSON<object | null>(ACCOUNT, null) !== null;

/** Whatever doesn't work is tried again on the next visit. */
export async function bringOver(ms = 15_000): Promise<void> {
  if (location.origin !== NEW_ADDRESS) return;
  const done: Done = { ...FRESH, ...readJSON<Partial<Done>>(DONE, {}) };
  if (finished(done, now())) return;
  const old = openOld(ms);
  try {
    const given = await old.ask<Given>({ move: "ask", account: done.account === "no" && !hasAccount() }, "given");
    if (!given) return;
    const t = take(given.saved, done);
    if (!t) return;
    done.taken = t.taken; done.had ||= Object.keys(given.saved).length > 0; done.since ||= now();
    // An account made here already stays. The page has had time to make one since asking, so look again.
    if (done.account === "no" && (hasAccount() || given.account === "none")) done.account = "done";
    writeJSON(DONE, done);
    if (t.changed) void syncNow(true);
    if (done.account === "no" && typeof given.account === "object") {
      const { account } = await claimLink(given.account.code, browserName());
      setMe({ createdAt: Date.now(), ...account } as Me);
      done.account = "here"; writeJSON(DONE, done);
      void Promise.allSettled([loadMe(), loadPlan(true)]);
    }
    // Only then does the old address leave the list of devices, and this one takes its place.
    if (done.account === "here" && (await old.ask<SignedOut>({ move: "signed-in" }, "signed-out"))) { done.account = "done"; writeJSON(DONE, done); }
  } catch (e) { if (!(e instanceof ApiError)) throw e; } finally { old.close(); }
}
