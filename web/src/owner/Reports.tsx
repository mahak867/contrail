// What is waiting for the owner's eyes: held posts and comments, and reported accounts. Names, captions, bios and
// notes were written by strangers, so they are only ever shown as text.
import { useEffect, useRef, useState, type ReactNode } from "react";
import * as fmt from "../core/format";
import { ApiError, sayWhy } from "../early/api";
import { REASONS } from "../feed/text";
import { Button, Confirm, cx, Empty, Icon, toast } from "../ui";
import { getPicture, getQueue, send, type Author, type Queue, type Report } from "./api";
import { When } from "./bits";

type Kind = "post" | "comment" | "account";
const LISTS = { post: "posts", comment: "comments", account: "accounts" } as const;
const NEXT = { post: "nextPosts", comment: "nextComments", account: "nextAccounts" } as const;
const AFTER = { post: "postsAfter", comment: "commentsAfter", account: "accountsAfter" } as const;
const KINDS: Kind[] = ["post", "comment", "account"];
const TITLE: Record<Kind, string> = { post: "Posts", comment: "Comments", account: "Profiles" };
export const itemKey = (kind: Kind, id: string): string => `${kind}-${id}`;
export const waiting = (q: Queue): { n: number; more: boolean } => ({ n: q.posts.length + q.comments.length + q.accounts.length, more: Boolean(q.nextPosts || q.nextComments || q.nextAccounts) });
/** A queue without the things decided after it was asked for. */
export const without = (q: Queue, gone: (key: string) => boolean): Queue => ({ ...q, posts: q.posts.filter((x) => !gone(itemKey("post", x.id))), comments: q.comments.filter((x) => !gone(itemKey("comment", x.id))), accounts: q.accounts.filter((x) => !gone(itemKey("account", x.id))) });
const mark = (q: Queue, id: string, suspended: boolean): Queue => {
  const by = <T extends { author: Author }>(x: T): T => (x.author.id === id ? { ...x, author: { ...x.author, suspended } } : x);
  return { ...q, posts: q.posts.map(by), comments: q.comments.map(by), accounts: q.accounts.map((a) => (a.id === id ? { ...a, suspended } : a)) };
};

interface Question { title: string; body: string; yes: string; run: () => void }
interface Props { queue: Queue; secret: string; change: (f: (q: Queue) => Queue) => void; /** When each thing was decided, by its key. */ decided: Map<string, number>; refused: () => void }

