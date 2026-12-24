import { useId, useRef, useState } from "react";
import type { Airports } from "../core/airports";
import { code, type AirportRef } from "../core/models";

/** A search box that offers airports as you type (the combobox pattern: arrows move, Enter picks, Escape closes). */
export function AirportField({ label, value, onChange, db, error, placeholder = "City or code" }: { label: string; value: AirportRef | null; onChange: (a: AirportRef | null) => void; db: Airports | null; error?: string; placeholder?: string }) {
  const id = useId(), [text, setText] = useState(value ? name(value) : ""), [open, setOpen] = useState(false), [at, setAt] = useState(0), input = useRef<HTMLInputElement>(null);
  const found = open && db && text.trim() ? db.search(text, 7) : [];
  const pick = (a: AirportRef) => { onChange(a); setText(name(a)); setOpen(false); };
  return (
    <div className="field fl-combo">
      <label htmlFor={id}>{label}</label>
      <input id={id} ref={input} className="input" role="combobox" aria-expanded={found.length > 0} aria-controls={`${id}-l`} aria-autocomplete="list" aria-activedescendant={found.length ? `${id}-${at}` : undefined}
        aria-invalid={error ? true : undefined} aria-describedby={error ? `${id}-e` : undefined} value={text} placeholder={placeholder} autoComplete="off" autoCorrect="off" spellCheck={false}
        onChange={(e) => { setText(e.target.value); setOpen(true); setAt(0); if (value) onChange(null); }} onFocus={(e) => e.target.select()}
        onBlur={() => { if (!value && found.length && text.trim().length === 3 && code(found[0]!).toLowerCase() === text.trim().toLowerCase()) pick(found[0]!); setOpen(false); }}
        onKeyDown={(e) => {
          if (!found.length) return;
          if (e.key === "ArrowDown" || e.key === "ArrowUp") { e.preventDefault(); setAt((at + (e.key === "ArrowDown" ? 1 : -1) + found.length) % found.length); }
          else if (e.key === "Enter") { e.preventDefault(); pick(found[at]!); }
          else if (e.key === "Escape") { e.preventDefault(); e.stopPropagation(); setOpen(false); }
        }} />
      {found.length > 0 && <ul id={`${id}-l`} role="listbox" aria-label={`${label} airports`} className="fl-options">{found.map((a, i) => (
        <li key={a.icao + a.iata} id={`${id}-${i}`} role="option" aria-selected={i === at} onPointerDown={(e) => { e.preventDefault(); pick(a); }}><b className="code">{code(a)}</b><span>{a.city}<small className="muted">{a.name}, {a.country}</small></span></li>
      ))}</ul>}
      <span className="vh" role="status">{open && text.trim() ? (found.length ? `${found.length} airports` : "No airports found") : ""}</span>
      {error && <div id={`${id}-e`} className="error-text" role="alert">{error}</div>}
    </div>
  );
}
const name = (a: AirportRef) => `${a.city} (${code(a)})`;
