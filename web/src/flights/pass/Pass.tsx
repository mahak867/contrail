import { useEffect, useMemo, useRef, useState, type PointerEvent, type ReactElement } from "react";
import type { Flight, Secs } from "../../core/models";
import { NAME } from "../../early/brand";
import { Button, Dialog, Icon, toast } from "../../ui";
import { drawPass, drawShare, PASS, passFonts } from "./draw";
import { passFacts, type PassFacts } from "./facts";
import "./pass.css";

/** The same object for as long as it says the same, so the clock's tick doesn't print the pass again. */
function useFacts(f: Flight, t: Secs): PassFacts { const v = passFacts(f, t), key = JSON.stringify(v), kept = useRef({ key, v }); if (kept.current.key !== key) kept.current = { key, v }; return kept.current.v; }
/** Prints the pass, once its letters have arrived, and again when something on it changes. */
function usePrint(facts: PassFacts, scale: number, seat?: string) {
  const ref = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    let on = true;
    void passFonts().then(() => { if (on && ref.current) try { drawPass(ref.current, facts, { scale, seat }); } catch { /* the words around it still say it all */ } });
    return () => { on = false; };
  }, [facts, scale, seat]);
  return ref;
}
const size = (scale: number) => ({ width: Math.round(PASS.w * scale), height: Math.round(PASS.h * scale) });

/** On an open flight: a small pass sticking out of its pocket. Press it for the whole one. */
export function PassStrip({ flight, t }: { flight: Flight; t: Secs }): ReactElement {
  const [open, setOpen] = useState(false), facts = useFacts(flight, t), ref = usePrint(facts, 0.3);
  return (
    <>
      <button type="button" className="card pass-strip" onClick={() => setOpen(true)}>
        <span className="pass-pocket" aria-hidden="true"><canvas ref={ref} {...size(0.3)} /></span>
        <span className="pass-strip-words"><b>Keepsake pass</b><span className="foot muted">{facts.stamp ? "Stamped on arrival. Yours to keep or share." : "It follows this flight, and gets a stamp when you land."}</span></span>
        <Icon name="next" size={18} />
      </button>
      {open && <PassDialog flight={flight} t={t} onClose={() => setOpen(false)} />}
    </>
  );
}

export function PassDialog({ flight: f, t, onClose }: { flight: Flight; t: Secs; onClose: () => void }): ReactElement {
  const facts = useFacts(f, t), seat = f.friendName ? undefined : f.seat, ref = usePrint(facts, 1.2, seat), [file, setFile] = useState<File | null>(null), [busy, setBusy] = useState(false), [failed, setFailed] = useState(false);
  // The picture is ready before the tap, because a share sheet only opens straight from one.
  useEffect(() => {
    let on = true; setFile(null); setFailed(false);
    void passFonts().then(() => {
      if (!on) return;
      try { const c = document.createElement("canvas"); drawShare(c, facts); c.toBlob((b) => { if (!on) return; setFailed(!b); setFile(b && new File([b], `${NAME.toLowerCase()}-${facts.number.replace(/\W+/g, "")}.png`, { type: "image/png" })); }, "image/png"); } catch { setFailed(true); }
    });
    return () => { on = false; };
  }, [facts]);
  const canShare = useMemo(() => Boolean(file && navigator.canShare?.({ files: [file] })), [file]);
  const save = () => {
    if (!file) return;
    const a = document.createElement("a"); a.href = URL.createObjectURL(file); a.download = file.name; a.click();
    setTimeout(() => URL.revokeObjectURL(a.href), 120_000);
  };
  const share = async () => {
    if (!file) return;
    setBusy(true);
    try { await navigator.share({ files: [file] }); } catch (e) { if ((e as Error).name !== "AbortError") toast("Couldn't share it. Save the picture instead."); }
    setBusy(false);
  };
  return (
    <Dialog title="Keepsake pass" onClose={onClose} wide>
      <div className="pass-page">
        <Tilt><canvas ref={ref} {...size(1.2)} role="img" aria-label={seat ? `${facts.words} Seat: ${seat}.` : facts.words} /></Tilt>
        <div className="pass-do">
          <p>{facts.stamp ? `${facts.number} is done, so its pass has been stamped.` : "Times, gate and sky change with the flight. It gets a stamp when you arrive."}</p>
          {canShare && <Button icon="share" busy={busy} onClick={() => void share()}>Share</Button>}
          <Button kind={canShare ? "quiet" : "primary"} icon="image" disabled={!file} onClick={save}>Save picture</Button>
          {failed && <p className="foot" role="alert">The picture couldn't be made in this browser. A screenshot of the pass works too.</p>}
          <p className="foot muted">A souvenir, not a boarding pass: an airport can't scan it. {seat ? "The picture you share leaves out your seat." : "It never shows a booking code."} Made on this device.</p>
        </div>
      </div>
    </Dialog>
  );
}

/** Holds the pass in space: it leans towards the pointer or finger, and light runs along the foil as it does. */
function Tilt({ children }: { children: ReactElement }): ReactElement {
  const ref = useRef<HTMLDivElement>(null), next = useRef<[number, number] | null>(null), frame = useRef(0);
  const lean = (to: [number, number] | null) => {
    next.current = to;
    if (frame.current) return;
    frame.current = requestAnimationFrame(() => {
      frame.current = 0;
      const el = ref.current, at = next.current;
      if (!el) return;
      el.classList.toggle("held", at !== null);
      const [x, y] = at ?? [-0.42, 0.34];
      el.style.setProperty("--x", x.toFixed(3)); el.style.setProperty("--y", y.toFixed(3));
    });
  };
  useEffect(() => () => cancelAnimationFrame(frame.current), []);
  const move = (e: PointerEvent) => {
    if (e.pointerType !== "mouse" && !e.currentTarget.hasPointerCapture(e.pointerId)) return;
    const b = e.currentTarget.getBoundingClientRect(), clamp = (v: number) => Math.max(-1, Math.min(1, v));
    lean([clamp(((e.clientX - b.left) / b.width) * 2 - 1), clamp(1 - ((e.clientY - b.top) / b.height) * 2)]);
  };
  return (
    <div className="pass-stage" onPointerDown={(e) => { if (e.pointerType !== "mouse") e.currentTarget.setPointerCapture(e.pointerId); move(e); }} onPointerMove={move} onPointerUp={(e) => { if (e.pointerType !== "mouse") lean(null); }} onPointerCancel={() => lean(null)} onPointerLeave={() => lean(null)}>
      <div className="pass-in">
        <div ref={ref} className="pass-body">
          <i className="pass-shadow" aria-hidden="true" />
          <i className="pass-edge" aria-hidden="true" /><i className="pass-edge" aria-hidden="true" /><i className="pass-edge" aria-hidden="true" />
          {children}
          <span className="pass-foil" aria-hidden="true"><i /></span>
          <span className="pass-shine" aria-hidden="true"><i /></span>
        </div>
      </div>
    </div>
  );
}
