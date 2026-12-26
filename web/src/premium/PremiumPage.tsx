// What Premium adds, what this account has, and buying it on the web. The server decides everything: this page sends
// the browser to the payment company's own page and then asks the server until the plan shows.
import { useCallback, useEffect, useRef, useState } from "react";
import { PREVIEW } from "../app/preview";
import { go, Link, useQuery, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { api, ApiError, explain } from "../data/api";
import { Button, Card, Confirm, Empty, Icon, Notice, Segmented, Skeleton, toast } from "../ui";
import { loadPlan, usePlan, type Feature, type Plan } from "./plan";
import "./premium.css";

export interface Offer { provider: "stripe" | "razorpay"; period: "monthly" | "yearly"; amount: number; currency: string }
const GAINS: { id: Feature; title: string; body: string }[] = [
  { id: "early_warnings", title: "Early delay warnings", body: "The delay forecast with its reasons, before the airline says so." },
  { id: "plane_history", title: "Your plane's day", body: "The plane's earlier flights, and how often this flight is on time." },
  { id: "full_replays", title: "Every replay", body: "Replay all your recorded flights in the phone app, not only the latest." },
  { id: "detailed_stats", title: "Detailed statistics", body: "Delays, aircraft, routes and monthly charts in your passport." },
  { id: "compare_friends", title: "Compare with friends", body: "See your distance, flights, countries and airports beside a friend's. Your friend needs no Premium to say yes." },
  { id: "feed_extras", title: "Feed extras", body: "A Premium mark beside your name, if you want it, and more posts a day." },
];
const PAYS = { stripe: "Stripe", razorpay: "Razorpay" };
/** "₹999.00". Amounts come in the currency's smallest unit; a few currencies have none. */
export function price(o: Offer): string {
  const f = new Intl.NumberFormat(undefined, { style: "currency", currency: o.currency }), digits = f.resolvedOptions().maximumFractionDigits ?? 2;
  return f.format(o.amount / 10 ** digits);
}
/** Only a real payment page over https is ever opened. */
export function safeCheckout(url: string): string | null {
  try { const u = new URL(url); return u.protocol === "https:" && !u.username && /(^|\.)(stripe\.com|razorpay\.com|rzp\.io)$/.test(u.hostname) ? u.href : null; } catch { return null; }
}

export default function PremiumPage() {
  useScreen("Premium");
  const plan = usePlan(), q = useQuery(), [asked, setAsked] = useState(false), [waiting, setWaiting] = useState(false), stop = useRef(false);
  /** Asks every 2 seconds for up to a minute, as the payment company's own redirect proves nothing. */
  const wait = useCallback(async () => {
    setWaiting(true); stop.current = false;
    for (let i = 0; i < 30 && !stop.current; i++) {
      if ((await loadPlan(true)).plan === "premium") { toast("You have Premium"); break; }
      await new Promise((r) => setTimeout(r, 2000));
    }
    setWaiting(false);
  }, []);
  useEffect(() => {
    void loadPlan(true).then(() => setAsked(true));
    if (q.get("plan") === "done") { go("/premium", true); void wait(); } else if (q.get("plan") === "cancelled") { go("/premium", true); toast("Nothing was charged"); }
    return () => { stop.current = true; };
  }, []);

  return (
    <div className="page"><div className="page-inner">
      <header className="page-head"><h1>Premium</h1></header>
      {!asked && !plan.enabled ? <><Skeleton h={180} r={18} /><Skeleton h={220} r={18} /></> : !plan.enabled ? (
        <Empty icon="star" title="Everything is open right now" actions={<Button onClick={() => go("/")}>Back to your flights</Button>}>Premium isn't on sale yet, so every feature is free to use.</Empty>
      ) : (
        <>
          <section className="pr-hero on-dark"><Icon name="star" size={30} /><h2>{plan.plan === "premium" ? "You have Premium" : "More from every flight"}</h2><p>{plan.plan === "premium" ? "On every device linked to this account." : "Flight status, alerts, connections and the feed stay free. Premium adds the detail."}</p></section>
          {plan.test && <Notice icon="info" tone="warn">Test mode: no real money moves.</Notice>}
          <Card title="What it adds"><ul className="pr-gains">{GAINS.map((g) => <li key={g.id} className={q.get("for") === g.id ? "asked" : undefined}><Icon name="check" size={18} stroke={2.6} /><span><b>{g.title}</b><span className="foot muted">{g.body}</span></span></li>)}</ul></Card>
          {plan.plan === "premium" || (plan.state !== "none" && plan.source) ? <Current plan={plan} /> : null}
          {plan.plan === "free" && (PREVIEW ? <Notice>Nothing is for sale in this preview.</Notice> : waiting ? <Card><div role="status"><b>Waiting for the payment</b><p className="foot muted">Finish on the payment page. This page notices by itself.</p></div><Button kind="quiet" onClick={() => { stop.current = true; setWaiting(false); }}>Stop waiting</Button></Card> : <Buy onOpened={() => void wait()} />)}
          <p className="foot muted">Bought Premium on your phone? <Link to="/link">Link this browser</Link> to the same account and it's here too.</p>
        </>
      )}
    </div></div>
  );
}

function Buy({ onOpened }: { onOpened: () => void }) {
  const [offers, setOffers] = useState<Offer[] | null>(null), [problem, setProblem] = useState<string | null>(null), [period, setPeriod] = useState<Offer["period"]>("yearly"), [busy, setBusy] = useState<string | null>(null), [blocked, setBlocked] = useState(false);
  const load = useCallback(() => { setProblem(null); api<{ offers: Offer[] }>("GET", "/v1/plan/offers").then((r) => { setOffers(r.offers); if (r.offers.length && !r.offers.some((o) => o.period === "yearly")) setPeriod("monthly"); }).catch((e) => setProblem(explain(e))); }, []);
  useEffect(load, [load]);
  if (problem) return <Notice icon="warn" tone="warn" action={<Button kind="plain" small onClick={load}>Try again</Button>}>Prices couldn't be loaded. {problem}</Notice>;
  if (!offers) return <Skeleton h={150} r={18} />;
  if (!offers.length) return <Notice>Premium can't be bought on the web yet.</Notice>;
  const buy = async (o: Offer) => {
    setBusy(o.provider);
    // Razorpay's page has no way back, so it opens beside this one. The tab opens now, inside the tap, or the browser blocks it.
    const tab = o.provider === "razorpay" ? window.open("about:blank", "_blank") : null;
    try {
      await api("POST", "/v1/plan/account");
      const url = safeCheckout((await api<{ url: string }>("POST", "/v1/plan/checkout", { provider: o.provider, period: o.period })).url);
      if (!url) throw new ApiError(502, "bad_checkout");
      if (tab) { tab.opener = null; tab.location.href = url; onOpened(); } else location.assign(url);
    } catch (e) {
      tab?.close();
      if (e instanceof ApiError && e.code === "already_premium") { await loadPlan(true); toast("This account already has Premium"); }
      else if (e instanceof ApiError && e.code === "payment_waiting") setBlocked(true);
      else toast(e instanceof ApiError && e.status === 502 ? "The payment company didn't answer. Nothing was charged." : explain(e));
    } finally { setBusy(null); }
  };
  const now = offers.filter((o) => o.period === period), both = new Set(offers.map((o) => o.period)).size > 1;
  return (
    <Card title="Choose a plan">
      {blocked && <div role="alert"><Notice icon="warn" tone="warn"><b>Cancel your older plan first.</b> A payment for it on your phone didn't go through and may still be taken. Cancel it in the App Store or Google Play, then come back. Nothing was charged here.</Notice></div>}
      {both && <Segmented label="How often you pay" value={period} onChange={setPeriod} options={[{ id: "yearly", label: "Yearly" }, { id: "monthly", label: "Monthly" }]} />}
      {now.map((o) => <div key={o.provider} className="pr-offer"><div><b className="pr-price">{price(o)}</b> <span className="muted">a {period === "yearly" ? "year" : "month"}</span></div><Button busy={busy === o.provider} disabled={busy !== null} onClick={() => void buy(o)}>Continue with {PAYS[o.provider]}</Button></div>)}
      <p className="foot muted">Renews every {period === "yearly" ? "year" : "month"} until you cancel, which you can do here. You pay on the payment company's own page, and Keepsky never sees your card.</p>
    </Card>
  );
}

const STORE: Record<string, string> = { apple: "the App Store", google: "Google Play", stripe: "Stripe", razorpay: "Razorpay" };
/** What the plan's state means, in words. A state this version doesn't know is told by the plan alone. */
export function planWords(plan: Plan): string {
  const ends = plan.expiresAt ? fmt.dayYear(plan.expiresAt / 1000) : null;
  switch (plan.state) {
    case "grace": return "The last payment didn't go through. Premium stays on for now; fix the payment to keep it.";
    case "on_hold": return "Premium is off because the last payment didn't go through. It may still be taken, so fix the payment or cancel the plan.";
    case "cancelled": return `Cancelled. Premium stays on until ${ends ?? "the end of what you paid for"}.`;
    case "paused": return "Your plan is paused.";
    case "expired": return "Your plan has ended.";
    case "refunded": return "This plan was refunded.";
    default: return plan.plan !== "premium" ? "Premium isn't active on this account." : plan.renews ? `Renews on ${ends ?? "its next date"}.` : ends ? `Ends on ${ends}.` : "Active.";
  }
}
function Current({ plan }: { plan: Plan }) {
  const [asking, setAsking] = useState(false), [stuck, setStuck] = useState(false), unpaid = plan.state === "grace" || plan.state === "on_hold", [busy, setBusy] = useState(false), ends = plan.expiresAt ? fmt.dayYear(plan.expiresAt / 1000) : null;
  const manage = async () => {
    setBusy(true);
    try { const r = await api<{ url: string | null; canCancel: boolean }>("POST", "/v1/plan/manage"); if (r.url && /^https:\/\//.test(r.url)) location.assign(r.url); else if (r.canCancel) setAsking(true); } catch (e) { toast(explain(e)); } finally { setBusy(false); }
  };
  const cancel = async () => {
    setBusy(true); setStuck(false);
    try { await api("POST", "/v1/plan/cancel"); await loadPlan(true); toast(unpaid ? "Your plan is cancelled" : "Your plan won't renew"); } catch (e) {
      if (e instanceof ApiError && e.status === 502) setStuck(true); else toast(e instanceof ApiError && e.code === "managed_by_store" ? `Cancel this plan in ${STORE[plan.source ?? ""] ?? "the store you bought it in"}.` : explain(e));
    } finally { setBusy(false); }
  };
  const badge = async (show: boolean) => { try { await api("PUT", "/v1/plan/badge", { show }); await loadPlan(true); } catch (e) { toast(explain(e)); } };
  return (
    <Card title="Your plan"><p>{planWords(plan)}</p><p className="foot muted">{plan.period === "yearly" ? "Yearly" : plan.period === "monthly" ? "Monthly" : "Premium"}, through {STORE[plan.source ?? ""] ?? "Keepsky"}.</p>
      {stuck && <div role="alert"><Notice icon="warn" tone="warn" action={<Button kind="plain" small busy={busy} onClick={() => void cancel()}>Try again</Button>}><b>Your plan isn't cancelled yet.</b> The payment company didn't confirm it.</Notice></div>}
      <div className="row" style={{ flexWrap: "wrap" }}>{(plan.renews || unpaid) && <Button kind="quiet" small busy={busy} onClick={() => void manage()}>Manage or cancel</Button>}
        {plan.plan === "premium" && <Button kind="quiet" small onClick={() => void badge(!plan.badge)}>{plan.badge ? "Hide the mark in the feed" : "Show the mark in the feed"}</Button>}</div>
      {asking && <Confirm title={unpaid ? "Cancel your plan?" : "Stop renewing?"} body={unpaid ? "It ends right away, because the last payment didn't go through." : `Premium stays on until ${ends ?? "the end of what you paid for"}. You won't be charged again.`} yes={unpaid ? "Cancel the plan" : "Stop renewing"} onYes={() => void cancel()} onClose={() => setAsking(false)} />}
    </Card>
  );
}
