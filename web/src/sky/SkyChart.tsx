// The round chart of the sky over a place: you in the middle, the horizon on the rim, planes where you would look.
import { memo, type ReactElement } from "react";
import { bearing, sunAltitude, subsolarPoint, type Coord } from "../core/geo";
import type { Secs } from "../core/models";
import { starField } from "../map/logic";
import { cx } from "../ui";
import { ahead, chartPoint, lightAt, MARK_SIZE, OUTLINE, placeLabels, relative, seenFrom, type Band, type Sighting, type Size } from "./logic";

/** The plane's outline alone, for the key, the list and the details. */
export function PlaneShape({ size, turn = 0, px }: { size: Size; turn?: number; px: number }): ReactElement {
  return <svg width={px} height={px} viewBox="-1.05 -1.05 2.1 2.1" aria-hidden="true" focusable="false"><path d={OUTLINE[size]} fill="currentColor" transform={`rotate(${turn})`} /></svg>;
}
/** Circle, square or diamond, so a height band never depends on colour alone. */
export function BandMark({ band, x = 0, y = 0 }: { band: Band; x?: number; y?: number }): ReactElement {
  if (band === "low") return <circle className="skyc-mark" cx={x} cy={y} r={3.6} />;
  if (band === "mid") return <rect className="skyc-mark" x={x - 3.4} y={y - 3.4} width={6.8} height={6.8} rx={1.2} />;
  if (band === "high") return <rect className="skyc-mark" x={x - 3.2} y={y - 3.2} width={6.4} height={6.4} rx={0.8} transform={`rotate(45 ${x} ${y})`} />;
  return <circle className="skyc-mark skyc-hollow" cx={x} cy={y} r={3} />;
}

const LETTER: Record<number, string> = { 0: "N", 90: "E", 180: "S", 270: "W" };
const LETTERS = Array.from({ length: 12 }, (_, i) => i * 30);
/** A point at a compass direction, `r` out from the middle. */
const rimPoint = (b: number, heading: number, r: number) => { const a = (relative(b, heading) * Math.PI) / 180; return { x: r * Math.sin(a), y: -r * Math.cos(a) }; };
const STARS = starField(110, 23).map((s) => ({ ...s, x: s.x * 2 - 1, y: s.y * 2 - 1 })).filter((s) => Math.hypot(s.x, s.y) < 0.97);

const Dial = memo(function Dial({ R, heading, light, sunAt, sunUp, facing }: { R: number; heading: number; light: string; sunAt: number; sunUp: number; facing: boolean }) {
  const sun = { bearing: sunAt, up: sunUp };
  const p = (b: number, r: number) => rimPoint(b, heading, r);
  const s = chartPoint(sun.bearing, sun.up, heading, R), left = p(heading - 20, R), right = p(heading + 20, R);
  const stars = light === "night" ? 1 : light === "twilight" ? 0.45 : 0;
  return (
    <g>
      <defs>
        <radialGradient id="skyc-air"><stop offset="0" className="skyc-zenith" /><stop offset="1" className="skyc-horizon" /></radialGradient>
        <radialGradient id="skyc-sun"><stop offset="0" className="skyc-sun-in" /><stop offset="1" className="skyc-sun-out" /></radialGradient>
        <linearGradient id="skyc-ahead" x1="0" y1="1" x2="0" y2="0"><stop offset="0" className="skyc-ahead-in" /><stop offset="1" className="skyc-ahead-out" /></linearGradient>
        <clipPath id="skyc-clip"><circle r={R} /></clipPath>
      </defs>
      <circle className="skyc-bezel" r={R + 26} />
      <circle r={R} fill="url(#skyc-air)" />
      <g clipPath="url(#skyc-clip)">
        {stars > 0 && <g className="skyc-stars" opacity={stars}>{STARS.map((x, i) => <circle key={i} cx={x.x * R} cy={x.y * R} r={x.r} opacity={x.a} />)}</g>}
        {sun.up > -12 && <circle cx={s.x} cy={s.y} r={R * 0.62} fill="url(#skyc-sun)" opacity={sun.up < 0 ? (sun.up + 12) / 12 : sun.up < 6 ? 1 : 0.5} />}
        {sun.up > 0 && <circle className="skyc-disc" cx={s.x} cy={s.y} r={7} />}
        {facing && <path d={`M0 0L${left.x} ${left.y}A${R} ${R} 0 0 1 ${right.x} ${right.y}Z`} fill="url(#skyc-ahead)" />}
      </g>
      {LETTERS.map((d) => { const a = p(d, R * 0.34), b = p(d, R); return <line key={d} className="skyc-spoke" x1={a.x} y1={a.y} x2={b.x} y2={b.y} />; })}
      {[15, 45, 75].map((e) => <circle key={e} className="skyc-ring faint" r={(R * (90 - e)) / 90} />)}
      {[30, 60].map((e) => <circle key={e} className="skyc-ring" r={(R * (90 - e)) / 90} />)}
      <circle className="skyc-rim" r={R} />
      {Array.from({ length: 36 }, (_, i) => i * 10).map((d) => {
        const main = d % 90 === 0, a = p(d, R), b = p(d, R + (main ? 9 : d % 30 === 0 ? 7 : 4)), t = p(d, R + 17);
        return (
          <g key={d} className={cx("skyc-tick", main && "main", d === 0 && "north")}>
            <line x1={a.x} y1={a.y} x2={b.x} y2={b.y} />
            {d % 30 === 0 && <text x={t.x} y={t.y}>{LETTER[d] ?? d}</text>}
          </g>
        );
      })}
    </g>
  );
});

