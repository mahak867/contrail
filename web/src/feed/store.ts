// The feed's posts and lists, shared by every feed screen so a like on one shows on all of them, and going back finds
// the list as it was. Posts are kept once by id; lists hold ids.
import { account, loadMe } from "../store/account";
import { flights } from "../store/flights";
import { createStore, readJSON, useStore, writeJSON } from "../store/store";
import { toast } from "../ui";
import { append, newer, withFresh, withLike } from "./pages";
import { problem, type Problem } from "./problems";
import { call } from "./request";
import { routesOf } from "./text";
import type { Post, PostPage, Scope, Suggestion, Topic, Trending } from "./types";

export interface List {
  ids: string[];
  next: string | null;
  /** When it was last loaded, in milliseconds; 0 for never. */
  at: number;
  loading: boolean;
  more: boolean;
  problem: Problem | null;
  moreProblem: Problem | null;
  /** Posts waiting behind "2 new posts", so nothing moves while someone is reading. */
  waiting: { page: PostPage; count: number } | null;
  /** What shows is the copy saved in this browser. */
  saved: boolean;
}
const EMPTY: List = { ids: [], next: null, at: 0, loading: false, more: false, problem: null, moreProblem: null, waiting: null, saved: false };
interface State {
  scope: Scope;
  topic: Topic | null;
  posts: Record<string, Post>;
  lists: Record<string, List>;
  /** Accounts followed; null until known. */
  follows: ReadonlySet<string> | null;
  trending: Trending | null;
  people: Suggestion[] | null;
}
const SCOPES: Scope[] = ["foryou", "following", "all", "routes", "mine"];
const session = { get: (): Scope => { try { const s = sessionStorage.getItem("contrail.feed.scope") as Scope; return SCOPES.includes(s) ? s : "foryou"; } catch { return "foryou"; } }, set: (s: Scope) => { try { sessionStorage.setItem("contrail.feed.scope", s); } catch { /* private window */ } } };
export const feed = createStore<State>({ scope: session.get(), topic: null, posts: {}, lists: {}, follows: null, trending: null, people: null });

export const listKey = (scope: Scope, topic: Topic | null): string => (scope === "foryou" && topic ? `foryou:${topic.kind}:${topic.key}` : scope);
export const useList = (key: string): List => useStore(feed, (s) => s.lists[key] ?? EMPTY);
export const usePost = (id: string): Post | undefined => useStore(feed, (s) => s.posts[id]);
const list = (key: string) => feed.get().lists[key] ?? EMPTY;
const setList = (key: string, p: Partial<List>) => feed.set((s) => ({ lists: { ...s.lists, [key]: { ...(s.lists[key] ?? EMPTY), ...p } } }));
export const patchPost = (id: string, f: (p: Post) => Post): void => feed.set((s) => (s.posts[id] ? { posts: { ...s.posts, [id]: f(s.posts[id]) } } : {}));

// --- A copy for offline -----------------------------------------------------------------------------------------

const KEY = "contrail.feed";
interface Saved { me: string | null; lists: Record<string, { at: number; posts: Post[] }> }
const SAVE = new Set(["foryou", "following", "all"]);
function save(key: string, posts: Post[]): void {
  if (!SAVE.has(key)) return;
  const me = account.get().me?.id ?? null, old = readJSON<Saved | null>(KEY, null);
  writeJSON(KEY, { me, lists: { ...(old?.me === me ? old.lists : {}), [key]: { at: Date.now(), posts: posts.slice(0, 10) } } } satisfies Saved);
}
function savedCopy(key: string): { at: number; posts: Post[] } | null {
  const s = readJSON<Saved | null>(KEY, null);
  return s && s.me === (account.get().me?.id ?? null) ? (s.lists?.[key] ?? null) : null;
}

// --- Loading ----------------------------------------------------------------------------------------------------

