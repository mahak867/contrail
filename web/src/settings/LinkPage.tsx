// Bringing a phone and this browser together. Two separate things, because they are kept apart on purpose: the feed
// account (public posts, and the plan) joins with a one-time code; flights (private, encrypted) join with a sync key.
import { useEffect, useRef, useState } from "react";
import { Link, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { explain } from "../data/api";
import { account, loadMe } from "../store/account";
import { useStore } from "../store/store";
import { disconnect, exportedKey, join, startSync, sync, syncNow } from "../sync/sync";
import { Button, Card, Confirm, Dialog, Field, Icon, IconButton, Notice, toast, useNow } from "../ui";
import { linkProblem, makeCode, tidyCode, enterCode } from "./links";
import { Qr } from "./Qr";
import "./settings.css";

export default function LinkPage() {
  useScreen("Connect your phone");
  useEffect(() => { void loadMe(); }, []);
  return (
    <div className="page"><div className="page-inner">
      <header className="page-head"><h1>Connect your phone</h1></header>
      <p className="muted">Use the same flights, feed account and Premium plan here and on your phone. There are two short steps, and you can do either one alone.</p>
      <FlightsLink /><AccountLink />
    </div></div>
  );
}

function FlightsLink() {
  const s = useStore(sync, (x) => x), t = useNow(30), [text, setText] = useState(""), [bad, setBad] = useState<string>(), [busy, setBusy] = useState(false), [showing, setShowing] = useState<string | null>(null), [scan, setScan] = useState(false), [leave, setLeave] = useState(false);
  const connect = async (value: string) => {
    setBusy(true); setBad(undefined);
    try { if (await join(value)) { setText(""); toast("Connected"); } else setBad("That isn't a whole sync key. It starts with CS1- and is 50 characters long."); } finally { setBusy(false); }
  };
  if (s.connected) return (
    <Card title="Your flights" icon="flights">
      <div className="spread"><div><b>{s.problem === "wrong_key" ? "This key doesn't open the synced flights" : "In step with your devices"}</b><p className="foot muted">{s.syncing ? "Syncing now" : s.problem === "offline" ? "Waiting for a connection" : s.problem === "server" ? "The server had a problem. It tries again by itself." : s.last ? `Synced ${fmt.ago(s.last, t)}` : "Not synced yet"}</p></div>
        <IconButton icon="refresh" label="Sync now" look="filled" disabled={s.syncing} onClick={() => void syncNow(true)} /></div>
      <div className="row" style={{ flexWrap: "wrap" }}><Button kind="quiet" small icon="phone" onClick={() => void exportedKey().then(setShowing)}>Add another device</Button><Button kind="plain" small onClick={() => setLeave(true)}>Stop syncing here</Button></div>
      {showing && <ShowKey value={showing} onClose={() => setShowing(null)} />}
      {leave && <Confirm title="Stop syncing here?" body="Your flights stay on this browser and on your other devices, but changes no longer travel between them. Keep a copy of the sync key if this is your only device." yes="Stop syncing" onYes={() => { disconnect(); toast("Syncing stopped"); }} onClose={() => setLeave(false)} />}
    </Card>
  );
  return (
    <Card title="Step 1: your flights" icon="flights">
      <p>On your phone, open <b>Settings</b>, then <b>Sync and email import</b>, and copy the sync key or show its QR code.</p>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); void connect(text); }}>
        <Field label="Sync key" error={bad} hint="Flights are encrypted on your devices with this key. The server never sees it.">{(p) => <input {...p} className="input" type="password" value={text} placeholder="CS1-" autoComplete="off" spellCheck={false} onChange={(e) => { setText(e.target.value); setBad(undefined); }} />}</Field>
        <div className="row" style={{ flexWrap: "wrap" }}><Button type="submit" busy={busy} disabled={!text.trim()}>Connect</Button>{"BarcodeDetector" in window && <Button kind="quiet" icon="camera" onClick={() => setScan(true)}>Scan the code</Button>}</div>
      </form>
      <p className="foot muted">No phone yet? <button type="button" className="set-inline" onClick={() => void startSync().then(exportedKey).then(setShowing)}>Start syncing from this browser</button> and bring your phone in later.</p>
      {scan && <Scanner onFound={(v) => { setScan(false); void connect(v); }} onClose={() => setScan(false)} />}
    </Card>
  );
}
function ShowKey({ value, onClose }: { value: string; onClose: () => void }) {
  return (
    <Dialog title="Add another device" onClose={onClose}>
      <p>On the other device, open <b>Settings</b>, then <b>Sync and email import</b>, and scan this or paste the key.</p>
      <Qr text={value} label="QR code of your sync key" />
      <Button kind="quiet" icon="copy" onClick={() => void navigator.clipboard.writeText(value).then(() => toast("Sync key copied"), () => toast("Couldn't copy"))}>Copy the key</Button>
      <Notice icon="lock" tone="warn">Anyone with this key can see and change your flights. Only use it on your own devices.</Notice>
    </Dialog>
  );
}

