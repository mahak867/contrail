// The owner's page as its owner meets it, with a made-up server behind it.
import app from "../src/app/App.tsx?raw";
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { whyLocked } from "../src/owner/api";
import { OwnerPage } from "../src/owner/OwnerPage";
import { APP_PARTS } from "../src/owner/parts";
import { toCsv } from "../src/owner/SignUps";

const LIST = "sample-list-key-0123456789abcdefghij", MOD = "sample-mod-key-0123456789abcdefghijk";
const now = Date.now(), who = (id: string, displayName: string, suspended = false) => ({ id, displayName, suspended });
const why = (reason: string, note: string | null = null) => ({ reason, note, createdAt: now - 60_000 });
const people = (n: number) => Array.from({ length: n }, (_, i) => ({ email: `person${i + 1}@example.com`, price: i ? null : "mid", currency: i ? null : "INR", joinedAt: 1_798_000_000 - i }));
const queue = () => ({
  posts: [
    { id: "p1", author: who("a1", "Sample Sam"), caption: '<img src=x onerror="alert(1)"> hello', hasPhoto: true, flight: "VL 12 MAA-LHR", heldBecause: "reports", createdAt: now - 7_200_000, reports: [why("spam", "<b>note</b>"), why("other")] },
    { id: "p2", author: who("a2", "Sample Riya"), caption: "Second", hasPhoto: false, flight: null, heldBecause: "check", createdAt: now, reports: [] },
  ],
  comments: [{ id: "c1", postId: "p9", author: who("a1", "Sample Sam"), text: "A comment", createdAt: now, reports: [why("offensive")] }],
  accounts: [{ id: "a3", displayName: "Sample Kai", suspended: false, bio: "A bio", hasAvatar: true, avatarHeld: true, firstReportAt: now, reports: [why("unsafe")] }],
  nextPosts: null as string | null, nextComments: null, nextAccounts: null,
});
interface Ask { path: string; init: RequestInit; auth: string | null; body: unknown }
let asked: Ask[], keys: { list: string | null; mod: string | null }, answers: Record<string, (a: Ask) => { status?: number; body?: unknown } | undefined>, made: string[], revoked: string[];

