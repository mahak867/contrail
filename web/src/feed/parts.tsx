// Small pieces every feed screen uses.
import { useEffect, useLayoutEffect, useRef, useState, type ReactNode } from "react";
import { Link } from "../app/router";
import { plural } from "../core/format";
import { Button, cx, Empty, Icon, Notice, Skeleton, useNow, type IconName } from "../ui";
import { withAccount } from "./overlay";
import { local, okTint } from "./pages";
import { waitText, type Problem } from "./problems";
import { feed, follow } from "./store";
import { useStore } from "../store/store";
import { hue, initial, longTime, shortTime } from "./text";
import type { Avatar as AvatarPhoto, Photo as PhotoData } from "./types";

/** The face, or the initial on the person's own colour. Decorative: the name is always beside it. */
export function Avatar({ id, name, photo, size = 40 }: { id: string; name: string; photo?: AvatarPhoto | null; size?: number }) {
  const [broken, setBroken] = useState(false);
  const src = local(photo?.thumbURL ?? photo?.url);
  return (
    <span className="feed-avatar" data-hue={hue(id)} aria-hidden="true" style={{ width: size, height: size, fontSize: size * 0.45 }}>
      {src && !broken ? <img src={src} alt="" width={size} height={size} loading="lazy" decoding="async" onError={() => setBroken(true)} /> : initial(name)}
    </span>
  );
}

/**
 * A photo in a frame that has its final size before anything loads, in the photo's own colour until it does. Tries
 * the other copy when one is gone.
 */
