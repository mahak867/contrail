// Moving from the old address to the new one: what a browser saved under contrail.mahakf.xyz has to arrive at
// keepsky.mahakf.xyz, signed in to the same account, and old links have to open the same page.
import { expect, test as base, type BrowserContext, type Page } from "@playwright/test";
import { NEW_ADDRESS, OLD_ADDRESS } from "../src/move/shared";
import { bothAddresses, type Addresses } from "./addresses";

const test = base.extend<{ site: BrowserContext }, { addresses: Addresses }>({
  addresses: [async ({}, use) => { const a = await bothAddresses(); await use(a); a.close(); }, { scope: "worker" }],
  site: async ({ browser, addresses, contextOptions }, use) => {
    const c = await browser.newContext({ ...contextOptions, baseURL: NEW_ADDRESS, proxy: { server: addresses.proxy }, ignoreHTTPSErrors: true, serviceWorkers: "block" });
    await use(c);
    for (const a of [OLD_ADDRESS, NEW_ADDRESS]) addresses.down(a, false);
    await c.close();
  },
});
const saved = (p: Page, key: string) => p.evaluate((k) => localStorage.getItem(k), key);
const FLIGHT = {
  id: "11111111-1111-4111-A111-111111111111", number: "QF 9", airlineIATA: "QF", airlineName: "Qantas", phase: "scheduled", phaseIsReported: false, events: [], source: "manual",
  departure: { airport: { iata: "PER", icao: "YPPH", name: "Perth Airport", city: "Perth", country: "Australia", lat: -31.94, lon: 115.97, tz: "Australia/Perth" }, scheduled: Date.now() / 1000 + 5 * 86400 },
  arrival: { airport: { iata: "LHR", icao: "EGLL", name: "London Heathrow Airport", city: "London", country: "United Kingdom", lat: 51.47, lon: -0.46, tz: "Europe/London" }, scheduled: Date.now() / 1000 + 5 * 86400 + 17 * 3600 },
};

/** Fills the old address as the old version left it. /move is its only page that doesn't open the new address. */
async function oldBrowser(site: BrowserContext, name?: string): Promise<void> {
  const p = await site.newPage();
  await p.goto(`${OLD_ADDRESS}/move`);
  await p.evaluate(async ([flight, displayName]) => {
    localStorage.setItem("contrail.flights", JSON.stringify([flight]));
    localStorage.setItem("contrail.settings", JSON.stringify({ miles: true, theme: "dark" }));
    localStorage.setItem("contrail.theme", "dark");
    if (!displayName) return;
    await fetch("/session", { method: "POST" });
    const r = await fetch("/v1/social/me", { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ displayName }) });
    if (!r.ok) throw new Error(String(r.status));
    localStorage.setItem("contrail.me", JSON.stringify(((await r.json()) as { account: unknown }).account));
  }, [FLIGHT, name] as const);
  await p.close();
}

test("an old bookmark opens the new address with the flights, settings and account", async ({ site }) => {
  const name = `Asha ${Math.random().toString(36).replace(/[^a-z]/g, "").slice(0, 5)}`;
  await oldBrowser(site, name);
  const p = await site.newPage();
  await p.goto(OLD_ADDRESS);
  await expect(p).toHaveURL(`${NEW_ADDRESS}/`);
  await expect(p.getByRole("link", { name: /QF 9/ }).first()).toBeVisible();
  await expect.poll(async () => (JSON.parse((await saved(p, "keepsky.moved")) ?? "{}") as { account?: string }).account).toBe("done");
  expect(JSON.parse((await saved(p, "contrail.settings"))!)).toMatchObject({ miles: true, theme: "dark" });
  await p.goto("/settings");
  await expect(p.getByText(name)).toBeVisible();
  // The old address signed itself out, so the account has one device, which may manage it.
  const list = p.getByRole("list", { name: "Devices on this account" });
  await expect(list.getByRole("listitem")).toHaveCount(1);
  expect(await p.evaluate(async () => ((await (await fetch("/v1/social/links")).json()) as { devices: { kind: string }[] }).devices[0]!.kind)).toBe("device");
  // The old copy is still there.
  const old = await site.newPage(); await old.goto(`${OLD_ADDRESS}/move`);
  expect(await saved(old, "contrail.flights")).toContain("QF 9");
});

test("a flight deleted after the move stays deleted, and nothing here is replaced", async ({ site }) => {
  await oldBrowser(site);
  const p = await site.newPage();
  await p.goto("/passport");
  await expect.poll(async () => (await saved(p, "contrail.flights")) ?? "").toContain("QF 9");
  await p.evaluate(() => localStorage.setItem("contrail.flights", "[]"));
  await p.goto("/");
  await expect(p.getByRole("heading").first()).toBeVisible();
  await p.waitForTimeout(1500);
  expect(await saved(p, "contrail.flights")).toBe("[]");
});

