// Against the real server: accounts, posting, linking a second browser, and encrypted flight sync between two.
import { expect, test, type Page } from "@playwright/test";

const name = () => `Asha ${Math.random().toString(36).replace(/[^a-z]/g, "").slice(0, 5)}`;
/** Makes this browser's account through the page's own requests, as the name dialog does. */
async function signUp(page: Page, who: string): Promise<void> {
  await page.goto("/settings");
  await page.evaluate(async (displayName) => {
    await fetch("/session", { method: "POST" });
    const r = await fetch("/v1/social/me", { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ displayName }) });
    if (!r.ok) throw new Error(String(r.status));
  }, who);
  await page.reload();
  await expect(page.getByText(who)).toBeVisible();
}

test("posts a photo and someone else likes and comments on it", async ({ page, browser }) => {
  const who = name(), words = `Sunrise over the wing ${Date.now()}`;
  await signUp(page, who);
  await page.goto("/feed?compose=1");
  // A real JPEG, turned on its side with EXIF, made in the browser itself.
  const jpeg = await page.evaluate(async () => {
    const c = document.createElement("canvas"); c.width = 1600; c.height = 1200; const g = c.getContext("2d")!;
    const s = g.createLinearGradient(0, 0, 0, 1200); s.addColorStop(0, "#1d3c78"); s.addColorStop(1, "#ff9a5a"); g.fillStyle = s; g.fillRect(0, 0, 1600, 1200);
    const b = await new Promise<Blob>((r) => c.toBlob((x) => r(x!), "image/jpeg", 0.9));
    return btoa(Array.from(new Uint8Array(await b.arrayBuffer()), (x) => String.fromCharCode(x)).join(""));
  });
  await page.getByRole("button", { name: "I agree" }).click();
  await page.locator('input[type="file"]').first().setInputFiles({ name: "wing.jpg", mimeType: "image/jpeg", buffer: Buffer.from(jpeg, "base64") });
  await page.getByRole("dialog").getByRole("textbox").first().fill(words);
  await page.getByRole("dialog").getByRole("button", { name: /^Post$/ }).click();
  await expect(page.getByRole("dialog")).toBeHidden({ timeout: 20_000 });
  await expect(page.getByText(words).first()).toBeVisible();

  const other = await (await browser.newContext({ baseURL: "http://localhost:8787" })).newPage();
  await signUp(other, name());
  await other.goto("/feed");
  await other.getByRole("radio", { name: "Everyone" }).click();
  const card = other.locator("article", { hasText: words });
  await expect(card).toBeVisible();
  // The photo really loads, from this site's own address.
  await expect.poll(() => card.locator("img").last().evaluate((i: HTMLImageElement) => i.naturalWidth)).toBeGreaterThan(300);
  await other.evaluate(() => { const s = JSON.parse(localStorage.getItem("contrail.settings") ?? "{}"); localStorage.setItem("contrail.settings", JSON.stringify({ ...s, feedRules: 1 })); });
  await other.reload();
  await other.getByRole("radio", { name: "Everyone" }).click();
  await card.getByRole("button", { name: /like/i }).first().click();
  await expect(card.getByRole("button", { name: /like/i }).first()).toContainText("1");
  await other.reload();
  await other.getByRole("radio", { name: "Everyone" }).click();
  await expect(card.getByRole("button", { name: /like/i }).first()).toHaveAttribute("aria-pressed", "true");

  await page.goto("/activity");
  await expect(page.getByText(/liked/i).first()).toBeVisible();
});

