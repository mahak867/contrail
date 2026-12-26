import { expect, test, type Page } from "@playwright/test";

const phone = (p: Page) => (p.viewportSize()?.width ?? 0) < 1000;
/** A console error is a failure: a blocked script or style (CSP), a crash or a missing file. */
test.beforeEach(async ({ page }) => {
  page.on("pageerror", (e) => { throw e; });
  page.on("console", (m) => { if (m.type() === "error" && /Content Security Policy|Refused to|Uncaught/i.test(m.text())) throw new Error(m.text()); });
});
async function addByHand(page: Page, number = "AI 302", inDays = 5) {
  await page.getByRole("button", { name: "Add a flight" }).click();
  const d = page.getByRole("dialog", { name: "Add a flight" });
  await d.getByLabel("Flight number").fill(number);
  await d.getByRole("combobox", { name: "From" }).fill("del");
  await d.getByRole("option", { name: /Delhi/ }).first().click();
  await d.getByRole("combobox", { name: "To" }).pressSequentially("bom");
  await expect(d.getByRole("option", { name: /Mumbai/ }).first()).toBeVisible();
  await page.keyboard.press("Enter");
  const day = new Date(Date.now() + inDays * 86400_000).toISOString().slice(0, 10);
  await d.getByLabel("Date it leaves").fill(day);
  await d.getByLabel("Leaves", { exact: true }).fill("14:30");
  await d.getByRole("button", { name: "Add flight", exact: true }).click();
}

