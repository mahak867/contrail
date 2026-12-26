// Moving from contrail.mahakf.xyz (the old name) to keepsky.mahakf.xyz without losing anything.
//
// A browser keeps flights, settings and the sign-in apart for each address. So on its first visit the new address
// opens a hidden page from the old one (move.html, give.ts), which hands over what is saved there. It goes straight
// from page to page inside the browser and never to a server. Both addresses are under mahakf.xyz, so browsers let the
// hidden page see its own storage, and each side answers only the other's exact address. The old copy stays. For a
// while the new address asks again on each visit, for flights an old copy of the app saved there in the meantime.
export const OLD_ADDRESS = "https://contrail.mahakf.xyz";
export const NEW_ADDRESS = "https://keepsky.mahakf.xyz";

/** Copied as they are when the new address has nothing saved under the same name. */
export const COPIED = ["contrail.settings", "contrail.theme", "contrail.sky.airport", "contrail.flightKey", "contrail.syncKey"];
export const FLIGHTS = "contrail.flights";
export const ACCOUNT = "contrail.me";
export const SYNC_KEY = "contrail.syncKey", SYNC_STATE = "contrail.sync";

export type Ask = { move: "ask"; account: boolean } | { move: "signed-in" };
export interface Given {
  move: "given";
  saved: Record<string, string>;
  /** A one-time code that joins the new address to the feed account this browser has; "none" without an account. */
  account: { code: string } | "none" | "failed" | "not-asked";
}
export interface SignedOut { move: "signed-out" }