interface Props { at: Coord; list: Sighting[]; t: Secs; heading: number; facing: boolean; wide: boolean; selected?: string; onPick: (id: string) => void; label: string }
export function SkyChart({ at, list, t, heading, facing, wide, selected, onPick, label }: Props): ReactElement {
  // Drawn at one of two sizes, so words and planes stay readable on a phone and don't balloon on a computer.
  const half = wide ? 268 : 200, R = half - 28;
  const light = lightAt(at, t), minute = Math.floor(t / 60) * 60, sunAt = Math.round(bearing(at, subsolarPoint(minute))), sunUp = Math.round(sunAltitude(at, minute));
  const point = (p: { lat: number; lon: number; altitudeFt: number | null }) => { const s = seenFrom(at, p); return chartPoint(s.bearing, s.up, heading, R); };
  const spots = list.map((s) => ({ s, ...chartPoint(s.bearing, s.up, heading, R), r: MARK_SIZE[s.size] / 2 + 5 }));
  // The chosen plane and the person's own keep their names when it gets crowded, then the nearest.
  const first = (x: (typeof spots)[number]) => (x.s.id === selected ? 0 : x.s.own ? 1 : 2);
  const room = [...spots].sort((a, b) => first(a) - first(b)).slice(0, wide ? 40 : 24);
  const width = (s: Sighting) => s.name.length * 7 + 22 + (arrow(s) ? 9 : 0);
  const labels = placeLabels(room.map((x) => ({ id: x.s.id, x: x.x, y: x.y, r: x.r, w: width(x.s) })), 18, half - 2, [{ x: 0, y: 6, w: 34, h: 34 }, ...LETTERS.map((d) => ({ ...rimPoint(d, heading, R + 17), w: 22, h: 14 }))]);
  const text = (e: number) => ({ x: 13, y: (-R * (90 - e)) / 90 });
  const line = (pts: { x: number; y: number }[]) => pts.map((p) => `${p.x.toFixed(1)},${p.y.toFixed(1)}`).join(" ");

  return (
    <svg className={cx("skyc", `skyc-${light}`, facing && "turning")} viewBox={`${-half} ${-half} ${half * 2} ${half * 2}`} role="img" aria-label={label}>
      <Dial R={R} heading={heading} light={light} sunAt={sunAt} sunUp={sunUp} facing={facing} />
      {spots.map(({ s, x, y }) => {
        const next = ahead(s.plane, 60), to = next && point(next);
        return (
          <g key={s.id} className={cx("skyc-way", `band-${s.band}`, s.own && "own")}>
            {s.trail.length > 0 && <polyline className="skyc-trail" points={line([...s.trail.map(point), { x, y }])} />}
            {to && <><line className="skyc-next" x1={x} y1={y} x2={to.x} y2={to.y} /><circle className="skyc-end" cx={to.x} cy={to.y} r={2} /></>}
          </g>
        );
      })}
      {[30, 60].map((e) => <g key={e} className="skyc-deg"><rect x={text(e).x - 13} y={text(e).y - 8} width={28} height={16} rx={8} /><text {...text(e)}>{e}°</text></g>)}
      <g className="skyc-you"><circle r={6} /><text y={17}>You</text></g>
      {[...spots].reverse().map(({ s, x, y, r }) => (
        <g key={s.id} className={cx("skyc-plane", `band-${s.band}`, s.own && "own", s.id === selected && "on", s.estimated && "guess")} style={{ transform: `translate(${x}px, ${y}px)` }} onClick={() => onPick(s.id)}>
          <circle className="skyc-hit" r={Math.max(22, r)} />
          <circle className="skyc-pad" r={r} />
          {(s.id === selected || s.own) && <circle className="skyc-halo" r={r + 1} />}
          <path d={OUTLINE[s.size]} transform={`rotate(${s.plane.track === null ? 0 : relative(s.plane.track, heading)}) scale(${MARK_SIZE[s.size] / 2})`} />
        </g>
      ))}
      {spots.map(({ s }) => {
        const l = labels.get(s.id), w = width(s), up = arrow(s);
        return l && (
          <g key={s.id} className={cx("skyc-label", `band-${s.band}`, s.own && "own", s.id === selected && "on")} style={{ transform: `translate(${l.x}px, ${l.y}px)` }} onClick={() => onPick(s.id)}>
            <rect x={-w / 2} y={-9} width={w} height={18} rx={9} />
            <BandMark band={s.band} x={-w / 2 + 10} />
            {up && <path className="skyc-climb" d={up > 0 ? "M0 4V-3.5M-2.8 -.8 0 -3.700 2.8 -.8" : "M0 -4V3.5M-2.8 .8 0 3.700 2.8 .8"} transform={`translate(${-w / 2 + 20} 0)`} />}
            <text x={-w / 2 + (up ? 27 : 18)}>{s.name}</text>
          </g>
        );
      })}
    </svg>
  );
}
const arrow = (s: Sighting): -1 | 0 | 1 => ((s.plane.climbFpm ?? 0) > 200 ? 1 : (s.plane.climbFpm ?? 0) < -200 ? -1 : 0);
