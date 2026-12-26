// Shared pieces. Feature screens use these before making their own, so controls look and behave the same everywhere.
import { useEffect, useId, useLayoutEffect, useRef, useState, type ButtonHTMLAttributes, type CSSProperties, type ReactNode } from "react";
import { airlineColour } from "../core/airlines";
import { phase } from "../core/clock";
import * as fmt from "../core/format";
import { delayMinutes, hasDeparted, now, PHASE_LABEL, type Flight, type FlightPhase, type Secs } from "../core/models";
import { createPortal } from "react-dom";
import { createStore, useStore } from "../store/store";
import { Icon, type IconName } from "./icons";
export { Icon, type IconName } from "./icons";

export const cx = (...c: (string | false | null | undefined)[]): string => c.filter(Boolean).join(" ");

// --- Time -------------------------------------------------------------------------------------------------------

/** The time now, updated every `seconds` while the page is showing. */
export function useNow(seconds = 30): Secs {
  const [t, set] = useState(now);
  useEffect(() => {
    let id: ReturnType<typeof setInterval> | undefined;
    const run = () => { clearInterval(id); if (!document.hidden) { set(now()); id = setInterval(() => set(now()), seconds * 1000); } };
    run();
    document.addEventListener("visibilitychange", run);
    return () => { clearInterval(id); document.removeEventListener("visibilitychange", run); };
  }, [seconds]);
  return t;
}
export function useMedia(query: string): boolean {
  const [on, set] = useState(() => matchMedia(query).matches);
  useEffect(() => { const m = matchMedia(query), f = () => set(m.matches); f(); m.addEventListener("change", f); return () => m.removeEventListener("change", f); }, [query]);
  return on;
}
export const useWide = (): boolean => useMedia("(min-width: 1000px)");
export const useCalm = (): boolean => useMedia("(prefers-reduced-motion: reduce)");
export function useOnline(): boolean {
  const [on, set] = useState(() => navigator.onLine);
  useEffect(() => { const f = () => set(navigator.onLine); addEventListener("online", f); addEventListener("offline", f); return () => { removeEventListener("online", f); removeEventListener("offline", f); }; }, []);
  return on;
}
/** "dark" or "light" as shown now, for canvases that can't use light-dark(). */
export function useScheme(): "dark" | "light" {
  const system = useMedia("(prefers-color-scheme: dark)");
  const [forced, set] = useState(() => document.documentElement.dataset.theme);
  useEffect(() => { const o = new MutationObserver(() => set(document.documentElement.dataset.theme)); o.observe(document.documentElement, { attributeFilter: ["data-theme"] }); return () => o.disconnect(); }, []);
  return forced === "dark" || forced === "light" ? forced : system ? "dark" : "light";
}

// --- Buttons ----------------------------------------------------------------------------------------------------

type Btn = ButtonHTMLAttributes<HTMLButtonElement>;
export function Button({ kind = "primary", small, icon, busy, children, className, ...p }: Btn & { kind?: "primary" | "quiet" | "tint" | "plain" | "danger"; small?: boolean; icon?: IconName; busy?: boolean }) {
  return (
    <button type="button" {...p} disabled={p.disabled || busy} aria-busy={busy || undefined} className={cx("btn", `btn-${kind}`, small && "btn-small", className)}>
      {icon && <Icon name={icon} size={small ? 16 : 19} stroke={2.2} />}{children}
    </button>
  );
}
/** An icon alone. `label` is its name for screen readers and the tooltip. */
export function IconButton({ icon, label, look, size = 22, className, ...p }: Btn & { icon: IconName; label: string; look?: "filled" | "glass"; size?: number }) {
  return <button type="button" title={label} aria-label={label} {...p} className={cx("icon-btn", look, className)}><Icon name={icon} size={size} /></button>;
}
export function Switch({ checked, onChange, label }: { checked: boolean; onChange: (v: boolean) => void; label: string }) {
  return <button type="button" role="switch" aria-checked={checked} aria-label={label} className="switch" onClick={() => onChange(!checked)} />;
}

/** One choice out of a few. Arrow keys move it, as in any radio group. */
export function Segmented<T extends string>({ value, options, onChange, label }: { value: T; options: readonly { id: T; label: string }[]; onChange: (v: T) => void; label: string }) {
  const ref = useRef<HTMLDivElement>(null);
  const move = (by: number) => {
    const i = (options.findIndex((o) => o.id === value) + by + options.length) % options.length;
    onChange(options[i]!.id);
    (ref.current?.children[i] as HTMLElement | undefined)?.focus();
  };
  return (
    <div className="segmented" role="radiogroup" aria-label={label} ref={ref}
      onKeyDown={(e) => { const d = e.key === "ArrowRight" || e.key === "ArrowDown" ? 1 : e.key === "ArrowLeft" || e.key === "ArrowUp" ? -1 : 0; if (d) { e.preventDefault(); move(d); } }}>
      {options.map((o) => <button key={o.id} type="button" role="radio" aria-checked={o.id === value} tabIndex={o.id === value ? 0 : -1} onClick={() => onChange(o.id)}>{o.label}</button>)}
    </div>
  );
}
export function Chip({ on, count, children, onClick, icon }: { on: boolean; count?: number; children: ReactNode; onClick: () => void; icon?: IconName }) {
  return <button type="button" className="chip" aria-pressed={on} onClick={onClick}>{icon && <Icon name={icon} size={16} />}{children}{count !== undefined && <span className="count">{fmt.number(count)}</span>}</button>;
}

