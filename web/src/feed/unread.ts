// How many new things wait in Activity, for the badge beside Feed. One small read, at most every two minutes, only
// while the page is showing and only for someone with a feed account. Loaded with the app, so it stays this small.
import { account } from "../store/account";
import { call } from "./request";

let asked = 0;
export async function checkUnread(force = false): Promise<void> {
  if (document.hidden || !account.get().me || (!force && Date.now() - asked < 120_000)) return;
  asked = Date.now();
  // The badge is a nicety: when it can't be read, the last count stays.
  try { const r = await call<{ unread: number; more: boolean }>("GET", "/activity/unread"); account.set({ unread: r.more ? 100 : r.unread }); } catch { /* next time */ }
}
