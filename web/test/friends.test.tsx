import { act, cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { feedData, ME, answer as feedAnswer } from "../e2e/fixtures/feed";
import { friendsAnswer, PRIYA_ID } from "../e2e/fixtures/friends";
import { go } from "../src/app/router";
import { close } from "../src/feed/overlay";
import FriendsPage from "../src/friends/FriendsPage";
import InvitePage from "../src/friends/InvitePage";
import { trails } from "../src/friends/Orbits";
import { cardOf, friends, inviteURL, keepFresh, readCode } from "../src/friends/store";
import type { FriendsList } from "../src/friends/types";
import { account } from "../src/store/account";
import { setOwn } from "../src/store/flights";
import { Toasts } from "../src/ui";
import { flight, T } from "./helpers";

type Sent = { method: string; path: string; body: any };
let sent: Sent[] = [], signedIn = true, rule: (s: Sent) => { status?: number; body: unknown } | undefined = () => undefined;
beforeEach(() => {
  localStorage.clear(); sent = []; signedIn = true; rule = () => undefined;
  HTMLDialogElement.prototype.showModal ??= function () { this.open = true; }; HTMLDialogElement.prototype.close ??= function () { this.open = false; };
  vi.stubGlobal("matchMedia", (q: string) => ({ matches: false, media: q, addEventListener() {}, removeEventListener() {} }));
  vi.stubGlobal("scrollTo", () => undefined);
  vi.stubGlobal("fetch", async (path: string, o: RequestInit = {}) => {
    const s: Sent = { method: o.method ?? "GET", path, body: typeof o.body === "string" ? JSON.parse(o.body) : undefined };
    sent.push(s);
    const r = rule(s) ?? (path.includes("/v1/social/friends") ? { body: friendsAnswer(path, Date.now(), s.method) } : feedAnswer(feedData(Date.now()), s.method, path, s.body, signedIn));
    return new Response(JSON.stringify(r?.body ?? {}), { status: (r as { status?: number } | null)?.status ?? 200 });
  });
  account.set({ me: ME, status: "ready", unread: 0 }); friends.set({ list: null, bad: null, busy: false }); setOwn([], true);
  go("/friends", true);
});
afterEach(() => { cleanup(); close(); vi.unstubAllGlobals(); });
const settle = () => act(async () => { await new Promise((r) => setTimeout(r, 20)); });
const show = async (page: React.ReactNode) => { render(<>{page}<Toasts /></>); await settle(); };
const calls = (method: string, part: string) => sent.filter((s) => s.method === method && s.path.includes(part));

describe("the totals a device shares", () => {
  const day = 86_400, past = T - 40 * day;
  it("counts the person's own landed flights and nothing else", () => {
    const all = [flight({ dep: past, from: "DEL", to: "LHR" }), flight({ dep: past - 400 * day, from: "BOM", to: "DEL" }), flight({ dep: T + day }), { ...flight({ dep: past, from: "HND", to: "HNL" }), friendName: "Priya" }, flight({ dep: past, from: "HND", to: "HNL", source: "demo" }), { ...flight({ dep: past }), phase: "cancelled" as const }];
    const c = cardOf(all, T);
    expect(c.all).toMatchObject({ flights: 2, countries: 2, airports: 3 }); expect(c.year).toMatchObject({ year: 2026, flights: 1 }); expect(c.countries).toEqual(["India", "United Kingdom"]);
    expect(c.all.longestKm).toBeGreaterThan(6_600);
  });
  it("holds totals and country names only", () => {
    const text = JSON.stringify(cardOf([flight({ dep: past, number: "VL 12", from: "DEL", to: "LHR" })], T));
    expect(text).not.toMatch(/VL|DEL|LHR|Delhi|scheduled|seat/);
  });
  it("sends new totals only for someone who compares, and only when they changed", async () => {
    await keepFresh(); expect(calls("PUT", "/friends/card")).toHaveLength(0);
    localStorage.setItem("contrail.card", ""); await keepFresh(); await keepFresh();
    expect(calls("PUT", "/friends/card")).toHaveLength(1);
  });
});

describe("codes", () => {
  it("reads a code however it was typed, and out of a link", () => {
    for (const x of ["HR7M-2QXK", " hr7m 2qxk", "https://keepsky.mahakf.xyz/f/HR7M2QXK?x=1", "HR7M\u20132QXK"]) expect(readCode(x)).toBe("HR7M-2QXK");
    for (const x of ["", "HR7M-2QX", "HR7M-2QX0", "https://example.com/HR7M2QXK/more"]) expect(readCode(x)).toBeNull();
    expect(inviteURL({ code: "HR7M-2QXK", expiresAt: 0 })).toBe(`${location.origin}/f/HR7M2QXK`);
  });
});

describe("the trails", () => {
  it("wind once per time around Earth, and no plane ends behind it", () => {
    for (const laps of [[1.5, 2.1], [0, 0.02], [0.4, 12], [33, 40], [2.25, 2.25]] as [number, number][]) {
      const [a, b] = trails(laps);
      for (const p of [a, b]) { expect(p.front || Math.hypot(p.x - 320, p.y - 165) >= 100).toBe(true); expect(p.x).toBeGreaterThan(0); expect(p.x).toBeLessThan(640); expect(p.y).toBeGreaterThan(0); expect(p.y).toBeLessThan(330); }
    }
  });
});

describe("the friends page", () => {
  it("lists who wants to connect and who compares, and adds someone only on Accept", async () => {
    await show(<FriendsPage />);
    expect(screen.getByRole("link", { name: /Priya Nair.*62 flights, 14 countries/ })).toBeTruthy(); expect(screen.getByText("Waiting for Mei to say yes")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Accept Omar Haddad" })); await settle();
    expect(calls("PUT", "/friends/requests/")).toHaveLength(1); expect(screen.queryByText("Wants to connect")).toBeNull(); expect(screen.getByText("5 friends")).toBeTruthy();
  });
  it("says what is shared before a yes, shared countries included, and sends only then", async () => {
    await show(<FriendsPage />);
    fireEvent.click(screen.getByRole("button", { name: "Look at what Ana asks" }));
    const d = screen.getByRole("dialog"); within(d).getByText("The names of countries you've both flown to"); within(d).getByText("Your flights, dates or seats");
    expect(calls("PUT", "/compare")).toHaveLength(0);
    fireEvent.click(within(d).getByRole("button", { name: "Compare" })); await settle();
    expect(Object.keys(calls("PUT", "/compare")[0]!.body.card).sort()).toEqual(["all", "countries", "year"]); expect(screen.queryByRole("dialog")).toBeNull();
  });
  it("says no to a question without sending any totals", async () => {
    await show(<FriendsPage />);
    fireEvent.click(screen.getByRole("button", { name: "Look at what Ana asks" })); fireEvent.click(screen.getByRole("button", { name: "No thanks" })); await settle();
    expect(calls("DELETE", "/compare")).toHaveLength(1); expect(calls("PUT", "/compare")).toHaveLength(0);
  });
  it("leads to Premium to start a comparison without it, and still lets the person answer one", async () => {
    const list = { ...(friendsAnswer("/v1/social/friends", Date.now()) as FriendsList), mayAsk: false };
    list.friends = list.friends.map((f, i) => (i === 0 ? { ...f, comparing: "off", totals: null } : f));
    rule = (s) => (s.method === "GET" && s.path.endsWith("/friends") ? { body: list } : undefined);
    await show(<FriendsPage />);
    fireEvent.click(screen.getByRole("button", { name: "Compare with Priya" })); expect(location.pathname + location.search).toBe("/premium?for=compare_friends");
    fireEvent.click(screen.getByRole("button", { name: "Look at what Ana asks" })); expect(screen.getByRole("dialog")).toBeTruthy();
  });
  it("asks for a name first, and shows the way to connect when there is nobody yet", async () => {
    signedIn = false; account.set({ me: null, status: "none" });
    await show(<FriendsPage />); expect(screen.getByRole("button", { name: "Pick your name" })).toBeTruthy(); expect(calls("GET", "/friends")).toHaveLength(0);
    cleanup(); signedIn = true; account.set({ me: ME, status: "ready" });
    rule = (s) => (s.method === "GET" && s.path.endsWith("/friends") ? { body: { friends: [], requests: [], invite: null, mayAsk: true, sharing: false } } : undefined);
    await show(<FriendsPage />); await settle(); expect(calls("POST", "/friends/invite")).toHaveLength(1); expect(screen.getByText("HR7M-2QXK")).toBeTruthy();
  });
  it("keeps the list and says so when it can't be loaded again", async () => {
    await show(<FriendsPage />); cleanup(); rule = (s) => (s.path.endsWith("/friends") ? { status: 500, body: { error: "server" } } : undefined);
    await show(<FriendsPage />); expect(screen.getByText(/This may be out of date/)).toBeTruthy(); expect(screen.getByText("Priya Nair")).toBeTruthy();
  });
});

describe("one comparison", () => {
  it("shows both sides, and stops only after a yes", async () => {
    await show(<FriendsPage id={PRIYA_ID} />);
    expect(screen.getByRole("heading", { level: 1, name: "You and Priya" })).toBeTruthy(); expect(screen.getByRole("img", { name: /You: 61,480 km, 1\.5 times around Earth\. Priya: 84,210 km, 2\.1/ })).toBeTruthy(); expect(screen.getByText(/India, Singapore/)).toBeTruthy();
    fireEvent.click(screen.getByRole("radio", { name: "2026" })); expect(screen.getByText("27,350 km")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "More" })); fireEvent.click(screen.getByRole("menuitem", { name: "Stop comparing" }));
    expect(calls("DELETE", "/compare")).toHaveLength(0);
    fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Stop comparing" })); await settle(); expect(calls("DELETE", "/compare")).toHaveLength(1);
  });
  it("says when a friend has no totals for the new year yet, and when the two stopped comparing", async () => {
    rule = (s) => { if (!s.path.endsWith("/compare")) return undefined; const c = friendsAnswer(s.path, 0) as { them: object }; return { body: { ...c, year: 2027, them: { ...c.them, year: null } } }; };
    await show(<FriendsPage id={PRIYA_ID} />); fireEvent.click(screen.getByRole("radio", { name: "2027" })); expect(screen.getByText(/Priya hasn't opened Keepsky in 2027 yet/)).toBeTruthy();
    cleanup(); rule = (s) => (s.path.endsWith("/compare") ? { status: 404, body: { error: "not_comparing" } } : undefined);
    await show(<FriendsPage id={PRIYA_ID} />); expect(screen.getByRole("button", { name: "Back to friends" })).toBeTruthy(); expect(screen.queryByText(/km/)).toBeNull();
  });
});

describe("a friend's link", () => {
  it("shows whose it is, and asks only on the button", async () => {
    await show(<InvitePage code="HR7M2QXK" />); expect(screen.getByRole("heading", { name: "Connect with Priya Nair?" })).toBeTruthy(); expect(calls("POST", "/requests")).toHaveLength(0);
    fireEvent.click(screen.getByRole("button", { name: "Ask to connect" })); await settle();
    expect(calls("POST", "/requests")[0]!.body).toEqual({ code: "HR7M-2QXK", via: "link" }); expect(screen.getByRole("heading", { name: "Waiting for Priya" })).toBeTruthy();
  });
  it("explains a code that no longer works, without asking the server about nonsense", async () => {
    await show(<InvitePage code="nope" />); expect(screen.getByText("This code doesn't work any more")).toBeTruthy(); expect(calls("GET", "/invites/")).toHaveLength(0);
    cleanup(); rule = (s) => (s.path.includes("/invites/") ? { status: 404, body: { error: "invite_invalid" } } : undefined);
    await show(<InvitePage code="HR7M2QXK" />); expect(screen.getByText("This code doesn't work any more")).toBeTruthy();
  });
});