export function Photo({ photo, ratio, alt, full, eager }: { photo: PhotoData; ratio: number; alt: string; full?: boolean; eager?: boolean }) {
  const thumb = local(photo.thumbURL), whole = local(photo.url);
  const sources = (full ? [whole, thumb] : [thumb, whole]).filter((s, i, a): s is string => Boolean(s) && a.indexOf(s) === i);
  const [at, setAt] = useState(0), [shown, setShown] = useState(false);
  const src = sources[at];
  // Signed addresses change every few hours; a new one gets a new chance.
  useEffect(() => setAt(0), [photo.url]);
  return (
    <span className={cx("feed-photo", full && "full", shown && "shown")} style={{ aspectRatio: String(ratio), backgroundColor: okTint(photo.tint) }}>
      {src
        ? <img key={src} src={src} alt={alt} width={photo.width} height={photo.height} loading={eager ? "eager" : "lazy"} fetchPriority={eager ? "high" : undefined} decoding="async"
            ref={(el) => { if (el?.complete && el.naturalWidth) setShown(true); }} onLoad={() => setShown(true)} onError={() => { setShown(false); setAt((n) => n + 1); }} />
        : <span className="feed-photo-gone" role="img" aria-label={`${alt}. The photo can't be shown right now.`}><Icon name="image" size={28} /><span aria-hidden="true">Photo can't be shown right now</span></span>}
    </span>
  );
}

export function Time({ at, className }: { at: number; className?: string }) {
  const now = useNow(60) * 1000;
  return <time dateTime={new Date(at).toISOString()} title={new Date(at).toLocaleString()} className={className}><span aria-hidden="true">{shortTime(at, now)}</span><span className="vh">{longTime(at, now)}</span></time>;
}

/** Follow, or Following once it is. Without `always` it leaves out people already followed. */
export function FollowButton({ id, name, label = "Follow", always, hero }: { id: string; name: string; label?: string; always?: boolean; hero?: boolean }) {
  const follows = useStore(feed, (s) => s.follows), on = follows?.has(id) ?? false;
  // The button stays after a tap, so nothing jumps and focus isn't lost.
  const [offered, setOffered] = useState(false);
  useEffect(() => { if (follows && !follows.has(id)) setOffered(true); }, [follows, id]);
  if (!follows || (on && !always && !offered)) return null;
  return (
    <button type="button" className={cx("feed-follow", on && "on", hero && "hero")} aria-label={on ? `Following ${name}. Press to unfollow` : `${label} ${name}`}
      onClick={() => withAccount("follow", () => void follow(id, name, !on))}>
      {on && <Icon name="check" size={14} stroke={2.6} />}{on ? "Following" : label}
    </button>
  );
}

/** A person in a list: face, name, one line, and something at the end. */
export function PersonRow({ id, name, photo, line, end, onOpen }: { id: string; name: string; photo?: AvatarPhoto | null; line?: string; end?: ReactNode; onOpen?: () => void }) {
  return (
    <li className="feed-person">
      <Link to={`/people/${id}`} className="feed-person-link" onClick={onOpen}>
        <Avatar id={id} name={name} photo={photo} />
        <span className="feed-person-text"><b className="truncate">{name}</b>{line && <span className="truncate muted foot">{line}</span>}</span>
      </Link>
      {end}
    </li>
  );
}

const LOOK: Record<Problem["kind"], { icon: IconName; title: string }> = {
  offline: { icon: "offline", title: "You're offline" },
  busy: { icon: "clock", title: "Taking a short break" },
  server: { icon: "warn", title: "The server is having trouble" },
  off: { icon: "feed", title: "The flight feed isn't switched on" },
  gone: { icon: "search", title: "This isn't here any more" },
  other: { icon: "warn", title: "This couldn't be loaded" },
};
/** The words for "busy" count down by themselves. */
function useProblemText(p: Problem): string {
  const now = useNow(15) * 1000;
  if (p.kind === "busy" && p.until) return `There was a lot of activity from here. ${waitText(p.until, now)}`;
  return p.text;
}
/** A whole screen's failure, with what to do about it. */
export function Failure({ problem: p, retry, busy, level }: { problem: Problem; retry: () => void; busy?: boolean; level?: 2 | 3 }) {
  const text = useProblemText(p), look = LOOK[p.kind];
  const body = p.kind === "off" ? "This server hasn't turned it on yet. Your flights, passport and sky work as usual." : p.kind === "offline" ? "Posts you've seen before show here once they've loaded. Connect to see what's new." : text;
  return <Empty icon={look.icon} title={p.kind === "offline" && navigator.onLine ? "Contrail can't be reached" : look.title} level={level} actions={p.kind !== "gone" && <Button kind="quiet" icon="refresh" busy={busy} onClick={retry}>{p.kind === "off" ? "Check again" : "Try again"}</Button>}>{body}</Empty>;
}
/** The same in one line, above or below things that did load. */
export function FailureLine({ problem: p, retry, before }: { problem: Problem; retry: () => void; before?: string }) {
  const text = useProblemText(p);
  return <Notice icon={LOOK[p.kind].icon} tone={p.kind === "offline" ? undefined : "warn"} action={<button type="button" className="feed-text-btn" onClick={retry}>Try again</button>}>{before && `${before} `}{text}</Notice>;
}

export const PostSkeleton = ({ ratio = 0.8 }: { ratio?: number }) => (
  <div className="feed-card" aria-hidden="true">
    <div className="skeleton feed-skeleton-photo" style={{ aspectRatio: String(ratio) }} />
    <div className="feed-head"><Skeleton h={40} w={40} r="50%" /><div className="feed-skeleton-lines"><Skeleton h={12} w={132} /><Skeleton h={10} w={88} /></div></div>
    <div className="feed-body"><Skeleton h={12} w="80%" /><Skeleton h={12} w="46%" /></div>
  </div>
);
export const RowsSkeleton = ({ rows = 5, label }: { rows?: number; label: string }) => (
  <div className="stack"><span className="vh" role="status">{label}</span>{Array.from({ length: rows }, (_, i) => <div key={i} className="feed-person" aria-hidden="true"><Skeleton h={40} w={40} r="50%" /><div className="feed-skeleton-lines"><Skeleton h={12} w={150 - (i % 3) * 24} /><Skeleton h={10} w={96} /></div></div>)}</div>
);

/** Loads the next page shortly before the end comes into view, with a button for when that doesn't happen. */
export function More({ onMore, busy, problem: p, label = "Load more" }: { onMore: () => void; busy: boolean; problem: Problem | null; label?: string }) {
  const ref = useRef<HTMLDivElement>(null), latest = useRef(onMore);
  latest.current = onMore;
  useEffect(() => {
    // After a failure only the button tries again, so a bad connection isn't asked over and over.
    if (busy || p || !("IntersectionObserver" in window)) return;
    const o = new IntersectionObserver((e) => { if (e.some((x) => x.isIntersecting)) latest.current(); }, { rootMargin: "1200px 0px" });
    o.observe(ref.current!);
    return () => o.disconnect();
  }, [busy, p]);
  return <div ref={ref} className="feed-more">{p ? <FailureLine problem={p} retry={onMore} before="More couldn't be loaded." /> : <Button kind="quiet" busy={busy} onClick={onMore}>{busy ? "Loading" : label}</Button>}</div>;
}

/** At most `lines` lines, with a More button only when there is more. */
export function Clamp({ text, lines = 4, className }: { text: string; lines?: number; className?: string }) {
  const ref = useRef<HTMLParagraphElement>(null), [open, setOpen] = useState(false), [cut, setCut] = useState(false);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el || open) return;
    const measure = () => setCut(el.scrollHeight > el.clientHeight + 2);
    measure();
    if (!("ResizeObserver" in window)) return;
    const o = new ResizeObserver(measure);
    o.observe(el);
    return () => o.disconnect();
  }, [text, open]);
  return (
    <div className={className}>
      <p ref={ref} className={cx("feed-caption", !open && "cut")} style={{ WebkitLineClamp: open ? undefined : lines }}>{/* Empty lines wait until it's open: a cut-off post never ends on one. */ open ? text : text.replace(/\n\s*\n/g, "\n")}</p>
      {(cut || open) && <button type="button" className="feed-text-btn muted" aria-expanded={open} onClick={() => setOpen(!open)}>{open ? "Less" : "More"}</button>}
    </div>
  );
}
/** "412 / 500", in red once over. */
export function Counter({ n, max }: { n: number; max: number }) {
  return <span className={cx("num caption", n > max ? "error-text" : "muted")}><span aria-hidden="true">{n} / {max}</span><span className="vh">{n > max ? `${plural(n - max, "character")} over the limit` : `${plural(max - n, "character")} left`}</span></span>;
}
