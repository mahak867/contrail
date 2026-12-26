// The 3D sky: satellite land from high up, with every plane at its true height. Drag to look round, pinch or scroll to go nearer.
import { useEffect, useMemo, useRef, type PointerEvent, type ReactElement } from "react";
import { bearing, distanceKm, sunAltitude, subsolarPoint, type Coord } from "../../core/geo";
import type { Secs } from "../../core/models";
import { cx, useCalm } from "../../ui";
import { feet } from "../PlaneDetails";
import type { Sighting } from "../logic";
import { placeNames } from "./labels";
import { modelFor } from "./planes";
import { World, type Craft, type Pack } from "./world";

export interface SkyWeather { rain: number; cloud: number; wind: { from: number; kmh: number } }
interface Props { at: Coord; pack: Pack; list: Sighting[]; t: Secs; heading: number; facing: boolean; weather: SkyWeather; selected?: string; onPick: (id: string) => void; onTrouble: () => void; label: string; children?: ReactElement }
const rad = Math.PI / 180;
const placeOf = (at: Coord, p: Coord): [number, number] => { const km = distanceKm(at, p), b = bearing(at, p) * rad; return [km * Math.sin(b), km * Math.cos(b)]; };
const AIRLINE = [0x12408f, 0xb3261e, 0x0f7a6c, 0x5b2a86, 0xc9731a, 0x1b1f2a];
const accent = (call: string) => { let h = 0; for (const c of call.slice(0, 3)) h = (h * 31 + c.charCodeAt(0)) >>> 0; return AIRLINE[h % AIRLINE.length]!; };
const LETTERS = [["N", 0], ["E", 90], ["S", 180], ["W", 270]] as const;

