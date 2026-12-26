import type { MouseEvent, ReactNode } from "react";
import { gateProgress, nextMilestone, phase } from "../core/clock";
import * as fmt from "../core/format";
import { best, code, delayMinutes, hasDeparted, type Flight, type FlightEndpoint, type Secs } from "../core/models";
import { Link } from "../app/router";
import { isSample } from "../store/flights";
import { AirlineTile, Countdown, cx, Icon, SampleTag, StatusPill } from "../ui";
import { PLANE_PATH } from "../ui/icons";
import { lead, type Connection } from "./logic";
import { openFlight } from "./window/opening";

/** An ordinary press opens the flight through the window; a new tab still works as for any link. */
const through = (id: string) => (e: MouseEvent<HTMLAnchorElement>) => { if (e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return; e.preventDefault(); void openFlight(id, e.currentTarget); };

/** The route as a shallow arc: solid behind the plane, dotted ahead. The plane turns with the curve. */
export function Arc({ progress, label }: { progress: number; label: string }) {
  const p = Math.min(1, Math.max(0, progress)), W = 300, H = 46, top = -26;
  const at = (t: number) => ({ x: 8 + (W - 16) * t, y: H - 8 + 2 * t * (1 - t) * top });
  const a = at(p), b = at(Math.min(1, p + 0.01)), c = at(Math.max(0, p - 0.01)), turn = (Math.atan2(b.y - c.y, b.x - c.x) * 180) / Math.PI + 90;
  const line = (from: number, to: number) => Array.from({ length: 33 }, (_, i) => at(from + ((to - from) * i) / 32)).map((q, i) => `${i ? "L" : "M"}${q.x.toFixed(1)} ${q.y.toFixed(1)}`).join("");
  return (
    <svg className="fl-arc" viewBox={`0 0 ${W} ${H}`} role="img" aria-label={label}>
      <path d={line(p, 1)} className="ahead" /><path d={line(0, p)} className="behind" />
      <circle cx={at(0).x} cy={at(0).y} r="3.5" className="dot on" /><circle cx={at(1).x} cy={at(1).y} r="3.5" className={cx("dot", p >= 1 && "on")} />
      <g transform={`translate(${a.x} ${a.y}) rotate(${turn}) scale(.92) translate(-12 -12)`}><path d={PLANE_PATH} className="craft" /></g>
    </svg>
  );
}

/** The flight that matters now, raised above the list, with a running countdown. */
export function NextUp({ flight: f, t, open }: { flight: Flight; t: Secs; open?: boolean }) {
  const next = nextMilestone(f, t), p = phase(f, t), way = Math.round(gateProgress(f, t) * 100);
  return (
    <Link to={`/flights/${f.id}`} className="fl-hero" onClick={through(f.id)} aria-current={open ? "true" : undefined}>
      <span className="spread"><span className="fl-hero-cities">{f.departure.airport.city} <span className="muted">to</span> {f.arrival.airport.city}</span><StatusPill flight={f} t={t} /></span>
      <span className="spread fl-hero-line">
        {next ? <span className="fl-hero-count"><span>{next.label}</span> <Countdown to={next.at} /></span> : <span />}
        <span className="fl-hero-number">{isSample(f) && <><SampleTag /> </>}{f.number}</span>
      </span>
      <span className="fl-hero-way" role="img" aria-label={`${way}% of the way`}><i style={{ transform: `scaleX(${Math.max(0.015, way / 100)})` }} /></span>
      <span className="spread fl-hero-line">
        {([[f.departure, "Departs"], [f.arrival, "Arrives"]] as const).map(([e, side]) => <span key={side}><span className="vh">{side} </span><b>{code(e.airport)}</b> <span className="num">{fmt.time(best(e), e.airport.tz)}</span>{side === "Departs" && !hasDeparted(p) && e.gate && <>, gate <b>{e.gate}</b></>}</span>)}
      </span>
    </Link>
  );
}

function RowTime({ e, side }: { e: FlightEndpoint; side: string }) {
  const late = Math.abs(delayMinutes(e)) >= 5;
  return <span className="fl-row-time"><span className="vh">{side} </span><b>{code(e.airport)}</b> <span className="num">{fmt.time(best(e), e.airport.tz)}</span>{late && <s className="num muted"><span className="vh">instead of </span>{fmt.time(e.scheduled, e.airport.tz)}</s>}</span>;
}
export function FlightRow({ flight: f, t, open, showDay }: { flight: Flight; t: Secs; open: boolean; showDay?: boolean }) {
  const l = lead(f, t), p = phase(f, t);
  return (
    <Link to={`/flights/${f.id}`} className={cx("fl-row", open && "open", p === "arrived" && "done")} onClick={through(f.id)} aria-current={open ? "true" : undefined}>
      <span className="fl-lead" aria-hidden={l ? undefined : true}>{l ? <><b className="num">{l.big}</b><small>{l.small}</small></> : <AirlineTile code={f.airlineIATA} size={38} />}</span>
      <span className="fl-row-main">
        <span className="fl-row-top"><span className="truncate">{f.number}{f.friendName ? ` · ${f.friendName}` : ""}</span>{isSample(f) && <SampleTag />}{showDay && <span className="fl-row-day">{fmt.day(best(f.departure), f.departure.airport.tz)}</span>}</span>
        <span className="fl-row-cities">{f.departure.airport.city} <span className="muted">to</span> {f.arrival.airport.city}</span>
        <span className="fl-row-bottom"><RowTime e={f.departure} side="Departs" /><RowTime e={f.arrival} side="Arrives" /></span>
      </span>
      <span className="fl-row-status"><StatusPill flight={f} t={t} /></span>
    </Link>
  );
}

const RATING = { relaxed: ["ok", "Plenty of time"], normal: ["sky", "Enough time"], tight: ["warn", "Tight"], risky: ["bad", "At risk"] } as const;
export function ConnectionRow({ c }: { c: Connection }) {
  const [tone, words] = RATING[c.rating];
  return <div className="fl-join"><Icon name={c.rating === "risky" || c.rating === "tight" ? "warn" : "clock"} size={16} /><span>{c.minutes > 0 ? `${fmt.duration(c.minutes * 60)} in ${c.from.arrival.airport.city}` : `Lands after ${c.to.number} leaves`}</span><span className={cx("pill", `tone-${tone}`)}>{words}</span></div>;
}
export function Facts({ children }: { children: ReactNode }) { return <dl className="facts">{children}</dl>; }
export function Fact({ name, children, wide }: { name: string; children: ReactNode; wide?: boolean }) { return <div className={wide ? "wide" : undefined}><dt>{name}</dt><dd>{children}</dd></div>; }
