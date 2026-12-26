// Ways to connect: a code to scan, a link to send, or a code to type. Nobody is added until the owner says yes.
import { useEffect, useRef, useState } from "react";
import { go } from "../app/router";
import * as fmt from "../core/format";
import { Qr } from "../settings/Qr";
import { flights, isSample } from "../store/flights";
import { useStore } from "../store/store";
import { Button, Dialog, Field, Icon, Skeleton, toast } from "../ui";
import { agree, firstName, friends, inviteURL, myCard, newInvite, readCode, stop } from "./store";
import type { Friend } from "./types";

export function ConnectPanel() {
  const v = useStore(friends, (s) => s.list?.invite ?? null), [code, setCode] = useState(""), [tried, setTried] = useState(false), [busy, setBusy] = useState(false), asked = useRef(false);
  const make = async () => { setBusy(true); await newInvite(); setBusy(false); };
  useEffect(() => { if (!v && !asked.current) { asked.current = true; void make(); } }, [v]);
  const url = v ? inviteURL(v) : "", good = readCode(code);
  const copy = () => void navigator.clipboard.writeText(url).then(() => toast("Link copied"), () => toast("The link couldn't be copied. Select it instead."));
  const send = () => { if (navigator.share) void navigator.share({ url }).catch(() => undefined); else copy(); };
  return (
    <div className="fr-connect">
      {v ? (
        <>
          <div className="fr-ticket on-dark">
            <Qr text={url} label="A code your friend can scan with their camera" />
            <div className="fr-ticket-text"><span>Scan with a phone camera, or type</span><b className="code">{v.code}</b><span>Works until {fmt.day(v.expiresAt / 1000)}</span></div>
          </div>
          <div className="fr-link"><span className="truncate">{url.replace(/^https?:\/\//, "")}</span><button type="button" onClick={copy}><Icon name="copy" size={18} />Copy</button></div>
          <Button icon="share" onClick={send}>Send your link</Button>
        </>
      ) : busy ? <><span className="vh" role="status">Making your link</span><Skeleton h={184} r={24} /><Skeleton h={48} r={12} /></> : <Button kind="quiet" icon="refresh" onClick={() => void make()}>Try again</Button>}
      <p className="fr-quiet"><Icon name="lock" size={16} /><span>Your friend sees your name and picture. You say yes before they're added, and then you follow each other in the feed.{v && <> <button type="button" className="fr-inline" disabled={busy} onClick={() => void make()}>Make a new link</button> to stop this one.</>}</span></p>
      <form className="fr-code" noValidate onSubmit={(e) => { e.preventDefault(); setTried(true); if (good) go(`/f/${good}?via=code`); }}>
        <Field label="Have a friend's code?" error={tried && !good ? "A code has 8 letters and numbers, like HR7M-2QXK." : undefined}>{(p) => <input {...p} className="input" value={code} onChange={(e) => { setCode(e.target.value); setTried(false); }} placeholder="8 letters and numbers" autoComplete="off" autoCapitalize="characters" spellCheck={false} />}</Field>
        <Button kind="quiet" type="submit">Connect</Button>
      </form>
    </div>
  );
}

const line = (ok: boolean, text: string) => <li key={text} className={ok ? "yes" : "no"}><Icon name={ok ? "check" : "close"} size={18} stroke={2.2} />{text}</li>;
/** What comparing shares, before either person says yes to it. */
export function Agree({ friend: f, onClose }: { friend: Friend; onClose: () => void }) {
  const name = firstName(f), asks = f.comparing === "asks", [busy, setBusy] = useState(false), n = useStore(flights, (s) => s.own.filter((x) => !isSample(x)).length), counted = n ? myCard().all.flights : 0;
  const run = async (work: () => Promise<unknown>) => { setBusy(true); const r = await work(); setBusy(false); if (r) onClose(); };
  return (
    <Dialog title={`Compare with ${name}?`} onClose={onClose}>
      <div className="fr-agree">
        <section><h3>You both see</h3><ul>{["Flights, distance and hours", "How many countries and airports", "Your longest flight's distance", "The names of countries you've both flown to"].map((x) => line(true, x))}</ul></section>
        <section><h3>Never shared</h3><ul>{["Your flights, dates or seats", "Trips you have coming up", "Where you are now"].map((x) => line(false, x))}</ul></section>
      </div>
      <p className="muted foot">{counted ? `Counted from the ${fmt.plural(counted, "flight")} you've landed, as saved in this browser.` : "This browser has no landed flights of yours, so your side starts at zero. Connect your phone or add flights first to change that."} {asks ? "" : `${name} has to say yes too. `}Either of you can stop at any time, and your totals are then deleted from the server.</p>
      <div className="fr-agree-act"><Button kind="quiet" disabled={busy} onClick={() => (asks ? void run(() => stop(f)) : onClose())}>{asks ? "No thanks" : "Not now"}</Button><Button busy={busy} onClick={() => void run(() => agree(f))}>{asks ? "Compare" : `Ask ${name}`}</Button></div>
    </Dialog>
  );
}
