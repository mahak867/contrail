// The feed's dialogs. Every feed screen renders <Overlays /> once; what is open is in overlay.ts.
import { useEffect, useRef, useState, type FormEvent } from "react";
import { go, usePath } from "../app/router";
import { account, saveName } from "../store/account";
import { changeSettings, settings } from "../store/settings";
import { useStore } from "../store/store";
import { Button, Confirm, Dialog, Field, Icon, toast, type IconName } from "../ui";
import { Composer } from "./Composer";
import { close, overlay } from "./overlay";
import { FailureLine, PersonRow, RowsSkeleton } from "./parts";
import { problem, type Problem } from "./problems";
import { call } from "./request";
import { block, deletePost, unblock } from "./store";
import { length, MAX_NOTE, okName, REASONS, RULES_VERSION, tidy } from "./text";
import type { ReportReason } from "./types";

// In your own copy, change this to your own address (docs/BUILD-YOUR-OWN.md); it matches AppLinks.contactEmail on iOS.
const CONTACT = "mailto:contrail@mahakf.xyz?subject=Flight%20feed%3A%20a%20problem";
// The same rules as the phone app (FeedAgreement.swift), with the web's way of reporting.
const RULES: { icon: IconName; text: string }[] = [
  { icon: "image", text: "Post your own photos from your own flights." },
  { icon: "block", text: "No hate, harassment, threats, nudity, violence or spam, and no other people's personal details, boarding passes or booking codes." },
  { icon: "warn", text: "There is zero tolerance for objectionable content and abusive users. Posts and comments that break these rules are removed, and the accounts that post them are banned, usually within 24 hours of a report." },
  { icon: "flag", text: "Report a post or a comment from its ••• menu. Block anyone you don't want to see: you won't see their posts or comments, and they won't see yours." },
];
const Rules = () => (
  <>
    <ul className="feed-rules">{RULES.map((r) => <li key={r.icon}><Icon name={r.icon} size={22} /><span>{r.text}</span></li>)}</ul>
    <a href={CONTACT}>Contact or report a problem</a>
  </>
);

function NameForm({ save, onDone }: { save: string; onDone: () => void }) {
  const me = useStore(account, (s) => s.me), [name, setName] = useState(me?.displayName ?? ""), [busy, setBusy] = useState(false), [error, setError] = useState<string>();
  const ref = useRef<HTMLInputElement>(null);
  useEffect(() => ref.current?.focus(), []);
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!okName(name)) { setError("Names are 2 to 30 characters."); return; }
    setBusy(true); setError(undefined);
    try { await saveName(tidy(name)); } catch (x) { setError(problem(x).text); setBusy(false); return; }
    onDone();
  };
  return (
    <form className="stack" onSubmit={(e) => void submit(e)}>
      <Field label="Display name" error={error} hint="This is all other people see. There is nothing to sign up for: the account lives in this browser.">
        {(p) => <input {...p} ref={ref} className="input" value={name} maxLength={60} autoComplete="nickname" enterKeyHint="done" onChange={(e) => { setName(e.target.value); setError(undefined); }} />}
      </Field>
      <Button type="submit" busy={busy} disabled={!name.trim()}>{save}</Button>
    </form>
  );
}
/** The step before a first post, comment, like or follow. */
function Join({ why, then }: { why: string; then: () => void }) {
  const agreed = useStore(settings, (s) => s.feedRules >= RULES_VERSION), me = useStore(account, (s) => s.me);
  const done = () => { close(); then(); };
  if (!agreed) return (
    <Dialog title="Flight feed rules" onClose={close}>
      <Rules />
      <p className="hint">By choosing I agree, you accept these rules. Everyone on the feed can see what you post.</p>
      <Button onClick={() => { changeSettings({ feedRules: RULES_VERSION }); if (me) done(); }}>I agree</Button>
    </Dialog>
  );
  return (
    <Dialog title={`Pick a name to ${why}`} onClose={close}>
      <NameForm save="Continue" onDone={done} />
      <div className="feed-or"><span>or</span></div>
      <Button kind="quiet" icon="phone" onClick={() => { close(); go("/link"); }}>I already use Contrail on my phone</Button>
    </Dialog>
  );
}

