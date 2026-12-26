// Friends: people who follow each other. The list, ways to connect, and one comparison beside it on a computer.
import { useEffect, useState } from "react";
import { SettingsButton } from "../app/App";
import { go, Link, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { Avatar, Failure, RowsSkeleton } from "../feed/parts";
import { problem, type Problem } from "../feed/problems";
import { call } from "../feed/request";
import { Button, cx, Dialog, Icon, useWide } from "../ui";
import { Compare } from "./Compare";
import { Agree, ConnectPanel } from "./Connect";
import type { Friend, FriendsList } from "./types";
import "../feed/feed.css";
import "../settings/settings.css";
import "./friends.css";

export default function FriendsPage({ id }: { id?: string }) {
  const wide = useWide(), [list, setList] = useState<FriendsList | null>(null), [bad, setBad] = useState<Problem | null>(null);
  const [connecting, setConnecting] = useState(false), [agree, setAgree] = useState<Friend | null>(null);
  const load = () => { setBad(null); call<FriendsList>("GET", "/friends").then(setList, (e: unknown) => setBad(problem(e))); };
  useEffect(load, []);
  useScreen(id ? "Compare" : "Friends");
  if (id && !wide) return <div className="page friends"><div className="page-inner"><Compare key={id} id={id} /></div></div>;

  const none = list && !list.friends.length && !list.requests.length;
  const body = (
    <>
      <header className="page-head"><h1>Friends</h1><div className="row">{!none && <Button small icon="plus" onClick={() => (wide ? go("/friends") : setConnecting(true))}>Connect</Button>}<SettingsButton /></div></header>
      {bad ? <Failure problem={bad} retry={load} /> : !list ? <RowsSkeleton label="Loading your friends" /> : none ? (
        <section className="fr-none"><h2>Connect with your friends</h2><p className="muted">Send your link or show the code. Once you're connected, you can compare how far you've both flown.</p>{!wide && list.invite && <ConnectPanel invite={list.invite} />}</section>
      ) : (
        <>
          {list.requests.length > 0 && <section className="fr-group"><h2>Wants to connect</h2><ul>{list.requests.map((r) => (
            <li key={r.id} className="fr-ask"><Avatar id={r.id} name={r.displayName} photo={r.avatar} size={44} /><div className="fr-text"><b className="truncate">{r.displayName}</b><span>{r.via === "link" ? "Opened your link" : "Typed your code"}</span></div>
              <div className="fr-ask-act"><Button small kind="quiet">Not now</Button><Button small>Accept</Button></div></li>))}</ul></section>}
          {list.friends.length > 0 && <section className="fr-group"><h2>{fmt.plural(list.friends.length, "friend")}</h2><ul>{list.friends.map((f) => <Row key={f.id} f={f} open={f.id === id} onAgree={() => setAgree(f)} />)}</ul></section>}
        </>
      )}
      {connecting && list?.invite && <Dialog title="Connect with your friends" onClose={() => setConnecting(false)}><ConnectPanel invite={list.invite} /></Dialog>}
      {agree && <Agree friend={agree} onClose={() => setAgree(null)} />}
    </>
  );
  if (!wide) return <div className="page friends"><div className="page-inner">{body}</div></div>;
  return (
    <div className="fr-wide friends">
      <div className="page fr-list"><div className="page-inner">{body}</div></div>
      <div className="page fr-panel"><div className="page-inner">{id ? <Compare key={id} id={id} /> : list?.invite && <section className="fr-invite"><h2>Connect with your friends</h2><ConnectPanel invite={list.invite} /></section>}</div></div>
    </div>
  );
}

function Row({ f, open, onAgree }: { f: Friend; open: boolean; onAgree: () => void }) {
  const face = <Avatar id={f.id} name={f.displayName} photo={f.avatar} size={44} />, first = f.displayName.split(" ")[0]!;
  const text = (line: string) => <span className="fr-text"><b className="truncate">{f.displayName}</b><span className="truncate">{line}</span></span>;
  if (f.comparing === "on" && f.totals) return <li><Link to={`/friends/${f.id}`} className={cx("fr-friend", open && "open")} aria-current={open || undefined}>{face}{text(`${fmt.plural(f.totals.flights, "flight")}, ${fmt.plural(f.totals.countries, "country", "countries")}`)}<Icon name="next" size={18} /></Link></li>;
  return (
    <li className="fr-friend">
      <Link to={`/people/${f.id}`} className="fr-friend-who">{face}{text(f.comparing === "asked" ? `Waiting for ${first} to say yes` : f.comparing === "asks" ? "Wants to compare with you" : "Not comparing")}</Link>
      {f.comparing !== "asked" && <button type="button" className={cx("feed-follow", f.comparing === "asks" && "fr-now")} onClick={onAgree}>{f.comparing === "asks" ? "Look" : "Compare"}</button>}
    </li>
  );
}
