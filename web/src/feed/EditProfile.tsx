// Your profile: photo, name, bio, home airport and whether its details are private. Only what changed is sent.
import { useEffect, useRef, useState, type FormEvent } from "react";
import { airports, loadAirports } from "../core/airports";
import { setMe, account } from "../store/account";
import { Button, Dialog, Field, Icon, Switch, toast } from "../ui";
import { upload } from "./draft";
import { Avatar, Counter } from "./parts";
import { prepare, PhotoError, type Prepared } from "./prepare";
import { problem } from "./problems";
import { call } from "./request";
import { length, MAX_BIO, okBio, okName, tidy } from "./text";
import type { Profile } from "./types";

export function EditProfile({ profile, onClose, onSaved }: { profile: Profile; onClose: () => void; onSaved: (p: Profile) => void }) {
  const [name, setName] = useState(profile.displayName), [bio, setBio] = useState(profile.bio), [home, setHome] = useState(profile.homeAirport ?? ""), [priv, setPriv] = useState(profile.isPrivate);
  const [photo, setPhoto] = useState<{ prepared: Prepared; url: string } | null>(null), [removed, setRemoved] = useState(false);
  const [busy, setBusy] = useState<"photo" | "save" | null>(null), [error, setError] = useState<string>(), [, ready] = useState(Boolean(airports));
  const input = useRef<HTMLInputElement>(null), homeInput = useRef<HTMLInputElement>(null);
  useEffect(() => { loadAirports().then(() => ready(true), () => undefined); }, []);
  useEffect(() => () => { if (photo) URL.revokeObjectURL(photo.url); }, [photo]);

  const code = home.trim().toUpperCase(), known = code.length === 3 ? airports?.get(code) : undefined;
  const found = home.trim().length > 1 && !known ? (airports?.search(home, 5) ?? []).filter((a) => a.iata) : [];
  const homeBad = code !== "" && airports !== null && !known;
  const pick = async (file: File | undefined) => {
    if (!file) return;
    setBusy("photo"); setError(undefined);
    try { const prepared = await prepare(file, true); setPhoto({ prepared, url: URL.createObjectURL(prepared.photo.blob) }); setRemoved(false); } catch (e) { setError(e instanceof PhotoError ? e.message : "That photo couldn't be opened. Try another one."); } finally { setBusy(null); }
  };
  const save = async (e: FormEvent) => {
    e.preventDefault();
    if (homeBad) { setError("Choose a home airport from the list, or leave it empty."); homeInput.current?.focus(); return; }
    setBusy("save"); setError(undefined);
    try {
      const change = {
        ...(tidy(name) !== profile.displayName ? { displayName: tidy(name) } : {}),
        ...(tidy(bio) !== profile.bio ? { bio: tidy(bio) } : {}),
        ...((code || null) !== profile.homeAirport ? { homeAirport: code || null } : {}),
        ...(priv !== profile.isPrivate ? { isPrivate: priv } : {}),
        ...(photo ? { avatarPhotoId: await upload(photo.prepared) } : removed ? { avatarPhotoId: null } : {}),
      };
      if (Object.keys(change).length) {
        const { profile: next } = await call<{ profile: Profile }>("PUT", "/me/profile", change);
        const me = account.get().me;
        if (me) setMe({ ...me, displayName: next.displayName });
        onSaved(next);
        toast("Profile saved.");
      }
      onClose();
    } catch (x) { setError(problem(x).text); setBusy(null); }
  };
  const hasPhoto = photo || (profile.avatar && !removed);
  return (
    <Dialog title="Edit profile" onClose={onClose}>
      <form className="stack feed-edit" onSubmit={(e) => void save(e)}>
        <input ref={input} type="file" accept="image/*,.heic,.heif" className="vh" tabIndex={-1} aria-hidden="true" onChange={(e) => { void pick(e.target.files?.[0]); e.target.value = ""; }} />
        <div className="row feed-edit-photo">
          <Avatar key={photo?.url ?? String(removed)} id={profile.id} name={name || profile.displayName} photo={photo ? { url: photo.url, thumbURL: null } : removed ? null : profile.avatar} size={72} />
          <Button kind="quiet" small icon="camera" busy={busy === "photo"} onClick={() => input.current?.click()}>{hasPhoto ? "Change photo" : "Add a photo"}</Button>
          {hasPhoto && <Button kind="plain" small onClick={() => { setPhoto(null); setRemoved(true); }}>Remove</Button>}
        </div>
        <Field label="Display name" error={okName(name) ? undefined : "Names are 2 to 30 characters."}>{(p) => <input {...p} className="input" value={name} autoComplete="nickname" onChange={(e) => setName(e.target.value)} />}</Field>
        <Field label="Bio" hint={<span className="spread"><span>Up to 4 lines, no web addresses.</span><Counter n={length(tidy(bio))} max={MAX_BIO} /></span>}>{(p) => <textarea {...p} className="input" rows={3} value={bio} onChange={(e) => setBio(e.target.value)} />}</Field>
        <Field label="Home airport" hint={known ? `${known.city}, ${known.name}` : "A city or code. Leave it empty to show none."}>{(p) => <input {...p} ref={homeInput} className="input" value={home} autoComplete="off" autoCapitalize="characters" spellCheck={false} onChange={(e) => setHome(e.target.value)} />}</Field>
        {found.length > 0 && <ul className="feed-found" aria-label="Matching airports">{found.map((a) => <li key={a.icao + a.iata}><button type="button" onClick={() => { setHome(a.iata); homeInput.current?.focus(); }}><b className="code">{a.iata}</b><span className="truncate">{a.city}, {a.name}</span></button></li>)}</ul>}
        <div className="spread"><div><b>Private profile</b><p className="hint">Your followers, routes and travel counts show only to people you follow. Posts stay public.</p></div><Switch checked={priv} onChange={setPriv} label="Private profile" /></div>
        {error && <p className="feed-error" role="alert"><Icon name="warn" size={18} /><span>{error}</span></p>}
        <Button type="submit" busy={busy === "save"} disabled={Boolean(busy) || !okName(name) || !okBio(bio)}>Save</Button>
      </form>
    </Dialog>
  );
}
