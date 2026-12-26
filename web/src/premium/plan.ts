// What this account's plan unlocks, as the server says (contract: docs for GET /v1/plan). While plans are off on the
// server everything is open and no price or lock shows anywhere. An error never locks anything.
import { api } from "../data/api";
import { account } from "../store/account";
import { createStore, readJSON, useStore, writeJSON } from "../store/store";

export const FEATURES = ["early_warnings", "plane_history", "full_replays", "detailed_stats", "feed_extras", "compare_friends"] as const;
export type Feature = (typeof FEATURES)[number];
export interface Plan {
  enabled: boolean;
  plan: "free" | "premium";
  features: string[];
  state: "none" | "active" | "grace" | "cancelled" | "on_hold" | "paused" | "expired" | "refunded";
  source: "apple" | "google" | "stripe" | "razorpay" | null;
  period: "monthly" | "yearly" | null;
  expiresAt: number | null;
  renews: boolean;
  offlineUntil: number | null;
  badge: boolean;
  test: boolean;
}
const OFF: Plan = { enabled: false, plan: "free", features: [...FEATURES], state: "none", source: null, period: null, expiresAt: null, renews: false, offlineUntil: null, badge: false, test: false };
const KEY = "contrail.plan";
const FREE = (p: Plan): Plan => ({ ...p, plan: "free", features: [], state: "none", badge: false });

/** The saved answer, or free once it is too old to trust without the server (`offlineUntil`). */
export function effective(p: Plan, ms = Date.now()): Plan {
  return p.enabled && p.plan === "premium" && p.offlineUntil !== null && ms > p.offlineUntil ? FREE(p) : p;
}
function read(): Plan { const p = { ...OFF, ...readJSON<Partial<Plan>>(KEY, {}) }; return Array.isArray(p.features) ? p : OFF; }
export const plan = createStore<{ plan: Plan; asked: number }>({ plan: effective(read()), asked: 0 });

/** Asks the server at most once an hour unless forced (after a purchase, or on the Premium page). */
export async function loadPlan(force = false): Promise<Plan> {
  if (!force && Date.now() - plan.get().asked < 3600_000) return plan.get().plan;
  plan.set({ asked: Date.now() });
  try {
    const p = { ...OFF, ...(await api<Partial<Plan>>("GET", "/v1/plan")) };
    writeJSON(KEY, p);
    plan.set({ plan: p });
  } catch {
    // Offline, busy, or a server from before plans: keep the last answer while it is still good.
    plan.set((s) => ({ plan: effective(s.plan) }));
  }
  return plan.get().plan;
}
// A plan belongs to an account: signing out or changing accounts puts it away until the server says what the next one has.
let who = account.get().me?.id;
account.subscribe(() => {
  const id = account.get().me?.id;
  if (id === who) return;
  who = id;
  plan.set((s) => ({ plan: FREE(s.plan) }));
  try { localStorage.removeItem(KEY); } catch { /* private window */ }
  void loadPlan(true);
});
export const usePlan = (): Plan => useStore(plan, (s) => s.plan);
/** True when the feature may be shown. Screens hide it or show <Locked> otherwise. */
export const useFeature = (f: Feature): boolean => useStore(plan, (s) => !s.plan.enabled || s.plan.features.includes(f));
