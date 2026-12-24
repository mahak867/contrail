// An interactive globe with routes on it, drawn here from public-domain outlines: no tiles, no map service.
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, type KeyboardEvent, type PointerEvent, type ReactElement } from "react";
import { greatCircle, type Coord } from "../core/geo";
import { code, now, type AirportRef } from "../core/models";
import { cx, IconButton, useCalm, useNow, useScheme } from "../ui";
import { land, loadLand } from "./land";
import { between, clampCamera, distanceToLine, drag, ease, fit, frame, moveTime, routeWords, zoomAt, type Camera, type Insets, type Size } from "./logic";
import "./map.css";
import { COLOURS, paintGlobe, paintRoutes, type Colours, type Painted, type View } from "./paint";
export { prefetchMap } from "./land";

export interface MapRoute {
  id: string; from: AirportRef; to: AirportRef; style: "active" | "planned" | "flown" | "quiet";
  /** 0..1 already flown along the great circle; solid behind, dashed ahead. */
  progress?: number;
  plane?: { at: Coord; track: number; live: boolean };
  /** The route's name in the list screen readers get; the two cities when left out. */
  label?: string;
}
export type MapInsets = Insets;
interface Props {
  routes: MapRoute[];
  /** Framed; all routes when absent. */
  focus?: string;
  onPick?: (id: string) => void;
  label: string;
  /** Parts of the map covered by something else: routes are framed in what is left. */
  insets?: Partial<MapInsets>;
  className?: string;
  /** True for a map that is the screen: the wheel zooms and touches turn it at once. Left out, the page keeps
   *  scrolling until the map is clicked. False also hides the buttons. */
  controls?: boolean;
}

/** Reads the CSS colours as the canvas can use them (it can't resolve light-dark() or variables itself). */
function readColours(el: HTMLElement): { colours: Colours; font: string } {
  const probe = document.createElement("span");
  probe.className = "rmap-probe"; el.append(probe);
  const style = getComputedStyle(probe), colours = {} as Colours;
  for (const name of COLOURS) { probe.style.color = `var(--${name})`; colours[name] = style.color; }
  const font = style.fontFamily || "sans-serif";
  probe.remove();
  return { colours, font };
}

interface Live {
  cam: Camera | null; size: Size; look: ReturnType<typeof readColours> | null; painted: Painted;
  frame: number; globeStale: boolean; moving: boolean; settle: ReturnType<typeof setTimeout> | undefined;
  flight: { from: Camera; to: Camera; start: number; time: number } | null;
  /** The person has moved the map, so new data no longer moves it. */
  touched: boolean; framedFor: string; focus: string | undefined;
  pointers: Map<number, { x: number; y: number }>; travelled: number; lastTap: { t: number; x: number; y: number };
}