beforeEach(() => {
  asked = []; keys = { list: LIST, mod: MOD }; made = []; revoked = [];
  answers = { "/v1/early/list": () => ({ body: { count: 2, answers: [{ price: "mid", currency: "INR", people: 1 }, { price: null, currency: null, people: 1 }], people: people(2) } }), "/v1/mod/queue": () => ({ body: queue() }) };
  vi.stubGlobal("fetch", vi.fn(async (url: string, init: RequestInit = {}) => {
    const path = url.split("?")[0]!, ask: Ask = { path: url, init, auth: new Headers(init.headers).get("authorization"), body: init.body ? JSON.parse(String(init.body)) : undefined };
    asked.push(ask);
    if (path === "/v1/info") return new Response('{"api":1}');
    const need = path.startsWith("/v1/mod/") ? keys.mod : keys.list, a = answers[path]?.(ask);
    if (need === null) return new Response('{"error":"not_found"}', { status: 404 });
    if (ask.auth !== `Bearer ${need}`) return new Response('{"error":"unauthorized"}', { status: 401 });
    if (path === "/v1/mod/photo" && !a) return new Response(new Uint8Array([255, 216, 255]), { headers: { "content-type": "image/jpeg" } });
    return new Response(JSON.stringify(a?.body ?? {}), { status: a?.status ?? 200 });
  }));
  URL.createObjectURL = () => { made.push(`blob:${made.length}`); return made.at(-1)!; };
  URL.revokeObjectURL = (u) => void revoked.push(u);
  localStorage.clear(); sessionStorage.clear();
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

const type = async (label: string, key: string, button: string) => { fireEvent.change(screen.getByLabelText(label), { target: { value: key } }); await act(async () => { fireEvent.click(screen.getByRole("button", { name: button })); }); };
async function open(key = LIST) { render(<OwnerPage />); await type("Your owner key", key, "Open"); }
const press = async (name: string | RegExp, inside: HTMLElement = document.body) => { await act(async () => { fireEvent.click(within(inside).getByRole("button", { name })); }); };
const writes = () => asked.filter((a) => a.init.method === "POST").map((a) => [a.path, a.body]);

describe("the key", () => {
  it("says when it's wrong, and opens nothing", async () => {
    await open("not-the-key");
    expect(screen.getByRole("alert").textContent).toBe("That key isn't right.");
    expect(screen.queryByText(/early access$/)).toBeNull();
    expect(document.activeElement).toBe(screen.getByLabelText("Your owner key"));
  });
  it("never sends what can't be a key, and asks for one when the box is empty", async () => {
    await open("ключ");
    expect(screen.getByRole("alert").textContent).toBe("That key isn't right.");
    await type("Your owner key", "  ", "Open");
    expect(screen.getByRole("alert").textContent).toBe("Type your key first.");
    expect(asked).toHaveLength(0);
  });
  it("goes only into the header, without the cookie, and is kept nowhere", async () => {
    keys.mod = LIST;
    await open();
    await screen.findByText(/are waiting for you/);
    for (const a of asked.filter((x) => x.path !== "/v1/info")) { expect(a.auth).toBe(`Bearer ${LIST}`); expect(a.path).not.toContain(LIST); expect(a.init.credentials).toBe("omit"); expect(a.init.cache).toBe("no-store"); }
    expect(JSON.stringify({ ...localStorage, ...sessionStorage }) + location.href + document.documentElement.outerHTML).not.toContain(LIST);
  });
  it("opens the part it fits, and the other with a key of its own", async () => {
    await open();
    expect(screen.getByText("2").parentElement!.textContent).toBe("2 people want early access");
    expect(screen.getByRole("link", { name: "Reports need their own key" })).toBeTruthy();
    await type("Your reports key", "wrong", "Open the reports");
    expect(screen.getByRole("alert").textContent).toBe("That key isn't right.");
    await type("Your reports key", MOD, "Open the reports");
    expect(screen.getByText("A comment")).toBeTruthy();
    expect(document.activeElement?.id).toBe("reports-title");
  });
  it("names the secret a part is missing on the server", async () => {
    keys.mod = null;
    await open();
    const s = screen.getByRole("region", { name: "Reports" });
    expect(s.textContent).toContain("aren't set up on the server yet"); expect(s.textContent).toContain("MOD_TOKEN");
    const v = { ready: { is: "ready", data: 1 }, refused: { is: "refused" }, missing: { is: "missing" } } as const;
    expect(whyLocked({ signups: v.missing, reports: v.missing })).toMatch(/EARLY_LIST_KEY and MOD_TOKEN/);
    expect(whyLocked({ signups: v.refused, reports: v.missing })).toBe("This key doesn't open the sign-ups, and the reports aren't set up on the server yet: add the secret MOD_TOKEN.");
    expect(whyLocked({ signups: v.ready, reports: v.refused })).toBeNull();
    expect(whyLocked({ signups: { is: "failed", why: "No connection" }, reports: v.refused })).toBe("No connection");
  });
  it("is forgotten with everything else by Lock, and by leaving the page", async () => {
    for (const leave of [() => press("Lock"), async () => { act(() => { dispatchEvent(new Event("pagehide")); }); }]) {
      await open();
      expect(screen.getByText("person1@example.com")).toBeTruthy();
      await leave();
      expect(screen.queryByText("person1@example.com")).toBeNull();
      expect((screen.getByLabelText("Your owner key") as HTMLInputElement).value).toBe("");
      cleanup();
    }
  });
});

describe("leaving before the page has opened", () => {
  it("forgets a key that was typed, and ignores the answer to one already sent", async () => {
    render(<OwnerPage />);
    const box = () => screen.getByLabelText("Your owner key") as HTMLInputElement, leave = () => act(() => { dispatchEvent(new Event("pagehide")); });
    fireEvent.change(box(), { target: { value: LIST } });
    leave();
    expect(box().value).toBe("");
    fireEvent.change(box(), { target: { value: LIST } });
    fireEvent.click(screen.getByRole("button", { name: "Open" }));
    leave();
    await act(async () => { await new Promise((r) => setTimeout(r, 20)); });
    expect(asked).toHaveLength(2); expect(box().value).toBe(""); expect(screen.queryByText("person1@example.com")).toBeNull();
    expect((screen.getByRole("button", { name: "Open" }) as HTMLButtonElement).disabled).toBe(false);
  });
});

describe("sign-ups", () => {
  it("shows the newest 20 of the true number, then the rest, and writes them all to the file", async () => {
    answers["/v1/early/list"] = () => ({ body: { count: 23, answers: [{ price: null, currency: null, people: 22 }, { price: "mid", currency: "INR", people: 1 }], people: people(23) } });
    await open();
    expect(screen.getByText("Showing the newest 20 of 23.")).toBeTruthy();
    expect(screen.queryByText("person21@example.com")).toBeNull();
    await press("Show all 23");
    expect(screen.getByText("person23@example.com")).toBeTruthy();
    expect(toCsv(people(2)).split("\r\n")).toEqual(["Email,Would pay a month,Joined", 'person1@example.com,"₹100 to ₹250",2026-12-23T04:26:40.000Z', 'person2@example.com,"Didn\'t say",2026-12-23T04:26:39.000Z']);
  });
  it("says when nobody has joined", async () => {
    answers["/v1/early/list"] = () => ({ body: { count: 0, answers: [], people: [] } });
    await open();
    expect(screen.getByText("Nobody has joined yet")).toBeTruthy();
  });
});

describe("reports", () => {
  const lead = () => screen.getAllByRole("link").find((a) => a.getAttribute("href") === "#reports" && a.textContent!.includes("waiting"))!.textContent;
  it("counts what is waiting and shows strangers' words as words", async () => {
    await open(MOD);
    expect(lead()).toBe("4 things are waiting for you");
    expect(screen.getByText('<img src=x onerror="alert(1)"> hello')).toBeTruthy(); expect(screen.getByText("<b>note</b>")).toBeTruthy();
    expect(document.querySelector('img[src="x"]')).toBeNull();
    expect(screen.getByText("The automatic check flagged this post.")).toBeTruthy(); expect(screen.getByText("The profile picture is hidden until you decide.")).toBeTruthy();
  });
  it("approves at once, takes the item away and moves on to the next", async () => {
    await open(MOD);
    screen.getByRole("button", { name: "Approve Sample Sam's post" }).focus();
    await press("Approve Sample Sam's post");
    expect(writes()).toEqual([["/v1/mod/review", { kind: "post", id: "p1", action: "approve" }]]);
    expect(screen.queryByText(/onerror/)).toBeNull(); expect(lead()).toBe("3 things are waiting for you");
    await waitFor(() => expect(document.activeElement?.textContent).toBe("Sample Riya"));
  });
  it.each([
    ["Remove Sample Sam's post", /photo is deleted for good/, "Remove the post", { kind: "post", id: "p1", action: "remove" }],
    ["Remove Sample Sam's comment", /can't undo/, "Remove the comment", { kind: "comment", id: "c1", action: "remove" }],
    ["Clear profile of Sample Kai", /bio is emptied/, "Clear the profile", { kind: "account", id: "a3", action: "clear" }],
  ])("asks before: %s", async (button, says, yes, body) => {
    await open(MOD);
    await press(button);
    const d = screen.getByRole("dialog");
    expect(d.textContent).toMatch(says);
    await press("Cancel", d);
    expect(writes()).toEqual([]);
    await press(button); await press(yes);
    expect(writes()).toEqual([["/v1/mod/review", body]]);
    expect(lead()).toBe("3 things are waiting for you");
  });
  it("suspends an account wherever it shows, and can undo it", async () => {
    await open(MOD);
    fireEvent.click(screen.getAllByRole("button", { name: "Suspend Sample Sam" })[0]!);
    await press("Suspend", screen.getByRole("dialog"));
    expect(writes()).toEqual([["/v1/mod/suspend", { accountId: "a1", suspended: true }]]);
    // On the post, on the comment, and in the list of this visit's suspensions.
    const undo = screen.getAllByRole("button", { name: "Undo suspension of Sample Sam" });
    expect(undo).toHaveLength(3);
    await act(async () => { fireEvent.click(undo[2]!); });
    expect(writes()[1]).toEqual(["/v1/mod/suspend", { accountId: "a1", suspended: false }]);
    expect(screen.queryByText("Suspended")).toBeNull(); expect(screen.queryByText(/since you opened/)).toBeNull();
  });
  it("keeps the item and says so when a change fails, and lets go of one that is already gone", async () => {
    await open(MOD);
    answers["/v1/mod/review"] = () => ({ status: 500, body: { error: "server_error" } });
    await press("Approve Sample Riya's post");
    expect(screen.getByRole("alert").textContent).toMatch(/went wrong on our side/); expect(screen.getByText("Second")).toBeTruthy();
    answers["/v1/mod/review"] = () => ({ status: 404, body: { error: "not_found" } });
    await press("Approve Sample Riya's post");
    expect(screen.queryByText("Second")).toBeNull();
  });
  it("asks for the next page from where the last one ended", async () => {
    answers["/v1/mod/queue"] = (a) => ({ body: a.path.includes("postsAfter=5_p2") ? { ...queue(), posts: [{ ...queue().posts[1], id: "p3", caption: "Third" }, queue().posts[1]] } : { ...queue(), nextPosts: "5_p2" } });
    await open(MOD);
    expect(lead()).toBe("4+ or more things are waiting for you");
    await press("Load more posts");
    expect(screen.getByText("Third")).toBeTruthy(); expect(screen.getAllByText("Second")).toHaveLength(1); expect(screen.getAllByText("A comment")).toHaveLength(1);
    expect(lead()).toBe("5 things are waiting for you");
  });
  it("fetches a photo only when asked, with the key, and forgets it after", async () => {
    await open(MOD);
    expect(asked.some((a) => a.path.startsWith("/v1/mod/photo"))).toBe(false);
    await press("Show the photo from Sample Sam");
    expect(asked.filter((a) => a.path.startsWith("/v1/mod/photo")).map((a) => [a.path, a.auth])).toEqual([["/v1/mod/photo?post=p1", `Bearer ${MOD}`], ["/v1/mod/photo?post=p1&size=thumb", `Bearer ${MOD}`]]);
    expect(screen.getByAltText("Sample Sam's photo").getAttribute("src")).toBe("blob:0");
    await press("Hide the photo from Sample Sam");
    expect(revoked).toEqual(made);
    await press("Show the photo from Sample Sam"); await press("Lock");
    expect(made).toHaveLength(4); expect(revoked).toEqual(made);
  });
  it("closes the reports, not the page, when the key stops working", async () => {
    keys.list = MOD;
    await open(MOD);
    keys.mod = "changed";
    await press("Approve Sample Riya's post");
    expect(screen.getByLabelText("Your reports key")).toBeTruthy(); expect(screen.getByText("person1@example.com")).toBeTruthy();
  });
  it("says when nothing is waiting", async () => {
    answers["/v1/mod/queue"] = () => ({ body: { ...queue(), posts: [], comments: [], accounts: [] } });
    await open(MOD);
    expect(screen.getByText("Nothing is waiting")).toBeTruthy(); expect(screen.getByText("Nothing is waiting for you")).toBeTruthy();
  });
});

describe("the list of the app's parts", () => {
  it("has every page the app has", () => {
    const pages = [...app.matchAll(/path === "([^"]+)"/g)].map((m) => m[1]);
    expect(pages.length).toBeGreaterThan(6);
    const listed = APP_PARTS.map((p) => p.to);
    for (const p of pages) expect(listed).toContain(p);
    // Pages about one flight, post or person open from the ones above. A new kind of page belongs in the list or here.
    expect([...app.matchAll(/match\("([^"]+)"/g)].map((m) => m[1])).toEqual(["/flights/:id", "/feed/:id", "/people/:id"]);
  });
  it("opens each in a tab of its own", async () => {
    await open();
    const part = within(screen.getByRole("region", { name: "The app" })).getAllByRole("link");
    expect(part.map((a) => a.getAttribute("href"))).toEqual(APP_PARTS.map((p) => p.to));
    for (const a of part) { expect(a.getAttribute("target")).toBe("_blank"); expect(a.getAttribute("rel")).toBe("noreferrer"); }
    expect(screen.getByText("The server is answering.")).toBeTruthy();
  });
});