export function Reports({ queue, secret, change, decided, refused }: Props) {
  const [saving, setSaving] = useState<ReadonlySet<string>>(new Set()), [errors, setErrors] = useState<Record<string, string>>({}), [question, setQuestion] = useState<Question | null>(null);
  const [suspended, setSuspended] = useState<{ id: string; name: string }[]>([]), [loading, setLoading] = useState<Kind | null>(null);
  const focus = useRef<string | null>(null), here = useRef(true);
  useEffect(() => { here.current = true; return () => { here.current = false; }; }, []);
  // A button that was pressed is switched off while it saves, and often gone after: carry on at that thing or the next
  // one, unless the owner has moved elsewhere meanwhile.
  useEffect(() => {
    const to = focus.current;
    focus.current = null;
    if (to && (document.activeElement === null || document.activeElement === document.body)) document.getElementById(to)?.focus();
  }, [queue, suspended, errors]);

  const place = (key: string) => (key.startsWith("undo-") ? "reports-title" : `h-${key}`);
  /** Runs one change at a time for each key, and says so in its place when it fails. */
  const act = async (key: string, run: () => Promise<void>, done: () => void, gone?: () => void) => {
    setSaving((s) => new Set(s).add(key)); setErrors(({ [key]: _, ...rest }) => rest);
    let failed: unknown = null;
    try { await run(); } catch (e) { failed = e; }
    if (!here.current) return;
    setSaving((s) => { const n = new Set(s); n.delete(key); return n; });
    if (failed === null) done();
    else if (failed instanceof ApiError && failed.status === 401) refused();
    else if (failed instanceof ApiError && failed.status === 404 && gone) gone();
    else { focus.current = place(key); setErrors((s) => ({ ...s, [key]: sayWhy(failed) })); }
  };
  const leave = (key: string) => {
    const all = [...document.querySelectorAll<HTMLElement>("[data-item]")].map((e) => e.dataset.item!), i = all.indexOf(key), to = all[i + 1] ?? all[i - 1];
    focus.current = to ? `h-${to}` : "reports-title";
    decided.set(key, Date.now());
    change((q) => without(q, (k) => k === key));
  };
  const review = (kind: Kind, id: string, action: "approve" | "remove" | "clear", said: string) => {
    const key = itemKey(kind, id);
    void act(key, () => send("review", secret, { kind, id, action }), () => { leave(key); toast(said); }, () => { leave(key); toast("That was already gone"); });
  };
  const suspend = (key: string, id: string, name: string, on: boolean) => void act(key, () => send("suspend", secret, { accountId: id, suspended: on }), () => {
    focus.current = place(key);
    change((q) => mark(q, id, on));
    setSuspended((s) => [...s.filter((x) => x.id !== id), ...(on ? [{ id, name }] : [])]);
    toast(on ? "Account suspended" : "Suspension undone");
  });
  const askSuspend = (key: string, id: string, name: string) => setQuestion({ title: `Suspend ${name}?`, body: "Everything they posted disappears from the feed, and they can't post or comment. Nothing is deleted, so you can undo it.", yes: "Suspend", run: () => suspend(key, id, name, true) });

  const more = async (kind: Kind) => {
    const from = queue[NEXT[kind]], asked = Date.now(), list = LISTS[kind];
    if (!from || loading) return;
    setLoading(kind); setErrors(({ [`more-${kind}`]: _, ...rest }) => rest);
    try {
      const page = without(await getQueue(secret, `${AFTER[kind]}=${encodeURIComponent(from)}`), (k) => (decided.get(k) ?? 0) >= asked);
      if (!here.current) return;
      change((q) => ({ ...q, [NEXT[kind]]: page[NEXT[kind]], [list]: [...q[list], ...page[list].filter((x) => !q[list].some((y) => y.id === x.id))] }));
    } catch (e) {
      if (!here.current) return;
      if (e instanceof ApiError && e.status === 401) refused(); else setErrors((s) => ({ ...s, [`more-${kind}`]: sayWhy(e) }));
    }
    setLoading(null);
  };

  /** One waiting thing: who, what, why it is here, and what to do about it. */
  const item = (kind: Kind, id: string, who: Author, at: number, what: ReactNode, why: ReactNode, reports: Report[], actions: (busy: boolean) => ReactNode) => {
    const key = itemKey(kind, id), busy = saving.has(key);
    return (
      <li key={key} className="own-item" data-item={key} aria-busy={busy || undefined}>
        <div className="own-who"><h4 id={`h-${key}`} tabIndex={-1}><bdi>{who.displayName}</bdi></h4>{who.suspended && <span className="pill tone-bad">Suspended</span>}<When at={at} /></div>
        {what}
        <div className="own-why">{why}{reports.length > 0 && <><p className="foot muted">{fmt.plural(reports.length, "report")}</p><ul>{reports.map((r, i) => <li key={i}><Icon name="flag" size={15} /><span><b>{REASONS.find((x) => x.id === r.reason)?.label ?? r.reason}</b>{r.note && <> <q>{r.note}</q></>} <When at={r.createdAt} /></span></li>)}</ul></>}</div>
        {errors[key] && <p className="error-text" role="alert">{errors[key]}</p>}
        <div className="own-actions">
          {actions(busy)}
          {who.suspended
            ? <Button kind="plain" disabled={busy} aria-label={`Undo suspension of ${who.displayName}`} onClick={() => suspend(key, who.id, who.displayName, false)}>Undo suspension</Button>
            : <Button kind="plain" disabled={busy} aria-label={`Suspend ${who.displayName}`} onClick={() => askSuspend(key, who.id, who.displayName)}>Suspend</Button>}
        </div>
      </li>
    );
  };
  const link = (to: string, text: string) => <a href={to} target="_blank" rel="noreferrer">{text}<span className="vh"> (opens in a new tab)</span></a>;

  const rows: Record<Kind, ReactNode[]> = {
    post: queue.posts.map((p) => item("post", p.id, p.author, p.createdAt,
      <>{p.caption && <p className="own-text">{p.caption}</p>}{p.flight && <p className="foot muted">Flight {p.flight}</p>}{p.hasPhoto && <Picture secret={secret} of="post" id={p.id} name={p.author.displayName} />}</>,
      p.heldBecause === "check" && <p>The automatic check flagged this post.</p>, p.reports,
      (busy) => <>
        <Button kind="quiet" icon="check" disabled={busy} aria-label={`Approve ${p.author.displayName}'s post`} onClick={() => review("post", p.id, "approve", "Post approved")}>Approve</Button>
        <Button kind="danger" icon="trash" disabled={busy} aria-label={`Remove ${p.author.displayName}'s post`} onClick={() => setQuestion({ title: "Remove this post?", body: `Nobody will see it again${p.hasPhoto ? ", and its photo is deleted for good" : ""}. You can't undo this.`, yes: "Remove the post", run: () => review("post", p.id, "remove", "Post removed") })}>Remove</Button>
      </>)),
    comment: queue.comments.map((c) => item("comment", c.id, c.author, c.createdAt,
      <><p className="own-text">{c.text}</p><p className="foot">{link(`/feed/${encodeURIComponent(c.postId)}`, "See the post it's on")}</p></>, null, c.reports,
      (busy) => <>
        <Button kind="quiet" icon="check" disabled={busy} aria-label={`Approve ${c.author.displayName}'s comment`} onClick={() => review("comment", c.id, "approve", "Comment approved")}>Approve</Button>
        <Button kind="danger" icon="trash" disabled={busy} aria-label={`Remove ${c.author.displayName}'s comment`} onClick={() => setQuestion({ title: "Remove this comment?", body: "Nobody will see it again. You can't undo this.", yes: "Remove the comment", run: () => review("comment", c.id, "remove", "Comment removed") })}>Remove</Button>
      </>)),
    account: queue.accounts.map((a) => item("account", a.id, { id: a.id, displayName: a.displayName, suspended: a.suspended }, a.firstReportAt,
      <>{a.bio ? <p className="own-text">{a.bio}</p> : <p className="muted">No bio.</p>}{a.hasAvatar && <Picture secret={secret} of="avatar" id={a.id} name={a.displayName} />}<p className="foot">{link(`/people/${encodeURIComponent(a.id)}`, "See the profile")}</p></>,
      a.avatarHeld && <p>The profile picture is hidden until you decide.</p>, a.reports,
      (busy) => <>
        <Button kind="quiet" icon="check" disabled={busy} aria-label={`Keep ${a.displayName}'s profile`} onClick={() => review("account", a.id, "approve", "Profile kept as it is")}>Keep</Button>
        <Button kind="danger" icon="trash" disabled={busy} aria-label={`Clear profile of ${a.displayName}`} onClick={() => setQuestion({ title: "Clear this profile?", body: "The profile picture is deleted for good and the bio is emptied. The account and its posts stay. You can't undo this.", yes: "Clear the profile", run: () => review("account", a.id, "clear", "Profile cleared") })}>Clear profile</Button>
      </>)),
  };
  const { n, more: any } = waiting(queue);
  return (
    <>
      {n === 0 && !any && <Empty icon="check" title="Nothing is waiting" level={3}>Reported posts, comments and profiles show up here.</Empty>}
      {KINDS.filter((k) => rows[k].length > 0 || queue[NEXT[k]]).map((k) => (
        <div key={k} className="own-group">
          <h3>{TITLE[k]} <span className="own-count">{fmt.number(rows[k].length)}{queue[NEXT[k]] && <><span aria-hidden="true">+</span><span className="vh"> or more</span></>}</span></h3>
          <ul>{rows[k]}</ul>
          {errors[`more-${k}`] && <p className="error-text" role="alert">{errors[`more-${k}`]}</p>}
          {queue[NEXT[k]] && <Button kind="quiet" className="own-start" busy={loading === k} disabled={loading !== null} onClick={() => void more(k)}>{loading === k ? "Loading" : `Load more ${TITLE[k].toLowerCase()}`}</Button>}
        </div>
      ))}
      {suspended.length > 0 && (
        <div className="own-group">
          <h3>Suspended since you opened this page</h3>
          <p className="foot muted">Undo it here before you lock the page. After that it takes a command on the server, unless the account is reported again.</p>
          <ul>{suspended.map((a) => { const key = `undo-${a.id}`; return <li key={a.id} className="own-undo"><span><b><bdi>{a.name}</bdi></b>{errors[key] && <span className="error-text" role="alert"> {errors[key]}</span>}</span><Button kind="quiet" busy={saving.has(key)} aria-label={`Undo suspension of ${a.name}`} onClick={() => suspend(key, a.id, a.name, false)}>Undo</Button></li>; })}</ul>
        </div>
      )}
      {question && <Confirm title={question.title} body={question.body} yes={question.yes} onYes={question.run} onClose={() => setQuestion(null)} />}
    </>
  );
}

