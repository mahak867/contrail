import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { airlineName } from "../core/airlines";
import { airports, loadAirports, type Airports } from "../core/airports";
import * as fmt from "../core/format";
import { distanceKm, typicalBlockMinutes } from "../core/geo";
import { best, code, now, uuid, type AirportRef, type Flight } from "../core/models";
import { displayNumber, parseNumber } from "../core/number";
import { LiveFailure, liveConfig, LIVE_ERROR_TEXT, lookup, type LiveConfig, type LiveError } from "../data/provider";
import { addFlight } from "../store/flights";
import { AirlineTile, Button, Dialog, Field, Icon, Notice, Segmented, toast } from "../ui";
import { AirportField } from "./AirportField";
import "./flights.css";

type Way = "number" | "hand";
const today = () => fmt.localDay(now());

/** A flight typed in by hand. Its times are the person's own; nothing about it is looked up. */
export function byHand(v: { number: string; from: AirportRef; to: AirportRef; day: string; leaves: string; arrives: string }): Flight {
  const p = parseNumber(v.number)!, dep = fmt.instant(v.day, v.leaves, v.from.tz);
  // Always from the calendar day and the clock time, since a day is 23 or 25 hours long when the clocks change.
  const lands = (days: number) => fmt.instant(new Date(Date.parse(v.day) + days * 86400_000).toISOString().slice(0, 10), v.arrives, v.to.tz);
  let days = 0, arr = v.arrives ? lands(0) : dep + typicalBlockMinutes(distanceKm(v.from, v.to)) * 60;
  // A clock time before departure means it lands the next day; crossing the date line can make it the day before.
  while (v.arrives && arr <= dep + 600) arr = lands(++days);
  while (v.arrives && arr - dep > 20 * 3600 && lands(days - 1) > dep + 600) arr = lands(--days);
  const at = now(), mine = { source: "You", observedAt: at, changedAt: at };
  return {
    id: uuid(), number: displayNumber(v.number), airlineIATA: p.airline, airlineName: airlineName(p.airline) ?? "", callsign: undefined,
    departure: { airport: v.from, scheduled: dep }, arrival: { airport: v.to, scheduled: arr }, phase: "scheduled", phaseIsReported: false, events: [], source: "manual", lastUpdated: at,
    stamps: { depTime: mine, arrTime: { ...mine } },
  };
}

