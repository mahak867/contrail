// Made-up people, posts and activity in the exact shape of the server's JSON, for tests and screenshots only.
// Nothing in src/ may import this file. `feedData(now)` is plain data; `answer()` is a small stand-in server.
import type { ActivityGroup, Author, Comment, GridPost, Person, Photo, Post, Profile, Suggestion, Trending } from "../../src/feed/types";
import { SCENES, type SceneName } from "./scenes";

const MIN = 60_000, H = 60 * MIN, D = 24 * H;
/** Ids look like the server's: 22 letters, digits, dashes and underscores. */
export const id = (name: string): string => name.padEnd(22, "0").slice(0, 22);
const ORIGIN = "https://contrail.example", SIGNED = "?exp=4102444800&sig=" + "0".repeat(64);
const url = (scene: SceneName, copy: "full" | "thumb") => `${ORIGIN}/ph/${id(scene)}/${copy}${SIGNED}`;
const photo = (scene: SceneName): Photo => ({ url: url(scene, "full"), thumbURL: url(scene, "thumb"), width: SCENES[scene].width, height: SCENES[scene].height, tint: SCENES[scene].tint });
const day = (ms: number) => new Date(ms).toISOString().slice(0, 10);

const who = (name: string, face?: SceneName): Author => ({ id: id(name.replace(/[^A-Za-z]/g, "")), displayName: name, avatar: face ? { url: url(face, "full"), thumbURL: url(face, "thumb") } : null });
export const ANA = who("Ana Lima", "sunriseWing"), MEI = who("Mei Tan"), OMAR = who("Omar Haddad", "coastline"), PRIYA = who("Priya Nair"), JONAS = who("Jonas Berg", "snowPeaks"), ELLA = who("Ella Okafor");
export const ME = { id: id("SamRivers"), displayName: "Sam Rivers", createdAt: Date.UTC(2026, 10, 2), signIn: ["device"] };
const meAuthor: Author = { id: ME.id, displayName: ME.displayName, avatar: null };

