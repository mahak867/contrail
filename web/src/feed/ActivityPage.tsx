// Who liked or commented on your posts, followed you or mentioned you. Opening it marks everything read.
import { useCallback, useEffect, useState } from "react";
import { go, goBack, Link, useScreen } from "../app/router";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { Button, cx, Empty, Icon, IconButton, useNow, type IconName } from "../ui";
import { open } from "./overlay";
import { Overlays } from "./Overlays";
import { local } from "./pages";
import { Avatar, Failure, FailureLine, FollowButton, More, RowsSkeleton, Time } from "./parts";
import { problem, type Problem } from "./problems";
import { call } from "./request";
import { loadAccount } from "./store";
import { headline, joinActivity, sections } from "./text";
import type { ActivityGroup } from "./types";
import "./feed.css";

const SIGN: Record<ActivityGroup["kind"], IconName> = { like: "heartFill", comment: "comment", follow: "user", mention: "comment" };
interface Page { groups: ActivityGroup[]; next: string | null }

export default function ActivityPage() {
  useScreen("Activity");
  const me = useStore(account, (s) => s.me?.id), status = useStore(account, (s) => s.status), now = useNow(60) * 1000;
  const [list, setList] = useState<ActivityGroup[] | null>(null), [next, setNext] = useState<string | null>(null), [busy, setBusy] = useState(false), [bad, setBad] = useState<Problem | null>(null);
  const load = useCallback(async (before?: string) => {
    setBusy(true); setBad(null);
    try {
      const r = await call<Page>("GET", `/activity${before ? `?before=${before}` : ""}`);
      setList((old) => (before && old ? joinActivity(old, r.groups) : r.groups));
      setNext(r.next);
      // Marks what is on show as read. The lines keep their "New" heading until the next visit.
      if (!before) {
        const upTo = Math.max(0, ...r.groups.map((g) => g.newestId));
        const seen = await call<{ unread: number; more: boolean }>("POST", "/activity/seen", { upTo }).catch(() => null);
        if (seen) account.set({ unread: seen.more ? 100 : seen.unread });
      }
    } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, []);
  useEffect(() => { void loadAccount(); setList(null); if (me) void load(); }, [me, load]);

  const off = status === "off" || bad?.kind === "off";
  return (
    <div className="page feed">
      <div className="page-inner feed-activity">
        <header className="page-head">
          <div className="row"><IconButton icon="back" label="Back" look="filled" onClick={() => goBack("/feed")} /><h1 className="feed-h1">Activity</h1></div>
          {me && list && <IconButton icon="refresh" label="Refresh" look="filled" size={20} className={busy ? "feed-spin" : undefined} onClick={() => void load()} />}
        </header>
        {off ? <Failure problem={{ kind: "off", text: "" }} busy={busy} retry={() => go("/feed")} />
          : !me ? (status === "unknown" ? <RowsSkeleton label="Loading activity" /> : <Empty icon="bell" title="Pick a name to see activity" actions={<><Button onClick={() => open({ kind: "join", why: "see activity", then: () => undefined })}>Pick a name</Button><Button kind="quiet" icon="phone" onClick={() => go("/link")}>I use Contrail on my phone</Button></>}>Likes and comments on your posts, new followers and mentions show here.</Empty>)
          : !list ? (bad ? <Failure problem={bad} retry={() => void load()} busy={busy} /> : <RowsSkeleton rows={7} label="Loading activity" />)
          : <>
              {bad && !next && <FailureLine problem={bad} retry={() => void load()} before="Couldn't refresh." />}
              {!list.length && <Empty icon="heart" title="No activity yet">When people like or comment on your posts, follow you or mention you, it shows here.</Empty>}
              {sections(list, now).map((s) => <section key={s.title} aria-label={s.title}><h2>{s.title}</h2><ul className="feed-acts">{s.groups.map((g) => <Row key={g.key} g={g} />)}</ul></section>)}
              {next && <More onMore={() => void load(next)} busy={busy} problem={bad} />}
            </>}
      </div>
      <Overlays />
    </div>
  );
}

function Row({ g }: { g: ActivityGroup }) {
  const { who, rest } = headline(g), lead = g.actors[0], two = g.actors[1], src = local(g.post?.thumbURL), back = g.kind === "follow" && g.count === 1 && lead;
  const to = g.kind === "follow" ? (lead ? `/people/${lead.id}` : null) : g.post ? `/feed/${g.post.id}` : null;
  const body = (
    <>
      <span className="feed-faces" aria-hidden="true">
        {lead && <Avatar id={lead.id} name={lead.displayName} size={two ? 32 : 44} />}{two && <Avatar id={two.id} name={two.displayName} size={32} />}
        <span className={cx("feed-sign", g.kind)}><Icon name={SIGN[g.kind]} size={12} stroke={2.4} /></span>
      </span>
      <span className="feed-act-text">
        <span><b>{who}</b> {rest}. <span className="feed-meta"><Time at={g.createdAt} /></span></span>
        {g.text && g.kind !== "like" && <span className="feed-quote">{g.text}</span>}
      </span>
      {src && <img className="feed-act-photo" src={src} alt="" width={48} height={48} loading="lazy" decoding="async" />}
    </>
  );
  return <li className={cx("feed-act-row", g.unread && "unread")}>{to ? <Link to={to}>{body}</Link> : <div>{body}</div>}{back && <FollowButton id={lead.id} name={lead.displayName} label="Follow back" always />}</li>;
}
