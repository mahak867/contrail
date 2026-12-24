// Everything known about one plane, and where to look for it.
import type { ReactElement } from "react";
import { airProgress } from "../core/clock";
import { compassWords, type Coord } from "../core/geo";
import * as fmt from "../core/format";
import { code, type Secs } from "../core/models";
import { Link } from "../app/router";
import { RouteMap } from "../map/RouteMap";
import { cx, Icon, SampleTag } from "../ui";
import { BAND_LABEL, climbWords, fists, roundFeet, SIZE_LABEL, upWords, type Sighting } from "./logic";
import { BandMark, PlaneShape } from "./SkyChart";

export const feet = (ft: number | null): string => (ft === null ? "Unknown" : `${fmt.number(roundFeet(ft))} ft`);
/** Close by, a decimal matters: "2.3 km". */
export function near(km: number, miles: boolean): string {
  const v = miles ? km / 1.609344 : km;
  return v < 10 ? `${fmt.number(v, 1)} ${miles ? "mi" : "km"}` : fmt.distance(km, miles);
}
export const speed = (kt: number | null, miles: boolean): string => (kt === null ? "Unknown" : miles ? `${fmt.number(kt * 1.150779)} mph` : `${fmt.number(kt * 1.852)} km/h`);

/** A quarter circle from the horizon to straight up, with a line where the plane is. */
function LookUp({ up }: { up: number }): ReactElement {
  const a = (Math.max(0, Math.min(90, up)) * Math.PI) / 180, r = 62, at = (d: number, k = r) => `${8 + k * Math.cos((d * Math.PI) / 180)} ${70 - k * Math.sin((d * Math.PI) / 180)}`;
  return (
    <svg className="sky-lookup" viewBox="0 0 80 78" width={88} height={86} aria-hidden="true">
      <path className="arc" d={`M${at(0)}A${r} ${r} 0 0 0 ${at(90)}`} />
      {[30, 60].map((d) => <path key={d} className="notch" d={`M${at(d, r - 4)}L${at(d, r + 3)}`} />)}
      <path className="ground" d="M2 70H78" /><path className="sight" d={`M8 70L${8 + r * Math.cos(a)} ${70 - r * Math.sin(a)}`} />
      <circle className="eye" cx={8} cy={70} r={4} /><circle className="spot" cx={8 + r * Math.cos(a)} cy={70 - r * Math.sin(a)} r={6} />
    </svg>
  );
}

export function PlaneDetails({ s, from, t, miles, sample, heading }: { s: Sighting; from: Coord & { name: string }; t: Secs; miles: boolean; sample: boolean; /** Shown by the panel or dialog round this already. */ heading?: boolean }): ReactElement {
  const p = s.plane, f = s.own, words = fists(s.up), made = f ? f.source === "demo" : sample;
  const facts: [string, string][] = [
    ["Height", feet(p.altitudeFt)], ["Speed", speed(p.speedKt, miles)], ["Going", climbWords(s.estimated ? null : p.climbFpm) === "Unknown" ? "Not reported" : climbWords(p.climbFpm)],
    ["Flying", p.track === null ? "Unknown" : `${compassWords(p.track)}, ${Math.round(p.track)}°`], ["Distance", near(s.km, miles)], ["Above horizon", `${Math.round(s.up)}°`],
    ["Aircraft", f?.aircraft?.model ?? p.type ?? "Not reported"], ["Registration", p.registration ?? "Not reported"],
  ];
  return (
    <div className={cx("sky-details", `band-${s.band}`, f && "own")}>
      <div className="sky-id">
        <span className="sky-tile"><PlaneShape size={s.size} px={34} turn={p.track ?? 0} /></span>
        <div className="truncate">
          {heading && <h2 className="code">{s.name}</h2>}
          <p className="muted foot">{[s.airline, SIZE_LABEL[s.size]].filter(Boolean).join(" · ")}</p>
        </div>
        <span className="sky-tags">{made && <SampleTag />}{f && <span className="pill tone-route">Your flight</span>}{p.military && <span className="pill tone-quiet">Military</span>}</span>
      </div>
      {f && <Link className="sky-route" to={`/flights/${f.id}`}><span className="code">{code(f.departure.airport)}<Icon name="next" size={16} />{code(f.arrival.airport)}</span><span>Open {f.number}</span></Link>}
      <div className="sky-look">
        <LookUp up={s.up} />
        <div><h3>Look {compassWords(s.bearing)}</h3><p>{upWords(s.up)}{words && <>, {words}</>}.</p>{words && <p className="muted caption">A fist at arm's length covers about 10° of sky.</p>}</div>
      </div>
      <dl className="sky-facts">{facts.map(([k, v]) => <div key={k}><dt>{k}</dt><dd className="num">{k === "Height" && <svg width={12} height={12} viewBox="-6 -6 12 12" aria-hidden="true"><BandMark band={s.band} /></svg>}{v}</dd></div>)}</dl>
      {f && (
        <RouteMap className="sky-map" label={`Map of ${f.number}`} controls={false} routes={[{
          id: f.id, from: f.departure.airport, to: f.arrival.airport, style: "active", progress: airProgress(f, t), plane: { at: p, track: p.track ?? 0, live: !s.estimated },
        }]} />
      )}
      <p className="muted caption">
        {made ? "This plane is made up, to show how the sky view works."
          : s.estimated ? "Placed from this flight's times, because it isn't sending a position we can see. It may be some way off."
          : `Position ${fmt.ago(p.seenAt, t)}, seen from ${from.name}. ${BAND_LABEL[s.band]}.`}
      </p>
    </div>
  );
}
