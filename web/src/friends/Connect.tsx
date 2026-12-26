// Ways to connect: a code to scan, a link to send, or a code to type. Nobody is added until both people say yes.
import { useState } from "react";
import * as fmt from "../core/format";
import { Qr } from "../settings/Qr";
import { Button, Dialog, Field, Icon, toast } from "../ui";
import type { Friend, Invite } from "./types";

export function ConnectPanel({ invite: v }: { invite: Invite }) {
  const [code, setCode] = useState(""), shown = v.url.replace(/^https:\/\//, "");
  const copy = () => void navigator.clipboard.writeText(v.url).then(() => toast("Link copied"), () => toast("The link couldn't be copied. Select it instead."));
  return (
    <div className="fr-connect">
      <div className="fr-ticket on-dark">
        <Qr text={v.url} label="A code your friend can scan with their camera" />
        <div className="fr-ticket-text"><span>Scan with a phone camera, or type</span><b className="code">{v.code}</b><span>Works until {fmt.day(v.expiresAt / 1000)}</span></div>
      </div>
      <div className="fr-link"><span className="truncate">{shown}</span><button type="button" onClick={copy}><Icon name="copy" size={18} />Copy</button></div>
      <Button icon="share" onClick={() => void navigator.share?.({ url: v.url }).catch(() => undefined)}>Send your link</Button>
      <p className="fr-quiet"><Icon name="lock" size={16} />Your friend sees your name and picture. You say yes before they're added.</p>
      <form className="fr-code" onSubmit={(e) => e.preventDefault()}>
        <Field label="Have a friend's code?">{(p) => <input {...p} className="input code" value={code} onChange={(e) => setCode(e.target.value.toUpperCase())} placeholder="8 letters and numbers" autoComplete="off" autoCapitalize="characters" spellCheck={false} />}</Field>
        <Button kind="quiet" type="submit" disabled={code.replace(/[^A-Z0-9]/g, "").length < 8}>Connect</Button>
      </form>
    </div>
  );
}

const line = (ok: boolean, text: string) => <li key={text} className={ok ? "yes" : "no"}><Icon name={ok ? "check" : "close"} size={18} stroke={2.2} />{text}</li>;
export function Agree({ friend, onClose }: { friend: Friend; onClose: () => void }) {
  const name = friend.displayName.split(" ")[0]!;
  return (
    <Dialog title={`Compare with ${name}?`} onClose={onClose}>
      <div className="fr-agree">
        <section><h3>You both see</h3><ul>{["Flights, distance and hours", "How many countries and airports", "Your longest distance", "Countries you've both flown to"].map((x) => line(true, x))}</ul></section>
        <section><h3>Never shared</h3><ul>{["Your flights, dates or seats", "Trips you have coming up", "Where you are now"].map((x) => line(false, x))}</ul></section>
      </div>
      <p className="muted foot">Either of you can stop at any time. Your numbers are then taken off the server.</p>
      <div className="fr-agree-act"><Button kind="quiet" onClick={onClose}>Not now</Button><Button onClick={onClose}>Compare</Button></div>
    </Dialog>
  );
}
