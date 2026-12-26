// The logbook: what past flights add up to, where they went, and each of them.
import { useMemo, useState, type CSSProperties, type ReactElement, type ReactNode } from "react";
import { SettingsButton } from "../app/App";
import { go, Link, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { best, code, delayMinutes, type Flight } from "../core/models";
import { RouteMap, type MapRoute } from "../map/RouteMap";
import { Locked } from "../premium/Locked";
import { useFeature } from "../premium/plan";
import { flights, isSample, start, visible } from "../store/flights";
import { settings } from "../store/settings";
import { useStore } from "../store/store";
import { AirlineTile, Button, Card, Chip, cx, Empty, Icon, SampleTag, Skeleton, useNow } from "../ui";
import "./passport.css";
import { YearCard } from "./YearCard";
import { delays, endOf, flownRoutes, hoursOf, kmOf, lapsWords, overTime, pastFlights, records, tops, totals, yearOf, yearsOf, type Count } from "./stats";

const MONTHS = new Intl.DateTimeFormat(undefined, { month: "narrow", timeZone: "UTC" }), LONG = new Intl.DateTimeFormat(undefined, { month: "long", timeZone: "UTC" });
const monthDay = (i: number) => new Date(Date.UTC(2024, i, 15));
const legs = (f: Flight) => `${code(f.departure.airport)} to ${code(endOf(f))}`;
const hoursText = (h: number) => (h < 10 ? fmt.duration(h * 3600) : `${fmt.number(h)} h`);

export default function PassportPage(): ReactElement {
  useScreen("Passport");
  const state = useStore(flights, (s) => s), hidden = useStore(settings, (s) => s.samplesHidden), miles = useStore(settings, (s) => s.miles);
  const t = useNow(60), open = useFeature("detailed_stats");
  const [picked, setYear] = useState<number | null>(null), [route, setRoute] = useState<string>();
  const all = useMemo(() => pastFlights(visible(state, hidden), t), [state, hidden, t]), years = yearsOf(all);
  const year = picked !== null && years.includes(picked) ? picked : null, past = useMemo(() => (year === null ? all : all.filter((f) => yearOf(f) === year)), [all, year]);
  const routes = useMemo(() => flownRoutes(past), [past]), sum = totals(past), sample = past.some(isSample), focus = routes.find((r) => r.id === route);
  const lines = useMemo(() => routes.map((r): MapRoute => ({ id: r.id, from: r.from, to: r.to, style: "flown", label: `${r.from.city || code(r.from)} and ${r.to.city || code(r.to)}, ${fmt.plural(r.count, "flight")}` })), [routes]);
  const pickYear = (y: number | null) => { setYear(y); setRoute(undefined); };

  let body: ReactNode;
  if (state.failed) body = <Empty icon="offline" title="The airport list didn't load" actions={<Button onClick={() => void start()}>Try again</Button>}>Your flights are still saved here. Check your connection.</Empty>;
  else if (!state.ready) body = <div className="stack" aria-busy="true"><span className="vh" role="status">Loading your logbook</span><Skeleton h={320} r={18} /><Skeleton h={220} r={18} /></div>;
  else if (!all.length) body = <Empty icon="passport" title="Your logbook starts with a landing" actions={<Button icon="plus" onClick={() => go("/passport?add=1")}>Add a flight</Button>}>Flights show up here once they've landed. You can add ones you took before, too.</Empty>;
  else body = (
    <>
      {sample && <p className="pass-sample foot"><SampleTag /> These trips are made up. Add a flight of your own and they go away.</p>}
      <div className="chips" role="group" aria-label="Years"><Chip on={year === null} onClick={() => pickYear(null)}>All time</Chip>{years.map((y) => <Chip key={y} on={year === y} onClick={() => pickYear(y)}>{y}</Chip>)}</div>
      <div className="pass-top">
        <section className="pass-hero on-dark" aria-label={year === null ? "All-time logbook" : `Logbook for ${year}`}>
          <div className="spread"><h2>{year === null ? "All-time logbook" : `${year} logbook`}</h2>{sample && <SampleTag />}</div>
          <dl>
            <Stat label="Flights" value={fmt.number(sum.flights)} note={sum.longHaul ? `${fmt.number(sum.longHaul)} long haul` : undefined} />
            <Stat label="Distance" value={fmt.distance(sum.km, miles)} note={lapsWords(sum.laps, (n) => fmt.number(n, 1))} />
            <Stat label="In the air" value={hoursText(sum.hours)} note={sum.hours >= 48 ? `${fmt.number(sum.hours / 24, 1)} days` : undefined} />
            <Stat label="Airports" value={fmt.number(sum.airports)} />
            <Stat label="Countries" value={fmt.number(sum.countries.length)} />
            <Stat label="Airlines" value={fmt.number(sum.airlines)} />
          </dl>
        </section>
        <section className="pass-mapbox" aria-label="Where you've flown">
          <RouteMap className="pass-map" label={`Map of ${fmt.plural(routes.length, "route")} flown`} routes={lines} focus={focus?.id} onPick={(id) => setRoute(id === route ? undefined : id)} insets={{ bottom: 44 }} />
          <p className="pass-caption" role="status">
            {focus ? <><b className="code">{code(focus.from)} – {code(focus.to)}</b> {fmt.plural(focus.count, "flight")}<button type="button" onClick={() => setRoute(undefined)}>Show all</button></> : <>{fmt.plural(routes.length, "route")}. Pick one to see it up close.</>}
          </p>
        </section>
      </div>
      <YearCard all={all} year={year ?? years[0]!} miles={miles} />
      {open ? <Detailed past={past} year={year} miles={miles} /> : <Locked feature="detailed_stats" title="See what your flights say about you">Delays, records, your busiest months, and your top routes, airports, airlines and aircraft.</Locked>}
      <section className="pass-past" aria-labelledby="pass-past"><h2 id="pass-past">{year === null ? "Past flights" : `Flights in ${year}`}</h2><PastList key={String(year)} list={past} miles={miles} split={year === null && years.length > 1} /></section>
    </>
  );
  return <div className="page pass"><div className="page-inner"><header className="page-head"><h1>Passport</h1><SettingsButton /></header>{body}</div></div>;
}

const Stat = ({ label, value, note }: { label: string; value: string; note?: string }) => <div><dt>{label}</dt><dd className="num">{value}{note && <small>{note}</small>}</dd></div>;

function Detailed({ past, year, miles }: { past: Flight[]; year: number | null; miles: boolean }): ReactElement {
  const late = delays(past), rec = records(past), top = tops(past), bars = overTime(past, year, (i) => MONTHS.format(monthDay(i))), most = Math.max(1, ...bars.map((b) => b.count));
  const full = (i: number, label: string) => (year === null ? label : LONG.format(monthDay(i)));
  return (
    <section className="pass-stats" aria-label="Your flying in detail">
      {late && (
        <section className="pass-hero pass-delays on-dark" aria-label="Delays">
          <h2>Delays</h2>
          <p className="pass-big num">{Math.round(late.share * 100)}%<span> on time</span></p>
          <div className="pass-meter" aria-hidden="true"><i style={{ width: `${late.share * 100}%` }} /></div>
          <dl>
            <Stat label="Lost to delays" value={fmt.duration(late.lostMinutes * 60)} /><Stat label="Average late" value={fmt.duration(late.averageLate * 60)} />
          </dl>
          {late.worst && <Link to={`/flights/${late.worst.id}`}>Latest arrival: {late.worst.number}, {legs(late.worst)}, {fmt.delay(delayMinutes(late.worst.arrival))}<Icon name="next" size={16} /></Link>}
          <p className="caption">From {fmt.plural(late.timed, "flight")} with recorded times. On time is up to 15 minutes late.</p>
        </section>
      )}
      <Card title="Records" className="pass-records">
        <ul>
          {rec.longest && <Record label="Longest" f={rec.longest} value={fmt.distance(kmOf(rec.longest), miles)} />}
          {rec.shortest && <Record label="Shortest" f={rec.shortest} value={fmt.distance(kmOf(rec.shortest), miles)} />}
          {rec.fastest && <Record label="Fastest on average" f={rec.fastest.flight} value={miles ? `${fmt.number(rec.fastest.kmh / 1.609344)} mph` : `${fmt.number(rec.fastest.kmh)} km/h`} />}
          {rec.busiestDay && <li className="pass-record"><span><small>Busiest day</small><b>{fmt.dayYear(Date.parse(rec.busiestDay.day + "T12:00:00Z") / 1000, "UTC")}</b></span><span className="num">{fmt.plural(rec.busiestDay.count, "flight")}</span></li>}
        </ul>
      </Card>
      {(year !== null || bars.length > 1) && (
        <Card title={year === null ? "Flights each year" : `Flights each month of ${year}`} className="pass-when">
          <ol className="pass-bars">{bars.map((b, i) => <li key={i} title={`${full(i, b.label)}: ${fmt.plural(b.count, "flight")}`}><span className="vh">{full(i, b.label)}: {fmt.plural(b.count, "flight")}</span><span className="track" aria-hidden="true"><span className="n num">{b.count || ""}</span><i className={cx(!b.count && "none")} style={{ height: `calc((100% - 18px) * ${b.count / most})` }} /></span><span className="l" aria-hidden="true">{b.label}</span></li>)}</ol>
        </Card>
      )}
      <Top title="Top routes" list={top.routes} /><Top title="Top airports" list={top.airports} /><Top title="Top airlines" list={top.airlines} plain /><Top title="Aircraft" list={top.aircraft} plain />
    </section>
  );
}
const Record = ({ label, f, value }: { label: string; f: Flight; value: string }) => <li><Link className="pass-record" to={`/flights/${f.id}`}><span><small>{label}</small><b className="code">{legs(f)}</b></span><span className="num">{value}</span><Icon name="next" size={16} /></Link></li>;

/** The most flown of something, with a bar for how it compares to the first. */
function Top({ title, list, plain }: { title: string; list: Count[]; plain?: boolean }): ReactElement | null {
  const [more, setMore] = useState(false), first = list[0]?.count ?? 1;
  if (!list.length) return null;
  return (
    <Card title={title} className="pass-toplist">
      <ol>{(more ? list : list.slice(0, 5)).map((c) => <li key={c.name} style={{ "--share": c.count / first } as CSSProperties}><span className="truncate"><b className={cx(!plain && "code")}>{c.name}</b>{!plain && c.detail && <small className="muted"> {c.detail}</small>}</span><span className="num">{fmt.number(c.count)}<span className="vh"> {c.count === 1 ? "flight" : "flights"}</span></span></li>)}</ol>
      {list.length > 5 && <Button kind="plain" small aria-expanded={more} onClick={() => setMore(!more)}>{more ? "Show fewer" : `Show all ${list.length}`}</Button>}
    </Card>
  );
}

const PAGE = 30;
function PastList({ list, miles, split }: { list: Flight[]; miles: boolean; split: boolean }): ReactElement {
  const [n, setN] = useState(PAGE), shown = list.slice(0, n);
  const groups = split ? [...new Set(shown.map(yearOf))].map((y) => ({ y, list: shown.filter((f) => yearOf(f) === y) })) : [{ y: 0, list: shown }];
  return (
    <>
      {groups.map((g) => <div key={g.y} className="pass-group">{split && <h3>{g.y}</h3>}<ul className="card">{g.list.map((f) => <li key={f.id}><PastRow f={f} miles={miles} /></li>)}</ul></div>)}
      {list.length > n && <Button kind="quiet" onClick={() => setN(n + PAGE)}>Show more</Button>}
    </>
  );
}
function PastRow({ f, miles }: { f: Flight; miles: boolean }): ReactElement {
  const late = delayMinutes(f.arrival), real = f.source === "live" || f.source === "demo";
  return (
    <Link className="pass-row" to={`/flights/${f.id}`}>
      <AirlineTile code={f.airlineIATA} size={40} />
      <span className="pass-who">
        <span className="row"><b className="code">{code(f.departure.airport)}<Icon name="next" size={14} stroke={2.4} /><span className="vh"> to </span>{code(endOf(f))}</b>{isSample(f) && <SampleTag />}</span>
        <span className="muted foot truncate">{f.number} · {fmt.day(best(f.departure), f.departure.airport.tz)}</span>
      </span>
      <span className="pass-end foot num"><span>{kmOf(f) ? fmt.distance(kmOf(f), miles) : hoursText(hoursOf(f))}</span>{f.phase === "diverted" ? <span className="bad">Diverted</span> : real && <span className={late > 15 ? "late" : "fine"}>{fmt.delay(late)}</span>}</span>
    </Link>
  );
}
