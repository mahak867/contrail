// The person's feed account on this browser, and how many new things wait in Activity.
import { api, ApiError, endSession, forgetSession } from "../data/api";
import { createStore, readJSON, writeJSON } from "./store";

export interface Me { id: string; displayName: string; createdAt: number }
type Status = "unknown" | "none" | "ready" | "off" | "error";
const KEY = "contrail.me";
const read = (): Me | null => { const m = readJSON<Me | null>(KEY, null); return m && typeof m === "object" && typeof m.id === "string" ? { ...m, displayName: String(m.displayName ?? "") } : null; };
const saved = read();
/** `status`: "none" is a browser with no account yet, "off" a server without the feed. */
export const account = createStore<{ me: Me | null; status: Status; unread: number }>({ me: saved, status: saved ? "ready" : "unknown", unread: 0 });

// The cookie is shared between tabs, so another tab signing in or out changes the account here too.
addEventListener("storage", (e) => {
  if (e.key !== KEY && e.key !== null) return;
  const me = read();
  forgetSession();
  account.set({ me, status: me ? "ready" : "none", ...(me?.id === account.get().me?.id ? {} : { unread: 0 }) });
});

export function setMe(me: Me | null): void {
  writeJSON(KEY, me);
  account.set({ me, status: me ? "ready" : "none", ...(me ? {} : { unread: 0 }) });
}
export async function loadMe(): Promise<void> {
  try { setMe((await api<{ account: Me }>("GET", "/v1/social/me")).account); } catch (e) {
    if (e instanceof ApiError && e.code === "no_account") setMe(null);
    else if (e instanceof ApiError && e.code === "social_disabled") account.set({ status: "off" });
    else if (!account.get().me) account.set({ status: "error" });
  }
}
/** Makes the account, or renames it. */
export async function saveName(displayName: string): Promise<Me> {
  const { account: me } = await api<{ account: Me }>("PUT", "/v1/social/me", { displayName });
  setMe(me);
  return me;
}
/** Deletes the account and everything it posted, everywhere. */
export async function deleteAccount(): Promise<void> { await api("DELETE", "/v1/social/me"); setMe(null); }
/** Signs this browser out. An account that lives only here can't be opened again afterwards. */
export async function signOut(): Promise<void> { await endSession(); forgetSession(); setMe(null); }
