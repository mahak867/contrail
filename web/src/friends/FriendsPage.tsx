// Friends: people who follow each other. The list, ways to connect, and one comparison beside it on a computer.
import { useEffect, useState } from "react";
import { SettingsButton } from "../app/App";
import { go, Link, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { withAccount } from "../feed/overlay";
import { Overlays } from "../feed/Overlays";
import { Avatar, Failure, FailureLine, RowsSkeleton } from "../feed/parts";
import { loadAccount } from "../feed/store";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { Button, cx, Dialog, Empty, Icon, useWide } from "../ui";
import { Compare } from "./Compare";
import { Agree, ConnectPanel } from "./Connect";
import { answer, firstName, friends, loadFriends } from "./store";
import type { Friend, Request } from "./types";
import "../feed/feed.css";
import "../settings/settings.css";
import "./friends.css";

export default function FriendsPage({ id }: { id?: string }) {
  const wide = useWide(), { list, bad } = useStore(friends, (s) => s), me = useStore(account, (s) => s.me?.id), status = useStore(account, (s) => s.status);
  const [connecting, setConnecting] = useState(false), [agreeing, setAgreeing] = useState<string | null>(null);
  useEffect(() => { void loadAccount(); }, []);
  useEffect(() => { void loadFriends(); }, [me]);
  useScreen(id && !wide ? "Compare" : "Friends");
  if (id && !wide) return <div className="page friends"><div className="page-inner"><Compare key={id} id={id} /></div><Overlays /></div>;

  const none = list && !list.friends.length && !list.requests.length, asking = list?.friends.find((f) => f.id === agreeing);
  const compare = (f: Friend) => (f.comparing === "asks" || list?.mayAsk ? setAgreeing(f.id) : go("/premium?for=compare_friends"));
  const body = (
    <>
      <header className="page-head"><h1>Friends</h1><div className="row">{list && !none && <Button small icon="plus" onClick={() => (wide ? go("/friends") : setConnecting(true))}>Connect</Button>}<SettingsButton /></div></header>
      {!me ? (status === "unknown" ? <RowsSkeleton label="Loading your friends" /> : status === "off" ? <Failure problem={{ kind: "off", text: "" }} retry={() => void loadAccount()} />
        : <Empty icon="users" title="Connect with your friends" actions={<Button onClick={() => withAccount("connect", () => void loadFriends())}>Pick your name</Button>}>Send a link, and compare how far you've both flown. First, pick the name your friends will see.</Empty>)
        : !list ? (bad ? <Failure problem={bad} retry={() => void loadFriends()} /> : <RowsSkeleton label="Loading your friends" />) : (
          <>
            {bad && <FailureLine problem={bad} retry={() => void loadFriends()} before="This may be out of date." />}
            {none && <section className="fr-none">{!wide && <h2>Connect with your friends</h2>}<p className="muted">Send your link or show the code. Once you're connected, you can compare how far you've both flown.</p>{!wide && <ConnectPanel />}</section>}
            {list.requests.length > 0 && <section className="fr-group"><h2>{list.requests.length === 1 ? "Wants to connect" : "Want to connect"}</h2><ul>{list.requests.map((r) => <Asker key={r.id} r={r} />)}</ul></section>}
            {list.friends.length > 0 && <section className="fr-group"><h2>{fmt.plural(list.friends.length, "friend")}</h2><ul>{list.friends.map((f) => <Row key={f.id} f={f} open={f.id === id} onCompare={() => compare(f)} />)}</ul></section>}
          </>
        )}
      {connecting && <Dialog title="Connect with your friends" onClose={() => setConnecting(false)}><ConnectPanel /></Dialog>}
      {asking && <Agree friend={asking} onClose={() => setAgreeing(null)} />}
    </>
  );
  if (!wide) return <div className="page friends"><div className="page-inner">{body}</div><Overlays /></div>;
  return (
    <div className="fr-wide friends">
      <div className="page fr-list"><div className="page-inner">{body}</div></div>
      <div className="page fr-panel"><div className="page-inner">{id && me ? <Compare key={id} id={id} /> : list && <section className="fr-invite"><h2>Connect with your friends</h2><ConnectPanel /></section>}</div></div>
      <Overlays />
    </div>
  );
}

function Asker({ r }: { r: Request }) {
  const [busy, setBusy] = useState(false), reply = async (yes: boolean) => { setBusy(true); await answer(r, yes); setBusy(false); };
  return (
    <li className="fr-ask"><Avatar id={r.id} name={r.displayName} photo={r.avatar} size={44} /><div className="fr-text"><b className="truncate">{r.displayName}</b><span>{r.via === "link" ? "Opened your link" : "Typed your code"}</span></div>
      <div className="fr-ask-act"><Button small kind="quiet" disabled={busy} aria-label={`Not now, ${r.displayName}`} onClick={() => void reply(false)}>Not now</Button><Button small disabled={busy} aria-label={`Accept ${r.displayName}`} onClick={() => void reply(true)}>Accept</Button></div></li>
  );
}
function Row({ f, open, onCompare }: { f: Friend; open: boolean; onCompare: () => void }) {
  const face = <Avatar id={f.id} name={f.displayName} photo={f.avatar} size={44} />, first = firstName(f);
  const text = (line: string) => <span className="fr-text"><b className="truncate">{f.displayName}</b><span className="truncate">{line}</span></span>;
  if (f.comparing === "on") return <li><Link to={`/friends/${f.id}`} className={cx("fr-friend", open && "open")} aria-current={open || undefined}>{face}{text(f.totals ? `${fmt.plural(f.totals.flights, "flight")}, ${fmt.plural(f.totals.countries, "country", "countries")}` : "Comparing")}<Icon name="next" size={18} /></Link></li>;
  return (
    <li className="fr-friend">
      <Link to={`/people/${f.id}`} className="fr-friend-who">{face}{text(f.comparing === "asked" ? `Waiting for ${first} to say yes` : f.comparing === "asks" ? "Wants to compare with you" : "Not comparing yet")}</Link>
      {f.comparing !== "asked" && <button type="button" className={cx("feed-follow", f.comparing === "asks" && "fr-now")} aria-label={f.comparing === "asks" ? `Look at what ${first} asks` : `Compare with ${first}`} onClick={onCompare}>{f.comparing === "asks" ? "Look" : "Compare"}</button>}
    </li>
  );
}
