// "What's that plane?": the sky over a place, with every plane in it. While live positions are switched off on the
// server the planes are made up and say so.
import { lazy, Suspense, useEffect, useMemo, useState, type ReactElement } from "react";
import { SettingsButton } from "../app/App";
import { useScreen } from "../app/router";
import { airports, loadAirports } from "../core/airports";
import { featured } from "../core/clock";
import { compassWords, type Coord } from "../core/geo";
import * as fmt from "../core/format";
import { code, type AirportRef } from "../core/models";
import { liveConfig, type LiveConfig } from "../data/provider";
import { flights, visible } from "../store/flights";
import { settings } from "../store/settings";
import { readJSON, useStore, writeJSON } from "../store/store";
import { Button, Chip, cx, Dialog, Empty, Field, Icon, IconButton, Notice, SampleTag, Skeleton, useNow, useOnline, useWide } from "../ui";
import { findMe, mayHaveCompass, SPOT_PROBLEM, useCompass, usePlanes, type SpotProblem } from "./live";
import { BAND_LABEL, kindChips, KIND_LABEL, LIGHT_LABEL, lightAt, overhead, passingSoon, RANGE_KM, relative, SAMPLE_AIRLINES, sampleSky, SIZE_LABEL, type Band, type Kind, type Sighting, type Size } from "./logic";
import { feet, near, PlaneDetails, speed } from "./PlaneDetails";
import { BandMark, PlaneShape, SkyChart } from "./SkyChart";
import { landNear, trialWeather } from "./scene/packs";
import "./sky.css";

const SkyScene = lazy(() => import("./scene/SkyScene"));

interface Spot extends Coord { name: string; here?: boolean }
const KEY = "contrail.sky.airport";
const FIRST: Spot = { lat: 51.4706, lon: -0.4619, name: "London Heathrow" };
const spotOf = (a: AirportRef): Spot => ({ lat: a.lat, lon: a.lon, name: `${a.city || a.name} (${code(a)})` });