export function feedData(now: number) {
  const post = (key: string, author: Author, ago: number, scene: SceneName | null, flight: [string, string, string, string, string, string] | null, caption: string, likes: number, comments: number, likedByMe = false): Post => ({
    id: id(key), author, caption, photo: scene && photo(scene), likes, comments, likedByMe, mine: author.id === ME.id, status: "visible", createdAt: now - ago,
    flight: flight && { number: flight[0], airline: flight[1], from: flight[2], to: flight[3], date: day(now - ago), aircraft: flight[4], registration: flight[5] },
  });
  const posts: Post[] = [
    post("post-sunrise", ANA, 2 * H, "sunriseWing", ["VL 12", "Velair", "LHR", "DEL", "Airbus A350-900", "G-VLRA"], "Sunrise from seat 32A, somewhere past the Caspian. Worth the 5 a.m. alarm.", 42, 3, true),
    post("post-city", MEI, 4 * H, "nightCity", ["NQ 847", "Norquay", "SIN", "NRT", "Boeing 787-9", "9V-NQC"], "Ten minutes of city lights before the clouds closed.", 118, 9),
    post("post-peaks", JONAS, 7 * H, "snowPeaks", ["HL 305", "Halden", "OSL", "GVA", "Airbus A220-300", "LN-HLD"], "The captain dipped the wing so both sides got a look at the Alps. The whole cabin went quiet, then everyone reached for a phone at once.\n\nLeft side going south, right side coming home. Ask for a row behind the wing if you can, the morning flight has the best light, and in winter the valley fog sits below the peaks until about ten.", 76, 5),
    post("post-tail", PRIYA, 11 * H, "tailAtGate", ["SB 210", "Sundial", "BOM", "DXB", "Airbus A321neo", "VT-SBL"], "Delayed an hour, but look at that sky.", 31, 2),
    post("post-coast", OMAR, 26 * H, "coastline", ["CQ 88", "Coastline", "MAA", "CMB", "ATR 72-600", "4R-CQA"], "Low and slow along the coast. Propellers are underrated.", 54, 4),
    post("post-clouds", ELLA, 2 * D + 3 * H, "cloudTops", ["VL 77", "Velair", "LOS", "LHR", "Airbus A330-900", "G-VLNE"], "", 19, 1),
  ];
  const wordsOnly = post("post-words", MEI, 9 * H, null, ["NQ 12", "Norquay", "SIN", "LAX", "Airbus A350-900ULR", "9V-NQA"], "Fifteen hours, two films, one very good noodle soup. Ask me anything about row 41.", 8, 0);
  const mine: Post = { ...post("post-mine", meAuthor, 3 * D, "cloudTops", ["VL 13", "Velair", "DEL", "LHR", "Airbus A350-900", "G-VLRB"], "Above it all.", 5, 0), status: "held" };

  const say = (key: string, author: Author, ago: number, text: string, more: Partial<Comment> = {}): Comment => ({ id: id(key), author: { id: author.id, displayName: author.displayName }, text, status: "visible", createdAt: now - ago, mine: author.id === ME.id, canDelete: author.id === ME.id, ...more });
  const comments: Comment[] = [
    say("comment-1", JONAS, 100 * MIN, "That colour is unreal. Which side were you on?"),
    say("comment-2", ANA, 92 * MIN, "Right side, just behind the wing. Heading east overnight you get it for almost an hour."),
    say("comment-3", meAuthor, 20 * MIN, "Booking a window next time."),
  ];

  const tile = (p: Post): GridPost => ({ id: p.id, photo: p.photo, flight: p.flight && { number: p.flight.number, from: p.flight.from, to: p.flight.to }, likes: p.likes, comments: p.comments, status: p.status, createdAt: p.createdAt });
  const scenes: SceneName[] = ["sunriseWing", "nightCity", "cloudTops", "coastline", "snowPeaks", "tailAtGate", "nightCity", "sunriseWing", "coastline"];
  const grid: GridPost[] = scenes.map((s, i) => ({ ...tile(posts[0]!), id: i === 0 ? posts[0]!.id : id(`grid-${i}`), photo: photo(s), likes: 42 - i * 3, createdAt: now - 2 * H - i * 4 * D }));
  const profile: Profile = {
    id: ANA.id, displayName: ANA.displayName, bio: "Chasing sunrises from 35,000 feet.\nLong-haul photos, mostly over the Alps.", homeAirport: "LHR", avatar: ANA.avatar!, isPrivate: false, createdAt: Date.UTC(2026, 7, 14),
    stats: { posts: grid.length, followers: 1284, following: 310, flights: 212, airports: 74, routes: 118, countries: 31 },
    viewer: { isMe: false, following: false, followsMe: true, blockedByMe: false, canSeeDetails: true },
  };
  const myProfile: Profile = { ...profile, id: ME.id, displayName: ME.displayName, bio: "", homeAirport: "DEL", avatar: null, stats: { posts: 1, followers: 2, following: 1, flights: 1, airports: 2, routes: 1, countries: 2 }, viewer: { isMe: true, following: false, followsMe: false, blockedByMe: false, canSeeDetails: true } };

  const person = (a: Author, bio: string, homeAirport: string | null, followers: number, count: number): Person => ({ id: a.id, displayName: a.displayName, avatar: a.avatar ?? null, bio, homeAirport, followers, posts: count, followedByMe: false, isMe: a.id === ME.id });
  const people: Person[] = [person(JONAS, "Mountains, mostly.", "OSL", 640, 22), person(MEI, "Night flights and noodle soup.", "SIN", 912, 41), person(meAuthor, "", "DEL", 2, 1)];
  const suggested: Suggestion[] = [
    { ...person(PRIYA, "Spotting from the terrace.", "DEL", 203, 14), reason: "home", reasonCode: "DEL" },
    { ...person(ANA, "Chasing sunrises.", "LHR", 1284, 9), reason: "route", reasonCode: "DEL-LHR" },
    { ...person(MEI, "Night flights and noodle soup.", "SIN", 912, 41), reason: "popular", reasonCode: null },
    { ...person(OMAR, "Low and slow.", "MAA", 377, 18), reason: "popular", reasonCode: null },
  ];
  const trending: Trending = {
    airports: [["DEL", 5], ["SIN", 3], ["LHR", 3], ["GVA", 2]].map(([key, posts], i) => ({ key: String(key), posts: Number(posts), authors: 4 - i, likes: 90 - i * 20 })),
    aircraft: [["A350", 4], ["787", 3], ["A321", 2]].map(([key, posts], i) => ({ key: String(key), posts: Number(posts), authors: 3 - i, likes: 80 - i * 20 })), hours: 24, computedAt: now - 9 * MIN,
  };

  const act = (n: number, kind: ActivityGroup["kind"], actors: Author[], count: number, ago: number, more: Partial<ActivityGroup> = {}): ActivityGroup => ({
    key: `${kind}:${n}`, kind, actors: actors.map((a) => ({ id: a.id, displayName: a.displayName, following: false })), count, post: kind === "follow" ? null : { id: mine.id, thumbURL: url("cloudTops", "thumb") }, text: null, mentionIn: null,
    createdAt: now - ago, unread: false, newestId: n, oldestId: n, ...more,
  });
  const activity: ActivityGroup[] = [
    act(60, "like", [ANA, MEI, JONAS], 13, 25 * MIN, { unread: true }),
    act(58, "follow", [PRIYA], 1, 2 * H, { unread: true }),
    act(55, "comment", [OMAR], 1, 5 * H, { text: "Those cloud towers look close enough to touch.", unread: true }),
    act(49, "mention", [MEI], 1, 2 * D, { text: "@SamRivers you were right about the left side.", mentionIn: "comment", post: { id: posts[1]!.id, thumbURL: url("nightCity", "thumb") } }),
    act(41, "follow", [JONAS, ELLA], 2, 3 * D),
    act(30, "like", [ELLA], 1, 12 * D),
  ];
  return { me: ME, posts, wordsOnly, mine, comments, profile, myProfile, grid, people, suggested, trending, activity };
}
export type FeedData = ReturnType<typeof feedData>;

