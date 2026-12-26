import { lazy, Suspense, useEffect, useState, type ReactNode } from "react";
import { AddFlight } from "../flights/AddFlight";
import { FlightsPage } from "../flights/FlightsPage";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { sync } from "../sync/sync";
import { Button, cx, Empty, Icon, IconButton, Skeleton, Toasts, type IconName } from "../ui";
import { Guard } from "./Guard";
import { PREVIEW } from "./preview";
import { go, Link, match, usePath, useQuery } from "./router";

const SkyPage = lazy(() => import("../sky/SkyPage"));
const FeedPage = lazy(() => import("../feed/FeedPage"));
const PostPage = lazy(() => import("../feed/PostPage"));
const ProfilePage = lazy(() => import("../feed/ProfilePage"));
const ActivityPage = lazy(() => import("../feed/ActivityPage"));
const PassportPage = lazy(() => import("../passport/PassportPage"));
const FriendsPage = lazy(() => import("../friends/FriendsPage"));
const InvitePage = lazy(() => import("../friends/InvitePage"));
const SettingsPage = lazy(() => import("../settings/SettingsPage"));
const PremiumPage = lazy(() => import("../premium/PremiumPage"));
const LinkPage = lazy(() => import("../settings/LinkPage"));

const TABS: { to: string; label: string; icon: IconName }[] = [
  { to: "/", label: "Flights", icon: "flights" },
  { to: "/friends", label: "Friends", icon: "users" },
  { to: "/feed", label: "Feed", icon: "feed" },
  { to: "/sky", label: "Sky", icon: "sky" },
  { to: "/passport", label: "Passport", icon: "passport" },
];
const section = (p: string) => (p.startsWith("/f/") ? "/friends" : p === "/" || p.startsWith("/flights") ? "/" : p.startsWith("/feed") || p.startsWith("/people") || p.startsWith("/activity") ? "/feed" : "/" + (p.split("/")[1] ?? ""));

function screen(path: string): ReactNode {
  let m: Record<string, string> | null;
  if (path === "/") return <FlightsPage />;
  if ((m = match("/flights/:id", path))) return <FlightsPage id={m.id} />;
  if (path === "/sky") return <SkyPage />;
  if (path === "/feed") return <FeedPage />;
  if ((m = match("/feed/:id", path))) return <PostPage key={m.id} id={m.id!} />;
  if ((m = match("/people/:id", path))) return <ProfilePage key={m.id} id={m.id!} />;
  if (path === "/activity") return <ActivityPage />;
  if (path === "/passport") return <PassportPage />;
  if (path === "/friends") return <FriendsPage />;
  if ((m = match("/friends/:id", path))) return <FriendsPage id={m.id} />;
  if ((m = match("/f/:code", path))) return <InvitePage key={m.code} code={m.code!} />;
  if (path === "/settings") return <SettingsPage />;
  if (path === "/premium") return <PremiumPage />;
  if (path === "/link") return <LinkPage />;
  return <div className="page"><div className="page-inner"><h1 className="vh">Page not found</h1><Empty icon="search" title="There's nothing at this address" actions={<Button onClick={() => go("/")}>Go to your flights</Button>} /></div></div>;
}
const Loading = () => <div className="page" aria-busy="true"><div className="page-inner"><span className="vh" role="status">Loading</span><Skeleton h={34} w={160} /><Skeleton h={180} r={18} /><Skeleton h={90} r={18} /><Skeleton h={90} r={18} /></div></div>;

export function App() {
  const path = usePath(), here = section(path), query = useQuery();
  const unread = useStore(account, (s) => s.unread), connected = useStore(sync, (s) => s.connected);
  const [adding, setAdding] = useState(false);
  useEffect(() => {
    // "N" adds a flight and "/" opens it too, as in the apps' keyboard shortcuts; never while typing.
    const f = (e: KeyboardEvent) => {
      const el = e.target as HTMLElement;
      if (e.metaKey || e.ctrlKey || e.altKey || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName) || el.isContentEditable || document.querySelector("dialog[open]")) return;
      if (e.key.toLowerCase() === "n") { e.preventDefault(); setAdding(true); }
    };
    addEventListener("keydown", f);
    return () => removeEventListener("keydown", f);
  }, []);
  useEffect(() => { if (query.get("add") === "1") { setAdding(true); go(path, true); } });

  const badge = unread > 0 ? <span className="badge"><span aria-hidden="true">{unread > 99 ? "99+" : unread}</span><span className="vh">{unread} new</span></span> : null;
  return (
    <div className="app">
      <a className="skip" href="#main" onClick={(e) => { e.preventDefault(); const m = document.getElementById("main")!; m.focus(); m.scrollIntoView(); }}>Skip to content</a>
      <nav className="rail" aria-label="Main">
        <Link to="/" className="brand"><img src="/icons/icon-180.png" alt="" width={32} height={32} style={{ borderRadius: 9 }} />Keepsky{PREVIEW && <span className="preview-tag">Preview</span>}</Link>
        {TABS.map((x) => <Link key={x.to} to={x.to} className="rail-link" aria-current={here === x.to ? "page" : undefined}><Icon name={x.icon} />{x.label}{x.to === "/feed" && badge}</Link>)}
        <Button icon="plus" className="rail-add" onClick={() => setAdding(true)}>Add a flight</Button>
        <div className="rail-foot">
          {!connected && <Link to="/link" className="rail-link"><Icon name="phone" />Connect your phone</Link>}
          <Link to="/settings" className="rail-link" aria-current={here === "/settings" ? "page" : undefined}><Icon name="settings" />Settings</Link>
        </div>
      </nav>
      {PREVIEW && <aside className="preview-strip" aria-label="About this site"><Link to="/settings"><b>Preview</b><span>Live flights aren't on yet</span><Icon name="next" size={14} /></Link></aside>}
      <main id="main" tabIndex={-1} style={{ outline: "none", minWidth: 0 }}><Guard key={path}><Suspense fallback={<Loading />}>{screen(path)}</Suspense></Guard></main>
      <div className="tabbar">
        <nav className="tabs" aria-label="Main">
          {TABS.map((x) => <Link key={x.to} to={x.to} className={cx("tab")} aria-current={here === x.to ? "page" : undefined}><Icon name={x.icon} size={24} />{x.label}{x.to === "/feed" && badge}</Link>)}
        </nav>
        <button type="button" className="tab-add" aria-label="Add a flight" title="Add a flight" onClick={() => setAdding(true)}><Icon name="plus" size={26} stroke={2.4} /></button>
      </div>
      {adding && <AddFlight onClose={() => setAdding(false)} onAdded={(id) => { setAdding(false); go(`/flights/${id}`); }} />}
      <Toasts />
    </div>
  );
}
/** The settings button that sits in each page's header on a phone, where there is no side rail. */
export const SettingsButton = () => <span className="phone-only"><IconButton icon="settings" label="Settings" look="filled" onClick={() => go("/settings")} /></span>;
