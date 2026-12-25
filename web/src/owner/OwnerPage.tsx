// The owner's private page: what is waiting, who signed up, and every part of the app. The keys live in this page's
// memory only. Locking the page, or leaving it, unmounts everything that knew them.
import { useCallback, useEffect, useRef, useState, type ReactNode } from "react";
import { flushSync } from "react-dom";
import { APP_NAME } from "../core/brand";
import * as fmt from "../core/format";
import { Button, Icon, IconButton, toast, Toasts } from "../ui";
import { getQueue, getSignUps, look, SECRET, whyLocked, type Part, type Queue, type SignUps as List, type View } from "./api";
import { Closed, KeyForm } from "./bits";
import { APP_PARTS } from "./parts";
import { Reports, waiting, without } from "./Reports";
import { SignUps } from "./SignUps";

interface Opened { keys: Record<Part, string>; signups: View<List>; reports: View<Queue> }

export function OwnerPage() {
  const [opened, setOpened] = useState<Opened | null>(null), [visit, setVisit] = useState(0), was = useRef(false), current = useRef(0);
  /** Forgets everything: what is open, a key typed but not sent yet, and the answer to one still on its way. */
  const lock = useCallback(() => { setVisit(++current.current); setOpened(null); }, []);
  useEffect(() => {
    // A page the browser keeps for its Back button must come back locked.
    const leave = () => flushSync(lock);
    addEventListener("pagehide", leave);
    return () => removeEventListener("pagehide", leave);
  }, [lock]);
  useEffect(() => { if (opened) was.current = true; if (was.current) document.querySelector<HTMLElement>("h1")?.focus(); }, [opened]);
  const open = async (key: string): Promise<string | null> => {
    const mine = current.current, [signups, reports] = await Promise.all([look(() => getSignUps(key)), look(() => getQueue(key))]);
    if (mine !== current.current) return null;
    const why = whyLocked({ signups, reports });
    if (why === null) setOpened({ keys: { signups: key, reports: key }, signups, reports });
    return why;
  };
  return (
    <>
      {opened ? <Inside first={opened} lock={lock} /> : (
        <main className="own-gate">
          <Icon name="lock" size={30} />
          <h1 tabIndex={-1}>Owner's view</h1>
          <p className="muted">Reported posts, your sign-ups and every part of {APP_NAME}, on one private page.</p>
          <KeyForm key={visit} label="Your owner key" button="Open" open={open} hint={<>The {SECRET.signups} or {SECRET.reports} you set on the server. This page never saves it, and forgets it when you lock or leave.</>} />
        </main>
      )}
      <Toasts />
    </>
  );
}