/** The drawn picture behind a photo address ("/ph/<id>/full"), or null. Serve it as image/svg+xml. */
export function pictureFor(pathname: string): string | null {
  const m = /^\/ph\/([^/]+)\/(full|thumb)$/.exec(pathname);
  const name = m && (Object.keys(SCENES) as SceneName[]).find((s) => id(s) === m[1]);
  return name ? SCENES[name].svg : null;
}

/**
 * What the server would answer, from this data. `signedIn` is a browser that already has a feed account. Changes are
 * answered but not remembered. Null means a path that isn't the feed's.
 */
export function answer(d: FeedData, method: string, address: string, body: unknown, signedIn: boolean): { status: number; body: unknown } | null {
  const u = new URL(address, ORIGIN), path = u.pathname.replace(/^\/v1\/social/, "");
  if (u.pathname === "/session") return { status: 200, body: { ok: true, isNew: !signedIn } };
  if (path === u.pathname) return null;
  const ok = (b: unknown) => ({ status: 200, body: b }), no = (status: number, error: string) => ({ status, body: { error } });
  const all = [...d.posts, d.wordsOnly, ...(signedIn ? [d.mine] : [])], b = (body ?? {}) as Record<string, string>;
  let m: RegExpExecArray | null;
  if (path === "/me" && method === "GET") return signedIn ? ok({ account: d.me }) : no(404, "no_account");
  if (path === "/me" && method === "PUT") return ok({ account: { ...d.me, displayName: b.displayName } });
  if (path === "/posts" && method === "GET") {
    const scope = u.searchParams.get("scope"), topic = u.searchParams.get("airport"), kind = u.searchParams.get("aircraft");
    let posts = scope === "mine" ? (signedIn ? [d.mine] : []) : scope === "following" ? (signedIn ? d.posts.slice(1, 2) : []) : scope === "all" ? [...d.posts, d.wordsOnly].sort((x, y) => y.createdAt - x.createdAt) : d.posts;
    if (topic) posts = posts.filter((p) => p.flight?.from === topic || p.flight?.to === topic);
    if (kind) posts = posts.filter((p) => p.flight?.aircraft?.includes(kind));
    return ok({ posts, next: null });
  }
  if (path === "/posts" && method === "POST") return ok({ post: { ...d.mine, id: id("post-new"), caption: b.caption ?? "", photo: b.photoId ? d.mine.photo : null, flight: b.flight ?? null, status: "visible", likes: 0, createdAt: Date.now() } });
  if (path === "/uploads") return ok({ photoId: id("photo-new"), uploadURL: `${ORIGIN}/v1/social/uploads/${id("photo-new")}${SIGNED}`, thumbUploadURL: `${ORIGIN}/v1/social/uploads/${id("photo-new")}/thumb${SIGNED}`, expiresAt: Date.now() + 15 * MIN });
  if (path.startsWith("/uploads/")) return ok({ photoId: id("photo-new") });
  if ((m = /^\/posts\/([^/]+)$/.exec(path))) { const p = all.find((x) => x.id === m![1]); return method === "DELETE" ? ok({ deleted: true }) : p ? ok({ post: p }) : no(404, "post_not_found"); }
  if ((m = /^\/posts\/([^/]+)\/like$/.exec(path))) { const p = all.find((x) => x.id === m![1])!; const on = method === "PUT"; return ok({ liked: on, likes: p.likes + (on === p.likedByMe ? 0 : on ? 1 : -1) }); }
  if ((m = /^\/posts\/([^/]+)\/comments$/.exec(path))) return method === "POST" ? ok({ comment: { id: id("comment-new"), author: { id: d.me.id, displayName: d.me.displayName }, text: b.text, status: "visible", createdAt: Date.now(), mine: true, canDelete: true } }) : ok({ comments: m[1] === d.posts[0]!.id ? d.comments : [], next: null });
  if (path === "/trending") return ok(d.trending);
  if (path === "/profiles/suggested") return ok({ accounts: d.suggested });
  if ((m = /^\/profiles\/([^/]+)(?:\/(posts|followers|following))?$/.exec(path))) {
    const p = [d.profile, d.myProfile].find((x) => x.id === m![1]);
    if (!p) return no(404, "profile_not_found");
    return ok(m[2] === "posts" ? { posts: p.viewer.isMe ? [{ ...d.grid[2]!, id: d.mine.id, status: "held" }] : d.grid, next: null } : m[2] ? { accounts: d.people, next: null, hidden: false } : { profile: p });
  }
  if (path === "/me/profile") return ok({ profile: { ...d.myProfile, ...b } });
  if (path === "/activity") return signedIn ? ok({ groups: d.activity, next: null, seenId: 50 }) : no(403, "no_account");
  if (path === "/activity/unread") return signedIn ? ok({ unread: 3, more: false }) : no(403, "no_account");
  if (path === "/activity/seen") return ok({ seenId: 60, unread: 0, more: false });
  if (path === "/follows") return ok({ accounts: signedIn ? [{ id: MEI.id, displayName: MEI.displayName }] : [] });
  if (path === "/blocks") return ok({ accounts: [{ id: ELLA.id, displayName: ELLA.displayName }] });
  if (path.startsWith("/follows/")) return ok({ following: method === "PUT" });
  if (path.startsWith("/blocks/")) return ok({ blocked: method === "PUT" });
  if (path.startsWith("/comments/")) return ok({ deleted: true });
  if (path === "/reports") return ok({ reported: true, hidden: false });
  return no(404, "not_found");
}
