// New post: a photo, the flight it is from, and a few words. The draft itself is in draft.ts.
import { useRef, useState } from "react";
import { useStore } from "../store/store";
import { flights } from "../store/flights";
import * as fmt from "../core/format";
import { now } from "../core/models";
import { Button, cx, Dialog, Field, Icon, IconButton } from "../ui";
import { chosenFlight, choosePhoto, discard, draft, isReady, isStarted, removePhoto, send, write } from "./draft";
import { close, open, overlay } from "./overlay";
import { frame } from "./pages";
import { Counter } from "./parts";
import { FlightLine } from "./FlightLine";
import { flightDay, length, MAX_CAPTION, postable, tagOf, tidy } from "./text";

export function Composer() {
  const d = useStore(draft, (s) => s), own = useStore(flights, (s) => s.own);
  const input = useRef<HTMLInputElement>(null), [over, setOver] = useState(false);
  const choices = postable(own, now()), f = chosenFlight(d), tag = f && tagOf(f), busy = Boolean(d.sending);
  const take = (list: FileList | null | undefined) => { const file = [...(list ?? [])].find((x) => x.type.startsWith("image/") || /\.(hei[cf]|jpe?g|png|webp|avif)$/i.test(x.name)); if (file && !busy) void choosePhoto(file); };
  // It may have been closed while sending, with another dialog open by now.
  const post = async () => { if ((await send()) && overlay.get().open?.kind === "compose") close(); };
  return (
    <Dialog title="New post" onClose={close}>
      <form className="feed-composer" onSubmit={(e) => { e.preventDefault(); void post(); }} onPaste={(e) => { if (e.clipboardData.files.length) { e.preventDefault(); take(e.clipboardData.files); } }}
        onDragOver={(e) => { if (e.dataTransfer.types.includes("Files")) { e.preventDefault(); setOver(true); } }} onDragLeave={(e) => { if (!e.currentTarget.contains(e.relatedTarget as Node)) setOver(false); }}
        onDrop={(e) => { e.preventDefault(); setOver(false); take(e.dataTransfer.files); }}>
        <input ref={input} type="file" accept="image/*,.heic,.heif" className="vh" tabIndex={-1} aria-hidden="true" onChange={(e) => { take(e.target.files); e.target.value = ""; }} />
        {d.preview && d.photo ? (
          <div className="feed-preview" style={{ aspectRatio: String(frame(d.photo.photo)), backgroundColor: d.photo.tint }}>
            <img src={d.preview} alt="Your photo, as it will show in the feed" />
            {tag && <FlightLine flight={tag} over />}
            {!busy && <div className="feed-preview-tools"><Button kind="quiet" small icon="image" busy={d.reading} onClick={() => input.current?.click()}>Change</Button><IconButton icon="close" label="Remove photo" look="glass" size={20} onClick={removePhoto} /></div>}
          </div>
        ) : (
          <button type="button" className={cx("feed-drop", over && "over")} disabled={d.reading || busy} aria-busy={d.reading || undefined} onClick={() => input.current?.click()}>
            <span className="feed-drop-glyph"><Icon name="camera" size={26} /></span>
            <b>{d.reading ? "Getting the photo ready" : "Choose a photo"}</b>
            <span className="muted foot wide-only">or drop one here</span>
          </button>
        )}
        <p className="hint feed-private"><Icon name="lock" size={15} />Location and camera details are taken out before the photo leaves this browser.</p>

        <Field label="Caption" hint={<span className="spread"><span>Everyone on the feed can see your post.</span><Counter n={length(tidy(d.caption))} max={MAX_CAPTION} /></span>}>
          {(p) => <textarea {...p} className="input" rows={3} placeholder="Say something about the flight" value={d.caption} disabled={busy} onChange={(e) => write({ caption: e.target.value })} />}
        </Field>

        <Field label="Flight" hint={!choices.length ? "Flights you add to Contrail show here, so a post can say where it was taken." : tag ? <>{tag.number}, {[tag.aircraft, flightDay(tag.date)].filter(Boolean).join(", ")} goes with the post. Your seat, booking code and notes never do.</> : "The post won't say which flight it is from."}>
          {(p) => (
            <select {...p} className="input" value={f?.id ?? ""} disabled={busy || !choices.length} onChange={(e) => write({ flightId: e.target.value || null })}>
              <option value="">No flight</option>
              {choices.map((x) => { const t = tagOf(x)!; return <option key={x.id} value={x.id}>{`${t.number}, ${t.from} to ${t.to}, ${fmt.day(x.departure.scheduled, x.departure.airport.tz)}`}</option>; })}
            </select>
          )}
        </Field>

        {d.error && <p className="feed-error" role="alert"><Icon name="warn" size={18} /><span>{d.error}{d.failed && " Your draft is kept."}</span></p>}
        <div className="feed-composer-end">
          {isStarted(d) && !busy && <Button kind="plain" onClick={() => { discard(); close(); }}>Discard</Button>}
          <Button type="submit" busy={busy} disabled={!isReady(d)}>{d.sending === "photo" ? "Sending the photo" : d.sending === "post" ? "Posting" : d.failed ? "Try again" : "Post"}</Button>
        </div>
      </form>
    </Dialog>
  );
}

/** What was being written, at the top of the feed while the composer is closed. */
export function DraftCard() {
  const d = useStore(draft, (s) => s), composing = useStore(overlay, (s) => s.open?.kind === "compose");
  if (composing || !isStarted(d)) return null;
  const f = chosenFlight(d), title = d.sending ? "Posting" : d.failed ? "Couldn't post" : "Draft";
  return (
    <section className={cx("feed-draft", d.failed && "failed")} aria-label={title}>
      {d.preview ? <img src={d.preview} alt="" /> : <span className="feed-draft-glyph"><Icon name="edit" /></span>}
      <div className="grow">
        <p className="feed-draft-title" role="status">{title}</p>
        <p className="muted foot truncate">{d.failed ? d.error : d.caption.trim() || (f ? tagOf(f)?.number : "") || "A photo, no caption yet"}</p>
      </div>
      {!d.sending && <div className="row"><Button small kind="quiet" onClick={() => open({ kind: "compose" })}>{d.failed ? "Open" : "Finish"}</Button>{d.failed && <Button small kind="quiet" onClick={() => void send()}>Try again</Button>}</div>}
    </section>
  );
}