/** Likes being sent: until they land, a page from the server may not know about them. */
const liking = new Map<string, { want: boolean }>();
/** Your posts made in this tab, newest first. */
let fresh: string[] = [];
export function putPosts(posts: readonly Post[]): void {
  feed.set((s) => {
    const next = { ...s.posts };
    for (const p of posts) { const job = liking.get(p.id); next[p.id] = job ? withLike(p, job.want) : p; }
    return { posts: next };
  });
}
function address(scope: Scope, topic: Topic | null, before?: string): string | null {
  const q = new URLSearchParams({ limit: "20" });
  if (scope === "routes") {
    const routes = routesOf(flights.get().own);
    if (!routes.length) return null;
    q.set("routes", routes.join(","));
  } else q.set("scope", scope);
  if (scope === "foryou" && topic) q.set(topic.kind, topic.key);
  if (before) q.set("before", before);
  return `/posts?${q}`;
}
const runs = new Map<string, number>();
const ids = (posts: readonly Post[]) => posts.map((p) => p.id);
const freshPosts = () => fresh.map((id) => feed.get().posts[id]).filter((p): p is Post => Boolean(p));
function show(key: string, page: PostPage): void {
  putPosts(page.posts);
  const top = key === "foryou" || key === "all" ? withFresh(ids(page.posts), freshPosts(), Date.now()) : ids(page.posts);
  setList(key, { ids: top, next: page.next, at: Date.now(), waiting: null, saved: false, problem: null, moreProblem: null });
  save(key, page.posts);
}
/** Loads the first page of what is on show. Without `force`, a list from the last minute is left alone. */
export async function load(force = false): Promise<void> {
  const { scope, topic } = feed.get(), key = listKey(scope, topic), old = list(key);
  if (!force && (old.loading || (old.at && Date.now() - old.at < 60_000 && !old.saved))) return;
  // Something is already on show: check for news instead of moving it.
  if (!force && old.ids.length && !old.saved) return peek();
  const path = address(scope, topic), run = (runs.get(key) ?? 0) + 1;
  runs.set(key, run);
  if (!path) { setList(key, { ...EMPTY, at: Date.now() }); return; }
  setList(key, { loading: true });
  try {
    const page = await call<PostPage>("GET", path);
    if (runs.get(key) === run) show(key, page);
  } catch (e) {
    if (runs.get(key) !== run) return;
    const p = problem(e), copy = !list(key).ids.length && p.kind !== "off" ? savedCopy(key) : null;
    if (copy?.posts.length) { putPosts(copy.posts); setList(key, { ids: ids(copy.posts), at: copy.at, next: null, saved: true }); }
    setList(key, { problem: p });
  } finally { if (runs.get(key) === run) setList(key, { loading: false }); }
}
export async function loadMore(): Promise<void> {
  const { scope, topic } = feed.get(), key = listKey(scope, topic), l = list(key);
  if (!l.next || l.more || l.loading) return;
  const path = address(scope, topic, l.next), run = runs.get(key);
  if (!path) return;
  setList(key, { more: true, moreProblem: null });
  try {
    const page = await call<PostPage>("GET", path);
    if (runs.get(key) !== run) return;
    putPosts(page.posts);
    setList(key, { ids: append(list(key).ids, ids(page.posts)), next: page.next });
  } catch (e) { setList(key, { moreProblem: problem(e) }); } finally { setList(key, { more: false }); }
}
/** Looks for newer posts and keeps them aside until asked for. Quiet when it fails. */
export async function peek(): Promise<void> {
  const { scope, topic } = feed.get(), key = listKey(scope, topic), path = address(scope, topic), run = runs.get(key);
  if (!path || document.hidden || list(key).loading) return;
  try {
    const page = await call<PostPage>("GET", path);
    if (runs.get(key) !== run) return;
    const have = list(key).ids.map((id) => feed.get().posts[id]).filter((p): p is Post => Boolean(p));
    const count = newer(have, page.posts).length;
    setList(key, { at: Date.now(), waiting: count ? { page, count } : null, problem: null });
  } catch { /* the list on show is still good */ }
}
export function showWaiting(): void {
  const { scope, topic } = feed.get(), key = listKey(scope, topic), w = list(key).waiting;
  if (!w) return;
  runs.set(key, (runs.get(key) ?? 0) + 1);
  // The page was fetched a while ago: what is on show may have been liked since.
  const now = feed.get().posts;
  show(key, { ...w.page, posts: w.page.posts.map((p) => now[p.id] ?? p) });
}
export function pickScope(scope: Scope): void { session.set(scope); feed.set({ scope, topic: null }); void load(); }
/** Narrows "For you" to an airport or aircraft; the same one again shows everything. */
export function pickTopic(t: Topic): void {
  const cur = feed.get().topic;
  session.set("foryou");
  feed.set({ scope: "foryou", topic: cur?.kind === t.kind && cur.key === t.key ? null : t });
  void load();
}
/** One post for its own page. Throws when it can't be read. */
export async function loadPost(id: string): Promise<void> { putPosts([(await call<{ post: Post }>("GET", `/posts/${id}`)).post]); }

let sideAt = 0;
/** What is trending and who to follow. Both are extras, so a failure just leaves them out. */
export async function loadSide(force = false): Promise<void> {
  if (!force && Date.now() - sideAt < (feed.get().trending ? 300_000 : 20_000)) return;
  sideAt = Date.now();
  await Promise.allSettled([
    call<Trending>("GET", "/trending").then((trending) => feed.set({ trending })),
    call<{ accounts: Suggestion[] }>("GET", "/profiles/suggested").then((r) => feed.set({ people: r.accounts })),
  ]);
}
let asked = false;
/** Once per visit: is there still an account behind this browser, and whom does it follow. */
export async function loadAccount(): Promise<void> {
  if (!asked) { asked = true; await loadMe(); }
  if (!account.get().me) { if (account.get().status === "none") feed.set({ follows: new Set() }); else asked = false; return; }
  if (feed.get().follows) return;
  try { feed.set({ follows: new Set((await call<{ accounts: { id: string }[] }>("GET", "/follows")).accounts.map((a) => a.id)) }); } catch { /* Follow buttons wait until this is known */ }
}