test("a second browser joins the same account with a code, and can be signed out", async ({ page, browser }) => {
  const who = name();
  await signUp(page, who);
  await page.goto("/link");
  await page.getByRole("button", { name: "Link another device" }).click();
  const code = (await page.locator(".set-big-code").textContent())!;
  expect(code).toMatch(/^[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$/);

  const other = await (await browser.newContext({ baseURL: "http://localhost:8787" })).newPage();
  await other.goto("/link");
  await other.getByLabel("Code from your phone").fill("AAAA-AAAA");
  await other.getByRole("button", { name: "Link this browser" }).click();
  await expect(other.getByText("That code didn't work.")).toBeVisible();
  await other.getByLabel("Code from your phone").fill(code.toLowerCase().replace("-", " "));
  await other.getByRole("button", { name: "Link this browser" }).click();
  await expect(other.getByText(who)).toBeVisible();
  // No script on the page can read the key that signs it in.
  expect(await other.evaluate(() => document.cookie)).toBe("");

  await other.goto("/settings");
  await expect(other.getByText("Only the first device on this account can sign out the others.")).toBeVisible();
  await expect(other.getByRole("list", { name: "Devices on this account" }).getByRole("button")).toHaveCount(0);

  await page.goto("/settings");
  const list = page.getByRole("list", { name: "Devices on this account" });
  await expect(list.getByRole("listitem")).toHaveCount(2);
  await list.getByRole("button", { name: /Sign out/ }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Sign out" }).click();
  await expect(list.getByRole("listitem")).toHaveCount(1);
  await other.goto("/settings");
  await expect(other.getByText(who)).toBeHidden();
});

test("flights travel between two browsers, encrypted", async ({ page, browser }) => {
  await page.goto("/link");
  await page.getByRole("button", { name: "Start syncing from this browser" }).click();
  await expect(page.getByRole("img", { name: "QR code of your sync key" })).toBeVisible();
  const key = await page.evaluate(() => localStorage.getItem("contrail.syncKey")!);
  await page.keyboard.press("Escape");
  await page.goto("/?add=1");
  const d = page.getByRole("dialog", { name: "Add a flight" });
  await d.getByLabel("Flight number").fill("QF 9");
  for (const [box, code, city] of [["From", "per", "Perth"], ["To", "lhr", "London"]] as const) { await d.getByRole("combobox", { name: box }).fill(code); await d.getByRole("option", { name: new RegExp(city) }).first().click(); }
  const sent = page.waitForRequest((r) => r.url().endsWith("/v1/sync") && r.method() === "PUT");
  await d.getByRole("button", { name: "Add flight", exact: true }).click();
  expect((await sent).postData()).not.toMatch(/"number"|QF 9|Perth|departure/);

  const other = await (await browser.newContext({ baseURL: "http://localhost:8787" })).newPage();
  await other.goto("/link");
  await other.getByLabel("Sync key").fill(key.slice(0, -3));
  await other.getByRole("button", { name: "Connect", exact: true }).click();
  await expect(other.getByText("That isn't a whole sync key.")).toBeVisible();
  await other.getByLabel("Sync key").fill(key);
  await other.getByRole("button", { name: "Connect", exact: true }).click();
  await expect(other.getByText("In step with your devices")).toBeVisible();
  await other.goto("/");
  await expect(other.getByRole("link", { name: /QF 9/ }).first()).toBeVisible();
});

test("two people connect with a link, compare after both say yes, and stop", async ({ page, browser }) => {
  const asha = name(), bilal = name(), first = (n: string) => n.split(" ")[0]!;
  const flown = (from: [string, string, string, number, number, string], to: [string, string, string, number, number, string], n: number) => Array.from({ length: n }, (_, i) => {
    const place = ([iata, city, country, lat, lon, tz]: typeof from) => ({ iata, icao: "", name: city, city, country, lat, lon, tz }), dep = Math.floor(Date.now() / 1000) - (i + 3) * 86_400;
    return { id: crypto.randomUUID(), number: `VL ${12 + i}`, airlineIATA: "VL", airlineName: "Velair", departure: { airport: place(from), scheduled: dep }, arrival: { airport: place(to), scheduled: dep + 9 * 3600 }, phase: "scheduled", phaseIsReported: false, events: [], source: "manual" };
  });
  const DEL: Parameters<typeof flown>[0] = ["DEL", "Delhi", "India", 28.5665, 77.1031, "Asia/Kolkata"], LHR: typeof DEL = ["LHR", "London", "United Kingdom", 51.4706, -0.4619, "Europe/London"], SIN: typeof DEL = ["SIN", "Singapore", "Singapore", 1.3592, 103.989, "Asia/Singapore"];
  const save = (p: Page, list: unknown) => p.evaluate((l) => localStorage.setItem("contrail.flights", JSON.stringify(l)), list);

  await signUp(page, asha); await save(page, flown(DEL, LHR, 2));
  const other = await (await browser.newContext({ baseURL: "http://localhost:8787" })).newPage();
  await signUp(other, bilal); await save(other, flown(DEL, SIN, 3));

  // Nobody is connected yet, so the way to connect is on the page.
  await page.goto("/friends");
  const code = page.locator(".fr-ticket-text .code");
  await expect(code).toHaveText(/^[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}$/);
  await other.goto(`/f/${(await code.textContent())!.replace("-", "")}`);
  await expect(other.getByRole("heading", { name: `Connect with ${asha}?` })).toBeVisible();
  await other.getByRole("button", { name: "Ask to connect" }).click();
  await expect(other.getByRole("heading", { name: `Waiting for ${first(asha)}` })).toBeVisible();

  await page.reload();
  await page.getByRole("button", { name: `Accept ${bilal}` }).click();
  await page.getByRole("button", { name: `Compare with ${first(bilal)}` }).click();
  await expect(page.getByRole("dialog")).toContainText("The names of countries you've both flown to");
  await expect(page.getByRole("dialog")).toContainText("Counted from the 2 flights");
  await page.getByRole("button", { name: `Ask ${first(bilal)}` }).click();
  await expect(page.getByText(`Waiting for ${first(bilal)} to say yes`)).toBeVisible();

  await other.goto("/friends");
  await other.getByRole("button", { name: `Look at what ${first(asha)} asks` }).click();
  await other.getByRole("dialog").getByRole("button", { name: "Compare" }).click();
  await other.getByRole("link", { name: /2 flights, 2 countries/ }).click();
  await expect(other.getByRole("heading", { level: 1, name: `You and ${first(asha)}` })).toBeVisible();
  await expect(other.getByText("1 country you've both flown to")).toBeVisible();
  await expect(other.locator(".fr-both p")).toHaveText("India");

  await page.reload();
  await page.getByRole("link", { name: /3 flights, 2 countries/ }).click();
  await expect(page.locator(".fr-row", { hasText: "Flights" })).toContainText("3");
  await page.getByRole("button", { name: "More" }).click();
  await page.getByRole("menuitem", { name: "Stop comparing" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Stop comparing" }).click();
  await other.reload();
  await expect(other.getByText(/km/)).toHaveCount(0);
  expect(await other.evaluate(async (id) => (await fetch(`/v1/social/friends/${id}/compare`)).status, new URL(other.url()).pathname.split("/").pop())).toBe(404);
});