export default function SkyPage(): ReactElement {
  useScreen("Sky");
  const wide = useWide(), online = useOnline(), t = useNow(1), miles = useStore(settings, (s) => s.miles), hidden = useStore(settings, (s) => s.samplesHidden);
  const state = useStore(flights, (s) => s), mine = visible(state, hidden);
  const [picked, setPicked] = useState<Spot | null>(null), [picking, setPicking] = useState(false), [finding, setFinding] = useState(false), [problem, setProblem] = useState<SpotProblem | null>(null);
  const [config, setConfig] = useState<LiveConfig | null>(null), [kind, setKind] = useState<Kind | null>(null), [chosen, setChosen] = useState<string>(), [putAway, setPutAway] = useState<string>();
  const compass = useCompass();
  useEffect(() => { let here = true; void liveConfig().then((c) => { if (here) setConfig(c); }); return () => { here = false; }; }, [online]);

  // Your spot this visit, else the airport picked last time, else where your next flight leaves from.
  const usual = useMemo(() => {
    const saved = airports?.get(readJSON<string>(KEY, "")), next = featured(mine)?.departure.airport;
    return saved ? spotOf(saved) : next ? spotOf(next) : FIRST;
  }, [state.ready, state.own, hidden]); // Not on every refresh: the sky shouldn't move to another city by itself.
  const spot = picked ?? usual, ready = config !== null && (state.ready || state.failed);

  const source = config?.planes ?? null, feed = usePlanes(ready && source ? spot : null);
  const live = Boolean(source) && !feed.off;
  const all = useMemo((): Sighting[] => {
    if (!ready) return [];
    if (live) return overhead(spot, feed.planes, t, mine.filter((f) => f.source !== "demo"), feed.trails);
    const made = sampleSky(spot, t);
    return overhead(spot, made.planes, t, mine, made.trails, SAMPLE_AIRLINES);
  }, [ready, live, spot, feed.planes, feed.trails, t, mine]);
  const chips = kindChips(all), filter = chips.some((c) => c.kind === kind) ? kind : null, list = filter ? all.filter((s) => s.kind === filter) : all;
  const open = all.find((s) => s.id === chosen);
  const heading = compass.heading ?? 0, facing = compass.heading !== null, light = lightAt(spot, t);
  const soon = passingSoon(spot, all), soonPlane = soon && all.find((s) => s.id === soon.id);
  const pack = useMemo(() => landNear(spot), [spot]), [flat, setFlat] = useState(false), weather = useMemo(trialWeather, []);
  const scene = pack !== null && !flat;
  const waiting = live && feed.answeredAt === null && !feed.problem, stale = live && feed.problem !== null && feed.answeredAt !== null && t - feed.answeredAt > 15;

  const here = async () => {
    setFinding(true); setProblem(null);
    try { setPicked({ ...(await findMe()), name: "your location", here: true }); setChosen(undefined); } catch (e) { setProblem(e as SpotProblem); }
    setFinding(false);
  };
  const pickAirport = (a: AirportRef) => { writeJSON(KEY, code(a)); setPicked(spotOf(a)); setProblem(null); setPicking(false); setChosen(undefined); };

  const details = open && <PlaneDetails s={open} from={spot} t={t} miles={miles} sample={!live} heading={wide} />;
  return (
    <div className={cx("page sky", scene && "sky-first")}><div className="page-inner">
      <header className="page-head"><h1>What's that plane?</h1><SettingsButton /></header>
      {!ready ? <div className="sky-grid" aria-busy="true"><span className="vh" role="status">Loading the sky</span><Skeleton h={360} r="50%" /><div className="stack"><Skeleton h={80} r={18} /><Skeleton h={80} r={18} /><Skeleton h={80} r={18} /></div></div> : <>
        {!live && <Notice icon={online ? "info" : "offline"}><p><SampleTag /> <b>{online ? "Live positions aren't switched on yet." : "You're offline."}</b> {online ? "The planes here are made up, to show how it works." : "Live positions need a connection. The planes here are made up."}{all.some((s) => s.own && s.own.source !== "demo") && " Your own flights are real, placed from their times."}</p></Notice>}
        {problem && <Notice icon="locate" tone="warn" action={<IconButton icon="close" label="Dismiss" size={18} onClick={() => setProblem(null)} />}><p role="alert">{SPOT_PROBLEM[problem]}</p></Notice>}
        <section className="sky-place" aria-label="Where you're looking from">
          <p><Icon name={spot.here ? "locate" : "target"} size={18} /><span>Looking up from <b>{spot.name}</b></span></p>
          <div className="row">
            <Button kind="tint" small icon="locate" busy={finding} onClick={() => void here()}>{finding ? "Finding you" : spot.here ? "Find me again" : "Use my location"}</Button>
            <Button kind="quiet" small icon="search" onClick={() => setPicking(true)}>Pick an airport</Button>
          </div>
          <p className="muted caption">{live ? `Your location stays in this browser. Only a spot rounded to about a kilometre is sent, to look up the planes there.` : "Your location stays in this browser and isn't saved or sent."}</p>
        </section>

        {live && feed.problem && (stale || feed.answeredAt === null) && (
          <Notice icon={feed.problem === "offline" ? "offline" : "clock"} tone="warn" action={<Button kind="plain" small onClick={feed.retry}>Try again</Button>}>
            <p role="status">{feed.problem === "offline" ? "Can't reach the live positions. Check your connection." : "The live positions are busy. They'll be asked again shortly."}{feed.answeredAt !== null && ` These planes are where they were seen ${fmt.ago(feed.answeredAt, t)}.`}</p>
          </Notice>
        )}
        {soonPlane && soonPlane.id !== putAway && (
          <div className="sky-soon"><Icon name="up" size={20} /><button type="button" onClick={() => setChosen(soonPlane.id)}>Look up: <b>{soonPlane.name}</b> passes nearly overhead in about <span className="num">{soon!.seconds}</span> seconds{!live && " (sample)"}</button><IconButton icon="close" label="Dismiss" size={18} onClick={() => setPutAway(soonPlane.id)} /></div>
        )}
        {chips.length > 0 && <div className="chips sky-chips" role="group" aria-label="Kinds of plane"><Chip on={!filter} count={all.length} onClick={() => setKind(null)}>All</Chip>{chips.map((c) => <Chip key={c.kind} on={filter === c.kind} count={c.count} onClick={() => setKind(filter === c.kind ? null : c.kind)}>{KIND_LABEL[c.kind]}</Chip>)}</div>}

        <div className="sky-grid">
          <section className="sky-left" aria-label="Sky chart">
            {pack && scene ? (
              <Suspense fallback={<div className="sky3" aria-busy="true" />}>
                <SkyScene at={spot} pack={pack} list={list} t={t} heading={heading} facing={facing} weather={weather} selected={chosen} onPick={setChosen} onTrouble={() => setFlat(true)}
                  label={`${live ? "" : "Sample. "}The sky from above, ${facing ? "facing the way you face" : "facing north"}. ${fmt.plural(list.length, "plane")}, also in the list.`}>
                  <div className="sky3-top"><span><Icon name={weather.rain ? "rain" : light === "night" || light === "twilight" ? "moon" : "sun"} size={15} />{weather.rain ? "Rain" : LIGHT_LABEL[light]}</span>{!live && <SampleTag />}<span className="sky3-right">Within {fmt.distance(RANGE_KM, miles)}</span></div>
                </SkyScene>
                <p className="muted caption sky3-credit">Land: contains modified Copernicus Sentinel data 2026. Heights: Mapzen terrain tiles.</p>
              </Suspense>
            ) : <><div className="sky-caption"><span><Icon name={light === "night" || light === "twilight" ? "moon" : "sun"} size={16} />{LIGHT_LABEL[light]}</span>{!live && <SampleTag />}<span><Icon name="target" size={16} />Within {fmt.distance(RANGE_KM, miles)}</span></div>
            <SkyChart at={spot} list={list} t={t} heading={heading} facing={facing} wide={wide} selected={chosen} onPick={setChosen}
              label={`${live ? "" : "Sample. "}Round chart of the sky with ${facing ? "the way you face" : "north"} at the top. ${fmt.plural(list.length, "plane")}, also in the list.`} /></>}
            {mayHaveCompass() && (
              <div className="sky-compass">
                <Button kind={facing ? "tint" : "quiet"} small icon="locate" aria-pressed={facing} busy={compass.state === "waiting"} onClick={facing ? compass.stop : compass.start}>{facing ? "Turning with your phone" : "Turn with my phone"}</Button>
                <p className="muted caption" role="status">{compass.state === "denied" ? "Your phone said no to motion access, so north stays at the top." : compass.state === "none" ? "No compass reading arrived, so north stays at the top." : facing ? `Facing ${compassWords(heading)}. Hold the phone flat.` : ""}</p>
              </div>
            )}
            {!scene && <Key />}
          </section>
          <div className="stack">
            {(wide || scene) && open && <section className={cx("card sky-panel", open.own && "own")} aria-label={`Details of ${open.name}`}><IconButton icon="close" label="Close details" look="filled" size={18} className="sky-shut" onClick={() => setChosen(undefined)} />{details}</section>}
            <section className="card sky-list" aria-label="Planes, nearest first">
              <h2 className="card-title">Nearest first {!live && <SampleTag />}</h2>
              {waiting ? <div className="stack" aria-busy="true"><span className="vh" role="status">Looking for planes</span><Skeleton h={56} /><Skeleton h={56} /><Skeleton h={56} /></div>
                : list.length ? <ul>{list.map((s) => <Row key={s.id} s={s} heading={heading} miles={miles} on={s.id === chosen} onPick={() => setChosen(s.id)} />)}</ul>
                : feed.problem && live ? <Empty icon="clock" level={3} title="No answer yet">Planes will show here as soon as one comes.</Empty>
                : <Empty icon="sky" level={3} title="No planes up there right now" actions={<Button kind="quiet" onClick={() => setPicking(true)}>Try a busier place</Button>}>Nothing is flying within {fmt.distance(RANGE_KM, miles)} of {spot.name}. This keeps looking.</Empty>}
            </section>
            {live && source && <p className="muted caption">Positions from <a href={source.credit} rel="noreferrer" target="_blank">{source.name}</a>{feed.answeredAt !== null && `, updated ${fmt.ago(feed.answeredAt, t)}`}.</p>}
          </div>
        </div>
      </>}
      {!wide && !scene && open && <Dialog title={open.name} onClose={() => setChosen(undefined)}>{details}</Dialog>}
      {picking && <AirportPicker onPick={pickAirport} onClose={() => setPicking(false)} />}
    </div></div>
  );
}

