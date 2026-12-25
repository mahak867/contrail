import { setHour12 } from "../core/format";
import { createStore, readJSON, writeJSON } from "./store";

export type MapStyle = "globe" | "detailed" | "satellite";
export interface Settings {
  theme: "system" | "light" | "dark";
  /** Miles and miles per hour instead of kilometres. */
  miles: boolean;
  clock: "system" | "12" | "24";
  /** Sample trips were put away; don't bring them back when the list is empty. */
  samplesHidden: boolean;
  /** Feed rules version agreed to on this browser (FeedAgreement.rulesVersion in the app). */
  feedRules: number;
  /** How routes are shown: on the drawn globe, on the flat map with borders, towns and roads, or on satellite pictures. */
  map: MapStyle;
}
const KEY = "contrail.settings";
const DEFAULTS: Settings = { theme: "system", miles: false, clock: "system", samplesHidden: false, feedRules: 0, map: "globe" };
export const settings = createStore<Settings>({ ...DEFAULTS, ...readJSON<Partial<Settings>>(KEY, {}) });

function apply(s: Settings): void {
  setHour12(s.clock === "system" ? undefined : s.clock === "12");
  if (s.theme === "system") delete document.documentElement.dataset.theme;
  else document.documentElement.dataset.theme = s.theme;
  // theme.js reads this one before the first paint.
  try { if (s.theme === "system") localStorage.removeItem("contrail.theme"); else localStorage.setItem("contrail.theme", s.theme); } catch { /* private window */ }
}
apply(settings.get());
// Saved in another tab, or just moved here from the old address (src/move).
addEventListener("storage", (e) => { if (e.key !== KEY && e.key !== null) return; settings.set({ ...DEFAULTS, ...readJSON<Partial<Settings>>(KEY, {}) }); apply(settings.get()); });
export function changeSettings(p: Partial<Settings>): void {
  settings.set(p);
  writeJSON(KEY, settings.get());
  apply(settings.get());
}
