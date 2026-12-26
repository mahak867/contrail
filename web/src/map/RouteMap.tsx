// An interactive map with routes on it: a drawn globe, a flat map with borders, towns and roads, or a globe of satellite
// pictures. All are made here from public-domain data served with the app: no map service.
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState, type CSSProperties, type KeyboardEvent, type PointerEvent, type ReactElement } from "react";
import { greatCircle, type Coord } from "../core/geo";
import { code, now, type AirportRef } from "../core/models";
import { Button, cx, IconButton, Segmented, toast, useCalm, useNow, useScheme } from "../ui";
import { airports } from "../core/airports";
import { changeSettings, settings, type MapStyle } from "../store/settings";
import { useStore } from "../store/store";
import { loadNames, startMap } from "./basemap";
import { CLOSEST, Earth } from "./earth";
import * as flat from "./flat";
import { land, loadLand } from "./land";
import * as round from "./logic";
import type { Plane3D } from "./plane3d";
import { distanceToLine, ease, frame, moveTime, routeWords, type Camera, type Insets, type Size } from "./logic";
import "./map.css";
import { measureAgain } from "./names";
import { countryAt, placeWords, facing, find, forget, framePoints, loadCountries, readCountries, TROUBLE, where, type Me } from "./where";
import { COLOURS, INDIA, nameGlobe, paintOver, paintFlat, paintGlobe, paintRoutes, type Colours, type Painted, type View } from "./paint";
export { prefetchMap } from "./land";

export interface MapRoute {
  id: string; from: AirportRef; to: AirportRef; style: "active" | "planned" | "flown" | "quiet";
  /** 0..1 already flown along the great circle; solid behind, dashed ahead. */
  progress?: number;
  plane?: { at: Coord; track: number; live: boolean; /** Type code, and the colour for its tail. */ type?: string; accent?: number };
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
  /** Offers the other maps beside the globe, and follows the person's choice. Left out, only a map with buttons does. */
  switcher?: boolean;
  /** The map behind the list of flights: in satellite it shows the whole Earth, turns slowly while nothing is picked,
   *  and offers to show where the person is. */
  home?: boolean;
}
const VIEWS = [{ id: "globe", label: "Globe" }, { id: "detailed", label: "Map" }, { id: "satellite", label: "Satellite" }] as const;
/** Degrees a second: a full turn takes four minutes. */
const TURN = 1.5;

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
  touched: boolean; framedFor: string; focus: string | undefined; flat: boolean; earth: Earth | null; me: Me | null;
  /** Turning by itself: when it last moved, and how long the last frames took. */
  spin: boolean; spunAt: number; slow: number; /** It has faced its first side, so it stays where it has turned to. */ faced: boolean;
  /** Draw now, however soon after the last frame. */ now: boolean; wait: ReturnType<typeof setTimeout> | undefined; /** How often the person has taken hold of the map. */ holds: number;
  /** The flight's own plane as a small solid model, for the route in focus. */ solid: Plane3D | null; solidFor: string | undefined;
  pointers: Map<number, { x: number; y: number }>; travelled: number; lastTap: { t: number; x: number; y: number };
}

