import { useEffect, useRef, useState, type KeyboardEvent, type PointerEvent, type ReactElement } from "react";
import { airlineColour } from "../../core/airlines";
import { cx, useCalm, useScheme } from "../../ui";
import type { Stage } from "./stage";
import "./plane.css";

const SIDES = ["the left side", "the front left", "the front", "the front right", "the right side", "the back right", "the back", "the back left"];
const side = (yaw: number) => SIDES[Math.round(yaw / 45) % 8]!;

/** The plane itself, to turn with a finger, a mouse or the arrow keys. It loads when it comes near the screen, and the
 *  card simply does without it where 3D or data is short. */
export function PlaneView({ type, name, airline }: { type: string; name: string; airline: string }): ReactElement | null {
  const box = useRef<HTMLDivElement>(null), stage = useRef<Stage | null>(null), drag = useRef<{ x: number; y: number; at: number; speed: number } | null>(null);
  const look = useScheme(), calm = useCalm(), [near, setNear] = useState(false), [state, setState] = useState<"wait" | "ready" | "off">("wait"), [yaw, setYaw] = useState(38);
  useEffect(() => {
    if ((navigator as { connection?: { saveData?: boolean } }).connection?.saveData) { setState("off"); return; }
    const el = box.current; if (!el) return;
    const o = new IntersectionObserver((e) => { if (e.some((x) => x.isIntersecting)) { setNear(true); o.disconnect(); } }, { rootMargin: "240px" });
    o.observe(el); return () => o.disconnect();
  }, []);
  useEffect(() => {
    if (!near) return;
    // A canvas keeps its first drawing context for good, so each stage gets one of its own.
    let on = true; const canvas = document.createElement("canvas"); canvas.setAttribute("aria-hidden", "true"); box.current?.prepend(canvas);
    import("./stage").then((m) => m.createStage(canvas, type, { look, calm, tail: airlineColour(airline), lost: () => on && setState("off") })).then((s) => { if (!on) return s.end(); stage.current = s; setState("ready"); }).catch(() => on && setState("off"));
    return () => { on = false; stage.current?.end(); stage.current = null; canvas.remove(); };
  }, [near, type, look, calm, airline]);
  if (state === "off") return null;
  const move = (e: PointerEvent) => {
    const d = drag.current; if (!d) return;
    const by = (e.clientX - d.x) * 0.55, dt = Math.max(1, e.timeStamp - d.at) / 1000;
    stage.current?.turn(by); if (e.pointerType === "mouse") stage.current?.tip((e.clientY - d.y) * 0.25);
    drag.current = { x: e.clientX, y: e.clientY, at: e.timeStamp, speed: d.speed * 0.6 + (by / dt) * 0.4 };
  };
  const up = (e: PointerEvent) => { const d = drag.current; drag.current = null; if (d && e.type === "pointerup" && e.timeStamp - d.at < 90) stage.current?.let(d.speed); setYaw(Math.round(stage.current?.yaw ?? 38)); };
  const key = (e: KeyboardEvent) => {
    const by = e.key === "ArrowLeft" ? -15 : e.key === "ArrowRight" ? 15 : 0, tip = e.key === "ArrowUp" ? 8 : e.key === "ArrowDown" ? -8 : 0;
    if (!by && !tip) return;
    e.preventDefault(); if (by) stage.current?.turn(by); if (tip) stage.current?.tip(tip); setYaw(Math.round(stage.current?.yaw ?? 38));
  };
  return (
    <div ref={box} className={cx("plane-stage", state)} role="slider" tabIndex={0} aria-label={`${name} in 3D. Arrow keys turn it`} aria-valuemin={0} aria-valuemax={359} aria-valuenow={yaw} aria-valuetext={`Seen from ${side(yaw)}`}
      onKeyDown={key} onPointerDown={(e) => { try { e.currentTarget.setPointerCapture(e.pointerId); } catch { /* gone */ } drag.current = { x: e.clientX, y: e.clientY, at: e.timeStamp, speed: 0 }; }} onPointerMove={move} onPointerUp={up} onPointerCancel={up}>
      <span className="plane-hint" aria-hidden="true">Drag to turn</span>
    </div>
  );
}
