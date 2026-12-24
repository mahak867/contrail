// What is trending and who to follow: beside the feed on a wide window, in it on a phone.
import { airports } from "../core/airports";
import * as fmt from "../core/format";
import { flights } from "../store/flights";
import { useStore } from "../store/store";
import { Card, Chip, Icon } from "../ui";
import { open } from "./overlay";
import { FollowButton, PersonRow } from "./parts";
import { feed, pickTopic } from "./store";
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
      <h2 id="trending-title">Trending <span className="muted">Last {hours} hours</span></h2>
      <div className="chips">{list.map((x) => <Chip key={x.topic.kind + x.topic.key} on={isOn(x.topic, topic)} icon={icon(x.topic)} count={x.posts} onClick={() => pickTopic(x.topic)}><span className="code">{x.topic.key}</span></Chip>)}</div>
    </section>
  );
}
export function SidePanel() {
  const list = useTrends(6), topic = useStore(feed, (s) => s.topic), hours = useStore(feed, (s) => s.trending?.hours ?? 24);
  // City names arrive with the airport list.
  useStore(flights, (s) => s.ready);
  return (
    <aside className="feed-side" aria-label="Trending and people">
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
