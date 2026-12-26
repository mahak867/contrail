// You and one friend, side by side. Only totals: the server never has either person's flights.
import { useEffect, useState } from "react";
import { go } from "../app/router";
import * as fmt from "../core/format";
import { Avatar, Failure } from "../feed/parts";
import { problem, type Problem } from "../feed/problems";
import { call } from "../feed/request";
import { loadAccount } from "../feed/store";
import { account } from "../store/account";
import { EARTH_ROUND_KM } from "../passport/stats";
import { settings } from "../store/settings";
import { useStore } from "../store/store";
import { Confirm, Icon, IconButton, MenuButton, Segmented, Skeleton, useWide } from "../ui";
import { Orbits } from "./Orbits";
import { firstName, stop } from "./store";
import type { Comparison, Totals } from "./types";

type Span = "all" | "year";
export function Compare({ id }: { id: string }) {
  const [c, setC] = useState<Comparison | null>(null), [bad, setBad] = useState<Problem | null>(null), [span, setSpan] = useState<Span>("all"), [stopping, setStopping] = useState(false);
  const miles = useStore(settings, (s) => s.miles), me = useStore(account, (s) => s.me), wide = useWide();
  const load = () => { setBad(null); call<Comparison>("GET", `/friends/${id}/compare`).then(setC, (e: unknown) => setBad(problem(e))); };
  useEffect(load, [id]);
  useEffect(() => void loadAccount(), []);
  const back = !wide && <IconButton icon="back" label="Back to friends" look="filled" onClick={() => go("/friends")} />;
  if (bad) return <><header className="page-head"><div className="row fr-title">{back}<h1 className={wide ? "vh" : undefined}>Compare</h1></div></header><Failure problem={bad} retry={load} /></>;
  if (!c) return <div className="stack" aria-busy="true"><span className="vh" role="status">Loading the comparison</span><Skeleton h={360} r={24} /><Skeleton h={300} r={18} /></div>;

  const name = firstName(c.friend), mine = c.me[span], theirs = c.them[span], km = (n: number) => fmt.distance(n, miles);
  const laps = (n: number) => { const x = n / EARTH_ROUND_KM; return x < 0.1 ? "less than a tenth of the way round Earth" : `${fmt.number(x, 1)} times around Earth`; };
  const rows: [string, keyof Totals, (n: number) => string][] = [["Flights", "flights", fmt.number], ["Hours in the air", "hours", fmt.number], ["Countries", "countries", fmt.number], ["Airports", "airports", fmt.number], ["Longest flight", "longestKm", km]];
  const side = (who: "fr-me" | "fr-them", title: string, t: Totals, face: React.ReactNode) => (
    <div className={`fr-side ${who}`}><div className="fr-who">{face}<h2 className="truncate">{title}</h2></div><b className="fr-km num">{km(t.km)}</b><span className="fr-laps">{laps(t.km)}</span></div>
  );
  return (
    <>
      <header className="page-head">
        <div className="row fr-title">{back}<h1>You and {name}</h1></div>
        <MenuButton label="More" look="filled" items={[{ label: `See ${name}'s profile`, icon: "user", onPick: () => go(`/people/${id}`) }, { label: "Stop comparing", icon: "close", danger: true, onPick: () => setStopping(true) }]} />
      </header>
      <Segmented<Span> value={span} label="Time" onChange={setSpan} options={[{ id: "all", label: "All time" }, { id: "year", label: String(c.year) }]} />
      {!mine || !theirs ? <p className="card">{mine ? `${name} hasn't` : "You haven't"} opened Keepsky in {c.year} yet, so there's nothing to compare for this year.</p> : <>
      <section className="fr-hero on-dark" aria-label="Distance flown">
        <Orbits km={[mine.km, theirs.km]} label={`You: ${km(mine.km)}, ${laps(mine.km)}. ${name}: ${km(theirs.km)}, ${laps(theirs.km)}.`} />
        <div className="fr-sides">
          {side("fr-me", "You", mine, <Avatar id={me?.id ?? "me"} name={me?.displayName ?? "You"} size={32} />)}
          {side("fr-them", name, theirs, <Avatar id={c.friend.id} name={c.friend.displayName} photo={c.friend.avatar} size={32} />)}
        </div>
      </section>
      <section className="card fr-rows" aria-label="Side by side">
        {rows.map(([label, key, show]) => {
          const a = mine[key], b = theirs[key], most = Math.max(a, b, 1);
          return (
            <div key={key} className="fr-row">
              <h3>{label}</h3>
              <b className="num"><span className="vh">You: </span>{show(a)}</b><b className="num"><span className="vh">{name}: </span>{show(b)}</b>
              <span className="fr-wing fr-me" aria-hidden="true"><i style={{ width: `${(a / most) * 100}%` }} /></span>
              <span className="fr-wing fr-them" aria-hidden="true"><i style={{ width: `${(b / most) * 100}%` }} /></span>
            </div>
          );
        })}
      </section></>}
      {c.bothBeenTo.length > 0 && <section className="fr-both"><h2>{fmt.plural(c.bothBeenTo.length, "country", "countries")} you've both flown to</h2><p>{c.bothBeenTo.join(", ")}</p></section>}
      <p className="fr-quiet"><Icon name="lock" size={16} />{name} sees this same page and nothing more. Either of you can stop at any time.</p>
      {stopping && <Confirm title={`Stop comparing with ${name}?`} body="Neither of you sees the other's totals any more. You stay connected." yes="Stop comparing" onClose={() => setStopping(false)} onYes={() => { setStopping(false); void stop(c.friend).then((ok) => { if (ok) go("/friends", true); }); }} />}
    </>
  );
}