test("opens on sample trips, clearly marked, and shows one with its map", async ({ page }) => {
  await page.goto("/");
  await expect(page.getByText("These are sample trips")).toBeVisible();
  await page.getByRole("link", { name: /VL 12/ }).first().click();
  await expect(page).toHaveURL(/\/flights\//);
  await expect(page.getByRole("heading", { name: "London to New York" })).toBeVisible();
  await expect(page.getByText("Estimated position")).toBeVisible();
  await expect(page.getByText("This is a sample trip.")).toBeAttached();
  // On a phone the window is up first and the map is behind its button.
  await expect(page.getByRole("button", { name: /^Window shade/ })).toBeVisible();
  const toMap = page.getByRole("button", { name: "Show the map" });
  if (await toMap.isVisible()) await toMap.click();
  // The map has drawn something: the canvas is not one flat colour.
  const drawn = await page.locator(".rmap canvas").first().evaluate((c: HTMLCanvasElement) => { const d = c.getContext("2d")!.getImageData(0, 0, c.width, c.height).data; const s = new Set<number>(); for (let i = 0; i < d.length; i += 4000) s.add((d[i]! << 16) | (d[i + 1]! << 8) | d[i + 2]!); return s.size; });
  expect(drawn).toBeGreaterThan(5);
  await page.goBack();
  await expect(page).toHaveURL(/\/$/);
});

test("a flight has a keepsake pass that says what it is, and can be saved", async ({ page }) => {
  await page.goto("/");
  await page.getByRole("link", { name: /CB 907/ }).first().click();
  await page.getByRole("button", { name: /^Keepsake pass/ }).click();
  const d = page.getByRole("dialog", { name: "Keepsake pass" });
  await expect(d.getByRole("img", { name: /Singapore to Sydney.*Arrived.*Not valid for travel/ })).toBeVisible();
  await expect(d.getByText("A souvenir, not a boarding pass")).toBeVisible();
  const [file] = await Promise.all([page.waitForEvent("download"), d.getByRole("button", { name: "Save picture" }).click()]);
  expect(file.suggestedFilename()).toBe("keepsky-CB907.png");
  await page.keyboard.press("Escape");
  await expect(d).toBeHidden();
});

/** Without a graphics card, as on the test machines, WebKit takes a second or more to put the globe on screen, and every step below redraws it. */
const slowGlobe = (browserName: string) => test.slow(browserName === "webkit", "WebKit draws the globe in software here");
test("adds a flight by hand, keeps it after a reload, and can undo removing it", async ({ page, browserName }) => {
  slowGlobe(browserName);
  await page.goto("/");
  await addByHand(page);
  await expect(page.getByRole("heading", { name: "Delhi to Mumbai" })).toBeVisible();
  await page.reload();
  await expect(page.getByRole("heading", { name: "Delhi to Mumbai" })).toBeVisible();
  await page.getByRole("button", { name: "More for this flight" }).click();
  await page.getByRole("menuitem", { name: "Remove flight" }).click();
  await page.getByRole("button", { name: "Undo" }).click();
  await expect(page.getByRole("heading", { name: "Delhi to Mumbai" })).toBeVisible();
});

test("an edit is saved the moment Save is pressed", async ({ page, browserName }) => {
  slowGlobe(browserName);
  await page.goto("/");
  await addByHand(page);
  await page.getByRole("button", { name: "Edit", exact: true }).click();
  await page.getByRole("textbox", { name: "Seat" }).fill("12a");
  await page.getByRole("button", { name: "Save" }).click();
  // Read at once and again after a reload, so an edit that only shows on screen would be noticed.
  expect(await page.evaluate(() => JSON.stringify({ ...localStorage }))).toContain("12A");
  await page.reload();
  await expect(page.getByText("12A")).toBeVisible();
});

test("a flight that has landed is no longer on now", async ({ page, browserName }) => {
  test.skip(browserName !== "chromium", "one engine is enough for a rule");
  await page.goto("/");
  await addByHand(page, "AI 302", -2);
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Past" })).toBeVisible();
  await expect(page.getByText("On now")).toHaveCount(0);
});

test("says what is missing instead of guessing", async ({ page }) => {
  await page.goto("/?add=1");
  const d = page.getByRole("dialog", { name: "Add a flight" });
  await expect(d.getByText("Live lookups aren't switched on here")).toBeVisible();
  await d.getByRole("button", { name: "Add flight", exact: true }).click();
  await expect(d.getByText("Type the airline code and number, like AI 302.")).toBeVisible();
  await expect(d.getByText("Pick the airport it leaves from.")).toBeVisible();
  await page.goto("/flights/nothing-here");
  await expect(page.getByText("This flight isn't on this browser")).toBeVisible();
  await page.goto("/no/such/page");
  await expect(page.getByText("There's nothing at this address")).toBeVisible();
});

test("works with the keyboard alone", async ({ page, browserName }) => {
  test.skip(phone(page), "a phone has no keyboard");
  await page.goto("/");
  await expect(page.getByText("These are sample trips")).toBeVisible();
  await page.keyboard.press("n");
  const d = page.getByRole("dialog", { name: "Add a flight" });
  await expect(d).toBeVisible();
  await expect(d.getByLabel("Flight number")).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(d).toBeHidden();
  // Safari moves to links with Option-Tab unless a setting says otherwise.
  const tab = browserName === "webkit" ? "Alt+Tab" : "Tab";
  await page.reload();
  await expect(page.getByText("These are sample trips")).toBeVisible();
  await page.keyboard.press(tab);
  await expect(page.getByRole("link", { name: "Skip to content" })).toBeFocused();
  await page.keyboard.press("Enter");
  await expect(page.locator("main")).toBeFocused();
});

test("opens without a connection once it has been visited", async ({ page, context, browserName }) => {
  test.skip(browserName === "webkit", "Playwright can't take WebKit offline with a service worker; checked by hand in Safari");
  await page.goto("/");
  await addByHand(page, "6E 204");
  await expect(page.getByRole("heading", { name: "Delhi to Mumbai" })).toBeVisible();
  await page.evaluate(() => navigator.serviceWorker.ready);
  await page.reload();
  await context.setOffline(true);
  await page.reload();
  await expect(page.getByRole("heading", { name: "Delhi to Mumbai" })).toBeVisible();
});

test("light, dark and units are remembered", async ({ page }) => {
  await page.goto("/settings");
  await page.getByRole("radio", { name: "Dark" }).click();
  await page.getByRole("switch", { name: "Miles instead of kilometres" }).click();
  await page.reload();
  await expect(page.getByRole("radio", { name: "Dark" })).toBeChecked();
  expect(await page.evaluate(() => getComputedStyle(document.body).backgroundColor)).toBe("rgb(8, 9, 11)");
  await expect(page.getByRole("switch", { name: "Miles instead of kilometres" })).toBeChecked();
});

test("sky and passport work without location or an account", async ({ page }) => {
  await page.goto("/sky");
  await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await expect(page.getByText(/sample/i).first()).toBeVisible();
  await page.goto("/passport");
  await expect(page.getByRole("heading", { level: 1, name: "Passport" })).toBeVisible();
  await expect(page.getByText(/sample/i).first()).toBeVisible();
});

test("on a computer the list scrolls and the page stays put", async ({ page }) => {
  test.skip(phone(page), "on a phone the page itself scrolls");
  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Coming up" })).toBeAttached();
  expect(await page.evaluate(() => document.documentElement.scrollHeight - innerHeight)).toBeLessThanOrEqual(1);
});

test("nothing is wider than the screen", async ({ page }) => {
  for (const path of ["/", "/feed", "/sky", "/passport", "/settings", "/link", "/activity", "/premium"]) {
    await page.goto(path);
    await expect(page.locator("main h1").first()).toBeAttached();
    await page.waitForTimeout(300);
    expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), path).toBeLessThanOrEqual(0);
  }
});
