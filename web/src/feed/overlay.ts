// Which of the feed's dialogs is open, and the step before a first post, comment, like or follow: agree to the rules
// and pick a name, then carry on with what was tapped.
import { account } from "../store/account";
import { settings } from "../store/settings";
import { createStore } from "../store/store";
import { RULES_VERSION } from "./text";

export type Overlay =
  | { kind: "join"; why: string; then: () => void }
  | { kind: "rules" }
  | { kind: "name" }
  | { kind: "compose" }
  | { kind: "blocked" }
  | { kind: "report"; what: "post" | "comment"; id: string; name: string }
  | { kind: "block"; id: string; name: string; then?: () => void }
  | { kind: "delete"; id: string; then?: () => void };
/** `path`: the screen it was opened on; leaving that screen closes it. */
export const overlay = createStore<{ open: Overlay | null; path: string }>({ open: null, path: "" });
export const open = (o: Overlay): void => overlay.set({ open: o, path: location.pathname });
export const close = (): void => overlay.set({ open: null });

export const hasAgreed = (): boolean => settings.get().feedRules >= RULES_VERSION;
/** Runs `then` now, or once there is a feed account. `rules`: words others will read also need the rules agreed to. */
export function withAccount(why: string, then: () => void, rules = false): void {
  if (account.get().me && (!rules || hasAgreed())) then();
  else open({ kind: "join", why, then });
}
export const compose = (): void => withAccount("post", () => open({ kind: "compose" }), true);
