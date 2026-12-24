// A post's comments and the field to add one.
import { useCallback, useEffect, useLayoutEffect, useRef, useState, type FormEvent } from "react";
import { Link } from "../app/router";
import { uuid } from "../core/models";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { Button, cx, Icon, MenuButton, toast, type MenuItem } from "../ui";
import { open, withAccount } from "./overlay";
import { Avatar, Counter, FailureLine, RowsSkeleton, Time } from "./parts";
import { problem, type Problem } from "./problems";
import { call, callOnce, mayHaveLanded } from "./request";
import { patchPost, usePost } from "./store";
import { length, MAX_COMMENT, okComment, tidy } from "./text";
import type { Comment } from "./types";

type Page = { comments: Comment[]; next: string | null };
const count = (postId: string, by: number) => patchPost(postId, (p) => ({ ...p, comments: Math.max(0, p.comments + by) }));

export function Comments({ postId }: { postId: string }) {
  const me = useStore(account, (s) => s.me), post = usePost(postId), held = post?.status === "held";
  const [list, setList] = useState<Comment[] | null>(null), [next, setNext] = useState<string | null>(null), [bad, setBad] = useState<Problem | null>(null), [busy, setBusy] = useState(false);
  const [text, setText] = useState(""), [error, setError] = useState<string>();
  const field = useRef<HTMLTextAreaElement>(null), key = useRef(uuid()), unsure = useRef<string | null>(null), sending = list?.some((c) => c.status === "sending") ?? false;

  const load = useCallback(async (after?: string) => {
    setBusy(true); setBad(null);
    try {
      const r = await call<Page>("GET", `/posts/${postId}/comments${after ? `?after=${encodeURIComponent(after)}` : ""}`);
      setList((old) => { const have = (old ?? []).filter((c) => after || c.status === "sending"), ids = new Set(have.map((c) => c.id)); return [...have, ...r.comments.filter((c) => !ids.has(c.id))].sort((a, b) => a.createdAt - b.createdAt); });
      setNext(r.next);
    } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, [postId]);
  useEffect(() => { void load(); }, [load, me?.id]);
  // The field grows with what is written.
  useLayoutEffect(() => { const el = field.current; if (el) { el.style.height = "auto"; el.style.height = `${Math.min(160, el.scrollHeight + 2)}px`; } }, [text]);

  const send = async () => {
    const author = account.get().me, words = tidy(text);
    if (!author || !okComment(text) || sending) return;
    const id = `sending-${key.current}`;
    setList((l) => [...(l ?? []), { id, author, text: words, status: "sending", createdAt: Date.now(), mine: true, canDelete: false }]);
    setText(""); setError(undefined);
    try {
      const post = (t: string) => callOnce<{ comment: Comment }>("POST", `/posts/${postId}/comments`, { text: t }, key.current);
      if (unsure.current !== null && unsure.current !== words) {
        // Changed since a try that may have gone through: take that one down first.
        const first = await post(unsure.current).catch((e) => { if (mayHaveLanded(e)) throw e; return null; });
        if (first) await call("DELETE", `/comments/${first.comment.id}`);
        unsure.current = null; key.current = uuid();
      }
      const { comment } = await post(words).catch((e) => { if (mayHaveLanded(e)) unsure.current = words; throw e; });
      unsure.current = null;
      key.current = uuid();
      setList((l) => [...(l ?? []).filter((c) => c.id !== id && c.id !== comment.id), comment]);
      count(postId, 1);
    } catch (e) {
      // The words go back in the field, so nothing written is lost.
      setList((l) => (l ?? []).filter((c) => c.id !== id));
      setText((t) => (t ? `${words}\n${t}` : words));
      setError(`Your comment wasn't sent. ${problem(e).text}`);
    }
  };
  const submit = (e?: FormEvent) => { e?.preventDefault(); if (okComment(text)) withAccount("comment", () => void send(), true); };
  const remove = async (c: Comment) => {
    setList((l) => l!.filter((x) => x.id !== c.id));
    try { await call("DELETE", `/comments/${c.id}`); if (c.status === "visible") count(postId, -1); toast("Comment deleted."); field.current?.focus(); } catch (e) {
      setList((l) => [...(l ?? []), c].sort((a, b) => a.createdAt - b.createdAt));
      toast(`Couldn't delete the comment. ${problem(e).text}`);
    }
  };
  const menu = (c: Comment): MenuItem[] => [
    ...(c.canDelete ? [{ label: "Delete comment", icon: "trash", danger: true, onPick: () => void remove(c) } as MenuItem] : []),
    ...(c.mine ? [] : [
      { label: "Report comment", icon: "flag", onPick: () => withAccount("report", () => open({ kind: "report", what: "comment", id: c.id, name: c.author.displayName })) } as MenuItem,
      { label: `Block ${c.author.displayName}`, icon: "block", danger: true, onPick: () => withAccount("block", () => open({ kind: "block", id: c.author.id, name: c.author.displayName, then: () => setList((l) => l!.filter((x) => x.author.id !== c.author.id)) })) } as MenuItem,
    ]),
  ];
  const n = length(tidy(text));
  return (
    <section className="feed-comments" aria-labelledby="comments-title">
      <h2 id="comments-title">Comments</h2>
      {!list ? (bad ? <FailureLine problem={bad} retry={() => void load()} /> : <RowsSkeleton rows={3} label="Loading comments" />) : (
        <>
          {!list.length && !bad && <p className="muted">{held ? "Comments open once the post has been checked." : "No comments yet. Say something nice."}</p>}
          <ul>{list.map((c) => (
            <li key={c.id} className={cx("feed-comment", c.status === "sending" && "sending")}>
              <Link to={`/people/${c.author.id}`} tabIndex={-1} aria-hidden="true"><Avatar id={c.author.id} name={c.author.displayName} photo={c.author.avatar} size={32} /></Link>
              <div className="feed-comment-text">
                <p className="feed-meta"><Link to={`/people/${c.author.id}`}><b>{c.author.displayName}</b></Link> {c.status === "sending" ? "Sending" : <Time at={c.createdAt} />}</p>
                <p className="feed-caption">{c.text}</p>
                {c.status === "held" && <p className="feed-meta feed-warn">Held for review. Only you can see it.</p>}
              </div>
              {c.status !== "sending" && <MenuButton label={`More about ${c.author.displayName}'s comment`} items={menu(c)} />}
            </li>
          ))}</ul>
          {bad ? <FailureLine problem={bad} retry={() => void load(next ?? undefined)} /> : next && <Button kind="quiet" small busy={busy} onClick={() => void load(next)}>Show more comments</Button>}
        </>
      )}
      {!held && (
        <form className="feed-comment-form" onSubmit={submit}>
          <label htmlFor="comment" className="vh">Add a comment</label>
          <textarea ref={field} id="comment" className="input" rows={1} placeholder="Add a comment" value={text} aria-describedby={error ? "comment-error" : undefined}
            onChange={(e) => { setText(e.target.value); setError(undefined); }} onKeyDown={(e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); submit(); } }} />
          <button type="submit" className="feed-send" aria-label="Send comment" title="Send comment" disabled={!okComment(text) || sending}><Icon name="up" size={22} stroke={2.4} /></button>
          {n > MAX_COMMENT - 60 && <Counter n={n} max={MAX_COMMENT} />}
          {error && <p id="comment-error" className="error-text" role="alert">{error}</p>}
        </form>
      )}
    </section>
  );
}