export function RouteMap(p: Props): ReactElement {
  const root = useRef<HTMLDivElement>(null), globe = useRef<HTMLCanvasElement>(null), top = useRef<HTMLCanvasElement>(null), pulses = useRef<HTMLDivElement>(null);
  const scheme = useScheme(), calm = useCalm(), minute = useNow(120);
  const insets: Insets = useMemo(() => ({ top: 0, right: 0, bottom: 0, left: 0, ...p.insets }), [p.insets?.top, p.insets?.right, p.insets?.bottom, p.insets?.left]);
  const cur = useRef({ p, insets, scheme, calm });
  cur.current = { p, insets, scheme, calm };
  const live = useRef<Live>({
    cam: null, size: { w: 0, h: 0 }, look: null, painted: { lines: [], planes: [] }, frame: 0, globeStale: true, moving: false, settle: undefined, flight: null,
    touched: false, framedFor: "", focus: undefined, pointers: new Map(), travelled: 0, lastTap: { t: 0, x: 0, y: 0 },
  });

  const middle = useCallback(() => { const f = frame(live.current.size, cur.current.insets); return { x: f.x + f.w / 2, y: f.y + f.h / 2 }; }, []);

  const paint = useCallback(() => {
    const s = live.current, el = root.current;
    s.frame = 0;
    const under = globe.current?.getContext("2d"), over = top.current?.getContext("2d");
    if (!el || !under || !over || !s.cam || !s.size.w) return;
    if (s.flight) {
      const f = s.flight, t = Math.min(1, (performance.now() - f.start) / f.time);
      s.cam = between(f.from, f.to, ease(t)); s.globeStale = true;
      if (t >= 1) { s.flight = null; s.moving = false; }
    }
    s.look ??= readColours(el);
    const m = middle(), v: View = { size: s.size, cx: m.x, cy: m.y, cam: s.cam, colours: s.look.colours, font: s.look.font, dark: cur.current.scheme === "dark" };
    if (s.globeStale) { paintGlobe(under, v, s.moving ? (land.low ?? land.high) : (land.high ?? land.low), now()); s.globeStale = false; }
    s.painted = paintRoutes(over, v, cur.current.p.routes, cur.current.p.focus);
    for (const ring of pulses.current?.children ?? []) {
      const at = s.painted.planes.find((x) => x.id === (ring as HTMLElement).dataset.id);
      (ring as HTMLElement).hidden = !at;
      if (at) (ring as HTMLElement).style.transform = `translate(${at.x}px, ${at.y}px)`;
    }
    if (s.flight) s.frame = requestAnimationFrame(paint);
  }, [middle]);
  /** Asks for one repaint; `all` redraws the globe too, not only the routes. */
  const ask = useCallback((all: boolean) => {
    const s = live.current;
    s.globeStale ||= all;
    s.frame ||= requestAnimationFrame(paint);
  }, [paint]);

  const moveTo = useCallback((to: Camera, quick = false) => {
    const s = live.current;
    to = clampCamera(to, s.size);
    if (!s.cam || cur.current.calm || document.hidden) { s.cam = to; s.flight = null; s.moving = false; ask(true); return; }
    s.flight = { from: s.cam, to, start: performance.now(), time: quick ? 200 : moveTime(s.cam, to) };
    s.moving = true; ask(true);
  }, [ask]);
  /** Moves by hand: the light outlines while it moves, the detailed ones a moment after it stops. */
  const nudge = useCallback((cam: Camera) => {
    const s = live.current;
    s.cam = clampCamera(cam, s.size); s.flight = null; s.touched = true; s.moving = true;
    clearTimeout(s.settle);
    s.settle = setTimeout(() => { s.moving = false; ask(true); }, 180);
    ask(true);
  }, [ask]);

  const framing = useCallback((): Camera => {
    const { p: { routes, focus }, insets: i } = cur.current, f = frame(live.current.size, i);
    const chosen = routes.filter((r) => r.id === focus);
    const places = (chosen.length ? chosen : routes).flatMap((r) => greatCircle(r.from, r.to, 12));
    // Room for the airport names, less of it on a small map.
    const side = Math.min(44, f.w * 0.12), end = Math.min(40, f.h * 0.14);
    return clampCamera(fit(places, { w: f.w - side * 2, h: f.h - end * 2 }), live.current.size);
  }, []);
  const refit = useCallback(() => { live.current.touched = false; moveTo(framing()); }, [framing, moveTo]);

  // Size, outlines and fonts.
  useLayoutEffect(() => {
    const el = root.current!, s = live.current;
    const size = () => {
      const w = el.clientWidth, h = el.clientHeight, dpr = Math.min(3, window.devicePixelRatio || 1);
      if (!w || !h) return;
      for (const c of [globe.current!, top.current!]) {
        if (c.width !== Math.round(w * dpr) || c.height !== Math.round(h * dpr)) { c.width = Math.round(w * dpr); c.height = Math.round(h * dpr); }
        c.getContext("2d")?.setTransform(dpr, 0, 0, dpr, 0, 0);
      }
      s.size = { w, h };
      if (!s.cam || !s.touched) { s.cam = framing(); s.flight = null; s.moving = false; } else s.cam = clampCamera(s.cam, s.size);
      // Painted now, not next frame, because sizing a canvas clears it.
      s.globeStale = true; cancelAnimationFrame(s.frame); paint();
    };
    size();
    const watch = typeof ResizeObserver === "function" ? new ResizeObserver(size) : null;
    watch?.observe(el);
    let here = true;
    void loadLand(() => { if (here) ask(true); });
    void document.fonts?.ready.then(() => { if (here) ask(false); });
    const wheel = (e: WheelEvent) => {
      const focused = document.activeElement === top.current;
      if (!s.cam || !(cur.current.p.controls || focused || e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      const box = el.getBoundingClientRect(), m = middle(), step = e.deltaY * (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 100 : 1);
      nudge(zoomAt(s.cam, Math.exp(-Math.max(-240, Math.min(240, step)) * (e.ctrlKey ? 0.008 : 0.0022)), e.clientX - box.left - m.x, e.clientY - box.top - m.y, s.size));
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => { here = false; watch?.disconnect(); el.removeEventListener("wheel", wheel); cancelAnimationFrame(s.frame); s.frame = 0; clearTimeout(s.settle); };
  }, [ask, framing, middle, nudge, paint]);

  useEffect(() => { live.current.look = null; ask(true); }, [scheme, ask]);
  useEffect(() => { ask(true); }, [minute, ask]);
  // New routes or a new focus move the camera; a plane's progress only redraws.
  const key = `${Object.values(insets).join()}|${p.routes.map((r) => `${r.id}${code(r.from)}${code(r.to)}`).join()}`;
  useEffect(() => {
    const s = live.current, asked = s.focus !== p.focus;
    if (s.cam && s.size.w && s.framedFor && (asked || (s.framedFor !== key && !s.touched))) { if (asked) s.touched = false; moveTo(framing()); }
    s.framedFor = key; s.focus = p.focus;
  }, [key, p.focus, framing, moveTo]);
  useEffect(() => { ask(false); }, [p.routes, p.focus, ask]);

  const local = (e: { clientX: number; clientY: number }) => { const b = root.current!.getBoundingClientRect(); return { x: e.clientX - b.left, y: e.clientY - b.top }; };
  const routeAt = (at: { x: number; y: number }, reach: number): string | undefined => {
    let best: string | undefined, near = reach;
    for (const l of live.current.painted.lines) { const d = distanceToLine(at.x, at.y, l.pts); if (d <= near) { near = d; best = l.id; } }
    return best;
  };
  const down = (e: PointerEvent<HTMLCanvasElement>) => {
    if (e.button) return;
    const s = live.current;
    if (!s.pointers.size) s.travelled = 0; else s.travelled = 99;
    s.pointers.set(e.pointerId, local(e));
    try { e.currentTarget.setPointerCapture(e.pointerId); } catch { /* already gone */ }
  };
  const move = (e: PointerEvent<HTMLCanvasElement>) => {
    const s = live.current, was = s.pointers.get(e.pointerId), at = local(e);
    if (!was) { if (e.pointerType === "mouse" && p.onPick) e.currentTarget.style.cursor = routeAt(at, 9) ? "pointer" : ""; return; }
    if (!s.cam) return;
    s.travelled += Math.hypot(at.x - was.x, at.y - was.y);
    const other = [...s.pointers].find(([id]) => id !== e.pointerId)?.[1];
    s.pointers.set(e.pointerId, at);
    if (s.travelled < 5) return;
    if (!other) { nudge(drag(s.cam, at.x - was.x, at.y - was.y)); return; }
    const m = middle(), before = Math.hypot(was.x - other.x, was.y - other.y), after = Math.hypot(at.x - other.x, at.y - other.y);
    const mid = { x: (at.x + other.x) / 2 - m.x, y: (at.y + other.y) / 2 - m.y };
    nudge(drag(zoomAt(s.cam, after / Math.max(1, before), mid.x, mid.y, s.size), (at.x - was.x) / 2, (at.y - was.y) / 2));
  };
  const up = (e: PointerEvent<HTMLCanvasElement>) => {
    const s = live.current, tap = s.pointers.delete(e.pointerId) && s.travelled < 5 && e.type === "pointerup";
    if (!tap || !s.cam) return;
    const at = local(e), t = performance.now(), again = t - s.lastTap.t < 320 && Math.hypot(at.x - s.lastTap.x, at.y - s.lastTap.y) < 28;
    s.lastTap = again ? { t: 0, x: 0, y: 0 } : { t, ...at };
    if (again) { const m = middle(); s.touched = true; moveTo(zoomAt(s.cam, 2.2, at.x - m.x, at.y - m.y, s.size)); return; }
    const id = p.onPick && routeAt(at, e.pointerType === "mouse" ? 9 : 20);
    if (id) p.onPick!(id);
  };
  const zoom = (by: number) => {
    const s = live.current, from = s.flight?.to ?? s.cam;
    if (from) { s.touched = true; moveTo({ ...from, k: from.k * by }); }
  };
  const keys = (e: KeyboardEvent) => {
    const s = live.current, from = s.flight?.to ?? s.cam;
    if (!from || e.metaKey || e.ctrlKey || e.altKey) return;
    const turn: Record<string, [number, number]> = { ArrowLeft: [70, 0], ArrowRight: [-70, 0], ArrowUp: [0, 70], ArrowDown: [0, -70] };
    if (turn[e.key]) { s.touched = true; moveTo(drag(from, ...turn[e.key]!), true); }
    else if (e.key === "+" || e.key === "=") zoom(1.5);
    else if (e.key === "-" || e.key === "_") zoom(1 / 1.5);
    else if (e.key === "0") refit();
    else return;
    e.preventDefault();
  };

  return (
    <div ref={root} className={cx("rmap", p.controls && "rmap-free", p.className)} role="group" aria-label={p.label}>
      <canvas ref={globe} aria-hidden="true" />
      <div ref={pulses} aria-hidden="true">{p.routes.filter((r) => r.plane?.live).map((r) => <span key={r.id} data-id={r.id} className="rmap-pulse" hidden />)}</div>
      <canvas ref={top} className="rmap-top" role="application" aria-label="Globe. Arrow keys turn it, plus and minus zoom, zero shows the whole route." tabIndex={0}
        onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onKeyDown={keys} />
      <ul className="vh">{p.routes.map((r) => <li key={r.id}>{routeWords(r)}</li>)}</ul>
      {p.controls !== false && (
        <div className="rmap-buttons" style={{ top: insets.top + 12, right: insets.right + 12 }}>
          <IconButton icon="plus" label="Zoom in" look="glass" size={20} onClick={() => zoom(1.8)} />
          <IconButton icon="minus" label="Zoom out" look="glass" size={20} onClick={() => zoom(1 / 1.8)} />
          <IconButton icon="target" label={p.focus ? "Show the whole route" : "Show all routes"} look="glass" size={20} onClick={refit} />
        </div>
      )}
    </div>
  );
}
