import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Plan } from "../src/premium/plan";
import PremiumPage, { planWords } from "../src/premium/PremiumPage";
import { Toasts } from "../src/ui";

const mode = vi.hoisted(() => ({ PREVIEW: false }));
vi.mock("../src/app/preview", () => mode);

const base = { enabled: true, plan: "free", features: [], state: "none", source: null, period: null, expiresAt: null, renews: false, offlineUntil: null, badge: false, test: false } as Plan;
let answers: Record<string, { status?: number; body: unknown }>;
beforeEach(() => {
  answers = { "/session": { body: {} }, "/v1/plan": { body: base }, "/v1/plan/offers": { body: { offers: [] } }, "/v1/plan/account": { body: {} } };
  vi.stubGlobal("fetch", vi.fn(async (url: string) => { const a = answers[url] ?? { status: 404, body: { error: "not_found" } }; return new Response(JSON.stringify(a.body), { status: a.status ?? 200 }); }));
  dialogPolyfill();
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });
function dialogPolyfill() { HTMLDialogElement.prototype.showModal ??= function () { this.open = true; }; HTMLDialogElement.prototype.close ??= function () { this.open = false; }; }
const show = () => render(<><PremiumPage /><Toasts /></>);

describe("the plan in words", () => {
  it("says a held plan is off and may still be charged, and tells an unknown state by the plan alone", () => {
    expect(planWords({ ...base, state: "on_hold" })).toMatch(/off.*may still be taken/); expect(planWords({ ...base, plan: "premium", state: "active", renews: true, expiresAt: 1829600000000 })).toMatch(/^Renews on/);
    expect(planWords({ ...base, state: "something_new" } as unknown as Plan)).toBe("Premium isn't active on this account."); expect(planWords({ ...base, plan: "premium", state: "something_new" } as unknown as Plan)).toBe("Active.");
  });
});
describe("the Premium page", () => {
  it("offers no price when nothing is for sale", async () => { show(); expect(await screen.findByText("Premium can't be bought on the web yet.")).toBeTruthy(); expect(screen.queryByText("Choose a plan")).toBeNull(); });
  it("shows no price in the preview, whatever the server offers", async () => {
    mode.PREVIEW = true; answers["/v1/plan/offers"] = { body: { offers: [{ provider: "stripe", period: "yearly", amount: 100, currency: "USD" }] } };
    show(); expect(await screen.findByText("Nothing is for sale in this preview.")).toBeTruthy(); expect(screen.queryByText(/Continue with/)).toBeNull(); mode.PREVIEW = false;
  });
  it("explains an older plan that a phone store may still charge", async () => {
    answers["/v1/plan/offers"] = { body: { offers: [{ provider: "stripe", period: "yearly", amount: 100, currency: "USD" }] } }; answers["/v1/plan/checkout"] = { status: 409, body: { error: "payment_waiting" } };
    show(); fireEvent.click(await screen.findByRole("button", { name: "Continue with Stripe" })); expect(await screen.findByText("Cancel your older plan first.")).toBeTruthy();
  });
  it("never says cancelled when the payment company didn't confirm", async () => {
    answers["/v1/plan"] = { body: { ...base, state: "on_hold", source: "razorpay", period: "yearly" } }; answers["/v1/plan/manage"] = { body: { url: null, canCancel: true } }; answers["/v1/plan/cancel"] = { status: 502, body: { error: "provider_unavailable" } };
    show(); fireEvent.click(await screen.findByRole("button", { name: "Manage or cancel" })); fireEvent.click(await screen.findByRole("button", { name: "Cancel the plan" }));
    expect(await screen.findByText("Your plan isn't cancelled yet.")).toBeTruthy(); expect(screen.queryByText("Your plan is cancelled")).toBeNull();
    answers["/v1/plan/cancel"] = { body: {} }; answers["/v1/plan"] = { body: { ...base, state: "expired", source: "razorpay" } };
    fireEvent.click(screen.getByRole("button", { name: "Try again" })); expect(await screen.findByText("Your plan has ended.")).toBeTruthy(); expect(screen.queryByText("Your plan isn't cancelled yet.")).toBeNull();
  });
});
