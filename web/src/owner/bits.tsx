// Small pieces both halves of the owner's page use.
import { useState, type FormEvent, type ReactNode } from "react";
import { longTime, shortTime } from "../feed/text";
import { Button, Field, Notice, useNow } from "../ui";
import { SECRET, type Part, type View } from "./api";

export function When({ at }: { at: number }) {
  const now = useNow(60) * 1000;
  return <time className="foot muted" dateTime={new Date(at).toISOString()} title={new Date(at).toLocaleString()}><span aria-hidden="true">{shortTime(at, now)}</span><span className="vh">{longTime(at, now)}</span></time>;
}

/** A key typed into this page. The field forgets it as soon as it has been used. */
export function KeyForm({ label, hint, button, open }: { label: string; hint: ReactNode; button: string; /** Resolves to why it didn't open, or null. */ open: (key: string) => Promise<string | null> }) {
  const [key, setKey] = useState(""), [busy, setBusy] = useState(false), [error, setError] = useState<string>();
  const submit = async (e: FormEvent<HTMLFormElement>) => {
    e.preventDefault();
    const box = e.currentTarget.querySelector("input");
    if (busy) return;
    if (!key.trim()) { setError("Type your key first."); box?.focus(); return; }
    setBusy(true); setError(undefined);
    const why = await open(key.trim());
    if (why === null) return;
    setBusy(false); setError(why); box?.focus();
  };
  return (
    <form className="own-key" onSubmit={(e) => void submit(e)} noValidate>
      <Field label={label} hint={hint} error={error}>{(p) => <input {...p} className="input" type="password" autoComplete="off" autoCapitalize="none" spellCheck={false} value={key} onChange={(e) => setKey(e.target.value)} />}</Field>
      <Button type="submit" busy={busy}>{busy ? "Checking" : button}</Button>
    </form>
  );
}

const WORDS: Record<Part, { label: string; button: string; refused: string; missing: string }> = {
  signups: { label: "Your sign-up list key", button: "Open the sign-ups", refused: "This key doesn't open the sign-ups. They have a key of their own.", missing: "The sign-up list isn't set up on the server yet." },
  reports: { label: "Your reports key", button: "Open the reports", refused: "This key doesn't open the reports. They have a key of their own.", missing: "Reports aren't set up on the server yet." },
};
/** What stands in a part's place while it isn't open: what is missing, and the way on. */
export function Closed({ part, view, busy, open, retry }: { part: Part; view: Exclude<View<unknown>, { is: "ready" }>; busy: boolean; open: (key: string) => Promise<string | null>; retry: () => void }) {
  const w = WORDS[part], again = <Button kind="quiet" busy={busy} onClick={retry}>{busy ? "Checking" : "Check again"}</Button>;
  if (view.is === "refused") return <div className="stack"><p>{w.refused}</p><KeyForm label={w.label} button={w.button} open={open} hint={`The ${SECRET[part]} you set on the server.`} /></div>;
  if (view.is === "missing") return <Notice icon="key" action={again}><b>{w.missing}</b> In Cloudflare, add the secret {SECRET[part]} to the server, 32 characters or longer.</Notice>;
  return <Notice icon="warn" tone="warn" action={again}><span role="alert">{view.why}</span></Notice>;
}
