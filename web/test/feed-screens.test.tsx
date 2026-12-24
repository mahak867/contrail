import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ANA, answer, feedData, id, ME } from "../e2e/fixtures/feed";
import { go } from "../src/app/router";
import ActivityPage from "../src/feed/ActivityPage";
import { discard, draft, send, write } from "../src/feed/draft";
import FeedPage from "../src/feed/FeedPage";
import { close } from "../src/feed/overlay";
import PostPage from "../src/feed/PostPage";
import ProfilePage from "../src/feed/ProfilePage";
import { feed, load, peek, pickScope } from "../src/feed/store";
import { account } from "../src/store/account";
import { changeSettings } from "../src/store/settings";
import type { Post } from "../src/feed/types";
import { Toasts } from "../src/ui";

type Sent = { method: string; path: string; body: unknown; key: string | null };
let sent: Sent[] = [], signedIn = false, data = feedData(Date.now());
/** Answers instead of the stand-in server when it returns something. */
let rule: (s: Sent) => { status: number; body: unknown } | "offline" | undefined = () => undefined;

beforeEach(() => {
  localStorage.clear(); sent = []; signedIn = false; rule = () => undefined; data = feedData(Date.now());
  // A phone-sized window: happy-dom has no layout, so only the queries matter.
  vi.stubGlobal("matchMedia", (q: string) => ({ matches: false, media: q, addEventListener() {}, removeEventListener() {} }));
  vi.stubGlobal("IntersectionObserver", class { observe() {} disconnect() {} });
  vi.stubGlobal("scrollTo", () => undefined);
  vi.stubGlobal("fetch", async (path: string, o: RequestInit) => {
    const s: Sent = { method: o.method!, path, body: typeof o.body === "string" ? JSON.parse(o.body) : o.body, key: new Headers(o.headers).get("idempotency-key") };
    sent.push(s);
    const r = rule(s) ?? answer(data, s.method, s.path, s.body, signedIn);
    if (r === "offline" || !r) throw new TypeError("failed");
    if (path.endsWith("/v1/social/me") && o.method === "PUT") signedIn = true;
    return new Response(JSON.stringify(r.body), { status: r.status, headers: r.status === 429 ? { "retry-after": "600" } : {} });
  });
  changeSettings({ feedRules: 0 });
  account.set({ me: null, status: "none", unread: 0 });
  feed.set({ scope: "foryou", topic: null, posts: {}, lists: {}, follows: null, trending: data.trending, people: null });
  go("/feed", true);
});
afterEach(() => { cleanup(); close(); discard(); vi.unstubAllGlobals(); });
const member = () => { signedIn = true; account.set({ me: ME, status: "ready" }); changeSettings({ feedRules: 1 }); };
const show = async (page: React.ReactNode) => { render(<>{page}<Toasts /></>); await act(async () => { await new Promise((r) => setTimeout(r, 20)); }); };
const calls = (method: string, part: string) => sent.filter((s) => s.method === method && s.path.includes(part));