function Row({ s, heading, miles, on, onPick }: { s: Sighting; heading: number; miles: boolean; on: boolean; onPick: () => void }): ReactElement {
  const p = s.plane, fpm = p.climbFpm ?? 0;
  return (
    <li><button type="button" className={cx("sky-row", `band-${s.band}`, s.own && "own")} aria-pressed={on} onClick={onPick}>
      <span className="sky-tile"><PlaneShape size={s.size} px={s.size === "light" ? 24 : 30} turn={p.track === null ? 0 : relative(p.track, heading)} /></span>
      <span className="sky-who">
        <span className="row"><b className="code truncate">{s.name}</b>{p.type && <span className="sky-type">{p.type}</span>}</span>
        <span className="muted foot truncate">{s.own ? `Your flight ${s.own.number}, ${code(s.own.departure.airport)} to ${code(s.own.arrival.airport)}` : (s.airline ?? SIZE_LABEL[s.size])}{s.estimated && ", estimated"}</span>
        <span className="sky-where foot num"><svg width={12} height={12} viewBox="-6 -6 12 12" aria-hidden="true"><path d="M0-5.500 4 4.500 0 2.300-4 4.500Z" fill="currentColor" transform={`rotate(${relative(s.bearing, heading)})`} /></svg>{near(s.km, miles)} {compassWords(s.bearing)}</span>
      </span>
      <span className="sky-high num">
        <b><svg width={12} height={12} viewBox="-6 -6 12 12" aria-hidden="true"><BandMark band={s.band} /></svg>{feet(p.altitudeFt)}{Math.abs(fpm) > 200 && <><Icon name={fpm > 0 ? "up" : "fall"} size={13} stroke={2.6} /><span className="vh">{fpm > 0 ? "climbing" : "descending"}</span></>}</b>
        <span className="muted foot">{speed(p.speedKt, miles)}</span><span className="muted foot">{Math.round(s.up)}° up</span>
      </span>
    </button></li>
  );
}

