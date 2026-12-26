import { useState } from "react";
import { go, Link } from "../app/router";
import { gateProgress, landing, nextMilestone, phase, positionEstimate, telemetry } from "../core/clock";
import * as fmt from "../core/format";
import { distanceKm } from "../core/geo";
import { best, code, delayMinutes, hasDeparted, type Flight, type FlightEndpoint, type Secs, type TrackedField } from "../core/models";
import { useFeature } from "../premium/plan";
import { Locked } from "../premium/Locked";
import { isSample, removeFlight, restoreFlight, updateFlight } from "../store/flights";
import { settings } from "../store/settings";
import { useStore } from "../store/store";
import { AirlineTile, Button, Card, Countdown, cx, Dialog, Field, GateTile, Icon, MenuButton, Notice, SampleTag, StatusPill, toast, type MenuItem } from "../ui";
import { connectionAfter, shareText, steps } from "./logic";
import { Arc, ConnectionRow, Fact, Facts } from "./parts";
import { PassStrip } from "./pass/Pass";
import { hasModel } from "./plane/models";
import { PlaneView } from "./plane/PlaneView";
import { outside } from "./window/light";

function End({ e, side }: { e: FlightEndpoint; side: "from" | "to" }) {
  const late = delayMinutes(e), moved = Math.abs(late) >= 5;
  return (
    <div className={cx("fl-end", side)}>
      <b className="fl-end-code code">{code(e.airport)}</b>
      <span className="fl-end-time"><span className="vh">{side === "from" ? "Departs" : "Arrives"} </span><b className={cx("num", moved && (late > 0 ? "late" : "early"))}>{fmt.time(best(e), e.airport.tz)}</b>{moved && <s className="num muted"><span className="vh">instead of </span>{fmt.time(e.scheduled, e.airport.tz)}</s>}</span>
      <span className="foot muted">{fmt.day(best(e), e.airport.tz)}, {fmt.zone(best(e), e.airport.tz, e.airport.city)}</span>
    </div>
  );
}