export function RouteMap(p: Props): ReactElement {
  const root = useRef<HTMLDivElement>(null), globe = useRef<HTMLCanvasElement>(null), top = useRef<HTMLCanvasElement>(null), pulses = useRef<HTMLDivElement>(null);
  const scheme = useScheme(), calm = useCalm(), minute = useNow(120);
  const offered = p.switcher ?? p.controls !== false, chosen = useStore(settings, (x) => x.map), view: MapStyle = offered ? chosen : "globe", detailed = view === "detailed", satellite = view === "satellite";
  const [still, setStill] = useState(false), here = useStore(where, (x) => x), photo = useRef<HTMLCanvasElement>(null), box = useRef<HTMLDivElement>(null), pressed = useRef(false);
  const buttons = p.controls !== false || detailed || satellite;
  // On a phone the detailed map gains the zoom buttons, so routes keep clear of them.
  const insets: Insets = useMemo(() => { const i = { top: 0, right: 0, bottom: 0, left: 0, ...p.insets }; return p.controls === false && (detailed || satellite) ? { ...i, top: Math.max(i.top, 56), right: Math.max(i.right, 62) } : i; }, [detailed, satellite, p.controls, p.insets?.top, p.insets?.right, p.insets?.bottom, p.insets?.left]);
  const alone = Boolean(satellite && p.home && !p.focus), turning = alone && !still && !calm;
  const cur = useRef({ p, insets, scheme, calm, detailed, satellite, alone });
  cur.current = { p, insets, scheme, calm, detailed, satellite, alone };
  const live = useRef<Live>({
    cam: null, size: { w: 0, h: 0 }, look: null, painted: { lines: [], planes: [] }, frame: 0, globeStale: true, moving: false, settle: undefined, flight: null,
    touched: false, framedFor: "", focus: undefined, flat: detailed, earth: null, me: where.get().me, spin: false, spunAt: 0, slow: 0, faced: false, now: false, wait: undefined, holds: 0, solid: null, solidFor: undefined, pointers: new Map(), travelled: 0, lastTap: { t: 0, x: 0, y: 0 },
  });

  const middle = useCallback(() => { const f = frame(live.current.size, cur.current.insets); return { x: f.x + f.w / 2, y: f.y + f.h / 2 }; }, []);
  /** The camera's moves for the map on show. */
  const by = () => (live.current.flat ? flat : round);
  const clamp = useCallback((c: Camera): Camera => (live.current.flat ? flat.clampCamera(c, live.current.size, middle().y) : (() => { const g = round.clampCamera(c, live.current.size); return cur.current.satellite ? { ...g, k: Math.min(g.k, CLOSEST) } : g; })()), [middle]);

  const paint = useCallback(() => {
    const s = live.current, el = root.current;
    s.frame = 0;
    const under = globe.current?.getContext("2d"), over = top.current?.getContext("2d");
    if (!el || !under || !over || !s.cam || !s.size.w) return;
    if (s.flight) {
      const f = s.flight, t = Math.min(1, (performance.now() - f.start) / f.time);
      s.cam = by().between(f.from, f.to, ease(t)); s.globeStale = true;
      if (t >= 1) { s.flight = null; s.moving = false; }
    }
    if (s.spin && !s.flight) {
      const t = performance.now(), gone = t - s.spunAt;
      // About 30 frames a second is smooth at this pace, and half the work.
      if (gone < 30 && !s.now) { s.frame = requestAnimationFrame(paint); return; }
      // On a phone the list can cover the map: no need to turn it then.
      if (cur.current.p.controls === false && scrollY > s.size.h && !s.now) { s.spunAt = t; clearTimeout(s.wait); s.wait = setTimeout(() => { if (s.spin) s.frame ||= requestAnimationFrame(paint); }, 500); return; }
      if (s.spunAt) {
        s.cam = { ...s.cam, lon: round.wrapLon(s.cam.lon - (TURN * Math.min(gone, 100)) / 1000) };
        s.slow = s.slow * 0.96 + Math.min(gone, 400) * 0.04;
        if (s.slow > 90) { s.spin = false; setStill(true); }
      }
      s.spunAt = t; s.globeStale = true;
    }
    s.now = false;
    s.look ??= readColours(el);
    const m = middle(), v: View = { size: s.size, cx: m.x, cy: m.y, cam: s.cam, colours: s.look.colours, font: s.look.font, dark: cur.current.scheme === "dark" || cur.current.satellite, flat: s.flat, me: cur.current.satellite && cur.current.p.home ? s.me : null };
    if (s.globeStale) {
      s.globeStale = false;
      if (s.flat) paintFlat(under, v, cur.current.p.routes, now(), () => { s.globeStale = true; s.frame ||= requestAnimationFrame(paint); });
      else if (cur.current.satellite) {
        const busy = s.moving || s.spin;
        s.earth?.draw(s.size, Math.min(3, window.devicePixelRatio || 1), m.x, m.y, s.cam, now(), busy);
        paintOver(under, v, busy ? (land.low ?? land.high) : (land.high ?? land.low), land.names, cur.current.p.routes, !busy);
      } else { paintGlobe(under, v, s.moving ? (land.low ?? land.high) : (land.high ?? land.low), now()); if (land.names && cur.current.p.controls !== false) nameGlobe(under, v, land.names, cur.current.p.routes); }
    }
    s.painted = paintRoutes(over, v, cur.current.p.routes, cur.current.p.focus, s.solid?.loaded ? s.solidFor : undefined);
    const own = s.solid && cur.current.p.routes.find((r) => r.id === s.solidFor), spot = s.painted.solid;
    if (s.solid && own?.plane?.type) {
      const small = Math.min(s.size.w, s.size.h) < 500;
      s.solid.show({ x: spot?.x ?? -999, y: spot?.y ?? -999, turn: spot?.turn ?? 0, track: own.plane.track, at: own.plane.at, type: own.plane.type, accent: own.plane.accent ?? 0x12408f, px: small ? 76 : 98, secs: now() });
    }
    for (const ring of pulses.current?.children ?? []) {
      const at = s.painted.planes.find((x) => x.id === (ring as HTMLElement).dataset.id);
      (ring as HTMLElement).hidden = !at;
      if (at) (ring as HTMLElement).style.transform = `translate(${at.x}px, ${at.y}px)`;
    }
    if (s.flight || s.spin) s.frame = requestAnimationFrame(paint);
  }, [middle]);
  /** Asks for one repaint; `all` redraws the globe too, not only the routes. */
  const ask = useCallback((all: boolean) => {
    const s = live.current;
    s.globeStale ||= all;
    s.frame ||= requestAnimationFrame(paint);
  }, [paint]);

  const moveTo = useCallback((to: Camera, quick = false) => {
    const s = live.current;
    to = clamp(to);
    if (!s.cam || cur.current.calm || document.hidden) { s.cam = to; s.flight = null; s.moving = false; ask(true); return; }
    s.flight = { from: s.cam, to, start: performance.now(), time: quick ? 200 : moveTime(s.cam, to) };
    s.moving = true; ask(true);
  }, [ask, clamp]);
  /** Someone has taken hold: it stops turning at once, and nothing else moves it. */
  const hold = useCallback(() => { const s = live.current; s.holds++; if (s.spin) { s.spin = false; setStill(true); } }, []);
  /** Moves by hand: the light outlines while it moves, the detailed ones a moment after it stops. */
  const nudge = useCallback((cam: Camera) => {
    const s = live.current;
    s.cam = clamp(cam); s.flight = null; s.touched = true; s.moving = true; hold();
    clearTimeout(s.settle);
    s.settle = setTimeout(() => { s.moving = false; ask(true); }, 180);
    ask(true);
  }, [ask, clamp, hold]);

  const framing = useCallback((flights = false): Camera => {
    const { p: { routes, focus }, insets: i, alone } = cur.current, f = frame(live.current.size, i);
    // The whole Earth, from the side this device's clock is on until something better is known.
    if (alone && !flights) {
      const s = live.current, lon = s.faced && s.cam ? s.cam.lon : s.me?.lon ?? facing(Intl.DateTimeFormat().resolvedOptions().timeZone, airports?.all ?? []);
      s.faced = Boolean(airports);
      return clamp({ lat: 16, lon, k: Math.min(f.w, f.h) * 0.45 });
    }
    const chosen = routes.filter((r) => r.id === focus);
    const places = (chosen.length ? chosen : routes).flatMap((r) => greatCircle(r.from, r.to, 12));
    // Room for the airport names, less of it on a small map.
    const side = Math.min(44, f.w * 0.12), end = Math.min(40, f.h * 0.14);
    return clamp(by().fit(places, { w: f.w - side * 2, h: f.h - end * 2 }));
  }, [clamp]);
  const refit = useCallback(() => { const s = live.current; s.touched = false; hold(); moveTo(framing(true)); }, [framing, hold, moveTo]);
  /** Turns to the country someone is in, all of it, and no closer than the pictures are clear. */
  const visit = useCallback((me: Me) => {
    const s = live.current;
    hold(); setStill(true); s.touched = true;
    const holds = s.holds, f = frame(s.size, cur.current.insets), under = cur.current.p.controls === false ? 52 : 104, room = { w: f.w * 0.9, h: (f.h - under) * 0.9 }, near = { ...me, k: Math.min(f.w, f.h) * 1.4 };
    // They may have hidden it, left, or moved the globe themselves while the outlines loaded.
    const go = (to: Camera) => { if (root.current && cur.current.alone && s.holds === holds) moveTo(to); };
    loadCountries().then((d) => {
      if (where.get().me !== me) return;
      const all = readCountries(d, INDIA), at = countryAt(me, all);
      where.set({ place: placeWords(me, at, all, airports?.all ?? []) });
      if (!at) { go(near); return; }
      // Up a little, so the buttons along the bottom cover sea or a neighbour and not the country.
      const c = round.fit([...framePoints(at.country, at.part), me], room);
      go({ ...c, lat: c.lat - (Math.asin(Math.min(0.5, under / 2 / c.k)) * 180) / Math.PI });
    // Without the outlines there is still the dot and the part of the world round it.
    }, () => { if (where.get().me === me) go(near); });
  }, [hold, moveTo]);

  // Size and fonts.
  useLayoutEffect(() => {
    const el = root.current!, s = live.current;
    const size = () => {
      const w = el.clientWidth, h = el.clientHeight, dpr = Math.min(3, window.devicePixelRatio || 1);
      if (!w || !h) return;
      for (const c of [globe.current!, top.current!, photo.current].filter((x) => x !== null)) {
        if (c.width !== Math.round(w * dpr) || c.height !== Math.round(h * dpr)) { c.width = Math.round(w * dpr); c.height = Math.round(h * dpr); }
        if (c !== photo.current) c.getContext("2d")?.setTransform(dpr, 0, 0, dpr, 0, 0);
      }
      s.size = { w, h };
      if (!s.cam || !s.touched) { s.cam = framing(); s.flight = null; s.moving = false; } else s.cam = clamp(s.cam);
      // Painted now, not next frame, because sizing a canvas clears it.
      s.globeStale = true; s.now = true; cancelAnimationFrame(s.frame); paint();
    };
    size();
    const watch = typeof ResizeObserver === "function" ? new ResizeObserver(size) : null;
    watch?.observe(el);
    let here = true;
    // Names are drawn again once their typeface is here; a rare letter can bring one in later.
    const typeface = () => { if (here) { measureAgain(); ask(true); } };
    void document.fonts?.ready.then(typeface);
    document.fonts?.addEventListener?.("loadingdone", typeface);
    const wheel = (e: WheelEvent) => {
      const focused = document.activeElement === top.current;
      if (!s.cam || !(cur.current.p.controls || focused || e.ctrlKey || e.metaKey)) return;
      e.preventDefault();
      const box = el.getBoundingClientRect(), m = middle(), step = e.deltaY * (e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 100 : 1);
      nudge(by().zoomAt(s.cam, Math.exp(-Math.max(-240, Math.min(240, step)) * (e.ctrlKey ? 0.008 : 0.0022)), e.clientX - box.left - m.x, e.clientY - box.top - m.y, s.size));
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => { here = false; document.fonts?.removeEventListener?.("loadingdone", typeface); watch?.disconnect(); el.removeEventListener("wheel", wheel); cancelAnimationFrame(s.frame); s.frame = 0; clearTimeout(s.settle); clearTimeout(s.wait); };
  }, [ask, clamp, framing, middle, nudge, paint]);

  // Another map opens on the same place, at the same size, when the person has moved this one.
  const before = useRef(view);
  useLayoutEffect(() => {
    const s = live.current, old = before.current;
    let on = true;
    const again = () => { if (on) ask(true); };
    const back = (why: string) => { if (on) { changeSettings({ map: "globe" }); toast(why); } };
    if (old !== view) {
      const was = s.flight?.to ?? s.cam;
      before.current = view; s.flat = detailed; s.flight = null; s.moving = false; s.look = null;
      setStill(false); s.slow = 33; s.faced = false;
      if (cur.current.alone) s.touched = false;
      if (s.size.w) s.cam = was && s.touched ? clamp(detailed ? flat.fromGlobe(was) : old === "detailed" ? flat.toGlobe(was) : was) : framing();
    }
    if (satellite && photo.current) {
      const c = photo.current, dpr = Math.min(3, window.devicePixelRatio || 1);
      c.width = Math.round(s.size.w * dpr); c.height = Math.round(s.size.h * dpr);
      try { s.earth = new Earth(c, again, () => back("The satellite view stopped, so here's the drawn globe.")); s.earth.start().catch(() => back("The satellite pictures couldn't load. Try again when you're online.")); }
      catch { queueMicrotask(() => back("This browser can't show the satellite view.")); }
      loadNames(again);
    }
    if (old !== view) {
      s.globeStale = true; s.now = true; cancelAnimationFrame(s.frame); paint();
      if (!cur.current.calm) globe.current?.animate?.([{ opacity: 0.2 }, { opacity: 1 }], { duration: 260, easing: "ease-out" });
    }
    if (!detailed) void loadLand(again);
    else startMap(again).catch(() => back("The detailed map couldn't load. Try again when you're online."));
    return () => { on = false; s.earth?.end(); s.earth = null; };
  }, [view, detailed, satellite, ask, clamp, framing, paint]);
  // Turning by itself, from the moment nothing is picked until the person does anything.
  useEffect(() => {
    const s = live.current;
    s.spin = turning; s.spunAt = 0;
    if (turning) { s.slow = 33; ask(true); } else if (satellite) ask(true);
  }, [turning, satellite, ask]);
  // Coming back to the list of flights sets the Earth turning again.
  useEffect(() => { if (alone) setStill(Boolean(live.current.me)); }, [alone]);
  // A position goes on this map wherever the answer finds it, also after a look at a flight in between.
  useEffect(() => {
    live.current.me = here.me; ask(false);
    if (here.me && alone && where.get().place === null) visit(here.me);
  }, [here.me, alone, ask, visit]);
  // The button that was pressed goes away, so the keyboard moves on to the one that took its place.
  useEffect(() => {
    if (!pressed.current || here.finding) return;
    pressed.current = false;
    if (!document.activeElement || document.activeElement === document.body) box.current?.querySelector("button")?.focus({ preventScroll: true });
  }, [here.me, here.finding, here.trouble]);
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

  // The solid plane, once a flight in the air is picked and its type has a model. The drawn one stays until then, and wherever 3D can't run.
  const model = useRef<HTMLCanvasElement>(null), flying = p.routes.find((r) => r.id === p.focus && r.plane?.type), solid = flying?.id;
  useEffect(() => {
    if (!solid || !model.current) return;
    let on = true; const s = live.current, c = model.current;
    void import("./plane3d").then(({ Plane3D, hasModel }) => {
      if (!on || !hasModel(cur.current.p.routes.find((r) => r.id === solid)?.plane?.type)) return;
      try { s.solid = new Plane3D(c, () => { ask(false); }); s.solidFor = solid; ask(false); } catch { /* the drawn plane stays */ }
    }, () => undefined);
    return () => { on = false; s.solid?.end(); s.solid = null; s.solidFor = undefined; };
  }, [solid, ask]);

  const local = (e: { clientX: number; clientY: number }) => { const b = root.current!.getBoundingClientRect(); return { x: e.clientX - b.left, y: e.clientY - b.top }; };
  const routeAt = (at: { x: number; y: number }, reach: number): string | undefined => {
    let best: string | undefined, near = reach;
    for (const l of live.current.painted.lines) { const d = distanceToLine(at.x, at.y, l.pts); if (d <= near) { near = d; best = l.id; } }
    return best;
  };
  const down = (e: PointerEvent<HTMLCanvasElement>) => {
    if (e.button) return;
    const s = live.current;
    hold();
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
    if (!other) { nudge(by().drag(s.cam, at.x - was.x, at.y - was.y)); return; }
    const m = middle(), before = Math.hypot(was.x - other.x, was.y - other.y), after = Math.hypot(at.x - other.x, at.y - other.y);
    const mid = { x: (at.x + other.x) / 2 - m.x, y: (at.y + other.y) / 2 - m.y };
    nudge(by().drag(by().zoomAt(s.cam, after / Math.max(1, before), mid.x, mid.y, s.size), (at.x - was.x) / 2, (at.y - was.y) / 2));
  };
  const up = (e: PointerEvent<HTMLCanvasElement>) => {
    const s = live.current, tap = s.pointers.delete(e.pointerId) && s.travelled < 5 && e.type === "pointerup";
    if (!tap || !s.cam) return;
    const at = local(e), t = performance.now(), again = t - s.lastTap.t < 320 && Math.hypot(at.x - s.lastTap.x, at.y - s.lastTap.y) < 28;
    s.lastTap = again ? { t: 0, x: 0, y: 0 } : { t, ...at };
    if (again) { const m = middle(); s.touched = true; moveTo(by().zoomAt(s.cam, 2.2, at.x - m.x, at.y - m.y, s.size)); return; }
    const id = p.onPick && routeAt(at, e.pointerType === "mouse" ? 9 : 20);
    if (id) p.onPick!(id);
  };
  const zoom = (times: number) => {
    const s = live.current, from = s.flight?.to ?? s.cam;
    if (!from) return;
    if (satellite && times > 1 && from.k > CLOSEST * 0.98) { toast("The satellite pictures blur any closer. The map goes on.", { label: "Open the map", run: () => changeSettings({ map: "detailed" }) }); return; }
    hold(); s.touched = true; moveTo(by().zoomAt(from, times, 0, 0, s.size));
  };
  const keys = (e: KeyboardEvent) => {
    const s = live.current, from = s.flight?.to ?? s.cam;
    if (!from || e.metaKey || e.ctrlKey || e.altKey) return;
    const turn: Record<string, [number, number]> = { ArrowLeft: [70, 0], ArrowRight: [-70, 0], ArrowUp: [0, 70], ArrowDown: [0, -70] };
    if (turn[e.key]) { hold(); s.touched = true; moveTo(by().drag(from, ...turn[e.key]!), true); }
    else if (e.key === "+" || e.key === "=") zoom(1.5);
    else if (e.key === "-" || e.key === "_") zoom(1 / 1.5);
    else if (e.key === "0") refit();
    else return;
    e.preventDefault();
  };

  const said = here.trouble ? TROUBLE[here.trouble] : here.finding ? "Finding you" : here.me ? (here.place ?? "This is where you are") : "";
  return (
    <div ref={root} className={cx("rmap", (p.controls || ((detailed || satellite) && p.controls === false)) && "rmap-free", p.controls === false && "rmap-phone", satellite && "rmap-sat", p.className)} role="group" aria-label={p.label}>
      {satellite && <canvas ref={photo} aria-hidden="true" />}
      <canvas ref={globe} aria-hidden="true" />
      <div ref={pulses} aria-hidden="true">{p.routes.filter((r) => r.plane?.live).map((r) => <span key={r.id} data-id={r.id} className="rmap-pulse" hidden />)}</div>
      <canvas ref={top} className="rmap-top" role="application" aria-label={`${detailed ? "Detailed map. Arrow keys move it" : satellite ? "Satellite globe. Arrow keys turn it" : "Globe. Arrow keys turn it"}, plus and minus zoom, zero shows the whole route.`} tabIndex={0}
        onPointerDown={down} onPointerMove={move} onPointerUp={up} onPointerCancel={up} onKeyDown={keys} />
      {solid && <canvas key={solid} ref={model} className="rmap-solid" width={1} height={1} aria-hidden="true" />}
      <ul className="vh">{p.routes.map((r) => <li key={r.id}>{routeWords(r)}</li>)}</ul>
      {buttons && (
        <div className={cx("rmap-buttons", p.controls === false && "rmap-corner")} style={p.controls === false ? undefined : { top: insets.top + 12, right: insets.right + 12 }}>
          <IconButton icon="plus" label="Zoom in" look="glass" size={20} onClick={() => zoom(1.8)} />
          <IconButton icon="minus" label="Zoom out" look="glass" size={20} onClick={() => zoom(1 / 1.8)} />
          <IconButton icon="target" label={p.focus ? "Show the whole route" : "Show all routes"} look="glass" size={20} onClick={refit} />
          {alone && !calm && <IconButton icon={turning ? "pause" : "play"} label={turning ? "Stop the globe turning" : "Turn the globe slowly"} look="glass" size={20} onClick={() => { if (turning) setStill(true); else { live.current.touched = false; moveTo(framing()); setStill(false); } }} />}
        </div>
      )}
      {offered && <div className={cx("rmap-views", p.controls !== false && "rmap-under")} style={p.controls === false ? undefined : middled(insets, 0)}><Segmented label="Kind of map" options={VIEWS} value={view} onChange={(map) => changeSettings({ map })} /></div>}
      {satellite && p.home && (
        <div ref={box} className="rmap-here rmap-under" style={middled(insets, p.controls === false ? 0 : 60)}>
          <div className={here.me ? "rmap-found" : undefined}>
            {/* Always there, so a screen reader hears it when the words arrive. */}
            <p role="status" className={said ? undefined : "vh"}>{said}</p>
            {here.me && <IconButton icon="close" label="Hide my location" size={18} onClick={() => { pressed.current = true; forget(); }} />}
          </div>
          {!here.me && (
            <><Button kind="quiet" small icon="locate" busy={here.finding} onClick={() => { pressed.current = true; void find(); }}>{here.trouble ? "Try again" : "Show where I am"}</Button>
              {!here.trouble && !here.finding && <p>Stays on this device</p>}</>
          )}
        </div>
      )}
    </div>
  );
}
/** Centred along the bottom of the part of the map that nothing covers. */
const middled = (i: Insets, up: number) => ({ bottom: i.bottom + 10 + up, "--mid": `calc(50% + ${(i.left - i.right) / 2}px)` }) as CSSProperties;
