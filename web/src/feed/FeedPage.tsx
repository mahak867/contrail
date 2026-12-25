// The flight feed: photos from people's flights. Reading needs no account.
import { useEffect } from "react";
import { go, useQuery, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { account } from "../store/account";
import { flights } from "../store/flights";
import { useStore } from "../store/store";
import { Button, Empty, Icon, IconButton, MenuButton, Notice, Segmented, useMedia, useNow, useOnline, type MenuItem } from "../ui";
import { DraftCard } from "./Composer";
import { draft, write } from "./draft";
import { compose, open } from "./overlay";
import { Overlays } from "./Overlays";
import { Failure, FailureLine, More, PostSkeleton } from "./parts";
import { PostCard } from "./PostCard";
import { People, SidePanel, TrendingChips } from "./Side";
import { feed, listKey, load, loadAccount, loadMore, loadSide, peek, pickScope, pickTopic, showWaiting, useList } from "./store";
import { emptyText, routesOf, SCOPE_LABEL } from "./text";
import type { Scope } from "./types";
import { checkUnread } from "./unread";
import "./feed.css";

const MAIN: Scope[] = ["foryou", "following", "all"];
export default function FeedPage() {
  useScreen("Feed");
  const me = useStore(account, (s) => s.me), off = useStore(account, (s) => s.status === "off"), unread = useStore(account, (s) => s.unread);
  const scope = useStore(feed, (s) => s.scope), topic = useStore(feed, (s) => s.topic), l = useList(listKey(scope, topic));
  const own = useStore(flights, (s) => s.own), online = useOnline(), aside = useMedia("(min-width: 1240px)"), query = useQuery(), wants = query.get("compose"), flight = query.get("flight");

  useEffect(() => { void loadAccount(); void loadSide(); void checkUnread(); }, [me?.id]);
  useEffect(() => { void load(); }, [me?.id]);
  // Coming back to the page, or to a connection: look for news without moving anything.
  useEffect(() => {
    const look = () => { if (!document.hidden) { void load(); void loadAccount(); } };
    const id = setInterval(() => { if (!document.hidden && navigator.onLine) void peek(); }, 180_000);
    document.addEventListener("visibilitychange", look);
    addEventListener("online", look);
    return () => { clearInterval(id); document.removeEventListener("visibilitychange", look); removeEventListener("online", look); };
  }, []);
  // /feed?compose=1&flight=<id> opens the composer, from a flight's own page.
  useEffect(() => {
    if (wants !== "1") return;
    go("/feed", true);
    if (flight && !draft.get().sending) write({ flightId: flight });
    compose();
  }, [wants, flight]);

  // The tabs stay in reach while scrolling, so another list starts at its own top.
  const show = (id: Scope) => { pickScope(id); scrollTo(0, 0); };
  const refresh = () => { scrollTo(0, 0); void load(true); void loadSide(true); void checkUnread(true); };
  const extra: Scope[] = ["routes", "mine"], segments = extra.includes(scope) ? [...MAIN, scope] : MAIN;
  const menu: MenuItem[] = [
    ...(me ? [
      { label: "Your profile", icon: "user", onPick: () => go(`/people/${me.id}`) },
      { label: "Change your name", icon: "edit", onPick: () => open({ kind: "name" }) },
      { label: "Blocked people", icon: "block", onPick: () => open({ kind: "blocked" }) },
    ] as MenuItem[] : [
      { label: "Pick a name", icon: "user", onPick: () => open({ kind: "join", why: "use the feed", then: () => undefined }) },
      { label: "I already use Contrail on my phone", icon: "phone", onPick: () => go("/link") },
    ] as MenuItem[]),
    { label: "Feed rules", icon: "info", onPick: () => open({ kind: "rules" }) },
    { label: "Settings", icon: "settings", onPick: () => go("/settings") },
  ];
  const empty = emptyText(scope, { account: Boolean(me), routes: routesOf(own).length > 0, topic: topic?.key });
  const shut = off || l.problem?.kind === "off";
  return (
    <div className="page feed">
      <div className="feed-page">
        <div className="feed-main">
          <header className="page-head">
            <h1>Feed</h1>
            {!shut && <div className="row">
              <IconButton icon="refresh" label="Refresh" look="filled" size={20} aria-busy={l.loading || undefined} className={l.loading ? "feed-spin" : undefined} onClick={refresh} />
              <span className="feed-bell"><IconButton icon="bell" label={unread ? `Activity, ${unread > 99 ? "more than 99" : unread} new` : "Activity"} look="filled" size={20} onClick={() => go("/activity")} />{unread > 0 && <span className="badge" aria-hidden="true">{unread > 99 ? "99+" : unread}</span>}</span>
              <MenuButton label={me ? `Feed account, ${me.displayName}` : "Feed account"} icon="user" look="filled" items={menu} />
              <Button icon="camera" className="feed-new" onClick={compose}>Post</Button>
            </div>}
          </header>
          {shut ? <Failure problem={{ kind: "off", text: "" }} busy={l.loading} retry={() => void load(true).then(() => { if (!feed.get().lists[listKey(scope, topic)]?.problem) account.set({ status: account.get().me ? "ready" : "none" }); })} /> : (
            <>
              <div className="feed-scopes">
                <Segmented label="Which posts to show" value={scope} options={segments.map((id) => ({ id, label: SCOPE_LABEL[id] }))} onChange={show} />
                <MenuButton label="More feeds" icon="filter" items={extra.map((id) => ({ label: SCOPE_LABEL[id], icon: id === "routes" ? "flights" : "user", onPick: () => show(id) }))} />
              </div>
              {scope === "foryou" && !aside && <TrendingChips />}
              {scope === "foryou" && topic && aside && <p className="feed-topic"><span>Posts about <b className="code">{topic.key}</b></span><button type="button" className="feed-text-btn" onClick={() => pickTopic(topic)}>Show all posts</button></p>}
              <DraftCard />
              <Freshness saved={l.saved} at={l.at} online={online} has={l.ids.length > 0} />
              {l.problem && l.ids.length > 0 && !l.saved && online && <FailureLine problem={l.problem} retry={refresh} before="Couldn't refresh." />}
              <div className="feed-list" aria-busy={l.loading || undefined}>
                <div className="feed-pill" role="status">{l.waiting && <button type="button" onClick={() => { showWaiting(); scrollTo(0, 0); }}><Icon name="up" size={16} stroke={2.6} />{fmt.plural(l.waiting.count, "new post")}</button>}</div>
                {l.ids.map((id, i) => <PostCard key={id} id={id} eager={i < 2} />)}
                {!l.ids.length && (l.problem && !l.loading ? <Failure problem={l.problem} retry={refresh} />
                  : !l.at || l.loading ? <><span className="vh" role="status">Loading posts</span><PostSkeleton /><PostSkeleton ratio={1.6} /></>
                  : <Empty icon="feed" title={empty.title} actions={topic ? <Button kind="quiet" onClick={() => pickTopic(topic)}>Show all posts</Button> : scope === "following" ? <Button kind="quiet" onClick={() => pickScope("all")}>See everyone's posts</Button> : scope === "routes" && !routesOf(own).length ? <Button kind="quiet" onClick={() => go("/?add=1")}>Add a flight</Button> : <Button icon="camera" onClick={compose}>Post a photo</Button>}>{empty.body}</Empty>)}
                {!l.ids.length && !l.loading && scope === "following" && !aside && <People max={5} />}
                {l.next ? <More onMore={() => void loadMore()} busy={l.more} problem={l.moreProblem} /> : l.ids.length > 3 && !l.saved && <p className="feed-end"><Icon name="check" size={16} />You're all caught up</p>}
              </div>
            </>
          )}
        </div>
        {aside && !shut && <SidePanel />}
      </div>
      <Overlays />
    </div>
  );
}
/** Says when the posts on show are a saved copy, or the connection is gone. */
function Freshness({ saved, at, online, has }: { saved: boolean; at: number; online: boolean; has: boolean }) {
  const t = useNow(30);
  if (!has || (online && !saved)) return null;
  return <Notice icon="offline" action={online ? <button type="button" className="feed-text-btn" onClick={() => void load(true)}>Try again</button> : undefined}><b>{online ? "Contrail can't be reached." : "You're offline."}</b> {saved ? `These are saved posts from ${fmt.ago(at / 1000, t)}. Photos may be missing.` : `Last updated ${fmt.ago(at / 1000, t)}.`}</Notice>;
}
