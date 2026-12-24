// A person on the feed: who they are, their travel in four numbers, and their photos.
import { useCallback, useEffect, useRef, useState } from "react";
import { go, goBack, Link, useScreen } from "../app/router";
import { airports } from "../core/airports";
import * as fmt from "../core/format";
import { account } from "../store/account";
import { flights } from "../store/flights";
import { useStore } from "../store/store";
import { Button, Dialog, Empty, Icon, IconButton, MenuButton, Skeleton, type MenuItem } from "../ui";
import { EditProfile } from "./EditProfile";
import { compose, open, withAccount } from "./overlay";
import { Overlays } from "./Overlays";
import { local, okId } from "./pages";
import { Avatar, Failure, FailureLine, FollowButton, More, PersonRow, RowsSkeleton } from "./parts";
import { problem, type Problem } from "./problems";
import { call } from "./request";
import { feed, loadAccount, unblock } from "./store";
import type { GridPost, Person, Profile } from "./types";
import "./feed.css";

type Kind = "followers" | "following";
export default function ProfilePage({ id }: { id: string }) {
  const me = useStore(account, (s) => s.me?.id), follows = useStore(feed, (s) => s.follows), good = okId(id);
  useStore(flights, (s) => s.ready);
  const [p, setP] = useState<Profile | null>(null), [bad, setBad] = useState<Problem | null>(null), [busy, setBusy] = useState(false);
  const [editing, setEditing] = useState(false), [people, setPeople] = useState<Kind | null>(null), [round, setRound] = useState(0);
  useScreen(p?.displayName ?? "Profile");
  const load = useCallback(async () => {
    if (!good) return;
    setBusy(true);
    try { setP((await call<{ profile: Profile }>("GET", `/profiles/${id}`)).profile); setBad(null); setRound((n) => n + 1); } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, [id, good]);
  useEffect(() => { void load(); void loadAccount(); }, [load, me]);

  if (!good || bad?.kind === "gone") return <Shell><h1 className="vh">Profile</h1><Empty icon="user" title="This profile isn't here" actions={<Button onClick={() => go("/feed")}>Go to the feed</Button>}>The person may have left the feed.</Empty></Shell>;
  if (!p) return <Shell><h1 className="vh">Profile</h1>{bad ? <Failure problem={bad} retry={() => void load()} busy={busy} /> : <div className="stack" aria-hidden="true"><Skeleton h={260} r={24} /><Skeleton h={72} r={18} /><Skeleton h={320} r={14} /></div>}{!bad && <span className="vh" role="status">Loading the profile</span>}</Shell>;

  const { viewer: v, stats: s } = p, city = p.homeAirport ? airports?.get(p.homeAirport)?.city : undefined;
  // Counts the reader's own follow at once, before the server's number catches up.
  const followers = Math.max(0, s.followers + (follows && !v.isMe ? Number(follows.has(id)) - Number(v.following) : 0));
  const undo = () => void unblock(id, p.displayName).then((ok) => { if (ok) void load(); });
  const menu: MenuItem[] = v.isMe ? [{ label: "Edit profile", icon: "edit", onPick: () => setEditing(true) }, { label: "Blocked people", icon: "block", onPick: () => open({ kind: "blocked" }) }]
    : v.blockedByMe ? [{ label: `Unblock ${p.displayName}`, icon: "block", onPick: undo }]
    : [{ label: `Block ${p.displayName}`, icon: "block", danger: true, onPick: () => withAccount("block", () => open({ kind: "block", id, name: p.displayName, then: () => void load() })) }];
  const stat = (n: number, label: string, kind?: Kind) => {
    const body = <><b className="num">{fmt.compact(n)}</b><span>{label}</span></>;
    return kind && v.canSeeDetails ? <button type="button" onClick={() => setPeople(kind)}>{body}</button> : <div>{body}</div>;
  };
  const travel: [number | null, string][] = [[s.flights, "Flights"], [s.airports, "Airports"], [s.routes, "Routes"], [s.countries, "Countries"]];
  return (
    <Shell menu={<MenuButton label="More" look="filled" items={menu} />}>
      {bad && <FailureLine problem={bad} retry={() => void load()} before="This may be out of date." />}
      <section className="feed-hero on-dark" aria-label="About">
        <div className="feed-hero-who">
          <Avatar key={p.avatar?.url} id={id} name={p.displayName} photo={p.avatar} size={84} />
          <div className="feed-hero-text">
            <h1 className="feed-hero-name">{p.displayName}</h1>
            {p.homeAirport && <p className="feed-home"><Icon name="home" size={14} /><span className="vh">Home airport</span><b className="code">{p.homeAirport}</b>{city && <span className="truncate">{city}</span>}</p>}
            {(p.isPrivate || (v.followsMe && !v.isMe)) && <p className="feed-hero-note">{p.isPrivate && <span className="row"><Icon name="lock" size={14} />Private</span>}{v.followsMe && !v.isMe && <span>Follows you</span>}</p>}
          </div>
        </div>
        {p.bio && <p className="feed-caption">{p.bio}</p>}
        <div className="feed-hero-stats">{stat(s.posts, s.posts === 1 ? "Post" : "Posts")}{stat(followers, followers === 1 ? "Follower" : "Followers", "followers")}{stat(s.following, "Following", "following")}</div>
        {v.isMe ? <button type="button" className="feed-follow hero" onClick={() => setEditing(true)}><Icon name="edit" size={16} />Edit profile</button> : !v.blockedByMe && <FollowButton id={id} name={p.displayName} always hero />}
      </section>
      {v.blockedByMe ? <Empty icon="block" title={`You blocked ${p.displayName}`} actions={<Button kind="quiet" onClick={undo}>Unblock</Button>}>You don't see each other's posts or comments.</Empty> : (
        <>
          {v.canSeeDetails
            ? <section className="card feed-travel-card" aria-label="Travel in their posts"><dl className="feed-travel">{travel.map(([n, label]) => <div key={label}><dt>{label}</dt><dd className="num">{n === null ? "–" : fmt.compact(n)}</dd></div>)}</dl></section>
            : <div className="card feed-private-note"><Icon name="lock" size={20} /><div><b>Private profile</b><p className="muted foot">Followers, routes and travel counts show only to people {p.displayName} follows. Posts are public.</p></div></div>}
          <Grid key={`${id}:${me ?? ""}`} id={id} round={round} mine={v.isMe} />
        </>
      )}
      {editing && <EditProfile profile={p} onClose={() => setEditing(false)} onSaved={setP} />}
      {people && <PeopleDialog id={id} kind={people} name={p.displayName} onClose={() => setPeople(null)} />}
    </Shell>
  );
}
function Shell({ children, menu }: { children: React.ReactNode; menu?: React.ReactNode }) {
  return <div className="page feed"><div className="page-inner feed-profile"><div className="page-head"><IconButton icon="back" label="Back" look="filled" onClick={() => goBack("/feed")} />{menu}</div>{children}</div><Overlays /></div>;
}

function Grid({ id, round, mine }: { id: string; round: number; mine: boolean }) {
  const [list, setList] = useState<GridPost[] | null>(null), [next, setNext] = useState<string | null>(null), [busy, setBusy] = useState(false), [bad, setBad] = useState<Problem | null>(null);
  const load = useCallback(async (before?: string) => {
    setBusy(true); setBad(null);
    try {
      const r = await call<{ posts: GridPost[]; next: string | null }>("GET", `/profiles/${id}/posts${before ? `?before=${encodeURIComponent(before)}` : ""}`);
      setList((old) => { const have = before ? (old ?? []) : [], ids = new Set(have.map((x) => x.id)); return [...have, ...r.posts.filter((x) => !ids.has(x.id))]; });
      setNext(r.next);
    } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, [id]);
  useEffect(() => { void load(); }, [load, round]);
  return (
    <section aria-labelledby="grid-title" className="stack">
      <h2 id="grid-title" className="vh">Posts</h2>
      {!list ? (bad ? <FailureLine problem={bad} retry={() => void load()} before="Posts couldn't be loaded." /> : <div className="feed-grid" aria-hidden="true">{[0, 1, 2, 3, 4, 5].map((i) => <div key={i} className="feed-tile skeleton" />)}</div>)
        : !list.length ? <Empty icon="image" title="No posts yet" actions={mine && <Button icon="camera" onClick={compose}>Post a photo</Button>}>{mine ? "Photos from your flights show here." : "When they post, it shows here."}</Empty>
        : <>
            <ul className="feed-grid">{list.map((x) => <li key={x.id}><Tile post={x} /></li>)}</ul>
            {next && <More busy={busy} problem={bad} onMore={() => void load(next)} />}
          </>}
    </section>
  );
}
function Tile({ post: x }: { post: GridPost }) {
  const [broken, setBroken] = useState(false), src = local(x.photo?.thumbURL ?? x.photo?.url), f = x.flight;
  const label = [x.photo ? "Photo" : "Post", f && `from ${f.number}, ${f.from} to ${f.to}`, x.likes > 0 && fmt.plural(x.likes, "like"), x.status === "held" && "held for review"].filter(Boolean).join(", ");
  return (
    <Link to={`/feed/${x.id}`} className="feed-tile" aria-label={label}>
      {src && !broken ? <img src={src} alt="" loading="lazy" decoding="async" onError={() => setBroken(true)} />
        : <span className="feed-tile-words">{f ? <><b className="code">{f.from}</b><Icon name="fall" size={16} /><b className="code">{f.to}</b></> : <Icon name="comment" size={26} />}</span>}
      {x.status === "held" && <span className="feed-tile-held"><Icon name="lock" size={14} />Held</span>}
    </Link>
  );
}

function PeopleDialog({ id, kind, name, onClose }: { id: string; kind: Kind; name: string; onClose: () => void }) {
  const [list, setList] = useState<Person[] | null>(null), [next, setNext] = useState<string | null>(null), [hidden, setHidden] = useState(false), [busy, setBusy] = useState(false), [bad, setBad] = useState<Problem | null>(null);
  const started = useRef(false);
  const load = useCallback(async (after?: string) => {
    setBusy(true); setBad(null);
    try {
      const r = await call<{ accounts: Person[]; next: string | null; hidden: boolean }>("GET", `/profiles/${id}/${kind}${after ? `?after=${encodeURIComponent(after)}` : ""}`);
      setList((old) => { const have = after ? (old ?? []) : [], ids = new Set(have.map((x) => x.id)); return [...have, ...r.accounts.filter((x) => !ids.has(x.id))]; });
      setNext(r.next); setHidden(r.hidden);
    } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, [id, kind]);
  useEffect(() => { if (!started.current) { started.current = true; void load(); } }, [load]);
  return (
    <Dialog title={kind === "followers" ? "Followers" : "Following"} onClose={onClose}>
      {hidden ? <p className="muted">{name} keeps this list private.</p>
        : !list ? (bad ? <FailureLine problem={bad} retry={() => void load()} /> : <RowsSkeleton label="Loading people" />)
        : !list.length ? <p className="muted">{kind === "followers" ? "No followers yet." : "Not following anyone yet."}</p>
        : <ul className="feed-people">{list.map((x) => <PersonRow key={x.id} id={x.id} name={x.displayName} photo={x.avatar} line={x.bio || (x.homeAirport ? `Based at ${x.homeAirport}` : fmt.plural(x.posts, "post"))} onOpen={onClose} end={!x.isMe && <FollowButton id={x.id} name={x.displayName} always />} />)}</ul>}
      {list && bad && <FailureLine problem={bad} retry={() => void load(next ?? undefined)} />}
      {list && next && !bad && <Button kind="quiet" busy={busy} onClick={() => void load(next)}>Load more</Button>}
    </Dialog>
  );
}