// --- Doing things -----------------------------------------------------------------------------------------------

/** Shows the like at once, sends it, and takes it back with a reason if the server refuses. Quick taps end in one state. */
export async function toggleLike(id: string): Promise<void> {
  const p = feed.get().posts[id];
  if (!p) return;
  const want = !p.likedByMe, running = liking.get(id);
  patchPost(id, (x) => withLike(x, want));
  if (running) { running.want = want; return; }
  const job = { want };
  let sure = p.likedByMe;
  liking.set(id, job);
  try {
    while (job.want !== sure) {
      const r = await call<{ liked: boolean; likes: number }>(job.want ? "PUT" : "DELETE", `/posts/${id}/like`);
      sure = r.liked;
      if (job.want === sure) patchPost(id, (x) => ({ ...x, likedByMe: sure, likes: r.likes }));
    }
  } catch (e) {
    patchPost(id, (x) => withLike(x, sure));
    toast(problem(e).text);
  } finally { liking.delete(id); }
}
const following = (id: string, on: boolean) => feed.set((s) => { const f = new Set(s.follows ?? []); if (on) f.add(id); else f.delete(id); return { follows: f }; });
const changing = new Set<string>();
export async function follow(id: string, name: string, on: boolean): Promise<void> {
  if (changing.has(id)) return;
  changing.add(id);
  following(id, on);
  try {
    await call(on ? "PUT" : "DELETE", `/follows/${id}`);
    // "Following" shows other posts now.
    if (feed.get().scope !== "following") setList("following", EMPTY);
  } catch (e) { following(id, !on); toast(`${on ? "Couldn't follow" : "Couldn't unfollow"} ${name}. ${problem(e).text}`); } finally { changing.delete(id); }
}
export function dropPosts(gone: (p: Post) => boolean): void {
  feed.set((s) => {
    const out = new Set(Object.values(s.posts).filter(gone).map((p) => p.id));
    return {
      posts: Object.fromEntries(Object.entries(s.posts).filter(([id]) => !out.has(id))),
      lists: Object.fromEntries(Object.entries(s.lists).map(([k, l]) => [k, { ...l, ids: l.ids.filter((id) => !out.has(id)), waiting: null }])),
    };
  });
  fresh = fresh.filter((id) => feed.get().posts[id]);
}
/** Returns whether it worked, and says so either way. */
export async function block(id: string, name: string): Promise<boolean> {
  try {
    await call("PUT", `/blocks/${id}`);
    dropPosts((p) => p.author.id === id);
    following(id, false);
    feed.set((s) => ({ people: s.people?.filter((p) => p.id !== id) ?? null }));
    toast(`${name} is blocked.`, { label: "Undo", run: () => void unblock(id, name).then((ok) => { if (ok) void load(true); }) });
    return true;
  } catch (e) { toast(`Couldn't block ${name}. ${problem(e).text}`); return false; }
}
export async function unblock(id: string, name: string): Promise<boolean> {
  try { await call("DELETE", `/blocks/${id}`); toast(`${name} is unblocked.`); return true; } catch (e) { toast(`Couldn't unblock ${name}. ${problem(e).text}`); return false; }
}
export async function deletePost(id: string): Promise<boolean> {
  try { await call("DELETE", `/posts/${id}`); dropPosts((p) => p.id === id); toast("Your post is deleted."); return true; } catch (e) { toast(`Couldn't delete the post. ${problem(e).text}`); return false; }
}
/** A post just made goes on top of the lists it belongs in. */
export function addOwn(p: Post): void {
  putPosts([p]);
  fresh = [p.id, ...fresh];
  feed.set((s) => ({ lists: Object.fromEntries(Object.entries(s.lists).map(([k, l]) => [k, ["foryou", "all", "mine"].includes(k) && l.at ? { ...l, ids: append([p.id], l.ids) } : l])) }));
}

// Another account (or none) sees other likes, lists and posts, so nothing of the last one stays.
let was = account.get().me?.id ?? null;
const leaving = new Set<() => void>();
export const onAccountChange = (f: () => void): void => { leaving.add(f); };
account.subscribe(() => {
  const id = account.get().me?.id ?? null;
  if (id === was) return;
  const first = was === null;
  was = id;
  fresh = []; sideAt = 0;
  // A first account changes nothing that is on show; it only follows nobody yet, or whoever the phone followed.
  if (first) { feed.set((s) => ({ follows: null, people: null, lists: Object.fromEntries(Object.entries(s.lists).filter(([k]) => k !== "mine" && k !== "following")) })); return; }
  try { localStorage.removeItem(KEY); } catch { /* private window */ }
  feed.set({ posts: {}, lists: {}, follows: id ? null : new Set(), people: null, topic: null });
  leaving.forEach((f) => f());
});
