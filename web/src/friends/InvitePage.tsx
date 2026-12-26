// A friend's link or code: who it is from, and asking to connect. Opened by the link itself, so it works without an account
// up to the point where the friend has to know who is asking.
import { useEffect, useState } from "react";
import { go, Link, useQuery, useScreen } from "../app/router";
import { withAccount } from "../feed/overlay";
import { Overlays } from "../feed/Overlays";
import { Avatar, Failure } from "../feed/parts";
import { problem, type Problem } from "../feed/problems";
import { call } from "../feed/request";
import { loadAccount } from "../feed/store";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { Button, Empty, Skeleton, toast } from "../ui";
import { firstName, loadFriends, readCode } from "./store";
import type { Person } from "./types";
import "../feed/feed.css";
import "./friends.css";

export default function InvitePage({ code: raw }: { code: string }) {
  const code = readCode(raw), via = useQuery().get("via") === "code" ? "code" : "link", me = useStore(account, (s) => s.me?.id), status = useStore(account, (s) => s.status);
  const [who, setWho] = useState<{ person: Person; friends: boolean } | null>(null), [bad, setBad] = useState<Problem | null>(null), [asked, setAsked] = useState(false), [busy, setBusy] = useState(false);
  useScreen("Connect with a friend");
  const load = () => { setBad(null); if (code && account.get().me) call<{ person: Person; friends: boolean }>("GET", `/friends/invites/${code}`).then(setWho, (e: unknown) => setBad(problem(e))); };
  useEffect(() => { void loadAccount(); }, []);
  useEffect(load, [code, me]);
  const ask = async () => {
    setBusy(true);
    try {
      const { state } = await call<{ state: "asked" | "friends" }>("POST", "/friends/requests", { code, via });
      if (state === "friends") { toast("You're connected."); void loadFriends(); go("/friends", true); } else setAsked(true);
    } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  };
  const all = <Button kind={asked ? "primary" : "quiet"} onClick={() => go("/friends")}>See your friends</Button>;
  const body = !code || bad?.kind === "gone" ? <Empty icon="users" title="This code doesn't work any more" actions={all}>Codes last 7 days, and making a new one stops the old one. Ask your friend to send theirs again.</Empty>
    : bad ? <Failure problem={bad} retry={load} />
    : !me ? (status === "unknown" ? <Skeleton h={260} r={24} /> : status === "off" ? <Failure problem={{ kind: "off", text: "" }} retry={() => void loadAccount()} />
      : <Empty icon="users" title="A friend wants to connect" actions={<Button onClick={() => withAccount("connect", load)}>Pick your name</Button>}>Pick the name your friend will see. Then you'll see whose link this is.<br />On the iPhone app? Open Friends, tap Connect and type <b className="code">{code}</b>.</Empty>)
    : !who ? <><span className="vh" role="status">Finding your friend</span><Skeleton h={260} r={24} /></>
    : <section className="fr-meet on-dark">
        <Avatar id={who.person.id} name={who.person.displayName} photo={who.person.avatar} size={96} />
        <h2>{asked ? `Waiting for ${firstName(who.person)}` : who.friends ? `You and ${firstName(who.person)} are connected` : `Connect with ${who.person.displayName}?`}</h2>
        <p>{asked ? "They'll see your name and picture, and say yes or not now." : who.friends ? "You can compare how far you've both flown." : "Once they say yes, you follow each other in the feed and can compare how far you've both flown."}</p>
        {asked || who.friends ? all : <Button busy={busy} onClick={() => void ask()}>Ask to connect</Button>}
      </section>;
  return <div className="page friends"><div className="page-inner fr-invited"><header className="page-head"><h1>Connect with a friend</h1></header>{body}{asked && <p className="muted foot">Want them to find you too? <Link to="/friends">Send your own link</Link>.</p>}</div><Overlays /></div>;
}