// --- Surfaces ---------------------------------------------------------------------------------------------------

export function Card({ title, icon, children, className, style }: { title?: string; icon?: IconName; children: ReactNode; className?: string; style?: CSSProperties }) {
  return <section className={cx("card", className)} style={style}>{title && <h2 className="card-title">{icon && <Icon name={icon} size={15} stroke={2.2} />}{title}</h2>}{children}</section>;
}
export function Empty({ icon, title, children, actions, level = 2 }: { icon: IconName; title: string; children?: ReactNode; actions?: ReactNode; level?: 2 | 3 }) {
  const H = `h${level}` as "h2";
  return <div className="empty"><span className="glyph"><Icon name={icon} size={30} /></span><H>{title}</H>{children && <p>{children}</p>}{actions && <div className="actions">{actions}</div>}</div>;
}
export function Notice({ icon = "info", tone, children, action }: { icon?: IconName; tone?: "warn"; children: ReactNode; action?: ReactNode }) {
  return <div className={cx("notice", tone)}><Icon name={icon} size={18} /><div className="grow">{children}</div>{action}</div>;
}
export const Skeleton = ({ h, w = "100%", r }: { h: number; w?: number | string; r?: number | string }) => <div className="skeleton" aria-hidden="true" style={{ height: h, width: w, borderRadius: r }} />;
export function Field({ label, hint, error, children }: { label: string; hint?: ReactNode; error?: string; children: (p: { id: string; "aria-describedby"?: string; "aria-invalid"?: true }) => ReactNode }) {
  const id = useId();
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      {children({ id, "aria-describedby": hint || error ? `${id}-h` : undefined, "aria-invalid": error ? true : undefined })}
      {(error || hint) && <div id={`${id}-h`} className={error ? "error-text" : "hint"} role={error ? "alert" : undefined}>{error ?? hint}</div>}
    </div>
  );
}

/** A modal on the browser's own <dialog>: focus stays inside, Escape closes it, and focus returns on close. */
/** Dialogs on show, the newest last. Everything outside it is covered and out of reach, so messages go inside. */
const dialogs = createStore<{ open: HTMLDialogElement[] }>({ open: [] });
export function Dialog({ title, onClose, children, wide, action }: { title: string; onClose: () => void; children: ReactNode; wide?: boolean; action?: ReactNode }) {
  const ref = useRef<HTMLDialogElement>(null), id = useId();
  useLayoutEffect(() => {
    const d = ref.current!, back = document.activeElement as HTMLElement | null;
    if (!d.open) d.showModal();
    dialogs.set((s) => ({ open: [...s.open, d] }));
    return () => { dialogs.set((s) => ({ open: s.open.filter((x) => x !== d) })); d.close(); back?.focus?.({ preventScroll: true }); };
  }, []);
  return (
    <dialog ref={ref} className={cx("dialog", wide && "wide")} aria-labelledby={id} onCancel={(e) => { e.preventDefault(); onClose(); }} onPointerDown={(e) => { if (e.target === ref.current) onClose(); }}>
      <div className="dialog-head"><h2 id={id}>{title}</h2><div className="row">{action}<IconButton icon="close" label="Close" look="filled" onClick={onClose} /></div></div>
      <div className="dialog-body">{children}</div>
    </dialog>
  );
}
/** A yes-or-no question before something that can't be undone. */
export function Confirm({ title, body, yes, danger = true, onYes, onClose }: { title: string; body: ReactNode; yes: string; danger?: boolean; onYes: () => void; onClose: () => void }) {
  return <Dialog title={title} onClose={onClose}><p className="muted">{body}</p><div className="stack"><Button kind={danger ? "danger" : "primary"} onClick={() => { onYes(); onClose(); }}>{yes}</Button><Button kind="quiet" onClick={onClose}>Cancel</Button></div></Dialog>;
}