export default function SkyScene({ at, pack, list, t, heading, facing, weather, selected, onPick, onTrouble, label, children }: Props): ReactElement {
  const box = useRef<HTMLDivElement>(null), canvas = useRef<HTMLCanvasElement>(null), names = useRef<HTMLDivElement>(null), world = useRef<World | null>(null), calm = useCalm();
  const turned = useRef({ by: 0, pointers: new Map<number, { x: number; y: number }>(), moved: 0, sides: new Map<string, number>() }), cur = useRef({ list, selected, heading, weather, onTrouble }); cur.current = { list, selected, heading, weather, onTrouble };
  const crafts = useMemo((): Craft[] => list.map((s) => {
    const p = s.plane, [x, z] = placeOf(at, p), kms = ((p.speedKt ?? 300) * 1.852) / 3600;
    return { id: s.id, model: modelFor(p.type), accent: accent(s.name), x, z, y: Math.max(0.12, (p.altitudeFt ?? 0) * 0.0003048), track: p.track, pitch: Math.max(-12, Math.min(16, (Math.atan2((p.climbFpm ?? 0) * 0.00000508, kms) / rad) * 1.6 + 1.5)), chosen: s.id === selected, trail: s.trail.map((q) => { const [a, b] = placeOf(at, q); return [a, (q.altitudeFt ?? 0) * 0.0003048, b]; }) };
  }), [list, at, selected]);

  useEffect(() => {
    const el = box.current!, lines = names.current!;
    let w: World;
    try { w = new World(canvas.current!, pack, calm, () => el.classList.add("ready")); } catch { cur.current.onTrouble(); return; }
    world.current = w;
    w.onDraw = (seen) => {
      const size = { w: el.clientWidth, h: el.clientHeight }, by = new Map(seen.map((s) => [s.id, s])), fixed: { x: number; y: number; w: number; h: number }[] = [{ x: 90, y: 24, w: 190, h: 44 }, { x: size.w - 74, y: 24, w: 150, h: 44 }];
      for (const c of lines.querySelectorAll<HTMLElement>("[data-way]")) { const b = Number(c.dataset["way"]) * rad, s = w.spot(Math.sin(b) * 46.3, Math.cos(b) * 46.3); c.hidden = !s; if (s) { c.style.translate = `${s.x}px ${s.y}px`; fixed.push({ x: s.x, y: s.y, w: 20, h: 20 }); } }
      const you = lines.querySelector<HTMLElement>("[data-you]"), here = w.spot(0, 0); if (you && here) { you.style.translate = `${here.x}px ${here.y}px`; fixed.push({ x: here.x, y: here.y, w: 26, h: 26 }); }
      const tags = [...lines.querySelectorAll<HTMLElement>("[data-id]")], first = (id: string) => (id === cur.current.selected ? 0 : cur.current.list.find((s) => s.id === id)?.own ? 1 : 2);
      const spots = tags.map((tag) => ({ tag, s: by.get(tag.dataset["id"]!) })).filter((x) => x.s && !x.s.behind).sort((a, b) => first(a.s!.id) - first(b.s!.id));
      const placed = placeNames(spots.map(({ tag, s }) => ({ id: s!.id, x: s!.x, y: s!.y, r: s!.r, w: tag.offsetWidth, h: tag.offsetHeight })), size, fixed, turned.current.sides);
      for (const tag of tags) { const l = placed.get(tag.dataset["id"]!); tag.classList.toggle("off", !l); if (l) { tag.style.translate = `${Math.round(l.x)}px ${Math.round(l.y)}px`; turned.current.sides.set(tag.dataset["id"]!, l.side); } }
    };
    const size = () => w.resize(el.clientWidth, el.clientHeight); size();
    const watch = new ResizeObserver(size); watch.observe(el);
    const wheel = (e: WheelEvent) => { if (!e.ctrlKey && !e.metaKey) return; e.preventDefault(); w.view.far = Math.max(34, Math.min(120, w.view.far * Math.exp(e.deltaY * 0.004))); w.ask(); };
    // The rain runs the way the phone leans, once the person has turned the compass on.
    const lean = (e: DeviceOrientationEvent) => { if (e.gamma === null || e.beta === null) return; const x = Math.sin(e.gamma * rad), y = Math.sin(e.beta * rad), n = Math.max(0.35, Math.hypot(x, y)); w.lean = { x: x / n, y: y / n }; };
    const lost = (e: Event) => { e.preventDefault(); };
    el.addEventListener("wheel", wheel, { passive: false }); window.addEventListener("deviceorientation", lean); canvas.current!.addEventListener("webglcontextlost", lost);
    return () => { watch.disconnect(); el.removeEventListener("wheel", wheel); window.removeEventListener("deviceorientation", lean); w.end(); world.current = null; };
  }, [pack, calm]);
  useEffect(() => { const w = world.current; if (w) { w.follow = selected ?? null; w.fly(crafts); } }, [crafts, selected, pack, calm]);
  const tenth = Math.floor(t / 60) * 60;
  useEffect(() => { world.current?.set({ sun: { bearing: bearing(at, subsolarPoint(tenth)), up: sunAltitude(at, tenth) }, ...weather }); }, [at, tenth, weather, pack, calm]);
  useEffect(() => { const w = world.current; if (w) { w.view.heading = heading + turned.current.by; w.ask(); } }, [heading, pack, calm]);

  const local = (e: PointerEvent) => { const b = box.current!.getBoundingClientRect(); return { x: e.clientX - b.left, y: e.clientY - b.top }; };
  const down = (e: PointerEvent) => { const d = turned.current; if (!d.pointers.size) d.moved = 0; d.pointers.set(e.pointerId, local(e)); try { e.currentTarget.setPointerCapture(e.pointerId); } catch { /* gone */ } };
  const move = (e: PointerEvent) => {
    const w = world.current, d = turned.current, was = d.pointers.get(e.pointerId); if (!w || !was) return;
    const p = local(e), other = [...d.pointers].find(([id]) => id !== e.pointerId)?.[1]; d.pointers.set(e.pointerId, p); d.moved += Math.hypot(p.x - was.x, p.y - was.y);
    if (other) w.view.far = Math.max(34, Math.min(120, w.view.far * (Math.hypot(was.x - other.x, was.y - other.y) / Math.max(1, Math.hypot(p.x - other.x, p.y - other.y)))));
    else { d.by -= (p.x - was.x) * 0.28; w.view.heading = cur.current.heading + d.by; w.view.down = Math.max(9, Math.min(84, w.view.down + (p.y - was.y) * (e.pointerType === "mouse" ? 0.2 : 0))); if (cur.current.weather.rain) w.wipe(p.x, p.y); }
    w.ask();
  };
  const up = (e: PointerEvent) => {
    const d = turned.current, tap = d.pointers.delete(e.pointerId) && d.moved < 6 && e.type === "pointerup"; if (!tap) return;
    const p = local(e); let best = 34, id: string | undefined;
    world.current?.onDraw && names.current?.querySelectorAll<HTMLElement>("[data-id]"); for (const s of seenNow.current) { const far = Math.hypot(s.x - p.x, s.y - p.y) - s.r * 0.4; if (far < best) { best = far; id = s.id; } }
    if (id) onPick(id);
  };
  const seenNow = useRef<{ id: string; x: number; y: number; r: number }[]>([]);
  useEffect(() => { const w = world.current; if (!w?.onDraw) return; const paint = w.onDraw; w.onDraw = (s) => { seenNow.current = s; paint(s); }; return () => { w.onDraw = paint; }; }, [pack, calm]);

  return (
    <div ref={box} className={cx("sky3", facing && "turning")} role="img" aria-label={label}>
      <canvas ref={canvas} aria-hidden="true" onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} />
      <div ref={names} className="sky3-names" aria-hidden="true">
        {LETTERS.map(([l, b]) => <span key={l} data-way={b} className="sky3-way">{l}</span>)}
        <span data-you className="sky3-you" />
        {list.map((s) => <span key={s.id} data-id={s.id} className={cx("sky3-name off", !modelFor(s.plane.type) && "plain", s.id === selected && "on", s.own && "own")}><b>{s.name}</b><i>{feet(s.plane.altitudeFt)}{(s.plane.climbFpm ?? 0) > 200 ? " ↑" : (s.plane.climbFpm ?? 0) < -200 ? " ↓" : ""}</i></span>)}
      </div>
      {children}
    </div>
  );
}
