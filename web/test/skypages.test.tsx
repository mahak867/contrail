// The sky, passport and map as a person meets them, with no canvas and no network behind them.
import rows from "../public/data/airports.json?raw";
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { useAirportRows } from "../src/core/airports";
import { now } from "../src/core/models";
import { sampleFlights } from "../src/data/sample";
import { RouteMap } from "../src/map/RouteMap";
import { flights } from "../src/store/flights";
import { settings } from "../src/store/settings";

vi.mock("../src/app/App", () => ({ SettingsButton: () => null }));
vi.mock("../src/premium/Locked", () => ({ Locked: ({ title }: { title: string }) => <div>Locked: {title}</div> }));
const { plan } = await import("../src/premium/plan");
const db = useAirportRows(JSON.parse(rows));
type Answer = { status?: number; body: unknown };
let answers: Record<string, () => Answer>;

beforeEach(() => {
  answers = { "/session": () => ({ body: { ok: true } }), "/data/live/config": () => ({ body: { flights: null, planes: null } }) };
  vi.stubGlobal("fetch", vi.fn(async (url: string) => {
    const a = answers[url.split("?")[0]!]?.() ?? { status: 404, body: {} };
    return new Response(JSON.stringify(a.body), { status: a.status ?? 200 });
  }));
  localStorage.clear(); vi.resetModules();
  flights.set({ own: [], samples: sampleFlights(db, now()), ready: true, failed: false });
  settings.set({ samplesHidden: false });
});
afterEach(() => { cleanup(); vi.unstubAllGlobals(); });

/** A fresh copy of the page and what it shares, so the server's settings are asked for again. */
async function open(page: "sky/SkyPage" | "passport/PassportPage") {
  const airports = await import("../src/core/airports"), store = await import("../src/store/flights"), prefs = await import("../src/store/settings"), plans = await import("../src/premium/plan");
  airports.useAirportRows(JSON.parse(rows));
  store.flights.set(flights.get()); prefs.settings.set(settings.get()); plans.plan.set(plan.get());
  const { default: Page } = page === "sky/SkyPage" ? await import("../src/sky/SkyPage") : await import("../src/passport/PassportPage");
  await act(async () => { render(<Page />); });
}

describe("sky", () => {
  it("says plainly that live positions are off and labels the sample sky", async () => {
    await open("sky/SkyPage");
    expect(screen.getByRole("heading", { level: 1 }).textContent).toBe("What's that plane?");
    expect(screen.getByText("Live positions aren't switched on yet.")).toBeTruthy();
    expect(screen.getAllByText("Sample").length).toBeGreaterThan(1);
    expect(screen.getByRole("img", { name: /^Sample\. Round chart of the sky/ })).toBeTruthy();
    const list = screen.getByRole("region", { name: "Planes, nearest first" });
    expect(within(list).getAllByRole("button").length).toBeGreaterThanOrEqual(5);
    expect(vi.mocked(fetch).mock.calls.some(([u]) => String(u).includes("/planes"))).toBe(false);
  });
  it("opens a plane's details from the list and marks it as made up", async () => {
    await open("sky/SkyPage");
    fireEvent.click(within(screen.getByRole("region", { name: "Planes, nearest first" })).getAllByRole("button")[0]!);
    expect(await screen.findByText(/This plane is made up/)).toBeTruthy();
    expect(screen.getByText("Above horizon")).toBeTruthy(); expect(screen.getByText(/^Look (north|south|east|west)/)).toBeTruthy();
  });
  it("filters by kind and goes back to all", async () => {
    await open("sky/SkyPage");
    const kinds = screen.getByRole("group", { name: "Kinds of plane" }), chip = within(kinds).getByRole("button", { name: /Airliners/ });
    fireEvent.click(chip);
    expect(chip.getAttribute("aria-pressed")).toBe("true");
    fireEvent.click(within(kinds).getByRole("button", { name: /^All/ })); expect(chip.getAttribute("aria-pressed")).toBe("false");
  });
  it("asks for the location only on a press, and explains a no", async () => {
    const ask = vi.fn((_: unknown, no: (e: { code: number }) => void) => no({ code: 1 }));
    vi.stubGlobal("navigator", Object.create(navigator, { geolocation: { value: { getCurrentPosition: ask } } }));
    await open("sky/SkyPage");
    expect(ask).not.toHaveBeenCalled();
    await act(async () => { fireEvent.click(screen.getByRole("button", { name: "Use my location" })); });
    expect(ask).toHaveBeenCalledOnce(); expect(screen.getByRole("alert").textContent).toContain("Location is blocked");
  });
  it("works from an airport and remembers it", async () => {
    await open("sky/SkyPage");
    fireEvent.click(screen.getByRole("button", { name: "Pick an airport" }));
    fireEvent.change(screen.getByLabelText("City, airport or code"), { target: { value: "HND" } });
    fireEvent.click(await screen.findByRole("button", { name: /^HND/ }));
    expect(screen.getByText("Tokyo (HND)")).toBeTruthy(); expect(localStorage.getItem("contrail.sky.airport")).toBe('"HND"');
  });
  const on = { flights: null, planes: { id: "x", name: "A source", credit: "https://example.org" } };
  it("shows real planes when a source is on, asking only about a rounded spot", async () => {
    answers["/data/live/config"] = () => ({ body: on });
    answers["/data/live/planes"] = () => ({ body: { source: "x", planes: [{ hex: "a1", callsign: "BAW12", lat: 51.5, lon: -0.5, altitudeFt: 9000, onGround: false, speedKt: 250, track: 90, climbFpm: 900, type: "B789", registration: "G-ABCD", category: "A5", military: false, squawk: null, seenAt: now() }] } });
    await open("sky/SkyPage");
    await waitFor(() => expect(within(screen.getByRole("region", { name: "Planes, nearest first" })).getByText("British Airways")).toBeTruthy());
    expect(screen.queryByText("Sample")).toBeNull(); expect(screen.getByRole("link", { name: "A source" })).toBeTruthy();
    const asked = vi.mocked(fetch).mock.calls.map(([u]) => String(u)).find((u) => u.includes("/planes"))!;
    expect(asked).toMatch(/\?lat=-?\d+(\.\d{1,2})?&lon=-?\d+(\.\d{1,2})?$/);
  });
  it("says when nothing is flying, and when the source is busy", async () => {
    answers["/data/live/config"] = () => ({ body: on }); answers["/data/live/planes"] = () => ({ body: { source: "x", planes: [] } });
    settings.set({ samplesHidden: true });
    await open("sky/SkyPage"); expect(await screen.findByText("No planes up there right now")).toBeTruthy();
    cleanup(); vi.resetModules();
    answers["/data/live/planes"] = () => ({ status: 503, body: { error: "busy" } });
    await open("sky/SkyPage"); expect(await screen.findByText(/live positions are busy/)).toBeTruthy(); expect(screen.getByRole("button", { name: "Try again" })).toBeTruthy();
  });
});