export interface MenuItem { label: string; icon?: IconName; danger?: boolean; onPick: () => void }
/** A button that opens a small menu. Arrow keys, Home, End, Escape and clicking away all work. */
export function MenuButton({ label, items, icon = "more", look }: { label: string; items: MenuItem[]; icon?: IconName; look?: "filled" | "glass" }) {
  const [open, set] = useState(false), box = useRef<HTMLDivElement>(null), btn = useRef<HTMLDivElement>(null), id = useId();
  useEffect(() => {
    if (!open) return;
    (box.current?.querySelector("button") as HTMLElement | null)?.focus();
    const away = (e: PointerEvent) => { if (!btn.current?.contains(e.target as Node)) set(false); };
    document.addEventListener("pointerdown", away);
    return () => document.removeEventListener("pointerdown", away);
  }, [open]);
  const close = () => { set(false); btn.current?.querySelector<HTMLElement>(".icon-btn")?.focus(); };
  const key = (e: React.KeyboardEvent) => {
    const all = [...box.current!.querySelectorAll<HTMLElement>("button")], i = all.indexOf(document.activeElement as HTMLElement);
    const to = e.key === "ArrowDown" ? i + 1 : e.key === "ArrowUp" ? i - 1 : e.key === "Home" ? 0 : e.key === "End" ? all.length - 1 : null;
    if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); close(); }
    else if (e.key === "Tab") set(false);
    else if (to !== null) { e.preventDefault(); all[(to + all.length) % all.length]?.focus(); }
  };
  return (
    <div ref={btn} style={{ position: "relative", flex: "none" }}>
      <IconButton icon={icon} label={label} look={look} aria-haspopup="menu" aria-expanded={open} aria-controls={open ? id : undefined} onClick={() => set(!open)} />
      {open && <div ref={box} id={id} className="menu" role="menu" aria-label={label} style={{ right: 0, top: "calc(100% + 6px)" }} onKeyDown={key}>
        {items.map((m) => <button key={m.label} type="button" role="menuitem" tabIndex={-1} className={m.danger ? "danger" : undefined} onClick={() => { close(); m.onPick(); }}>{m.icon && <Icon name={m.icon} size={19} />}{m.label}</button>)}
      </div>}
    </div>
  );
}

// --- Toasts -----------------------------------------------------------------------------------------------------

interface Toast { id: number; text: string; action?: { label: string; run: () => void } }
const toasts = createStore<{ list: Toast[] }>({ list: [] });
let nextToast = 1;
/** A short message at the bottom, read out by screen readers. With an action it stays longer. */
export function toast(text: string, action?: Toast["action"]): void {
  const id = nextToast++;
  toasts.set((s) => ({ list: [...s.list.slice(-1), { id, text, action }] }));
  setTimeout(() => toasts.set((s) => ({ list: s.list.filter((t) => t.id !== id) })), action ? 9000 : 4500);
}
export function Toasts() {
  const list = useStore(toasts, (s) => s.list), over = useStore(dialogs, (s) => s.open.at(-1));
  const box = <div className="toasts" role="status" aria-live="polite">{list.map((t) => <div key={t.id} className="toast"><span>{t.text}</span>{t.action && <button type="button" onClick={() => { t.action!.run(); toasts.set((s) => ({ list: s.list.filter((x) => x.id !== t.id) })); }}>{t.action.label}</button>}</div>)}</div>;
  return over ? createPortal(box, over) : box;
}

// --- Flight pieces ----------------------------------------------------------------------------------------------

export type Tone = "sky" | "ok" | "warn" | "bad" | "route" | "quiet";
export function phaseTone(p: FlightPhase, delay: number): Tone {
  if (p === "cancelled" || p === "diverted") return "bad";
  if (p === "enRoute" || p === "taxiOut" || p === "landed") return "sky";
  if (p === "boarding" || p === "gateClosed") return "route";
  return delay >= 15 ? "warn" : "ok";
}
/** The status in words, with an icon, so lateness never depends on colour alone. */
export function StatusPill({ flight, t }: { flight: Flight; t: Secs }) {
  const p = phase(flight, t), d = hasDeparted(p) ? delayMinutes(flight.arrival) : delayMinutes(flight.departure);
  const waiting = p === "scheduled" || p === "checkIn";
  const text = waiting ? (d >= 5 ? fmt.delay(d) : p === "checkIn" ? "Check-in open" : "On time") : p === "arrived" ? (d >= 5 ? `Arrived ${fmt.delay(d)}` : "Arrived on time") : PHASE_LABEL[p];
  const icon: IconName = p === "cancelled" ? "close" : p === "diverted" ? "warn" : d >= 15 && (waiting || p === "arrived") ? "clock" : waiting || p === "arrived" || p === "landed" ? "check" : "plane";
  return <span className={cx("pill", `tone-${phaseTone(p, d)}`)}><Icon name={icon} size={13} stroke={2.6} />{text}</span>;
}
export const SampleTag = () => <span className="sample">Sample</span>;
export function AirlineTile({ code, size = 36 }: { code: string; size?: number }) {
  return <span className="airline" aria-hidden="true" style={{ width: size, height: size, fontSize: size * 0.38, background: airlineColour(code) }}>{code || "–"}</span>;
}
export function GateTile({ terminal, gate }: { terminal?: string; gate?: string }) {
  if (!terminal && !gate) return null;
  return <span className="gate">{terminal && <span><small>Terminal</small><b>{terminal}</b></span>}{gate && <span><small>Gate</small><b>{gate}</b></span>}</span>;
}
/** A ticking countdown that a screen reader hears once in words, not every second. */
export function Countdown({ to, className }: { to: Secs; className?: string }) {
  const t = useNow(1);
  return <span className={cx("num", className)}><span aria-hidden="true">{fmt.countdown(to - t)}</span><span className="vh">{fmt.spokenDuration(Math.max(0, to - t))}</span></span>;
}