export function AddFlight({ onClose, onAdded }: { onClose: () => void; onAdded: (id: string) => void }) {
  const [way, setWay] = useState<Way>("number"), [db, setDb] = useState(airports), [live, setLive] = useState<LiveConfig | null>(null);
  const [number, setNumber] = useState(""), [day, setDay] = useState(today), [bad, setBad] = useState<string>();
  const [busy, setBusy] = useState(false), [problem, setProblem] = useState<LiveError | null>(null), [legs, setLegs] = useState<Flight[] | null>(null);
  const first = useRef<HTMLInputElement>(null);
  useEffect(() => { void loadAirports().then(setDb).catch(() => undefined); void liveConfig().then((c) => { setLive(c); if (!c.flights) { setWay("hand"); setProblem("off"); } }); }, []);
  // In the same moment the form appears, so it never takes the cursor from a field already being filled in.
  useLayoutEffect(() => { first.current?.focus(); }, [way]);

  const parsed = parseNumber(number), name = parsed && airlineName(parsed.airline);
  const add = (f: Flight) => {
    const saved = addFlight(f);
    toast(saved === f || saved.id === f.id ? `${f.number} added` : `${f.number} is already in your flights`);
    onAdded(saved.id);
  };
  const find = async () => {
    if (!parsed) { setBad("Type the airline code and number, like AI 302."); return; }
    setBusy(true); setProblem(null); setLegs(null);
    try { const found = await lookup(number, day); if (found.length === 1) add(found[0]!); else setLegs(found); }
    catch (e) { setProblem(e instanceof LiveFailure ? e.reason : "busy"); }
    finally { setBusy(false); }
  };
  const numberField = (
    <Field label="Flight number" error={bad} hint={name ? name : "As printed on your ticket, like AI 302"}>
      {(p) => <input {...p} ref={first} className="input code" value={number} autoCapitalize="characters" autoComplete="off" autoCorrect="off" spellCheck={false} enterKeyHint="next" maxLength={10} onChange={(e) => { setNumber(e.target.value.toUpperCase()); setBad(undefined); setLegs(null); }} />}
    </Field>
  );
  return (
    <Dialog title="Add a flight" onClose={onClose}>
      {live?.flights && <Segmented label="How to add it" value={way} onChange={(w) => { setWay(w); setProblem(null); setLegs(null); }} options={[{ id: "number", label: "Look it up" }, { id: "hand", label: "By hand" }]} />}
      {problem && <Notice icon={problem === "offline" ? "offline" : "info"} tone={problem === "off" ? undefined : "warn"} action={way === "number" ? <Button kind="plain" small onClick={() => { setWay("hand"); setProblem(null); }}>By hand</Button> : undefined}><b>{LIVE_ERROR_TEXT[problem].title}</b><br />{LIVE_ERROR_TEXT[problem].body}</Notice>}
      {way === "number" ? (
        <form className="stack" onSubmit={(e) => { e.preventDefault(); void find(); }}>
          {numberField}
          <Field label="Date it leaves" hint="The local date at the airport it leaves from">{(p) => <input {...p} type="date" className="input" value={day} required onChange={(e) => { setDay(e.target.value); setLegs(null); }} />}</Field>
          {legs ? (
            <div className="stack" role="group" aria-label="Pick your flight"><p><b>This number flies more than one leg.</b> Which is yours?</p>
              {legs.map((f) => <button key={f.id} type="button" className="fl-pick" onClick={() => add(f)}><AirlineTile code={f.airlineIATA} size={36} /><span><b>{f.departure.airport.city} to {f.arrival.airport.city}</b><span className="foot muted">{code(f.departure.airport)} {fmt.time(best(f.departure), f.departure.airport.tz)}, {code(f.arrival.airport)} {fmt.time(best(f.arrival), f.arrival.airport.tz)}</span></span><Icon name="next" size={18} /></button>)}
            </div>
          ) : <Button type="submit" busy={busy} icon="search">{busy ? "Looking" : "Find flight"}</Button>}
          {live?.flights && <p className="caption muted">Flight data by <a href={live.flights.credit} target="_blank" rel="noreferrer">{live.flights.name}</a></p>}
        </form>
      ) : <ByHand db={db} numberField={numberField} valid={Boolean(parsed)} number={number} day={day} setDay={setDay} onBad={() => setBad("Type the airline code and number, like AI 302.")} onAdd={add} />}
    </Dialog>
  );
}

function ByHand({ db, numberField, valid, number, day, setDay, onBad, onAdd }: { db: Airports | null; numberField: React.ReactNode; valid: boolean; number: string; day: string; setDay: (d: string) => void; onBad: () => void; onAdd: (f: Flight) => void }) {
  const [from, setFrom] = useState<AirportRef | null>(null), [to, setTo] = useState<AirportRef | null>(null), [leaves, setLeaves] = useState("09:00"), [arrives, setArrives] = useState("");
  const [tried, setTried] = useState(false), same = Boolean(from && to && from.icao === to.icao && from.iata === to.iata);
  const save = () => {
    setTried(true);
    if (!valid) onBad();
    if (valid && from && to && !same && day && leaves) onAdd(byHand({ number, from, to, day, leaves, arrives }));
  };
  return (
    <form className="stack" noValidate onSubmit={(e) => { e.preventDefault(); save(); }}>
      {numberField}
      <AirportField label="From" value={from} onChange={setFrom} db={db} error={tried && !from ? "Pick the airport it leaves from." : undefined} />
      <AirportField label="To" value={to} onChange={setTo} db={db} error={tried && !to ? "Pick the airport it lands at." : same && tried ? "Pick a different airport from the first." : undefined} />
      <Field label="Date it leaves" error={tried && !day ? "Pick the date." : undefined}>{(p) => <input {...p} type="date" className="input" value={day} onChange={(e) => setDay(e.target.value)} />}</Field>
      <div className="fl-two">
        <Field label="Leaves" hint={from ? `${from.city} time` : "Local time"}>{(p) => <input {...p} type="time" className="input" value={leaves} onChange={(e) => setLeaves(e.target.value)} />}</Field>
        <Field label="Lands (optional)" hint={to ? `${to.city} time` : "Local time"}>{(p) => <input {...p} type="time" className="input" value={arrives} onChange={(e) => setArrives(e.target.value)} />}</Field>
      </div>
      <Button type="submit" icon="plus">Add flight</Button>
    </form>
  );
}