/**
 * A reported picture, asked for only when the owner wants to look: it may be unpleasant, and it needs the key. The
 * small copy comes with it, since the app makes that one separately and it's what the feed shows.
 */
function Picture({ secret, of, id, name }: { secret: string; of: "post" | "avatar"; id: string; name: string }) {
  const [state, setState] = useState<"hidden" | "loading" | "shown">("hidden"), [error, setError] = useState<string | null>(null), [urls, setUrls] = useState<string[]>([]);
  const made = useRef<string[]>([]), turn = useRef(0);
  const forget = () => { turn.current++; made.current.forEach((u) => URL.revokeObjectURL(u)); made.current = []; };
  useEffect(() => forget, []);
  const word = of === "post" ? "photo" : "picture";
  const toggle = async () => {
    if (state !== "hidden") { forget(); setUrls([]); setState("hidden"); return; }
    const mine = ++turn.current;
    setState("loading"); setError(null);
    try {
      const got = await Promise.all([getPicture(secret, of, id), getPicture(secret, of, id, true).catch(() => null)]);
      if (mine !== turn.current) return;
      made.current = got.filter((b) => b !== null).map((b) => URL.createObjectURL(b));
      setUrls(made.current); setState("shown");
    } catch (e) {
      if (mine !== turn.current) return;
      setError(e instanceof ApiError && e.status === 404 ? `This ${word} isn't there any more.` : sayWhy(e)); setState("hidden");
    }
  };
  return (
    <div className="stack">
      <Button kind="quiet" icon="image" className="own-start" aria-expanded={state === "shown"} aria-busy={state === "loading" || undefined} onClick={() => void toggle()}>{state === "loading" ? "Loading" : state === "shown" ? "Hide" : "Show"} the {word}<span className="vh"> from {name}</span></Button>
      {error && <p className="error-text" role="alert">{error}</p>}
      {state === "shown" && <div className="own-pictures">{urls.map((u, i) => <figure key={u} className={cx(i > 0 && "small")}><img src={u} alt={i ? `The small copy of ${name}'s ${word}` : `${name}'s ${word}`} />{i > 0 && <figcaption className="foot muted">Small copy, as lists show it</figcaption>}</figure>)}</div>}
    </div>
  );
}
