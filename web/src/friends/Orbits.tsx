// Two people's distance as contrails wound around one Earth: a full turn is once around the equator.
import { geoOrthographic, geoPath } from "d3-geo";
import { useEffect, useMemo, useState } from "react";
import { land, loadLand } from "../map/land";
import { EARTH_ROUND_KM } from "../passport/stats";
import { PLANE_PATH } from "../ui/icons";

const W = 640, H = 330, CX = W / 2, CY = H / 2, R = 88, INNER = 128, OUTER = 292, FLAT = 0.4, STEP = 3, TAU = 360;
interface Bit { d: string; w: number; front: boolean }
interface Trail { bits: Bit[]; x: number; y: number; turn: number; front: boolean }

const at = (deg: number, r: number): [number, number] => { const a = (deg * Math.PI) / 180; return [CX + r * Math.cos(a), CY + r * FLAT * Math.sin(a)]; };
const isFront = (deg: number) => Math.sin((deg * Math.PI) / 180) >= 0;
const isHidden = (deg: number, r: number) => { const [x, y] = at(deg, r); return !isFront(deg) && Math.hypot(x - CX, y - CY) < R + 14; };

/** Both trails start side by side, turned so neither plane ends behind the Earth. */
export function trails(real: [number, number]): [Trail, Trail] {
  // More than 24 turns run into each other, so both are then drawn shorter by the same share.
  const squeeze = Math.min(1, 24 / Math.max(1, ...real)), laps = real.map((n) => n * squeeze), most = Math.max(1, ...laps), gap = Math.min(46, (OUTER - INNER) / (most + 0.5));
  const radius = (who: number, deg: number) => INNER + (who * gap) / 2 + (gap * deg) / TAU;
  let start = 150;
  for (let i = 0; i < 36; i++) { const s = 150 + i * 10; if (laps.every((n, who) => !isHidden(s + n * TAU, radius(who, n * TAU)))) { start = s; break; } }
  return laps.map((n, who) => {
    const whole = Math.max(4, n * TAU), bits: Bit[] = [], thick = Math.min(5, gap * 0.34);
    for (let a = 0; a < whole; a += STEP) {
      const b = Math.min(whole, a + STEP), p = at(start + a, radius(who, a)), q = at(start + b, radius(who, b));
      bits.push({ d: `M${p[0].toFixed(1)} ${p[1].toFixed(1)}L${q[0].toFixed(1)} ${q[1].toFixed(1)}`, w: 0.8 + (thick - 0.8) * (b / whole) ** 0.7, front: isFront(start + (a + b) / 2) });
    }
    const end = at(start + whole, radius(who, whole)), before = at(start + whole - 3, radius(who, whole - 3));
    return { bits, x: end[0], y: end[1], turn: (Math.atan2(end[1] - before[1], end[0] - before[0]) * 180) / Math.PI + 90, front: isFront(start + whole) };
  }) as [Trail, Trail];
}

export function Orbits({ km, label }: { km: [number, number]; label: string }) {
  const [, redraw] = useState(0), [a, b] = km;
  useEffect(() => { let on = true; void loadLand(() => on && redraw((n) => n + 1)); return () => { on = false; }; }, []);
  const lines = useMemo(() => trails([a / EARTH_ROUND_KM, b / EARTH_ROUND_KM]), [a, b]), low = land.low;
  const ground = useMemo(() => (low ? geoPath(geoOrthographic().rotate([-68, -16]).translate([CX, CY]).scale(R).clipAngle(90))(low.land) ?? "" : ""), [low]);
  const side = (front: boolean) => lines.map((t, who) => (
    <g key={who} className={who ? "fr-them" : "fr-me"} strokeLinecap="round" fill="none">
      {t.bits.filter((x) => x.front === front).map((x, i) => <path key={i} d={x.d} strokeWidth={x.w} />)}
      {t.front === front && <g transform={`translate(${t.x.toFixed(1)} ${t.y.toFixed(1)}) rotate(${t.turn.toFixed(1)}) scale(1.7) translate(-12 -11)`}><path className="fr-plane" d={PLANE_PATH} /></g>}
    </g>
  ));
  return (
    <svg className="fr-orbits" viewBox={`0 0 ${W} ${H}`} role="img" aria-label={label}>
      <defs>
        <radialGradient id="fr-sea" cx="36%" cy="28%" r="80%"><stop offset="0" stopColor="#5f9fd6" /><stop offset="0.45" stopColor="#1d5792" /><stop offset="1" stopColor="#081a33" /></radialGradient>
        <radialGradient id="fr-shade" cx="34%" cy="26%" r="84%"><stop offset="0.35" stopColor="#020816" stopOpacity="0" /><stop offset="1" stopColor="#020816" stopOpacity="0.82" /></radialGradient>
      </defs>
      <g transform={`rotate(-11 ${CX} ${CY})`}>
        {side(false)}
        <g transform={`rotate(11 ${CX} ${CY})`}>
          <circle cx={CX} cy={CY} r={R} fill="url(#fr-sea)" /><path d={ground} fill="#dbe7ee" fillOpacity="0.86" /><circle cx={CX} cy={CY} r={R} fill="url(#fr-shade)" />
        </g>
        {side(true)}
      </g>
    </svg>
  );
}