export function Detail({ flight: f, all, t }: { flight: Flight; all: Flight[]; t: Secs }) {
  const [editing, setEditing] = useState(false);
  const miles = useStore(settings, (s) => s.miles), p = phase(f, t), next = nextMilestone(f, t), sample = isSample(f);
  const early = useFeature("early_warnings"), planeDay = useFeature("plane_history");
  const join = connectionAfter(f, all), before = all.map((x) => connectionAfter(x, all)).find((c) => c?.to.id === f.id);
  const ahead = !hasDeparted(p) && p !== "cancelled";

  const share = async () => {
    const text = shareText(f, fmt.time, fmt.day);
    try {
      if (navigator.share) await navigator.share({ text });
      else { await navigator.clipboard.writeText(text); toast("Flight copied"); }
    } catch (e) { if ((e as Error).name !== "AbortError") toast("Couldn't share. Try again."); }
  };
  const remove = () => {
    const gone = removeFlight(f.id);
    if (!gone) return;
    go("/");
    toast(`${gone.number} removed`, { label: "Undo", run: () => { restoreFlight(gone); go(`/flights/${gone.id}`); } });
  };
  const items: MenuItem[] = [{ label: "Share flight", icon: "share", onPick: () => void share() }];
  if (!sample) items.push({ label: "Post to the feed", icon: "camera", onPick: () => go(`/feed?compose=1&flight=${f.id}`) }, { label: "Seat, booking and notes", icon: "edit", onPick: () => setEditing(true) }, { label: "Remove flight", icon: "trash", danger: true, onPick: remove });

  return (
    <div className="fl-detail">
      <header className="stack" data-rise>
        <div className="spread">
          <div className="row" style={{ minWidth: 0 }}><AirlineTile code={f.airlineIATA} size={40} /><div style={{ minWidth: 0 }}><div className="row"><b>{f.number}</b>{sample && <SampleTag />}</div><div className="foot muted truncate">{f.friendName ? `${f.friendName}, ${f.airlineName}` : f.airlineName}</div></div></div>
          <div className="row"><StatusPill flight={f} t={t} /><MenuButton label="More for this flight" look="filled" items={items} /></div>
        </div>
        <h1 className="fl-title">{f.departure.airport.city} <span className="muted">to</span> {f.arrival.airport.city}</h1>
        <div className="fl-ends"><End e={f.departure} side="from" /><End e={f.arrival} side="to" /></div>
        {p !== "cancelled" && <Arc progress={gateProgress(f, t)} label={`${Math.round(gateProgress(f, t) * 100)}% of the way`} />}
        <div className="spread fl-now">
          {next ? <div><div className="foot muted">{next.label}</div><Countdown to={next.at} className="fl-count" /></div> : <div className="muted">{p === "arrived" ? `Arrived ${fmt.ago(best(f.arrival), t)}` : p === "cancelled" ? "The airline cancelled this flight." : ""}</div>}
          {ahead ? <GateTile terminal={f.departure.terminal} gate={f.departure.gate} /> : p !== "cancelled" && <GateTile terminal={f.arrival.terminal} gate={f.arrival.gate} />}
        </div>
      </header>

      {p === "cancelled" && <Notice icon="warn" tone="warn">Ask the airline for a refund or another flight. The Keepsky phone app shows what the rules where you're flying may offer.</Notice>}
      <div className="fl-rest" data-rise>
      <PassStrip flight={f} t={t} />
      {before && <Card title="Connection before" icon="clock"><ConnectionRow c={before} />{before.changeTerminal && <p className="foot muted">You land at terminal {before.from.arrival.terminal} and leave from terminal {before.to.departure.terminal}.</p>}</Card>}
      {p === "enRoute" && <Position f={f} t={t} miles={miles} />}
      {ahead && f.forecast && (early ? <Forecast f={f} /> : <Locked feature="early_warnings" title="Delay forecast">How likely a delay is, and why, before the airline says so.</Locked>)}
      {ahead && f.inbound && <Inbound f={f} t={t} full={planeDay} />}
      {p !== "cancelled" && <Timeline f={f} t={t} />}
      {join && <Card title="Your connection" icon="clock"><ConnectionRow c={join} /><p className="foot muted">Changing planes at {join.from.arrival.airport.name} usually takes at least {join.minimum} minutes.{join.changeTerminal ? ` You land at terminal ${join.from.arrival.terminal} and leave from terminal ${join.to.departure.terminal}.` : ""}</p><Link to={`/flights/${join.to.id}`} className="foot">Open {join.to.number} to {join.to.arrival.airport.city}</Link></Card>}
      <Airports f={f} />
      <Aircraft f={f} />
      {!sample && !f.friendName && <Card title="Your details" icon="user">
        <Facts><Fact name="Seat">{f.seat || "Not added"}</Fact><Fact name="Cabin">{f.cabin || "Not added"}</Fact><Fact name="Booking code">{f.bookingCode || "Not added"}</Fact>{f.notes && <Fact name="Notes" wide><span style={{ whiteSpace: "pre-line" }}>{f.notes}</span></Fact>}</Facts>
        <Button kind="quiet" small icon="edit" onClick={() => setEditing(true)} style={{ justifySelf: "start" }}>Edit</Button>
      </Card>}
      {f.events.length > 0 && <Card title="What changed" icon="bell"><ul className="fl-events">{[...f.events].sort((a, b) => b.date - a.date).slice(0, 12).map((e) => <li key={e.id}><span>{e.message}</span><time className="foot muted" dateTime={new Date(e.date * 1000).toISOString()}>{fmt.ago(e.date, t)}</time></li>)}</ul></Card>}
      <Source f={f} t={t} />
      </div>
      {editing && <EditDetails f={f} onClose={() => setEditing(false)} />}
    </div>
  );
}

function Position({ f, t, miles }: { f: Flight; t: Secs; miles: boolean }) {
  const e = positionEstimate(f, t), v = telemetry(f, t), left = distanceKm(e.coord, f.arrival.airport);
  const speed = miles ? `${fmt.number(v.speedKt * 1.15078)} mph` : `${fmt.number(v.speedKt * 1.852)} km/h`;
  return (
    <Card title={e.isLive ? "Live position" : "Estimated position"} icon="locate">
      <Facts>
        <Fact name="Altitude">{fmt.number(Math.round(v.altitudeFt / 100) * 100)} ft</Fact><Fact name="Ground speed">{speed}</Fact>
        <Fact name="Distance left">{fmt.distance(left, miles)}</Fact><Fact name="Lands">{fmt.relative(landing(f), t)}</Fact>
        <Fact name={`Time in ${f.arrival.airport.city}`}>{fmt.time(t, f.arrival.airport.tz)}</Fact><Fact name="Outside">{outside(f, t).words}</Fact>
      </Facts>
      <p className="foot muted">{e.isLive ? `From ${f.position?.source}, ${fmt.ago(f.position!.reportedAt, t)}.` : e.isDeadReckoned ? `Carried on from the last signal, ${fmt.ago(f.position!.reportedAt, t)}.` : "No signal from the plane, so this is worked out from its times and route."}</p>
    </Card>
  );
}

function Forecast({ f }: { f: Flight }) {
  const c = f.forecast!, names = ["On time", "15 to 29 min", "30 to 59 min", "Over an hour", "Cancelled"], top = Math.max(...c.buckets);
  return (
    <Card title="Delay forecast" icon="clock">
      <p><b>{c.expectedMinutes >= 5 ? `Likely to leave about ${c.expectedMinutes} minutes late` : "Likely to leave on time"}</b></p>
      <ul className="fl-bars">{c.buckets.slice(0, 5).map((b, i) => <li key={i}><span className="foot">{names[i]}</span><span className="bar" aria-hidden="true"><i style={{ width: `${Math.max(2, (b / (top || 1)) * 100)}%` }} className={i === 0 ? "ok" : i < 3 ? "warn" : "bad"} /></span><span className="foot num">{Math.round(b * 100)}%</span></li>)}</ul>
      {c.reasons.length > 0 && <ul className="fl-reasons foot muted">{c.reasons.map((r) => <li key={r}>{r}</li>)}</ul>}
    </Card>
  );
}

function Inbound({ f, t, full }: { f: Flight; t: Secs; full: boolean }) {
  const i = f.inbound!, late = Math.round((i.arrival - i.arrivalScheduled) / 60);
  const where = t > i.arrival ? `Landed in ${f.departure.airport.city} ${fmt.ago(i.arrival, t)}` : t > i.departure ? `On its way from ${i.from.city}, arrives ${fmt.relative(i.arrival, t)}` : `Leaves ${i.from.city} ${fmt.relative(i.departure, t)}`;
  return (
    <Card title="Your plane" icon="plane">
      <div className="spread"><b>{where}</b><span className={cx("pill", late >= 15 ? "tone-warn" : "tone-ok")}>{fmt.delay(late)}</span></div>
      <p className="foot muted">It flies {i.number} from {i.from.city} before yours.</p>
      {i.earlier?.length ? full ? <ul className="fl-reasons foot muted">{i.earlier.map((l) => <li key={l.number + l.departure}>{l.number}, {l.from.city} to {l.to.city}: {fmt.delay(Math.round((l.arrival - l.arrivalScheduled) / 60)).toLowerCase()}</li>)}</ul> : <Locked feature="plane_history" title="The plane's day">Its earlier flights today, and whether it's losing or making up time.</Locked> : null}
    </Card>
  );
}

function Timeline({ f, t }: { f: Flight; t: Secs }) {
  const list = steps(f, t), at = list.findIndex((s) => !s.done), day = fmt.day(best(f.departure), f.departure.airport.tz);
  return (
    <Card title="Step by step" icon="clock">
      <ol className="fl-steps">{list.map((s, i) => {
        const moved = s.planned !== undefined && Math.abs(s.at - s.planned) >= 300;
        return <li key={s.id} className={cx(s.done && "done", i === at && "now")} aria-current={i === at ? "step" : undefined}>
          <span className="mark" aria-hidden="true">{s.done && <Icon name="check" size={12} stroke={3.2} />}</span><span>{s.label}{s.done && <span className="vh">, done</span>}</span>
          <span className="num">{fmt.day(s.at, s.tz) !== day && <span className="muted">{fmt.day(s.at, s.tz)} </span>}{moved && <s className="muted"><span className="vh">instead of </span>{fmt.time(s.planned!, s.tz)}</s>} {fmt.time(s.at, s.tz)}{s.estimated && <span className="muted" title="Estimated"> est.</span>}</span>
        </li>;
      })}</ol>
    </Card>
  );
}

function Airports({ f }: { f: Flight }) {
  return (
    <Card title="Airports" icon="flag">
      {([["Leaving from", f.departure], ["Arriving at", f.arrival]] as const).map(([label, e]) => (
        <div key={label} className="fl-airport"><div className="foot muted">{label}</div><b>{e.airport.name}</b>
          <div className="foot">{[e.terminal && `Terminal ${e.terminal}`, e.gate ? `Gate ${e.gate}` : "Gate not published yet", e.checkInDesk && `Check-in ${e.checkInDesk}`, e.baggageBelt && `Bags on belt ${e.baggageBelt}`].filter(Boolean).join(", ")}</div></div>
      ))}
    </Card>
  );
}

function Aircraft({ f }: { f: Flight }) {
  const a = f.aircraft, miles = useStore(settings, (s) => s.miles);
  return (
    <Card title="Aircraft" icon="plane">
      {hasModel(a?.typeCode) && <PlaneView key={a.typeCode} type={a.typeCode} name={a.model ?? "The aircraft"} airline={f.airlineIATA} />}
      {a?.photoURL && f.source === "live" && <figure className="fl-photo"><img src={a.photoURL} alt={`${a.model ?? "The aircraft"}${a.registration ? `, ${a.registration}` : ""}`} loading="lazy" referrerPolicy="no-referrer" />{a.photoCredit && <figcaption className="caption muted">Photo: {a.photoCredit}</figcaption>}</figure>}
      <Facts>
        <Fact name="Type">{a?.model ?? "Not known yet"}</Fact><Fact name="Registration">{a?.registration ?? "Not assigned yet"}</Fact>
        {a?.ageYears !== undefined && <Fact name="Age">{fmt.plural(Math.round(a.ageYears), "year")}</Fact>}{a?.seats !== undefined && <Fact name="Seats">{a.seats}</Fact>}
        <Fact name="Distance">{fmt.distance(distanceKm(f.departure.airport, f.arrival.airport), miles)}</Fact><Fact name="Planned time">{fmt.duration(f.arrival.scheduled - f.departure.scheduled)}</Fact>
      </Facts>
    </Card>
  );
}

function Source({ f, t }: { f: Flight; t: Secs }) {
  const names: [TrackedField, string][] = [["status", "Status"], ["depTime", "Departure"], ["arrTime", "Arrival"], ["depGate", "Gate"], ["position", "Position"]];
  const seen = names.filter(([k]) => f.stamps?.[k]);
  if (isSample(f)) return <p className="foot muted fl-source">This is a sample trip. Its times follow the clock, but no such flight exists.</p>;
  if (f.source === "manual") return <p className="foot muted fl-source">You added this flight by hand, so its times are the ones you typed and won't update by themselves.</p>;
  if (!seen.length) return null;
  const adb = seen.some(([k]) => f.stamps![k]!.source === "AeroDataBox");
  return <details className="fl-source foot muted"><summary>Where this comes from</summary><ul>{seen.map(([k, n]) => <li key={k}>{n}: {f.stamps![k]!.source}, {fmt.ago(f.stamps![k]!.observedAt, t)}</li>)}</ul>{adb && <a href="https://aerodatabox.com" target="_blank" rel="noreferrer">Data by AeroDataBox</a>}</details>;
}

function EditDetails({ f, onClose }: { f: Flight; onClose: () => void }) {
  const [v, set] = useState({ seat: f.seat ?? "", cabin: f.cabin ?? "", bookingCode: f.bookingCode ?? "", notes: f.notes ?? "" });
  const save = () => {
    updateFlight(f.id, (x) => {
      const next: Flight = { ...x };
      for (const k of ["seat", "cabin", "bookingCode", "notes"] as const) { const s = v[k].trim(); if (s) next[k] = k === "seat" || k === "bookingCode" ? s.toUpperCase() : s; else delete next[k]; }
      return next;
    });
    onClose(); toast("Saved");
  };
  return (
    <Dialog title="Seat, booking and notes" onClose={onClose}>
      <form className="stack" onSubmit={(e) => { e.preventDefault(); save(); }}>
        <div className="fl-two"><Field label="Seat">{(p) => <input {...p} className="input" value={v.seat} maxLength={5} autoCapitalize="characters" onChange={(e) => set({ ...v, seat: e.target.value })} />}</Field>
          <Field label="Cabin">{(p) => <select {...p} className="input" value={v.cabin} onChange={(e) => set({ ...v, cabin: e.target.value })}>{["", "Economy", "Premium economy", "Business", "First", ...(["", "Economy", "Premium economy", "Business", "First"].includes(v.cabin) ? [] : [v.cabin])].map((c) => <option key={c} value={c}>{c || "Not set"}</option>)}</select>}</Field></div>
        <Field label="Booking code">{(p) => <input {...p} className="input" value={v.bookingCode} maxLength={12} autoCapitalize="characters" autoComplete="off" onChange={(e) => set({ ...v, bookingCode: e.target.value })} />}</Field>
        <Field label="Notes" hint="Only you see these. They're never shared or posted.">{(p) => <textarea {...p} className="input" value={v.notes} maxLength={1000} onChange={(e) => set({ ...v, notes: e.target.value })} />}</Field>
        <Button type="submit">Save</Button>
      </form>
    </Dialog>
  );
}
