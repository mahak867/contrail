import { useEffect, useMemo, useState } from "react";
import { SettingsButton } from "../app/App";
import { go, Link, useScreen } from "../app/router";
import { featured, phase } from "../core/clock";
import { code, hasDeparted, isFinished } from "../core/models";
import { LIVE_ERROR_TEXT } from "../data/provider";
import { RouteMap } from "../map/RouteMap";
import { flights, isSample, refresh, start, visible } from "../store/flights";
import { changeSettings, settings } from "../store/settings";
import { useStore } from "../store/store";
import { sync, syncNow } from "../sync/sync";
import { Button, Empty, Icon, IconButton, Notice, Skeleton, useNow, useOnline, useWide } from "../ui";
import { Detail } from "./Detail";
import "./flights.css";
import { connectionAfter, group, matches, toRoute } from "./logic";
import { ConnectionRow, FlightRow, NextUp } from "./parts";
import { closeFlight, openFlight, warmUp } from "./window/opening";
import { CabinWindow, WINDOW_PICTURES } from "./window/Window";

/** My flights, and one of them open: beside each other on a computer, one at a time on a phone. */
export function FlightsPage({ id }: { id?: string }) {
  const t = useNow(20), wide = useWide(), online = useOnline();
  const state = useStore(flights, (s) => s), hidden = useStore(settings, (s) => s.samplesHidden), satellite = useStore(settings, (s) => s.map === "satellite"), link = useStore(sync, (s) => s);
  const [query, setQuery] = useState(""), [older, setOlder] = useState(false), [mapped, setMapped] = useState(false);
  useEffect(() => warmUp(WINDOW_PICTURES), []);
  const all = visible(state, hidden), top = featured(all, t);
  // Beside the list the next flight opens by itself, except on satellite, where the whole Earth comes first.
  const open = id ? all.find((f) => f.id === id) : wide && !satellite ? top : undefined;
  useScreen(id && open ? `${open.number} to ${open.arrival.airport.city}` : "Flights");

  const list = all.filter((f) => matches(f, query)), g = group(list, t);
  const sampling = all.length > 0 && all.every(isSample);
  // With one flight open, the others stay on the map as quiet lines.
  const routes = useMemo(() => {
    const now = group(all, t), near = [...now.now, ...now.ahead].slice(0, 12), shown = open && !near.includes(open) ? [...near, open] : near;
    return (id && !wide && open ? [open] : shown).map((f) => { const r = toRoute(f, t); return open && f !== open && r.style !== "quiet" ? { ...r, style: "quiet" as const, plane: undefined } : r; });
  }, [all, t, open, id, wide]);

  if (state.failed) return <div className="page"><div className="page-inner"><h1>Flights</h1><Empty icon="offline" title="Keepsky couldn't load" actions={<Button onClick={() => void start()}>Try again</Button>}>The airport list didn't arrive. Check your connection.</Empty></div></div>;
  if (!state.ready) return <div className="page" aria-busy="true"><div className="page-inner"><h1>Flights</h1><span className="vh" role="status">Loading your flights</span><Skeleton h={220} r={18} /><Skeleton h={92} r={18} /><Skeleton h={92} r={18} /></div></div>;
  if (id && !open) return <div className="page"><div className="page-inner"><h1 className="vh">Flight not found</h1><Empty icon="flights" title="This flight isn't on this browser" actions={<><Button onClick={() => go("/")}>See your flights</Button><Button kind="quiet" onClick={() => go("/link")}>Connect your phone</Button></>}>It may have been removed, or it's saved on another device.</Empty></div></div>;

  const map = <RouteMap className="fl-map" routes={routes} focus={open?.id} controls={wide} switcher home={!id} label={open ? `Map of ${open.number}, ${open.departure.airport.city} to ${open.arrival.airport.city}` : "Map of your flights"}
    insets={wide ? { top: 24, right: 72, bottom: 24, left: open ? 448 : 24 } : { top: id ? 64 : 20, right: 16, bottom: 44, left: 16 }} onPick={(x) => void openFlight(x)} />;

  if (id && open && !wide) return (
    <div className="fl-phone fl-one" data-flight={open.id}>
      <div className="fl-stage">{mapped ? map : <CabinWindow flight={open} t={t} count={1} />}<div className="fl-over"><IconButton icon="back" label="Back to flights" look="glass" onClick={() => void closeFlight()} /><IconButton icon={mapped ? "sun" : "globe"} label={mapped ? "Show the window" : "Show the map"} look="glass" onClick={() => setMapped((x) => !x)} /></div></div>
      <div className="fl-sheet"><Detail key={open.id} flight={open} all={all} t={t} /></div>
    </div>
  );

  const section = (title: string, items: typeof list, showDay = false) => items.length > 0 && (
    <section className="fl-group"><h2>{title}</h2><ul>{items.map((f) => {
      const c = title === "Past" ? null : connectionAfter(f, all);
      return <li key={f.id}><FlightRow flight={f} t={t} open={wide && f === open} showDay={showDay} />{c && items.includes(c.to) && <ConnectionRow c={c} />}</li>;
    })}</ul></section>
  );
  const problem = !online ? LIVE_ERROR_TEXT.offline : state.problem ? LIVE_ERROR_TEXT[state.problem] : null;
  const body = (
    <>
      <header className="page-head"><h1>{wide ? "Flights" : "My flights"}</h1><div className="row">
        <IconButton icon="refresh" label="Check for changes" look="filled" className={state.refreshing || link.syncing ? "spin" : undefined} onClick={() => { void refresh(true); void syncNow(true); }} />
        <SettingsButton />
      </div></header>
      {problem && <Notice icon="offline" tone="warn">{problem.title}. {online ? "" : "Times below are the last ones saved."}</Notice>}
      {state.unsaved && <Notice icon="warn" tone="warn">This browser isn't saving. Your flights last until you close the tab.</Notice>}
      {link.problem === "wrong_key" && <Notice icon="key" tone="warn">Your synced flights couldn't be opened with this browser's key. <Link to="/link">Connect again</Link></Notice>}
      {sampling && <Notice icon="info" action={<Button kind="plain" small onClick={() => changeSettings({ samplesHidden: true })}>Hide</Button>}>These are sample trips, so you can look around. <Link to="/?add=1">Add your flight</Link> or <Link to="/link">connect your phone</Link>.</Notice>}
      {all.length === 0 ? (
        <Empty icon="flights" title="No flights yet" actions={<><Button icon="plus" onClick={() => go("/?add=1")}>Add a flight</Button><Button kind="quiet" icon="phone" onClick={() => go("/link")}>Connect your phone</Button></>}>Add one by its number, or bring over the flights you already follow on your phone.<br /><button type="button" className="btn btn-plain btn-small" onClick={() => changeSettings({ samplesHidden: false })}>Show sample trips</button></Empty>
      ) : (
        <>
          {top && !query && !isFinished(phase(top, t)) && <NextUp flight={top} t={t} open={wide && top === open} />}
          {all.length > 5 && <div className="fl-search"><Icon name="search" size={18} /><input className="input" type="search" value={query} onChange={(e) => setQuery(e.target.value)} placeholder="Number, city or airline" aria-label="Find in your flights" /></div>}
          {query && list.length === 0 && <Empty icon="search" level={2} title="No matches">Nothing in your flights fits "{query}".</Empty>}
          {section(g.now.some((f) => hasDeparted(phase(f, t))) ? "Now and today" : "Next 24 hours", g.now)}
          {section("Coming up", g.ahead, true)}
          {(query || older || !(g.now.length + g.ahead.length)) ? section("Past", g.past, true) : g.past.length > 0 && <Button kind="quiet" onClick={() => setOlder(true)}>Show {g.past.length} past {g.past.length === 1 ? "flight" : "flights"}</Button>}
        </>
      )}
    </>
  );
  if (!wide) return <div className="fl-phone"><div className="fl-stage">{all.length > 0 && map}</div><div className="fl-sheet fl-list">{body}</div></div>;
  return (
    <div className="fl-wide">
      <div className="fl-side fl-list">{body}</div>
      <div className="fl-stage">{map}{open && <section className="fl-panel" data-flight={open.id} aria-label={`${open.number}, ${code(open.departure.airport)} to ${code(open.arrival.airport)}`}><div className="fl-panel-window"><CabinWindow key={open.id} flight={open} t={t} count={3} /></div><Detail key={open.id} flight={open} all={all} t={t} /></section>}</div>
    </div>
  );
}