function Inside({ first, lock }: { first: Opened; lock: () => void }) {
  const [keys, setKeys] = useState(first.keys), [signups, setSignups] = useState(first.signups), [reports, setReports] = useState(first.reports), [busy, setBusy] = useState(false);
  const here = useRef(true), decided = useRef(new Map<string, number>());
  useEffect(() => { here.current = true; return () => { here.current = false; }; }, []);

  /** Asks for a part again. What was there stays when only the connection failed. */
  const load = useCallback(async (part: Part, key: string): Promise<View<unknown> | null> => {
    const asked = Date.now(), keep = <T,>(next: View<T>) => (old: View<T>): View<T> => (next.is === "failed" && old.is === "ready" ? old : next);
    let v: View<unknown>;
    if (part === "signups") { const got = await look(() => getSignUps(key)); if (!here.current) return null; setSignups(keep(got)); v = got; }
    else {
      const got = await look(async () => without(await getQueue(key), (k) => (decided.current.get(k) ?? 0) >= asked));
      if (!here.current) return null;
      setReports(keep(got)); v = got;
    }
    return v;
  }, []);
  const refresh = async (only?: Part) => {
    // A part that refused its key would only refuse it again.
    const parts = only ? [only] : ([["signups", signups], ["reports", reports]] as const).filter(([, v]) => v.is !== "refused").map(([p]) => p);
    setBusy(true);
    const got = await Promise.all(parts.map((p) => load(p, keys[p])));
    if (!here.current) return;
    setBusy(false);
    const bad = got.find((v) => v?.is === "failed");
    if (bad?.is === "failed") toast(bad.why); else if (got.every((v) => v?.is !== "refused")) toast("Up to date");
  };
  /** Another key for one part. The part keeps its old state until the new key has worked. */
  const openPart = (part: Part) => async (key: string): Promise<string | null> => {
    const v = part === "signups" ? await look(() => getSignUps(key)) : await look(() => getQueue(key));
    if (!here.current) return null;
    if (v.is === "refused") return "That key isn't right.";
    if (v.is === "failed") return v.why;
    setKeys((k) => ({ ...k, [part]: key }));
    if (part === "signups") setSignups(v as View<List>); else setReports(v as View<Queue>);
    document.getElementById(`${part}-title`)?.focus();
    return null;
  };
  const closed = (part: Part, view: View<unknown>) => view.is !== "ready" && <Closed part={part} view={view} busy={busy} open={openPart(part)} retry={() => void refresh(part)} />;

  return (
    <>
      <a className="skip" href="#main">Skip to content</a>
      <header className="own-top"><div className="own-wide">
        <span className="own-brand"><img src="/icons/icon-180.png" alt="" width={30} height={30} />{APP_NAME}</span>
        <IconButton icon="refresh" label="Get the latest" disabled={busy} aria-busy={busy || undefined} onClick={() => void refresh()} />
        <Button kind="quiet" icon="lock" onClick={lock}>Lock</Button>
      </div></header>
      <div className="own-wide own-page">
        <nav className="own-nav" aria-label="On this page"><a href="#reports">Reports</a><a href="#signups">Sign-ups</a><a href="#app">The app</a></nav>
        <main id="main" tabIndex={-1}>
          <div className="own-lead">
            <h1 tabIndex={-1}>Owner's view</h1>
            <Lead to="#reports" view={reports} words={{ refused: "Reports need their own key", missing: "Reports aren't set up yet", failed: "Reports didn't load" }}>{(q) => {
              const { n, more } = waiting(q);
              return n === 0 ? (more ? "More is waiting for you" : "Nothing is waiting for you") : <><b className="due">{fmt.number(n)}{more && <><span aria-hidden="true">+</span><span className="vh"> or more</span></>}</b> {n === 1 && !more ? "thing is waiting for you" : "things are waiting for you"}</>;
            }}</Lead>
            <Lead to="#signups" view={signups} words={{ refused: "Sign-ups need their own key", missing: "The sign-up list isn't set up yet", failed: "Sign-ups didn't load" }}>{(l) => l.count === 0 ? "Nobody has joined the list yet" : <><b>{fmt.number(l.count)}</b> {l.count === 1 ? "person wants early access" : "people want early access"}</>}</Lead>
          </div>
          <Section id="reports" title="Reports">{closed("reports", reports) || (reports.is === "ready" && <Reports queue={reports.data} secret={keys.reports} decided={decided.current} refused={() => setReports({ is: "refused" })} change={(f) => setReports((v) => (v.is === "ready" ? { is: "ready", data: f(v.data) } : v))} />)}</Section>
          <Section id="signups" title="Sign-ups">{closed("signups", signups) || (signups.is === "ready" && <SignUps list={signups.data} />)}</Section>
          <Section id="app" title="The app">
            <Server />
            <p className="foot muted">Each part opens in a new tab, so this page stays open.</p>
            <ul className="own-parts">{APP_PARTS.map((p) => <li key={p.to}><a href={p.to} target="_blank" rel="noreferrer"><Icon name={p.icon} /><span><b>{p.label}</b><span className="foot muted">{p.about}</span></span><Icon name="external" size={16} /><span className="vh">(opens in a new tab)</span></a></li>)}</ul>
          </Section>
        </main>
      </div>
    </>
  );
}

const Section = ({ id, title, children }: { id: string; title: string; children: ReactNode }) => <section id={id} className="own-section" aria-labelledby={`${id}-title`}><h2 id={`${id}-title`} tabIndex={-1}>{title}</h2>{children}</section>;
function Lead<T>({ to, view, words, children }: { to: string; view: View<T>; words: Record<"refused" | "missing" | "failed", string>; children: (d: T) => ReactNode }) {
  return <p><a href={to}>{view.is === "ready" ? children(view.data) : words[view.is]}<Icon name="fall" size={20} stroke={2.4} /></a></p>;
}

/** Whether the server answers right now, from the address every app asks first. */
function Server() {
  const [state, setState] = useState<"asking" | "yes" | "no">("asking"), here = useRef(true);
  const ask = useCallback(async () => {
    setState("asking");
    const ok = await fetch("/v1/info", { cache: "no-store", credentials: "omit" }).then(async (r) => r.ok && typeof ((await r.json()) as { api?: unknown }).api === "number").catch(() => false);
    if (here.current) setState(ok ? "yes" : "no");
  }, []);
  useEffect(() => { here.current = true; void ask(); return () => { here.current = false; }; }, [ask]);
  return (
    <div className="own-server">
      <p role="status" className={state}><Icon name={state === "yes" ? "check" : state === "no" ? "warn" : "clock"} size={18} stroke={2.4} />{state === "yes" ? "The server is answering." : state === "no" ? "The server isn't answering. Check your connection, then try again." : "Asking the server"}</p>
      <Button kind="plain" disabled={state === "asking"} onClick={() => void ask()}>Check again</Button>
    </div>
  );
}