describe("passport", () => {
  it("adds up the sample trips and links each one", async () => {
    await open("passport/PassportPage");
    const book = screen.getByRole("region", { name: "All-time logbook" });
    expect(within(book).getByText("Distance")).toBeTruthy(); expect(within(book).getByText("Sample")).toBeTruthy();
    expect(screen.getByRole("group", { name: /^Map of \d+ routes flown$/ })).toBeTruthy();
    expect(screen.getAllByRole("link").some((a) => a.getAttribute("href")?.startsWith("/flights/"))).toBe(true);
    expect(screen.getByRole("heading", { name: "Records" })).toBeTruthy();
  });
  it("keeps totals and the map free when the detail is locked", async () => {
    const free = plan.get();
    plan.set({ plan: { ...free.plan, enabled: true, features: [] } });
    await open("passport/PassportPage");
    expect(screen.getByText(/^Locked:/)).toBeTruthy(); expect(screen.queryByRole("heading", { name: "Records" })).toBeNull();
    expect(screen.getByRole("region", { name: "All-time logbook" })).toBeTruthy(); expect(screen.getByRole("group", { name: /^Map of/ })).toBeTruthy();
    plan.set(free);
  });
  it("invites a first flight when there are none", async () => {
    settings.set({ samplesHidden: true });
    await open("passport/PassportPage"); expect(screen.getByRole("heading", { name: "Your logbook starts with a landing" })).toBeTruthy();
  });
});

describe("RouteMap", () => {
  it("says its routes in words and offers buttons, even with no canvas", () => {
    const LHR = db.get("LHR")!, JFK = db.get("JFK")!;
    render(<RouteMap label="Trip map" routes={[{ id: "a", from: LHR, to: JFK, style: "active", progress: 0.5, plane: { at: { lat: 55, lon: -35 }, track: 280, live: true } }]} />);
    const map = screen.getByRole("group", { name: "Trip map" });
    expect(within(map).getByText("London to New York, 50 percent flown, live position")).toBeTruthy();
    for (const name of ["Zoom in", "Zoom out", "Show all routes"]) fireEvent.click(within(map).getByRole("button", { name }));
    fireEvent.keyDown(within(map).getByRole("application"), { key: "ArrowLeft" });
  });
});
