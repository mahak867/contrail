import { useCallback, useEffect, useState, type ReactNode } from "react";
import { PREVIEW } from "../app/preview";
import { go, Link, useScreen } from "../app/router";
import * as fmt from "../core/format";
import { ApiError, explain } from "../data/api";
import { flightKey, liveConfig, type LiveConfig } from "../data/provider";
import { usePlan } from "../premium/plan";
import { account, deleteAccount, loadMe, signOut } from "../store/account";
import { flights, setOwn } from "../store/flights";
import { changeSettings, settings } from "../store/settings";
import { useStore } from "../store/store";
import { disconnect, sync } from "../sync/sync";
import { Button, Card, Confirm, Field, Icon, Notice, Segmented, Switch, toast, type IconName } from "../ui";
import { linkProblem, listDevices, removeDevice, type Device } from "./links";
import "./settings.css";

const Row = ({ label, hint, children }: { label: string; hint?: ReactNode; children: ReactNode }) => <div className="set-row"><div><span>{label}</span>{hint && <p className="foot muted">{hint}</p>}</div>{children}</div>;
const Go = ({ to, icon, label, value }: { to: string; icon: IconName; label: string; value: string }) => <Link to={to} className="set-go"><Icon name={icon} /><span className="grow">{label}</span><span className="muted">{value}</span><Icon name="next" size={16} /></Link>;

export default function SettingsPage() {
  useScreen("Settings");
  const s = useStore(settings, (x) => x), on = useStore(sync, (x) => x.connected), plan = usePlan(), [live, setLive] = useState<LiveConfig | null>(null), [wipe, setWipe] = useState(false);
  useEffect(() => { void liveConfig().then(setLive); void loadMe(); }, []);
  const safari = /^((?!chrome|android|crios|fxios).)*safari/i.test(navigator.userAgent), installed = matchMedia("(display-mode: standalone)").matches;
  return (
    <div className="page"><div className="page-inner">
      <header className="page-head"><h1>Settings</h1></header>
      {PREVIEW && <Card title="This is a preview" icon="info">
        <p className="foot">Contrail isn't finished, and you're welcome to try it. Some things aren't real yet:</p>
        <ul className="set-preview foot"><li>The sample trips and the planes in the sky view are made up, and marked Sample.</li><li>Live flight tracking isn't on. Flights you add keep the times you type, so check with your airline before you travel.</li><li>Nothing is for sale.</li></ul>
        <p className="foot muted">Posts, profiles and comments in the feed are real, and anyone with this address can see them.</p>
        <p className="foot"><a href="/early-access">Get early access</a> to hear when Contrail is ready.</p>
      </Card>}
      <section className="card set-list"><h2 className="vh">Your phone and plan</h2>
        <Go to="/link" icon="phone" label="Connect your phone" value={on ? "Flights in sync" : "Not connected"} />
        {plan.enabled && <Go to="/premium" icon="star" label="Premium" value={plan.plan === "premium" ? "On" : "Free plan"} />}
      </section>
      <Card title="Look and units" icon="sun">
        <div className="field"><span className="label">Appearance</span><Segmented label="Appearance" value={s.theme} onChange={(theme) => changeSettings({ theme })} options={[{ id: "system", label: "Automatic" }, { id: "light", label: "Light" }, { id: "dark", label: "Dark" }]} /></div>
        <div className="field"><span className="label">Clock</span><Segmented label="Clock" value={s.clock} onChange={(clock) => changeSettings({ clock })} options={[{ id: "system", label: "Automatic" }, { id: "12", label: "12-hour" }, { id: "24", label: "24-hour" }]} /></div>
        <Row label="Miles instead of kilometres"><Switch label="Miles instead of kilometres" checked={s.miles} onChange={(miles) => changeSettings({ miles })} /></Row>
        <Row label="Sample trips" hint="Shown only while you have no flights of your own"><Switch label="Sample trips" checked={!s.samplesHidden} onChange={(v) => changeSettings({ samplesHidden: !v })} /></Row>
      </Card>
      <LiveData live={live} />
      <FeedAccount />
      <Card title="What this site keeps" icon="lock">
        <p className="foot">Your flights and settings stay in this browser. If you sync, they're encrypted here first, and the server can't read them. If you show where you are on the satellite globe, your position stays in this browser until you close the page; it's never saved or sent. There are no trackers, ads or other companies' scripts on this site.</p>
        {safari && !installed && !on && <Notice icon="info" tone="warn">Safari can clear a site's saved data after a week without a visit. Connect your phone, or add Contrail to your Home Screen or Dock, to keep your flights safe.</Notice>}
        <Button kind="danger" small style={{ justifySelf: "start" }} onClick={() => setWipe(true)}>Erase flights from this browser</Button>
        {wipe && <Confirm title="Erase flights here?" body={on ? "This browser stops syncing and forgets its flights. Your phone and other devices keep theirs." : "The flights saved here are gone for good. They aren't on any other device."} yes="Erase flights" onYes={() => { disconnect(); setOwn([], true); flights.set({ unsaved: false }); toast("Flights erased from this browser"); }} onClose={() => setWipe(false)} />}
      </Card>
      <Card title="Credits" icon="info">
        <ul className="set-credits foot muted">
          <li>Globe and detailed map: <a href="https://www.naturalearthdata.com" target="_blank" rel="noreferrer">Natural Earth</a>, public domain</li>
          <li>Satellite pictures: Blue Marble and the lights at night, <a href="https://visibleearth.nasa.gov/collection/1484/blue-marble" target="_blank" rel="noreferrer">NASA Earth Observatory</a>. NASA doesn't endorse Contrail</li>
          <li>Airports: <a href="https://ourairports.com/data/" target="_blank" rel="noreferrer">OurAirports</a>, with time zones from <a href="https://openflights.org/data" target="_blank" rel="noreferrer">OpenFlights</a> (ODbL)</li>
          {live?.flights && <li>Flight data: <a href={live.flights.credit} target="_blank" rel="noreferrer">{live.flights.name}</a></li>}{live?.planes && <li>Live positions: <a href={live.planes.credit} target="_blank" rel="noreferrer">{live.planes.name}</a></li>}
          <li>Typefaces: Inter and Nunito (SIL Open Font License)</li>
        </ul>
      </Card>
    </div></div>
  );
}

function LiveData({ live }: { live: LiveConfig | null }) {
  const [key, setKey] = useState(flightKey.get), [saved, setSaved] = useState(() => flightKey.get() !== "");
  return (
    <Card title="Live flight data" icon="locate">
      {!live ? null : !live.flights ? <p className="foot muted">Live lookups aren't switched on for this site yet. Flights you add by hand keep the times you type, and flights synced from your phone update when your phone does.</p> : live.flights.needsKey ? (
        <form className="stack" onSubmit={(e) => { e.preventDefault(); const k = key.trim(); flightKey.set(k); setSaved(k !== ""); toast(k ? "Key saved" : "Key removed"); }}>
          <Field label={`Your ${live.flights.name} key`} hint="Kept in this browser and sent only with your lookups. This site doesn't store it.">{(p) => <input {...p} className="input" type="password" autoComplete="off" spellCheck={false} value={key} onChange={(e) => setKey(e.target.value)} />}</Field>
          <div className="row"><Button type="submit" small>{key.trim() || !saved ? "Save key" : "Remove key"}</Button><a className="foot" href={live.flights.credit} target="_blank" rel="noreferrer">About {live.flights.name}</a></div>
        </form>
      ) : <p className="foot muted">Lookups are on, from {live.flights.name}.</p>}
      <p className="foot muted">{live?.planes ? `The sky view shows live positions from ${live.planes.name}.` : "The sky view shows sample planes until live positions are switched on."}</p>
    </Card>
  );
}