interface Detector { detect(v: HTMLVideoElement): Promise<{ rawValue: string }[]> }
function Scanner({ onFound, onClose }: { onFound: (v: string) => void; onClose: () => void }) {
  const video = useRef<HTMLVideoElement>(null), [problem, setProblem] = useState(false), found = useRef(onFound);
  found.current = onFound;
  useEffect(() => {
    let stream: MediaStream | undefined, over = false, timer: ReturnType<typeof setTimeout>;
    (async () => {
      try {
        const D = (window as unknown as { BarcodeDetector: new (o: { formats: string[] }) => Detector }).BarcodeDetector, d = new D({ formats: ["qr_code"] });
        stream = await navigator.mediaDevices.getUserMedia({ video: { facingMode: "environment" } });
        if (over) { stream.getTracks().forEach((x) => x.stop()); return; }
        video.current!.srcObject = stream; await video.current!.play();
        const look = async () => {
          if (over) return;
          const hit = (await d.detect(video.current!).catch(() => [])).find((x) => x.rawValue.startsWith("CS1-"));
          if (hit) found.current(hit.rawValue); else timer = setTimeout(() => void look(), 250);
        };
        void look();
      } catch { setProblem(true); }
    })();
    return () => { over = true; clearTimeout(timer); stream?.getTracks().forEach((x) => x.stop()); };
  }, []);
  return <Dialog title="Scan the sync key" onClose={onClose}>{problem ? <Notice icon="camera" tone="warn">The camera isn't available. Paste the key instead.</Notice> : <><video ref={video} className="set-video" muted playsInline aria-label="Camera view" /><p className="muted">Point the camera at the QR code on your phone.</p></>}</Dialog>;
}

function AccountLink() {
  const { me, status } = useStore(account, (s) => s), [code, setCode] = useState(""), [bad, setBad] = useState<string>(), [busy, setBusy] = useState(false), [replace, setReplace] = useState(false), [made, setMade] = useState<{ code: string; expiresAt: number } | null>(null);
  if (status === "off") return null;
  const claim = async (removeOld: boolean) => {
    setBusy(true); setBad(undefined);
    try { const { oldLeft } = await enterCode(code, removeOld); setCode(""); toast(oldLeft ? "This browser is linked, but the old account couldn't be deleted. Its posts are still up." : "This browser is linked"); }
    catch (e) { setBad(linkProblem(e) ?? explain(e)); } finally { setBusy(false); }
  };
  const make = async () => { setBusy(true); try { setMade(await makeCode()); } catch (e) { toast(linkProblem(e) ?? explain(e)); } finally { setBusy(false); } };
  return (
    <Card title={me ? "Your feed account and plan" : "Step 2: your feed account and plan"} icon="feed">
      {me && <div className="spread"><div><b>{me.displayName || "Account without a name"}</b><p className="foot muted">Signed in on this browser</p></div><Button kind="quiet" small icon="phone" busy={busy} onClick={() => void make()}>Link another device</Button></div>}
      <p className={me ? "foot muted" : undefined}>{me ? "To use a different account from your phone instead, make a code there." : <>On your phone, open the feed's account menu, then <b>Linked devices</b>, and make a code.</>}</p>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); if (code.length < 9) setBad("The code has 8 letters and numbers."); else if (me) setReplace(true); else void claim(false); }}>
        <Field label="Code from your phone" error={bad}>{(p) => <input {...p} className="input set-code" value={code} placeholder="XXXX-XXXX" inputMode="text" autoCapitalize="characters" autoComplete="one-time-code" spellCheck={false} onChange={(e) => { setCode(tidyCode(e.target.value)); setBad(undefined); }} />}</Field>
        <Button type="submit" kind={me ? "quiet" : "primary"} busy={busy} disabled={!code} style={{ justifySelf: "start" }}>Link this browser</Button>
      </form>
      {replace && me && <Dialog title={`Leave ${me.displayName || "this account"}?`} onClose={() => setReplace(false)}>
        <p className="muted">This browser has its own feed account. After linking to your phone's account, you can only open the old one from another device it's linked to.</p>
        <div className="stack"><Button onClick={() => { setReplace(false); void claim(false); }}>Link, and leave its posts up</Button><Button kind="danger" onClick={() => { setReplace(false); void claim(true); }}>Link, and delete the old account</Button><Button kind="quiet" onClick={() => setReplace(false)}>Cancel</Button></div>
      </Dialog>}
      {made && <ShowCode made={made} again={() => void make()} onClose={() => setMade(null)} />}
      <p className="foot muted">Flights and the feed are kept apart, so your posts are never tied to flights you haven't posted. <Link to="/settings">Manage devices</Link></p>
    </Card>
  );
}
export function ShowCode({ made, again, onClose }: { made: { code: string; expiresAt: number }; again: () => void; onClose: () => void }) {
  const t = useNow(1), left = made.expiresAt / 1000 - t;
  return (
    <Dialog title="Link another device" onClose={onClose}>
      <p>On the other device, open the feed's account menu, then <b>Linked devices</b>, and enter this code. In a browser, use <b>Connect your phone</b>.</p>
      {left > 0 ? <><p className="set-big-code" aria-label={made.code.split("").join(" ")}>{made.code}</p><p className="foot muted" style={{ textAlign: "center" }}>Works once, for <span className="num">{fmt.countdown(left)}</span></p></> : <div className="stack" style={{ justifyItems: "center" }}><p><b>This code has run out.</b></p><Button onClick={again}>Make a new one</Button></div>}
      <div className="row foot muted"><Icon name="lock" size={16} />Never share it. Whoever enters it is signed in as you.</div>
    </Dialog>
  );
}
