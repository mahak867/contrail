// The launch page (early-access.html): joining the list, the price question and removing an email. Plain
// scripts, so the page stays small for someone arriving from a post. The server side is backend/src/early.ts.
import { ApiError, post, sayWhy } from "./api";
import { EARLY_OFF } from "./brand";
import { PRICES, type Currency } from "./prices";

const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const joinForm = $<HTMLFormElement>("join-form"), priceForm = $<HTMLFormElement>("price-form"), removeForm = $<HTMLFormElement>("remove-form");
let joinedAs = "", joinedPlan: "free" | "premium" = "free";

/** Runs a form's request once at a time, with the button saying so, and puts what went wrong under the field. */
function send(form: HTMLFormElement, error: HTMLElement, field: HTMLInputElement | null, work: () => Promise<void>): void {
  const button = form.querySelector<HTMLButtonElement>('button[type="submit"]')!;
  if (button.disabled) return;
  error.textContent = ""; field?.removeAttribute("aria-invalid");
  const says = button.textContent; button.disabled = true; button.textContent = "Sending…"; form.setAttribute("aria-busy", "true");
  work().catch((e: unknown) => {
    error.textContent = sayWhy(e);
    if (field && e instanceof ApiError && e.code === "bad_email") field.setAttribute("aria-invalid", "true");
    field?.focus();
  }).finally(() => { button.disabled = false; button.textContent = says; form.removeAttribute("aria-busy"); });
}
/** The window after joining, for the version someone picked. */
function showJoined(plan: "free" | "premium"): void {
  joinedPlan = plan; const premium = plan === "premium";
  $("joined-title").textContent = premium ? "You're on the early Premium list" : "You're on the list";
  $("joined-text").textContent = premium ? `We'll email you when Premium opens. Your first year is ${EARLY_OFF}% off the standard price, which isn't set yet. After that you'd pay the standard price. You pay nothing now, and only then if you still want it.` : $("joined-text").dataset.free!;
  $("switch").hidden = premium; showPrices(priceForm.dataset.currency as Currency);
  joinForm.hidden = true; $("joined").hidden = false; $("joined-title").focus();
}
$("joined-text").dataset.free = $("joined-text").textContent!;
function emailIn(input: HTMLInputElement): string {
  const v = input.value.trim();
  if (!v || !input.validity.valid) throw new ApiError(400, "bad_email");
  return v;
}

joinForm.addEventListener("submit", (e) => {
  e.preventDefault();
  const input = $<HTMLInputElement>("email");
  send(joinForm, $("join-error"), input, async () => {
    const email = emailIn(input);
    const plan = new FormData(joinForm).get("plan") === "premium" ? "premium" : "free";
    await post("/v1/early", { email, plan, nickname: (joinForm.elements.namedItem("zq") as HTMLInputElement).value });
    joinedAs = email; showJoined(plan);
  });
});
$("go-premium").addEventListener("click", (e) => {
  const button = e.currentTarget as HTMLButtonElement, email = joinedAs; if (button.disabled) return;
  $("switch-error").textContent = ""; button.disabled = true;
  // Closed or removed meanwhile: the answer is for someone who is no longer on the list here.
  post("/v1/early", { email, plan: "premium" }).then(() => { if (joinedAs === email) showJoined("premium"); }, (x: unknown) => { $("switch-error").textContent = sayWhy(x); button.focus(); }).finally(() => { button.disabled = false; });
});

function showPrices(currency: Currency): void {
  for (const b of priceForm.querySelectorAll<HTMLButtonElement>("[data-currency]")) b.setAttribute("aria-pressed", String(b.dataset.currency === currency));
  const picked = priceForm.querySelector<HTMLInputElement>("input:checked")?.value;
  $("prices").replaceChildren(...PRICES[currency].filter(([value]) => value !== "free" || joinedPlan === "free").map(([value, label]) => {
    const l = document.createElement("label"), i = document.createElement("input");
    i.type = "radio"; i.name = "price"; i.value = value; i.required = true; i.checked = value === picked;
    l.append(i, label);
    return l;
  }));
  priceForm.dataset.currency = currency;
}
showPrices(/^Asia\/(Kolkata|Calcutta)$/.test(Intl.DateTimeFormat().resolvedOptions().timeZone) ? "INR" : "USD");
priceForm.addEventListener("click", (e) => { const c = (e.target as HTMLElement).dataset.currency; if (c === "INR" || c === "USD") showPrices(c); });
priceForm.addEventListener("submit", (e) => {
  e.preventDefault();
  send(priceForm, $("price-error"), null, async () => {
    const price = new FormData(priceForm).get("price");
    await post("/v1/early", { email: joinedAs, price, currency: priceForm.dataset.currency });
    priceForm.hidden = true; $("price-thanks").hidden = false; $("price-thanks").focus();
  });
});

removeForm.addEventListener("submit", (e) => {
  e.preventDefault();
  const input = $<HTMLInputElement>("remove-email");
  $("remove-done").textContent = "";
  send(removeForm, $("remove-error"), input, async () => {
    const email = emailIn(input);
    await post("/v1/early/remove", { email });
    input.value = "";
    // Removed means removed: the window behind "Early access" goes back to its start, so a late answer to the price
    // question can't put the email back.
    if (joinedAs.toLowerCase() === email.toLowerCase()) { joinedAs = ""; joinedPlan = "free"; joinForm.reset(); showPrices(priceForm.dataset.currency as Currency); priceForm.reset(); joinForm.hidden = priceForm.hidden = false; $("joined").hidden = $("price-thanks").hidden = true; }
    $("remove-done").textContent = "Done. If that email was on the list, it's gone now.";
  });
});

// Before this script is here a press would only reload the page, so the buttons wait for it.
for (const b of document.querySelectorAll<HTMLButtonElement>("#join-form [type=submit], #remove-form [type=submit]")) b.disabled = false;
