// The post being written. It lives outside the composer, so closing the composer (or a failed send) loses nothing
// while this tab is open. What already reached the server is remembered, so "Try again" carries on from there, and
// the keys make sure a try whose answer got lost never posts twice.
import { ApiError } from "../data/api";
import { uuid } from "../core/models";
import { flights } from "../store/flights";
import { createStore } from "../store/store";
import { toast } from "../ui";
import { local } from "./pages";
import { prepare, PhotoError, type Prepared } from "./prepare";
import { problem } from "./problems";
import { call, callOnce, mayHaveLanded } from "./request";
import { addOwn, onAccountChange } from "./store";
import { canPost, postable, tagOf, tidy } from "./text";
import type { Post } from "./types";

export interface Draft {
  caption: string;
  /** null for no flight, undefined until chosen (the newest flight is offered). */
  flightId: string | null | undefined;
  photo: Prepared | null;
  /** An address for showing the chosen photo. */
  preview: string | null;
  reading: boolean;
  sending: "photo" | "post" | null;
  error: string | null;
  /** The error was about sending, so the words offer Try again. */
  failed: boolean;
}
const NEW: Draft = { caption: "", flightId: undefined, photo: null, preview: null, reading: false, sending: null, error: null, failed: false };
export const draft = createStore<Draft>(NEW);
/** What was sent under `postKey` when no clear answer came back. */
let unsure: { caption: string; photoId: string | null; flight: unknown } | null = null;
let postKey = uuid(), picks = 0, draftNo = 0;

export const isStarted = (d: Draft): boolean => Boolean(d.photo || d.caption.trim() || d.sending);
export const isReady = (d: Draft): boolean => !d.reading && !d.sending && canPost(d.caption, Boolean(d.photo));
export const chosenFlight = (d: Draft) => {
  const list = postable(flights.get().own, Date.now() / 1000);
  return d.flightId === null ? undefined : (list.find((f) => f.id === d.flightId) ?? (d.flightId === undefined ? list[0] : undefined));
};
export const write = (p: Partial<Pick<Draft, "caption" | "flightId">>): void => draft.set({ ...p, error: null, failed: false });

function dropPreview(): void { const u = draft.get().preview; if (u) URL.revokeObjectURL(u); }
export async function choosePhoto(file: File): Promise<void> {
  const mine = ++picks;
  draft.set({ reading: true, error: null, failed: false });
  try {
    const photo = await prepare(file);
    if (mine !== picks) return;
    dropPreview();
    draft.set({ photo, preview: URL.createObjectURL(photo.photo.blob), reading: false });
  } catch (e) {
    if (mine === picks) draft.set({ reading: false, error: e instanceof PhotoError ? e.message : "That photo couldn't be opened. Try another one." });
  }
}
export function removePhoto(): void { picks++; dropPreview(); draft.set({ photo: null, preview: null, reading: false, error: null, failed: false }); }
export function discard(): void { picks++; draftNo++; dropPreview(); postKey = uuid(); unsure = null; draft.set(NEW); }
onAccountChange(discard);

// --- Sending ----------------------------------------------------------------------------------------------------

interface Ticket { photoId: string; uploadURL: string; thumbUploadURL: string; expiresAt: number }
interface Upload { key: string; ticket: Ticket | null; done: boolean }
/** How far each prepared photo got. */
const uploads = new WeakMap<Prepared, Upload>();

/** Puts a prepared photo on the server and returns its id. Calling it again after a failure carries on. */
export async function upload(p: Prepared): Promise<string> {
  const u = uploads.get(p) ?? { key: uuid(), ticket: null, done: false };
  uploads.set(p, u);
  if (u.done && u.ticket) return u.ticket.photoId;
  const send = async () => {
    if (!u.ticket || u.ticket.expiresAt < Date.now() + 30_000) {
      const { blob, width, height } = p.photo;
      u.ticket = await callOnce<Ticket>("POST", "/uploads", { type: "image/jpeg", bytes: blob.size, width, height, tint: p.tint }, u.key);
    }
    const put = async (address: string, blob: Blob) => {
      const path = local(address);
      if (!path?.startsWith("/v1/social/")) throw new Error("unexpected upload address");
      try { await call("PUT", path.slice("/v1/social".length), blob); } catch (e) {
        // The first try arrived and only its answer got lost.
        if (!(e instanceof ApiError) || e.code !== "already_uploaded") throw e;
      }
    };
    await put(u.ticket.uploadURL, p.photo.blob);
    // The smaller copy only makes the feed faster: without it the full photo shows.
    if (p.thumb) await put(u.ticket.thumbUploadURL, p.thumb.blob).catch(() => undefined);
  };
  try { await send(); } catch (e) {
    // An upload address that ran out or was cleaned up: once more with a new one.
    if (!(e instanceof ApiError) || !["bad_signature", "not_found"].includes(e.code)) throw e;
    u.ticket = null; u.key = uuid();
    await send();
  }
  u.done = true;
  return u.ticket!.photoId;
}

/** Sends the draft. True when it is posted; otherwise the draft stays, with what went wrong. */
export async function send(): Promise<boolean> {
  const d = draft.get(), mine = draftNo;
  if (!isReady(d)) return false;
  const f = chosenFlight(d), flight = f ? tagOf(f) : null;
  draft.set({ sending: d.photo ? "photo" : "post", error: null, failed: false });
  try {
    const go = async () => {
      const photoId = d.photo ? await upload(d.photo) : null;
      if (mine === draftNo) draft.set({ sending: "post" });
      const body = { caption: tidy(d.caption), photoId, flight };
      if (unsure && JSON.stringify(unsure) !== JSON.stringify(body)) {
        // Changed since a try that may have gone through. The same key says which post that was; take it down first,
        // so the words that were corrected don't stay up.
        const first = await callOnce<{ post: Post }>("POST", "/posts", unsure, postKey).catch((e) => { if (mayHaveLanded(e)) throw e; return null; });
        if (first) await call("DELETE", `/posts/${first.post.id}`);
        unsure = null; postKey = uuid();
      }
      try { const { post } = await callOnce<{ post: Post }>("POST", "/posts", body, postKey); unsure = null; return post; } catch (e) { if (mine === draftNo && mayHaveLanded(e)) unsure = body; throw e; }
    };
    let post: Post;
    try { post = await go(); } catch (e) {
      // The server cleans up photos that wait a day without a post: upload it again, once.
      if (!(e instanceof ApiError) || e.code !== "bad_photo" || !d.photo) throw e;
      uploads.delete(d.photo);
      post = await go();
    }
    addOwn(post);
    if (mine === draftNo) discard();
    toast("Posted.");
    return true;
  } catch (e) {
    if (mine === draftNo) draft.set({ sending: null, failed: true, error: problem(e).text });
    return false;
  }
}