test("someone adding a flight while the move is under way keeps both", async ({ site }) => {
  await oldBrowser(site, "Asha Slow");
  // The account takes its time; the flights are already here.
  await site.route("**/session/link", async (r) => { await new Promise((x) => setTimeout(x, 6000)); await r.continue(); });
  const p = await site.newPage();
  await p.goto("/?add=1");
  const d = p.getByRole("dialog", { name: "Add a flight" });
  await d.getByLabel("Flight number").fill("BA 117");
  for (const [box, code, city] of [["From", "lhr", "London"], ["To", "jfk", "New York"]] as const) { await d.getByRole("combobox", { name: box }).fill(code); await d.getByRole("option", { name: new RegExp(city) }).first().click(); }
  await expect.poll(async () => (await saved(p, "contrail.flights")) ?? "").toContain("QF 9");
  await d.getByRole("button", { name: "Add flight", exact: true }).click();
  await expect.poll(async () => (JSON.parse((await saved(p, "contrail.flights"))!) as { number: string }[]).map((f) => f.number).sort()).toEqual(["BA 117", "QF 9"]);
  await expect.poll(() => saved(p, "contrail.me"), { timeout: 15_000 }).toContain("Asha Slow");
});

test("a flight an old copy of the app adds later still arrives", async ({ site }) => {
  await oldBrowser(site);
  const p = await site.newPage();
  await p.goto("/");
  await expect(p.getByRole("link", { name: /QF 9/ }).first()).toBeVisible();
  const old = await site.newPage();
  await old.goto(`${OLD_ADDRESS}/move`);
  await old.evaluate((f) => localStorage.setItem("contrail.flights", JSON.stringify([f, { ...f, id: "22222222-2222-4222-A222-222222222222", number: "QF 10", departure: { ...f.departure, scheduled: f.departure.scheduled + 9 * 86400 }, arrival: { ...f.arrival, scheduled: f.arrival.scheduled + 9 * 86400 } }])), FLIGHT);
  await p.reload();
  await expect(p.getByRole("link", { name: /QF 10/ }).first()).toBeVisible();
});

test("old links keep their page, search and everything after the #", async ({ site }) => {
  const p = await site.newPage();
  await p.goto(`${OLD_ADDRESS}/early-access?from=post#join`);
  await expect(p).toHaveURL(`${NEW_ADDRESS}/early-access?from=post#join`);
  await p.goto(`${OLD_ADDRESS}/settings?x=1`);
  await expect(p).toHaveURL(new RegExp(`^${NEW_ADDRESS}/settings`));
});

test("a live page shared under the old address still opens there", async ({ site }) => {
  const p = await site.newPage(), url = `${OLD_ADDRESS}/s/AAECAwQFBgcICQoLDA0ODw#key`;
  await p.goto(url);
  expect(p.url()).toBe(url);
  await expect(p).toHaveTitle(/Keepsky/);
});

test("when the old address doesn't answer, the app works and tries again next time", async ({ site, addresses }) => {
  await oldBrowser(site);
  addresses.down(OLD_ADDRESS, true);
  const p = await site.newPage();
  await p.goto("/");
  await expect(p.getByRole("heading").first()).toBeVisible();
  expect(await saved(p, "keepsky.moved")).toBeNull();
  addresses.down(OLD_ADDRESS, false);
  await p.reload();
  await expect(p.getByRole("link", { name: /QF 9/ }).first()).toBeVisible();
});

test("no other page can open the hidden page or get an answer from it", async ({ site }) => {
  await oldBrowser(site);
  // The same address in its own window: there is no page around it to answer.
  const p = await site.newPage();
  await p.goto(`${OLD_ADDRESS}/move`);
  const heard = await p.evaluate(() => new Promise<number>((r) => { let n = 0; addEventListener("message", (e) => { if ((e.data as { move?: string }).move === "given") n++; }); postMessage({ move: "ask", account: true }, location.origin); setTimeout(() => r(n), 500); }));
  expect(heard).toBe(0);
  const policy = (await site.request.get(`${OLD_ADDRESS}/move`)).headers()["content-security-policy"]!;
  expect(policy).toContain(`frame-ancestors ${NEW_ADDRESS}`);
  expect((await site.request.get(`${OLD_ADDRESS}/`)).headers()["content-security-policy"]).toContain("frame-ancestors 'none'");
});
