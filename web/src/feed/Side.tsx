// What is trending and who to follow: beside the feed on a wide window, in it on a phone.
import { useMemo, useRef } from "react";
import { airports } from "../core/airports";
import { distanceKm } from "../core/geo";
import * as fmt from "../core/format";
import { flights } from "../store/flights";
import { settings } from "../store/settings";
import { useStore } from "../store/store";
import { Card, Chip, Icon, useMedia } from "../ui";
import { RouteMap, type MapRoute } from "../map/RouteMap";
import { looking } from "./inView";
import { open } from "./overlay";
import { FollowButton, PersonRow } from "./parts";
import { feed, listKey, pickTopic, useList } from "./store";
import { why } from "./text";
import type { Topic } from "./types";

type Trend = { topic: Topic; posts: number };
/** Airports and aircraft in turn, most posted first, as chips would read best. */
function useTrends(max: number): Trend[] {
  const t = useStore(feed, (s) => s.trending);
  if (!t) return [];
  const a = t.airports.map((x): Trend => ({ topic: { kind: "airport", key: x.key }, posts: x.posts })), b = t.aircraft.map((x): Trend => ({ topic: { kind: "aircraft", key: x.key }, posts: x.posts }));
  return Array.from({ length: Math.max(a.length, b.length) }, (_, i) => [a[i], b[i]]).flat().filter((x): x is Trend => Boolean(x)).slice(0, max);
}
const isOn = (t: Topic, cur: Topic | null) => cur?.kind === t.kind && cur.key === t.key;
const icon = (t: Topic) => (t.kind === "airport" ? "target" : "plane") as "target" | "plane";

export function TrendingChips() {
  const list = useTrends(12), topic = useStore(feed, (s) => s.topic), hours = useStore(feed, (s) => s.trending?.hours ?? 24);
  if (!list.length) return null;
  return (
    <section className="feed-trending" aria-labelledby="trending-title">
      <h2 id="trending-title" className="vh">Trending, last {hours} hours</h2>
      <div className="chips">{list.map((x) => <Chip key={x.topic.kind + x.topic.key} on={isOn(x.topic, topic)} icon={icon(x.topic)} count={x.posts} onClick={() => pickTopic(x.topic)}><span className="code">{x.topic.key}</span></Chip>)}</div>
    </section>
  );
}
/** The globe beside the feed: every photo's flight, turned to the one being looked at. */
function FeedMap() {
  const scope = useStore(feed, (s) => s.scope), topic = useStore(feed, (s) => s.topic), l = useList(listKey(scope, topic)), posts = useStore(feed, (s) => s.posts);
  const ready = useStore(flights, (s) => s.ready), id = useStore(looking, (s) => s.id), miles = useStore(settings, (s) => s.miles);
  const routes = useMemo(() => l.ids.flatMap((x): MapRoute[] => {
    const f = posts[x]?.flight, from = f && airports?.get(f.from), to = f && airports?.get(f.to);
    return f && from && to && from !== to ? [{ id: x, from, to, style: "flown", label: `${f.number}, ${from.city} to ${to.city}` }] : [];
  }), [l.ids, posts, ready]);
  const last = useRef<string | null>(null), calm = useMedia("(prefers-reduced-motion: reduce)");
  // A post without a flight leaves the globe where it was.
  if (routes.some((r) => r.id === id)) last.current = id;
  const on = routes.find((r) => r.id === last.current) ?? routes[0];
  if (!on) return null;
  return (
    <section className="feed-map" aria-label="Where these photos were taken">
      <RouteMap className="feed-globe" label="Globe with the flights in this feed" controls={false} routes={routes} focus={on.id}
        onPick={(x) => document.getElementById(`post-${x}`)?.closest("article")?.scrollIntoView({ block: "start", behavior: calm ? "auto" : "smooth" })} />
      <p><b className="truncate">{on.from.city} to {on.to.city}</b><span className="muted foot num">{fmt.distance(distanceKm(on.from, on.to), miles)}</span></p>
    </section>
  );
}
export function SidePanel() {
  const list = useTrends(6), topic = useStore(feed, (s) => s.topic), hours = useStore(feed, (s) => s.trending?.hours ?? 24);
  // City names arrive with the airport list.
  useStore(flights, (s) => s.ready);
  return (
    <aside className="feed-side" aria-label="Map, trending and people">
      <FeedMap />
      {list.length > 0 && (
        <Card title={`Trending, last ${hours} hours`} className="feed-side-card">
          <ul>{list.map((x) => (
            <li key={x.topic.kind + x.topic.key}>
              <button type="button" className="feed-trend" aria-pressed={isOn(x.topic, topic)} onClick={() => { pickTopic(x.topic); scrollTo(0, 0); }}>
                <span className="feed-trend-glyph"><Icon name={icon(x.topic)} size={18} /></span>
                <span className="grow truncate"><b className="code">{x.topic.key}</b> <span className="muted foot">{x.topic.kind === "airport" ? airports?.get(x.topic.key)?.city : ""}</span></span>
                <span className="muted foot num">{fmt.plural(x.posts, "post")}</span>
              </button>
            </li>
          ))}</ul>
        </Card>
      )}
      <People max={5} />
      <p className="feed-side-foot"><button type="button" className="feed-text-btn muted" onClick={() => open({ kind: "rules" })}>Feed rules</button></p>
    </aside>
  );
}
export function People({ max }: { max: number }) {
  const list = useStore(feed, (s) => s.people);
  if (!list?.length) return null;
  return (
    <Card title="People to follow" className="feed-side-card">
      <ul className="feed-people">{list.slice(0, max).map((p) => <PersonRow key={p.id} id={p.id} name={p.displayName} photo={p.avatar} line={why(p)} end={<FollowButton id={p.id} name={p.displayName} always />} />)}</ul>
    </Card>
  );
}
