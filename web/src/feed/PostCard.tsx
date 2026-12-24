// One post: who and when, the photo across the whole card with its flight on it, the words, then like, comment and share.
import { Link } from "../app/router";
import * as fmt from "../core/format";
import { cx, Icon, IconButton, MenuButton, toast, type MenuItem } from "../ui";
import { useStore } from "../store/store";
import { open, withAccount } from "./overlay";
import { frame, fullFrame } from "./pages";
import { Avatar, Clamp, FollowButton, Photo, Time } from "./parts";
import { feed, follow, toggleLike, usePost } from "./store";
import { flightDay } from "./text";
import type { FlightTag, Post } from "./types";

/** Shares or copies the post's own address on this site. */
export async function share(p: Post): Promise<void> {
  const url = `${location.origin}/feed/${p.id}`;
  // The system's share sheet belongs on phones and tablets; on a computer a copied link is quicker.
  if (typeof navigator.share === "function" && matchMedia("(pointer: coarse)").matches) {
    try { await navigator.share({ title: `${p.author.displayName} on Contrail`, url }); return; } catch (e) { if ((e as DOMException).name === "AbortError") return; }
  }
  try { await navigator.clipboard.writeText(url); toast("Link copied."); } catch { toast(`Copy this link: ${url}`); }
}

const Route = ({ from, to }: { from: string; to: string }) => <><span className="code">{from}</span> <span className="feed-arrow" aria-hidden="true">→</span><span className="vh">to</span> <span className="code">{to}</span></>;
export function FlightChip({ flight: f, row }: { flight: Pick<FlightTag, "number" | "from" | "to">; row?: boolean }) {
  return <span className={row ? "feed-flight-row" : "feed-chip"}><Icon name="plane" size={14} /><b className="code">{f.number}</b><span><Route from={f.from} to={f.to} /></span></span>;
}

export function PostCard({ id, full, eager, onGone, level = 2 }: { id: string; full?: boolean; eager?: boolean; onGone?: () => void; level?: 2 | 3 }) {
  const p = usePost(id), followed = useStore(feed, (s) => (p ? s.follows?.has(p.author.id) : false));
  if (!p) return null;
  const f = p.flight, name = p.author.displayName, H = `h${level}` as "h2", held = p.status === "held";
  const alt = f ? `Photo from ${f.number}, ${f.from} to ${f.to}` : `Photo by ${name}`;
  const items: MenuItem[] = p.mine
    ? [{ label: "Delete post", icon: "trash", danger: true, onPick: () => open({ kind: "delete", id, then: onGone }) }]
    : [
        { label: followed ? `Unfollow ${name}` : `Follow ${name}`, icon: "user", onPick: () => withAccount("follow", () => void follow(p.author.id, name, !followed)) },
        { label: "Report post", icon: "flag", onPick: () => withAccount("report", () => open({ kind: "report", what: "post", id, name })) },
        { label: `Block ${name}`, icon: "block", danger: true, onPick: () => withAccount("block", () => open({ kind: "block", id: p.author.id, name, then: onGone })) },
      ];
  const photo = p.photo && <Photo photo={p.photo} ratio={full ? fullFrame(p.photo) : frame(p.photo)} alt={alt} full={full} eager={eager} />;
  return (
    <article className="feed-card" aria-labelledby={`post-${id}`}>
      <header className="feed-head">
        <Link to={`/people/${p.author.id}`} tabIndex={-1} aria-hidden="true"><Avatar id={p.author.id} name={name} photo={p.author.avatar} /></Link>
        <div className="feed-who">
          <H id={`post-${id}`} className="truncate"><Link to={`/people/${p.author.id}`}>{name}</Link></H>
          <p className="feed-meta truncate"><Link to={`/feed/${id}`}><Time at={p.createdAt} /></Link>{f && <><span aria-hidden="true"> · </span><Route from={f.from} to={f.to} /></>}</p>
        </div>
        {!p.mine && <FollowButton id={p.author.id} name={name} />}
        <MenuButton label={`More about ${name}'s post`} items={items} />
      </header>
      {held && <p className="feed-held"><Icon name="lock" size={16} /><span><b>Held for review.</b> People reported this post or an automatic check stopped it. Only you can see it until someone has looked at it.</span></p>}
      {p.photo && (
        <div className="feed-photo-box">
          {full ? photo : <Link to={`/feed/${id}`} className="feed-photo-link">{photo}</Link>}
          {f && <FlightChip flight={f} />}
        </div>
      )}
      <div className="feed-body">
        {!p.photo && f && <FlightChip flight={f} row />}
        {p.caption && (full ? <p className={cx("feed-caption", !p.photo && "feed-words")}>{p.caption}</p> : <Clamp text={p.caption} lines={p.photo ? 4 : 8} className={p.photo ? undefined : "feed-words"} />)}
        {f && <p className="feed-meta">{[f.aircraft, f.airline && full ? f.airline : null, flightDay(f.date)].filter(Boolean).join(" · ")}</p>}
      </div>
      <footer className="feed-actions">
        <button type="button" className={cx("feed-act", p.likedByMe && "liked")} aria-pressed={p.likedByMe} aria-label={`Like, ${fmt.plural(p.likes, "like")}`} onClick={() => withAccount("like", () => void toggleLike(id))}>
          <Icon name={p.likedByMe ? "heartFill" : "heart"} size={23} />{p.likes > 0 && <span className="num">{fmt.compact(p.likes)}</span>}
        </button>
        {full
          ? <a className="feed-act" href="#comment" aria-label={fmt.plural(p.comments, "comment")} onClick={(e) => { e.preventDefault(); document.getElementById("comment")?.focus(); }}><Icon name="comment" size={23} />{p.comments > 0 && <span className="num">{fmt.compact(p.comments)}</span>}</a>
          : <Link className="feed-act" to={`/feed/${id}`} aria-label={p.comments ? fmt.plural(p.comments, "comment") : "Comment"}><Icon name="comment" size={23} />{p.comments > 0 && <span className="num">{fmt.compact(p.comments)}</span>}</Link>}
        {!held && <IconButton icon="share" label="Share post" size={22} className="feed-share" onClick={() => void share(p)} />}
      </footer>
    </article>
  );
}