function Key(): ReactElement {
  return (
    <section className="card sky-key" aria-label="Key">
      <div><h2 className="card-title">Height</h2><ul>{(["low", "mid", "high"] as Band[]).map((b) => <li key={b} className={`band-${b}`}><svg width={18} height={18} viewBox="-6 -6 12 12" aria-hidden="true"><BandMark band={b} /></svg>{BAND_LABEL[b]}</li>)}<li><i><Icon name="up" size={13} stroke={2.4} /><Icon name="fall" size={13} stroke={2.4} /></i>Climbing, descending</li></ul></div>
      <div><h2 className="card-title">Size</h2><ul>{(["light", "regional", "narrow", "wide"] as Size[]).map((x, i) => <li key={x}><i><PlaneShape size={x} px={15 + i * 2} /></i>{SIZE_LABEL[x]}</li>)}</ul></div>
    </section>
  );
}

function AirportPicker({ onPick, onClose }: { onPick: (a: AirportRef) => void; onClose: () => void }): ReactElement {
  const [q, setQ] = useState(""), [db, setDb] = useState(airports), [failed, setFailed] = useState(false);
  const load = () => { setFailed(false); loadAirports().then(setDb, () => setFailed(true)); };
  useEffect(load, []);
  const found = q.trim() && db ? db.search(q, 12) : [];
  return (
    <Dialog title="Pick an airport" onClose={onClose}>
      <Field label="City, airport or code">{(f) => <input {...f} className="input" type="search" value={q} onChange={(e) => setQ(e.target.value)} autoFocus autoComplete="off" spellCheck={false} placeholder="Tokyo or HND" enterKeyHint="search" onKeyDown={(e) => { if (e.key === "Enter" && found[0]) onPick(found[0]); }} />}</Field>
      <p className="vh" role="status">{q.trim() && db ? fmt.plural(found.length, "airport") : ""}</p>
      {failed ? <Notice icon="offline" tone="warn" action={<Button kind="plain" small onClick={load}>Try again</Button>}>The airport list didn't load.</Notice>
        : found.length ? <ul className="sky-airports">{found.map((a) => <li key={a.icao || a.iata}><button type="button" onClick={() => onPick(a)}><b className="code">{code(a)}</b><span className="truncate"><span className="truncate">{a.city || a.name}</span><small className="muted truncate">{a.name}, {a.country}</small></span></button></li>)}</ul>
        : <p className="muted foot">{q.trim() ? (db ? "No airport matches that. Try the city or its three-letter code." : "Loading the airport list.") : "The sky over it is what you'll see."}</p>}
    </Dialog>
  );
}
