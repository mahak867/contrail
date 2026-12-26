// The owner's view of the early access list (early-access-list.html). The key stays in this page's memory only.
import "@fontsource-variable/inter/wght.css";
import "@fontsource-variable/nunito/wght.css";
import "../styles/tokens.css";
import "../styles/base.css";
import "../styles/ui.css";
import "./early.css";
import { ApiError, call, sayWhy } from "./api";
import { NAME } from "./brand";
import { priceLabel } from "./prices";

interface Person { email: string; plan: string; price: string | null; currency: string | null; joinedAt: number }
interface List { count: number; plans: { free: number; premium: number }; answers: { price: string | null; currency: string | null; people: number }[]; people: Person[] }
const $ = <T extends HTMLElement>(id: string) => document.getElementById(id) as T;
const make = (tag: string, text: string) => { const e = document.createElement(tag); e.textContent = text; return e; };
const day = (s: number) => new Date(s * 1000).toLocaleString(undefined, { day: "numeric", month: "short", year: "numeric", hour: "numeric", minute: "2-digit" });
const planLabel = (plan: string) => (plan === "premium" ? "Early Premium" : "Free");
let people: Person[] = [];

$("key-form").addEventListener("submit", (e) => {
  e.preventDefault();
  const key = $<HTMLInputElement>("key").value.trim(), error = $("key-error");
  error.textContent = "";
  call("/v1/early/list", { headers: { authorization: `Bearer ${key}` } }).then((l) => show(l as List)).catch((x: unknown) => {
    error.textContent = x instanceof ApiError && x.status === 401 ? "That key isn't right." : x instanceof ApiError && x.status === 404 ? "The list isn't set up on the server yet: add the secret EARLY_LIST_KEY." : sayWhy(x);
    $("key").focus();
  });
});

function show(l: List): void {
  people = l.people;
  $("key-form").hidden = true; $("list").hidden = false;
  $("count").textContent = l.count.toLocaleString(); $("count-label").textContent = l.count === 1 ? "person wants early access" : "people want early access";
  $("plans").textContent = `${l.plans.free.toLocaleString()} for the free version, ${l.plans.premium.toLocaleString()} for Premium at the early price. Nobody has paid anything.`;
  const order = ["high", "mid", "low", "free", null], rows = [...l.answers].sort((a, b) => (a.currency ?? "~").localeCompare(b.currency ?? "~") || order.indexOf(a.price) - order.indexOf(b.price));
  $("answers").replaceChildren(...rows.map((a) => {
    const li = document.createElement("li"), bar = document.createElement("meter");
    bar.max = l.count; bar.value = a.people; bar.setAttribute("aria-hidden", "true");
    li.append(make("span", priceLabel(a.price, a.currency)), bar, make("b", a.people.toLocaleString()));
    return li;
  }));
  $("more").hidden = l.count <= people.length; $("more").textContent = `Showing the newest ${people.length.toLocaleString()}.`;
  $("rows").replaceChildren(...people.map((p) => { const tr = document.createElement("tr"); tr.append(make("td", p.email), make("td", planLabel(p.plan)), make("td", priceLabel(p.price, p.currency)), make("td", day(p.joinedAt))); return tr; }));
  $("count").focus();
}

$("save").addEventListener("click", () => {
  // The server only takes emails that a spreadsheet can't mistake for a formula, and the answers are our own words.
  const csv = ["Email,Version,Would pay a month,Joined", ...people.map((p) => `${p.email},${planLabel(p.plan)},"${priceLabel(p.price, p.currency)}",${new Date(p.joinedAt * 1000).toISOString()}`)].join("\r\n");
  const a = document.createElement("a");
  a.href = URL.createObjectURL(new Blob(["\ufeff", csv], { type: "text/csv" })); a.download = `${NAME.toLowerCase()}-early-access.csv`; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10_000);
});