function Report({ what, id, name }: { what: "post" | "comment"; id: string; name: string }) {
  const [reason, setReason] = useState<ReportReason | null>(null), [note, setNote] = useState(""), [busy, setBusy] = useState(false), [error, setError] = useState<string>();
  const submit = async (e: FormEvent) => {
    e.preventDefault();
    if (!reason) return;
    setBusy(true); setError(undefined);
    try {
      await call("POST", "/reports", { kind: what, id, reason, ...(tidy(note) ? { note: tidy(note) } : {}) });
      close();
      toast(`Thanks. ${what === "post" ? "Posts" : "Comments"} reported by several people are hidden until they're checked.`);
    } catch (x) { setError(problem(x).text); setBusy(false); }
  };
  return (
    <Dialog title={`Report this ${what}`} onClose={close}>
      <form className="stack" onSubmit={(e) => void submit(e)}>
        <fieldset className="feed-reasons"><legend className="muted foot">What is wrong with {name}'s {what}? They won't know who reported it.</legend>
          {REASONS.map((r) => <label key={r.id}><input type="radio" name="reason" value={r.id} checked={reason === r.id} onChange={() => setReason(r.id)} /><span>{r.label}</span></label>)}
        </fieldset>
        <Field label="Anything to add (optional)" error={length(tidy(note)) > MAX_NOTE ? `At most ${MAX_NOTE} characters.` : error}>{(p) => <textarea {...p} className="input" rows={2} value={note} onChange={(e) => setNote(e.target.value)} />}</Field>
        <Button type="submit" busy={busy} disabled={!reason || length(tidy(note)) > MAX_NOTE}>Send report</Button>
      </form>
    </Dialog>
  );
}

function Blocked() {
  const [list, setList] = useState<{ id: string; displayName: string }[] | null>(null), [bad, setBad] = useState<Problem | null>(null);
  const load = () => { setBad(null); call<{ accounts: { id: string; displayName: string }[] }>("GET", "/blocks").then((r) => setList(r.accounts), (e) => setBad(problem(e))); };
  useEffect(load, []);
  return (
    <Dialog title="Blocked people" onClose={close}>
      {bad ? <FailureLine problem={bad} retry={load} /> : !list ? <RowsSkeleton rows={3} label="Loading" /> : !list.length ? <p className="muted">You haven't blocked anyone. When you do, you can undo it here.</p>
        : <ul className="feed-people">{list.map((p) => <PersonRow key={p.id} id={p.id} name={p.displayName} onOpen={close} end={<Button small kind="quiet" aria-label={`Unblock ${p.displayName}`} onClick={() => void unblock(p.id, p.displayName).then((ok) => { if (ok) setList((l) => l!.filter((x) => x.id !== p.id)); })}>Unblock</Button>} />)}</ul>}
    </Dialog>
  );
}

export function Overlays() {
  const { open: o, path } = useStore(overlay, (s) => s), here = usePath();
  if (!o || path !== here) return null;
  switch (o.kind) {
    case "join": return <Join why={o.why} then={o.then} />;
    case "rules": return <Dialog title="Flight feed rules" onClose={close}><Rules /></Dialog>;
    case "name": return <Dialog title="Your name on the feed" onClose={close}><NameForm save="Save" onDone={() => { close(); toast("Name saved."); }} /></Dialog>;
    case "compose": return <Composer />;
    case "blocked": return <Blocked />;
    case "report": return <Report what={o.what} id={o.id} name={o.name} />;
    case "block": return <Confirm title={`Block ${o.name}?`} body="You won't see their posts or comments, and they won't see yours. You can unblock them from the feed's account menu." yes="Block" onClose={close} onYes={() => void block(o.id, o.name).then((ok) => { if (ok) o.then?.(); })} />;
    case "delete": return <Confirm title="Delete this post?" body="The photo, likes and comments go too. This can't be undone." yes="Delete" onClose={close} onYes={() => void deletePost(o.id).then((ok) => { if (ok) o.then?.(); })} />;
  }
}
