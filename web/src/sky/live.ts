// The browser side of the sky: planes from this app's own server, where the person is, and which way a phone points.
import { ensureSession } from "../data/api";
import { useCallback, useEffect, useRef, useState } from "react";
import type { Coord } from "../core/geo";
import { now, type Secs } from "../core/models";
import { growTrails, headingFrom, nextAsk, roundSpot, turnTowards, type Plane, type TrailPoint } from "./logic";

export interface Feed {
  planes: Plane[]; trails: Map<string, TrailPoint[]>;
  /** When the last good answer came; null until the first. */
  answeredAt: Secs | null;
  problem: "busy" | "offline" | null;
  /** The server turned live positions off since the page asked. */
  off: boolean;
}
const NOTHING: Feed = { planes: [], trails: new Map(), answeredAt: null, problem: null, off: false };

/** Asks for the planes around a spot every 5 seconds while the page shows, and less often after failures. */
export function usePlanes(spot: Coord | null): Feed & { retry: () => void } {
  const [feed, setFeed] = useState<Feed>(NOTHING), askNow = useRef(() => {});
  const r = spot && roundSpot(spot), key = r ? `lat=${r.lat}&lon=${r.lon}` : null;
  useEffect(() => {
    setFeed(NOTHING);
    if (!key) return;
    const stop = new AbortController(), trails = new Map<string, TrailPoint[]>();
    let failures = 0, timer: ReturnType<typeof setTimeout> | undefined, asking = false;
    const ask = async () => {
      clearTimeout(timer);
      if (document.hidden || asking || stop.signal.aborted) return;
      asking = true;
      try {
        await ensureSession();
        const res = await fetch(`/data/live/planes?${key}`, { signal: stop.signal });
        if (res.status === 501) { setFeed({ ...NOTHING, off: true }); return; }
        if (!res.ok) throw new Error("busy");
        const { planes } = (await res.json()) as { planes: Plane[] };
        failures = 0;
        growTrails(trails, planes, now());
        setFeed({ planes, trails: new Map(trails), answeredAt: now(), problem: null, off: false });
      } catch (e) {
        if (stop.signal.aborted) return;
        failures++;
        // fetch rejects with a TypeError when nothing answered at all.
        setFeed((f) => ({ ...f, problem: e instanceof TypeError ? "offline" : "busy" }));
      } finally { asking = false; }
      if (!stop.signal.aborted) timer = setTimeout(ask, nextAsk(failures) * 1000);
    };
    const wake = () => { failures = 0; void ask(); };
    askNow.current = wake;
    const seen = () => { if (document.hidden) clearTimeout(timer); else wake(); };
    void ask();
    document.addEventListener("visibilitychange", seen); addEventListener("online", wake);
    return () => { stop.abort(); clearTimeout(timer); document.removeEventListener("visibilitychange", seen); removeEventListener("online", wake); };
  }, [key]);
  return { ...feed, retry: useCallback(() => askNow.current(), []) };
}

export type SpotProblem = "denied" | "unavailable" | "timeout" | "unsupported";
export const SPOT_PROBLEM: Record<SpotProblem, string> = {
  denied: "Location is blocked for this site. Allow it in your browser's settings for this site, or pick an airport instead.",
  unavailable: "Your browser couldn't work out where you are. Try again, or pick an airport instead.",
  timeout: "Finding your location is taking too long. Try again near a window, or pick an airport instead.",
  unsupported: "This browser can't share a location here. Pick an airport instead.",
};
/** Asks the browser where the person is. Called from a button only. */
export function findMe(): Promise<Coord> {
  return new Promise((yes, no: (p: SpotProblem) => void) => {
    if (!navigator.geolocation) { no("unsupported"); return; }
    navigator.geolocation.getCurrentPosition(
      (p) => yes({ lat: p.coords.latitude, lon: p.coords.longitude }),
      (e) => no(e.code === 1 ? "denied" : e.code === 3 ? "timeout" : "unavailable"),
      { enableHighAccuracy: false, timeout: 15_000, maximumAge: 120_000 },
    );
  });
}

type Orientation = typeof DeviceOrientationEvent & { requestPermission?: () => Promise<"granted" | "denied"> };
/** Whether this looks like a phone or tablet with a compass worth offering. */
export const mayHaveCompass = (): boolean => typeof DeviceOrientationEvent !== "undefined" && matchMedia("(pointer: coarse)").matches;

/** The way the phone points, while switched on. `start` must run from a tap, because iPhones ask first. */
export function useCompass(): { heading: number | null; state: "off" | "waiting" | "on" | "denied" | "none"; start: () => void; stop: () => void } {
  const [state, setState] = useState<"off" | "waiting" | "on" | "denied" | "none">("off"), [heading, setHeading] = useState<number | null>(null);
  const listening = state === "waiting" || state === "on";
  useEffect(() => {
    if (!listening) { setHeading(null); return; }
    let smooth: number | null = null, shown = 0;
    const read = (e: Event) => {
      const h = headingFrom(e as DeviceOrientationEvent & { webkitCompassHeading?: number }, screen.orientation?.angle ?? 0);
      if (h === null) return;
      smooth = smooth === null ? h : turnTowards(smooth, h, 0.25);
      if (performance.now() - shown < 80) return;
      shown = performance.now(); setHeading(Math.round(smooth)); setState("on");
    };
    // Android reports true north on its own event; iPhones put it on the ordinary one.
    addEventListener("deviceorientationabsolute", read); addEventListener("deviceorientation", read);
    const giveUp = setTimeout(() => { if (smooth === null) setState("none"); }, 3000);
    return () => { clearTimeout(giveUp); removeEventListener("deviceorientationabsolute", read); removeEventListener("deviceorientation", read); };
  }, [listening]);
  const start = useCallback(() => {
    const ask = (DeviceOrientationEvent as Orientation).requestPermission;
    if (!ask) { setState("waiting"); return; }
    ask.call(DeviceOrientationEvent).then((a) => setState(a === "granted" ? "waiting" : "denied"), () => setState("denied"));
  }, []);
  return { heading, state, start, stop: useCallback(() => setState("off"), []) };
}
