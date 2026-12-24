// One post on its own page, the address a shared link opens. Comments sit beside it on a wide window.
import { useCallback, useEffect, useState } from "react";
import { go, goBack, useScreen } from "../app/router";
import { account } from "../store/account";
import { useStore } from "../store/store";
import { Button, Empty, IconButton } from "../ui";
import { Comments } from "./Comments";
import { Overlays } from "./Overlays";
import { okId } from "./pages";
import { Failure, FailureLine, PostSkeleton } from "./parts";
import { PostCard } from "./PostCard";
import { problem, type Problem } from "./problems";
import { loadAccount, loadPost, usePost } from "./store";
import "./feed.css";

export default function PostPage({ id }: { id: string }) {
  const p = usePost(id), me = useStore(account, (s) => s.me?.id), good = okId(id);
  const [bad, setBad] = useState<Problem | null>(null), [busy, setBusy] = useState(false);
  useScreen(p ? `${p.author.displayName}'s post` : "Post");
  const load = useCallback(async () => {
    if (!good) return;
    setBusy(true);
    try { await loadPost(id); setBad(null); } catch (e) { setBad(problem(e)); } finally { setBusy(false); }
  }, [id, good]);
  useEffect(() => { void load(); void loadAccount(); }, [load, me]);
  const missing = !good || bad?.kind === "gone";
  return (
    <div className="page feed">
      <div className="feed-page">
        <div className="feed-main">
          <header className="page-head"><div className="row"><IconButton icon="back" label="Back" look="filled" onClick={() => goBack("/feed")} /><h1 className="feed-h1">Post</h1></div></header>
          {missing ? <Empty icon="search" title="This post isn't here" actions={<Button onClick={() => go("/feed")}>Go to the feed</Button>}>It may have been deleted, or the link isn't complete.</Empty>
            : p ? <>{bad && <FailureLine problem={bad} retry={() => void load()} before="This may be out of date." />}<PostCard id={id} full eager onGone={() => goBack("/feed")} /></>
            : bad ? <Failure problem={bad} retry={() => void load()} busy={busy} />
            : <><span className="vh" role="status">Loading the post</span><PostSkeleton /></>}
        </div>
        {p && !missing && <aside className="feed-side feed-side-comments"><Comments postId={id} /></aside>}
      </div>
      <Overlays />
    </div>
  );
}