describe("the feed", () => {
  it("reads without an account, with photos from this site and one main heading", async () => {
    await show(<FeedPage />);
    expect(screen.getAllByRole("article")).toHaveLength(6);
    expect(screen.getAllByRole("heading", { level: 1 }).map((h) => h.textContent)).toEqual(["Feed"]);
    for (const img of document.querySelectorAll("img")) expect(img.getAttribute("src")).toMatch(/^\/ph\//);
    expect(screen.getByAltText("Photo from VL 12, LHR to DEL")).toBeTruthy();
    expect(screen.getByRole("button", { name: /DEL/, pressed: false })).toBeTruthy();
  });
  it("narrows to a trending airport and back", async () => {
    await show(<FeedPage />);
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: /^DEL/ })); });
    await waitFor(() => expect(screen.getAllByRole("article")).toHaveLength(1));
    expect(calls("GET", "airport=DEL")).toHaveLength(1);
  });
  it("asks for the rules and a name before a first like, then likes", async () => {
    await show(<FeedPage />);
    const mei = screen.getAllByRole("article")[1]!;
    fireEvent.click(within(mei).getByRole("button", { name: /^Like/ }));
    fireEvent.click(screen.getByRole("button", { name: "I agree" }));
    expect(screen.getByRole("button", { name: "I already use Contrail on my phone" })).toBeTruthy();
    fireEvent.change(screen.getByLabelText("Display name"), { target: { value: " Sam Rivers " } });
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Continue" })); });
    await waitFor(() => expect(within(mei).getByRole("button", { name: "Like, 119 likes" }).getAttribute("aria-pressed")).toBe("true"));
    expect(calls("PUT", "/v1/social/me")[0]!.body).toEqual({ displayName: "Sam Rivers" });
    expect(screen.queryByRole("dialog")).toBeNull();
  });
  it("takes a like back when the server refuses it, and says when to try again", async () => {
    member(); rule = (s) => (s.path.endsWith("/like") ? { status: 429, body: { error: "rate_limited" } } : undefined);
    await show(<FeedPage />);
    const mei = screen.getAllByRole("article")[1]!;
    await act(async () => { fireEvent.click(within(mei).getByRole("button", { name: /^Like/ })); });
    await waitFor(() => expect(within(mei).getByRole("button", { name: "Like, 118 likes" }).getAttribute("aria-pressed")).toBe("false"));
    expect(screen.getByText(/Try again in 10 minutes/)).toBeTruthy();
  });
  it("shows saved posts, labelled, when the server can't be reached", async () => {
    await load(true);
    feed.set({ posts: {}, lists: {} });
    rule = () => "offline";
    await show(<FeedPage />);
    expect(screen.getAllByRole("article")).toHaveLength(6);
    expect(screen.getByText(/These are saved posts from/)).toBeTruthy();
  });
  it("says what is wrong when there is nothing to show, and tries again", async () => {
    rule = (s) => (s.path.includes("/posts") ? { status: 500, body: { error: "server_error" } } : undefined);
    await show(<FeedPage />);
    expect(screen.getByText("The server is having trouble")).toBeTruthy();
    rule = () => undefined;
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Try again" })); });
    await waitFor(() => expect(screen.getAllByRole("article")).toHaveLength(6));
  });
  it("explains a server without the feed", async () => {
    rule = () => ({ status: 501, body: { error: "social_disabled" } });
    await show(<FeedPage />);
    expect(screen.getByText("The flight feed isn't switched on")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "Post" })).toBeNull();
  });
  it("opens the composer from a flight's page, on that flight", async () => {
    member(); go("/feed?compose=1&flight=ABC", true);
    await show(<FeedPage />);
    expect(screen.getByRole("dialog", { name: "New post" })).toBeTruthy();
    expect([location.search, draft.get().flightId]).toEqual(["", "ABC"]);
  });
  it("keeps newer posts behind a button instead of moving the list", async () => {
    await show(<FeedPage />);
    const late: Post = { ...data.posts[1]!, id: id("post-late"), createdAt: Date.now() };
    data = { ...data, posts: [late, ...data.posts] };
    await act(() => peek());
    expect(screen.getAllByRole("article")).toHaveLength(6);
    fireEvent.click(screen.getByRole("button", { name: "1 new post" }));
    expect(screen.getAllByRole("article")).toHaveLength(7);
  });
  it("keeps an extra feed reachable by keyboard and explains empty ones", async () => {
    await show(<FeedPage />);
    await act(async () => { pickScope("mine"); });
    expect(screen.getByRole("radio", { name: "Yours", checked: true }).tabIndex).toBe(0);
    expect(screen.getByText("You haven't posted yet")).toBeTruthy();
    await act(async () => { pickScope("routes"); });
    expect(screen.getByText("No routes to match yet")).toBeTruthy();
    expect(calls("GET", "routes=")).toHaveLength(0);
  });
});

describe("posting", () => {
  it("keeps a failed post and sends it again under the same key", async () => {
    member(); rule = (s) => (s.method === "POST" && s.path.endsWith("/posts") ? "offline" : undefined);
    await show(<FeedPage />);
    act(() => write({ caption: "Above it all", flightId: null }));
    await act(async () => { await send(); });
    expect(draft.get()).toMatchObject({ caption: "Above it all", sending: null, failed: true });
    expect(screen.getByText("Couldn't post")).toBeTruthy();
    rule = () => undefined;
    await act(async () => { await send(); });
    const tries = calls("POST", "/v1/social/posts");
    expect(tries).toHaveLength(2);
    expect(tries[0]!.key).toMatch(/^[A-Za-z0-9-]{1,64}$/);
    expect(tries[1]!.key).toBe(tries[0]!.key);
    expect(tries[1]!.body).toEqual({ caption: "Above it all", photoId: null, flight: null });
    expect(draft.get().caption).toBe("");
    expect(within(screen.getAllByRole("article")[0]!).getByText("Above it all")).toBeTruthy();
  });
  it("carries on after an upload whose answer was lost, without sending the photo twice", async () => {
    member();
    const blob = new Blob(["x".repeat(200)], { type: "image/jpeg" });
    draft.set({ photo: { photo: { blob, width: 800, height: 1000 }, thumb: null, tint: "#112233" }, flightId: null });
    let first = true;
    rule = (s) => { if (s.method !== "PUT" || !s.path.includes("/uploads/")) return undefined; if (first) { first = false; return "offline"; } return { status: 409, body: { error: "already_uploaded" } }; };
    expect(await send()).toBe(false);
    expect(await send()).toBe(true);
    expect(calls("POST", "/uploads")).toHaveLength(1);
    expect(calls("POST", "/uploads")[0]!.body).toEqual({ type: "image/jpeg", bytes: 200, width: 800, height: 1000, tint: "#112233" });
    expect(calls("POST", "/v1/social/posts").map((s) => (s.body as { photoId: string }).photoId)).toEqual([id("photo-new")]);
  });
  it("checks what can be posted, and keeps the draft when the composer closes", async () => {
    member();
    await show(<FeedPage />);
    fireEvent.click(screen.getByRole("button", { name: "Post" }));
    const box = screen.getByRole("dialog");
    expect(within(box).getByText(/Location and camera details are taken out/)).toBeTruthy();
    const button = within(box).getByRole("button", { name: "Post" }) as HTMLButtonElement;
    expect(button.disabled).toBe(true);
    fireEvent.change(within(box).getByLabelText("Caption"), { target: { value: "x".repeat(501) } });
    expect(within(box).getByText("1 character over the limit")).toBeTruthy();
    expect(button.disabled).toBe(true);
    // Closing keeps what was written.
    fireEvent.change(within(box).getByLabelText("Caption"), { target: { value: "Hello" } });
    fireEvent.click(within(box).getByRole("button", { name: "Close" }));
    expect(screen.getByText("Hello")).toBeTruthy();
  });
});