function FeedAccount() {
  const { me, status } = useStore(account, (s) => s), [devices, setDevices] = useState<Device[] | null>(null), [problem, setProblem] = useState<string | null>(null), [ask, setAsk] = useState<"out" | "delete" | Device | null>(null);
  const load = useCallback(() => { listDevices().then((d) => { setDevices(d); setProblem(null); }, (e) => setProblem(e instanceof ApiError && e.code === "not_found" ? "" : (linkProblem(e) ?? explain(e)))); }, []);
  useEffect(() => { if (me) load(); }, [me?.id, load]);
  if (status === "off" || !me) return null;
  const first = devices?.find((d) => d.current)?.kind === "device";
  const alone = !devices || devices.length < 2;
  const run = async (what: () => Promise<unknown>, done: string) => { try { await what(); toast(done); } catch (e) { toast(linkProblem(e) ?? explain(e)); } };
  const leave = async () => {
    // Takes this browser off the account's list first. The last device can't be taken off, so its key is just forgotten.
    try { await removeDevice("current"); } catch (e) { if (!(e instanceof ApiError) || !["last_device", "not_found"].includes(e.code)) throw e; }
    await signOut();
    try { localStorage.removeItem("contrail.feed"); } catch { /* nothing saved */ }
  };
  return (
    <Card title="Feed account" icon="feed">
      <div className="spread"><b>{me.displayName || "Account without a name"}</b><Button kind="plain" small onClick={() => go(`/people/${me.id}`)}>See profile</Button></div>
      {devices && <ul className="set-devices" aria-label="Devices on this account">{devices.map((d) => <li key={d.id}><Icon name={/iphone|ipad|android|phone/i.test(d.name) ? "phone" : "computer"} /><span className="grow"><span>{d.name}</span><span className="foot muted">{d.current ? "This browser" : `Added ${fmt.dayYear(d.createdAt / 1000)}`}</span></span>{first && !d.current && <Button kind="quiet" small aria-label={`Sign out ${d.name}`} onClick={() => setAsk(d)}>Sign out</Button>}</li>)}</ul>}
      {devices && !first && devices.length > 1 && <p className="foot muted">Only the first device on this account can sign out the others.</p>}
      {problem && <Notice icon="warn" tone="warn" action={<Button kind="plain" small onClick={load}>Try again</Button>}>{problem}</Notice>}
      <div className="row" style={{ flexWrap: "wrap" }}><Button kind="quiet" small onClick={() => setAsk("out")}>Sign out here</Button><Button kind="danger" small onClick={() => setAsk("delete")}>Delete account</Button></div>
      {ask === "out" && <Confirm title="Sign out here?" body={alone ? "This browser is the only device on the account, so nobody could open it again. Link your phone first to keep it, or delete the account to remove its posts." : "Your account and posts stay, and your other devices are still signed in."} yes={alone ? "Sign out for good" : "Sign out"} onYes={() => void run(leave, "Signed out")} onClose={() => setAsk(null)} />}
      {ask === "delete" && <Confirm title="Delete your feed account?" body="Every post, photo, comment and like goes, on all your devices. This can't be undone. A Premium plan bought in a phone store has to be cancelled there." yes="Delete everything" onYes={() => void run(deleteAccount, "Account deleted")} onClose={() => setAsk(null)} />}
      {ask && typeof ask === "object" && <Confirm title={`Sign out ${ask.name}?`} body="It can't post or read your activity any more. You can link it again with a new code." yes="Sign out" onYes={() => void run(async () => { await removeDevice(ask.id); load(); }, "Signed out")} onClose={() => setAsk(null)} />}
    </Card>
  );
}