describe("one post", () => {
  const post = data.posts[0]!.id;
  it("shows comments, adds one and puts the words back when it fails", async () => {
    member();
    await show(<PostPage id={post} />);
    expect(screen.getByText(/That colour is unreal/)).toBeTruthy();
    const field = screen.getByLabelText("Add a comment") as HTMLTextAreaElement;
    rule = (s) => (s.method === "POST" ? { status: 400, body: { error: "links_not_allowed" } } : undefined);
    fireEvent.change(field, { target: { value: "see x.com" } });
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Send comment" })); });
    expect(field.value).toBe("see x.com");
    expect(screen.getByRole("alert").textContent).toMatch(/Web addresses can't be posted/);
    rule = () => undefined;
    fireEvent.change(field, { target: { value: "Lovely" } });
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Send comment" })); });
    expect(field.value).toBe("");
    expect(screen.getByText("Lovely")).toBeTruthy();
    expect(feed.get().posts[post]!.comments).toBe(4);
  });
  it("says why your own post is held, and closes its comments", async () => {
    member();
    await show(<PostPage id={data.mine.id} />);
    expect(screen.getByText("Held for review.")).toBeTruthy();
    expect(screen.queryByLabelText("Add a comment")).toBeNull();
    expect(screen.queryByRole("button", { name: "Share post" })).toBeNull();
  });
  it("handles a broken or deleted link without asking twice", async () => {
    await show(<PostPage id="nope" />);
    expect(screen.getByText("This post isn't here")).toBeTruthy();
    expect(calls("GET", "/posts/")).toHaveLength(0);
    cleanup();
    await show(<PostPage id={id("gone")} />);
    expect(screen.getByText("This post isn't here")).toBeTruthy();
  });
});

describe("profiles and activity", () => {
  it("shows four travel counts and the grid, and follows", async () => {
    member();
    await show(<ProfilePage id={ANA.id} />);
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("Ana Lima");
    expect(screen.getByLabelText("Travel in their posts").querySelectorAll("dd")).toHaveLength(4);
    expect(document.querySelectorAll(".feed-tile")).toHaveLength(9);
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Follow Ana Lima" })); });
    expect(screen.getByRole("button", { name: /1,285\s*Followers/ })).toBeTruthy();
    expect(calls("PUT", `/follows/${ANA.id}`)).toHaveLength(1);
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: /Followers/ })); });
    expect(within(screen.getByRole("dialog")).getAllByRole("listitem")).toHaveLength(3);
  });
  it("sends only what changed in your profile", async () => {
    member();
    await show(<ProfilePage id={ME.id} />);
    fireEvent.click(screen.getByRole("button", { name: "Edit profile" }));
    fireEvent.change(screen.getByLabelText("Bio"), { target: { value: "Window seat, always." } });
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Save" })); });
    expect(calls("PUT", "/me/profile")[0]!.body).toEqual({ bio: "Window seat, always." });
    expect(screen.getByText("Window seat, always.")).toBeTruthy();
  });
  it("lists activity, marks it read and clears the badge", async () => {
    member(); account.set({ unread: 3 });
    await show(<ActivityPage />);
    expect(screen.getByRole("heading", { name: "New" })).toBeTruthy();
    expect(screen.getByRole("link", { name: /Ana Lima and 12 others liked your post/ }).getAttribute("href")).toBe(`/feed/${data.mine.id}`);
    expect(screen.getByRole("button", { name: "Follow back Priya Nair" })).toBeTruthy();
    expect(calls("POST", "/activity/seen")[0]!.body).toEqual({ upTo: 60 });
    expect(account.get().unread).toBe(0);
  });
  it("asks for a name first when there is no account", async () => {
    await show(<ActivityPage />);
    expect(screen.getByText("Pick a name to see activity")).toBeTruthy();
    expect(calls("GET", "/activity")).toHaveLength(0);
  });
});
