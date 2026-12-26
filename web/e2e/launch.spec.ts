// The launch page: its story runs, holds gently and never traps anyone; without motion it is an ordinary page.
import AxeBuilder from "@axe-core/playwright";
import { expect, test, type Page } from "@playwright/test";

type Site = { launch: { lenis: { scrollTo(y: number, o: object): void }; stops(): number[] } };
async function open(page: Page): Promise<string[]> {
  const errors: string[] = []; page.on("pageerror", (e) => errors.push(e.message)); page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
  await page.goto("/early-access"); await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 });
  return errors;
}
/** Whether this browser fell back to the ordinary page. The Chromium ones can always draw the phone, so there it is a failure. */
const isStill = async (page: Page) => { const s = (await page.locator("html.still").count()) > 0; if (s && page.context().browser()!.browserType().name() === "chromium") throw new Error("the moving page didn't start"); return s; };
const to = (page: Page, p: number) => page.evaluate((q) => { const d = document.querySelector<HTMLElement>("#dark")!; (window as unknown as Site).launch.lenis.scrollTo(q * (d.offsetHeight - innerHeight), { immediate: true }); }, p);
const sideways = (page: Page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);

test("the story runs through its steps with the 3D phone", async ({ page }) => {
  test.setTimeout(120_000);
  const errors = await open(page);
  if (await isStill(page)) { test.info().annotations.push({ type: "note", description: "no WebGL here: the ordinary page" }); await expect(page.getByRole("heading", { name: "Follow it gate to gate." })).toBeVisible(); return; }
  for (const [p, name] of [[0.2, "Add your flight."], [0.45, "Follow it gate to gate."], [0.62, "Keep all of it."]] as const) { await to(page, p); await expect(page.locator(".step.in h2")).toContainText(name, { timeout: 15_000 }); }
  await to(page, 1); await expect(page.locator(".band p")).toHaveClass(/in/, { timeout: 15_000 });
  expect(await sideways(page)).toBeLessThanOrEqual(0);
  expect(errors).toEqual([]);
});

test("the first screen also leads to the preview", async ({ page }) => {
  await open(page);
  const link = page.locator("#hero").getByRole("link", { name: "Try it" });
  await expect(link).toBeInViewport(); await link.click(); await expect(page).toHaveURL(/\/$/);
});

test("the sign-up opens from anywhere, says what's wrong and gives the keyboard back", async ({ page }) => {
  await open(page);
  const button = page.getByRole("banner").getByRole("button", { name: "Early access" });
  await button.focus(); await page.keyboard.press("Enter");
  await expect(page.getByLabel(/Leave your email/)).toBeFocused();
  await page.getByLabel(/Leave your email/).fill("nope"); await page.keyboard.press("Enter");
  await expect(page.getByRole("dialog").getByText("doesn't look like an email")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("dialog")).toBeHidden(); await expect(button).toBeFocused();
  // Its small print leads to the removal form.
  await button.click(); await page.getByRole("link", { name: "you can remove your email any time" }).click();
  await expect(page.getByRole("dialog")).toBeHidden(); await expect(page.getByLabel("Remove my email")).toBeInViewport({ timeout: 10_000 });
  // A link can open it, too.
  await page.goto("/early-access#join"); await page.reload(); await expect(page.getByRole("dialog")).toBeVisible();
});

test("when the server can't be reached the sign-up says so and keeps the email", async ({ page }) => {
  await page.route("**/v1/early", (r) => r.abort());
  await page.goto("/early-access"); await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 });
  await page.getByRole("banner").getByRole("button", { name: "Early access" }).click();
  await page.getByLabel(/Leave your email/).fill("asha@example.com"); await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByText("Check your connection and try again")).toBeVisible(); await expect(page.getByLabel(/Leave your email/)).toHaveValue("asha@example.com");
  await expect(page.getByRole("button", { name: "I want early access" })).toBeEnabled();
});

test("removing your email also closes the question that could bring it back", async ({ page }) => {
  const sent: string[] = []; await page.route("**/v1/early**", (r) => { sent.push(`${new URL(r.request().url()).pathname} ${r.request().postData()}`); return r.fulfill({ json: { ok: true } }); });
  await open(page); const button = page.getByRole("banner").getByRole("button", { name: "Early access" });
  await button.click(); await page.getByLabel(/Leave your email/).fill("asha@example.com"); await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByRole("heading", { name: "You're on the list" })).toBeFocused(); await page.keyboard.press("Escape");
  await page.getByLabel("Remove my email").fill("Asha@example.com"); await page.getByRole("button", { name: "Remove it" }).click(); await expect(page.getByText("it's gone now")).toBeVisible();
  await button.click(); await expect(page.getByLabel(/Leave your email/)).toBeVisible(); await expect(page.getByLabel(/Leave your email/)).toHaveValue(""); await expect(page.getByRole("button", { name: "Send my answer" })).toBeHidden();
  expect(sent.map((x) => x.split(" ")[0])).toEqual(["/v1/early", "/v1/early/remove"]);
});

test("the moving page and the sign-up window pass the accessibility rules", async ({ page, browserName }) => {
  test.skip(browserName !== "chromium", "one engine is enough for these rules"); test.setTimeout(120_000);
  await open(page); const check = async () => (await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa"]).analyze()).violations.map((v) => `${v.id}: ${v.nodes.slice(0, 4).map((n) => n.target.join(" ")).join(" | ")}`);
  await to(page, 0.2); await page.waitForTimeout(2500); expect(await check(), "a step").toEqual([]);
  await page.getByRole("banner").getByRole("button", { name: "Early access" }).click(); await page.waitForTimeout(900); expect(await check(), "the window").toEqual([]);
});

test("the full list can be narrowed to one version", async ({ page }) => {
  await open(page);
  const list = page.locator("#everything"); await list.scrollIntoViewIfNeeded();
  const all = await list.locator("li").count(); expect(all).toBeGreaterThan(30);
  await list.getByRole("button", { name: "Android" }).click();
  const some = await list.locator("li:visible").count(); expect(some).toBeGreaterThan(5); expect(some).toBeLessThan(all);
  await expect(page.locator("#shown")).toHaveText(`${some} of ${all}`);
  for (const t of await list.locator("li:visible small").allTextContents()) expect(t).toContain("Android");
  await list.getByRole("button", { name: "Everything" }).click(); await expect(list.locator("li:visible")).toHaveCount(all);
});

test("without motion it is an ordinary page, and the page's own switch is kept", async ({ page, browser }) => {
  test.setTimeout(120_000);
  const still = await (await browser.newContext({ baseURL: "http://localhost:8787", reducedMotion: "reduce" })).newPage(), errors = await open(still);
  await expect(still.locator("html")).toHaveClass(/still/); await expect(still.locator("#hero .still-phone")).toBeVisible();
  await still.locator("#questions").scrollIntoViewIfNeeded(); await still.getByText("What works today?").click(); await expect(still.getByText("neither is in a store yet")).toBeVisible();
  await expect(still.getByRole("button", { name: /Turn motion/ })).toBeHidden(); expect(await sideways(still)).toBeLessThanOrEqual(0); expect(errors).toEqual([]);
  await open(page); test.skip(await isStill(page), "no WebGL here");
  await page.getByRole("button", { name: "Turn motion off" }).click(); await expect(page.locator("html")).toHaveClass(/still/);
  await page.reload(); await expect(page.locator("html")).toHaveClass(/still/);
  await page.getByRole("button", { name: "Turn motion on" }).click(); await expect(page.locator("html")).not.toHaveClass(/still/);
});

test("without scripts or without its pictures the page still opens", async ({ browser, page }) => {
  const plain = await (await browser.newContext({ baseURL: "http://localhost:8787", javaScriptEnabled: false })).newPage();
  await plain.goto("/early-access"); await expect(plain.getByRole("heading", { name: "Add your flight." })).toBeVisible(); await expect(plain.locator(".noscript")).toBeVisible();
  await page.route("**/early/recap.webp", (r) => r.abort()); await page.goto("/early-access");
  await expect(page.locator("html")).toHaveClass(/still/, { timeout: 30_000 }); await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
});

const stops = (page: Page) => page.evaluate(() => (window as unknown as Site).launch.stops()), y = (page: Page) => page.evaluate(() => Math.round(scrollY));
const put = async (page: Page, at: number) => { await page.evaluate((q) => (window as unknown as Site).launch.lenis.scrollTo(q, { immediate: true }), at); await page.waitForTimeout(500); };
/** One turn of the wheel, and the wait until the page has answered it: a test browser that draws the 3D phone without a graphics card can take a second. */
const turn = async (page: Page, by: number) => { const was = await y(page); await page.mouse.wheel(0, by); await page.waitForFunction((w) => Math.abs(scrollY - w) > 1, was, { timeout: 15_000 }).catch(() => undefined); };
/** Waits until the page has been still for a while, and says where it is. */
async function rest(page: Page): Promise<number> { let a = -1, same = 0; for (let i = 0; i < 120 && same < 16; i++) { const b = await y(page); same = Math.abs(a - b) < 1 ? same + 1 : 0; a = b; await page.waitForTimeout(100); } return a; }

test("the hold is gentle with a wheel, a trackpad and keys", async ({ page, isMobile }) => {
  test.skip(!!isMobile, "a phone has no wheel"); test.setTimeout(240_000);
  await page.setViewportSize({ width: 1000, height: 640 }); await open(page); test.skip(await isStill(page), "no WebGL here");
  const [, one, two, three, end] = await stops(page) as [number, number, number, number, number], h = page.viewportSize()!.height;
  await page.mouse.move(400, 300);
  // Stopping just short of a scene, from above or from below: it eases into place.
  await put(page, one - h * 0.4); await turn(page, Math.round(h * 0.28)); expect(Math.abs(await rest(page) - one), "wheel down").toBeLessThan(5);
  await put(page, two + h * 0.4); await turn(page, -Math.round(h * 0.28)); expect(Math.abs(await rest(page) - two), "wheel up").toBeLessThan(5);
  await put(page, end - h * 0.4); await turn(page, Math.round(h * 0.28)); expect(Math.abs(await rest(page) - end), "the ending").toBeLessThan(5);
  // Stopping between scenes: it stays where you stopped.
  const between = Math.round((one + two) / 2); await put(page, between - 200); await turn(page, 200); expect(Math.abs(await rest(page) - between), "between scenes").toBeLessThan(6);
});

test("the white part is never pulled, and a fast wheel goes straight through", async ({ page, isMobile }) => {
  test.skip(!!isMobile, "a phone has no wheel"); test.setTimeout(240_000);
  await page.setViewportSize({ width: 1000, height: 640 }); await open(page); test.skip(await isStill(page), "no WebGL here");
  const [, one, , three, end] = await stops(page) as [number, number, number, number, number], h = page.viewportSize()!.height;
  await page.mouse.move(400, 300);
  // The white part is never pulled.
  const white = await page.evaluate(() => document.querySelector(".figures")!.getBoundingClientRect().top + scrollY); await put(page, white - 150); await turn(page, 150); expect(Math.abs(await rest(page) - white), "the white part").toBeLessThan(6);
  // A trackpad's stream of small steps never runs backwards, and isn't held at a scene.
  await put(page, one - h * 0.5); const seen: number[] = []; for (let i = 0; i < 70; i++) { await page.mouse.wheel(0, 14); seen.push(await y(page)); await page.waitForTimeout(12); }
  expect(seen.every((v, i) => i === 0 || v >= seen[i - 1]! - 1), "never backwards").toBe(true); expect(seen.at(-1)!, "through the scene").toBeGreaterThan(one + h * 0.2);
  // A fast wheel goes straight through every scene, both ways.
  await put(page, 0); for (let i = 0; i < 24; i++) await page.mouse.wheel(0, Math.ceil((three + h * 0.6) / 24)); expect(await rest(page), "fast down").toBeGreaterThan(three + h * 0.4);
  for (let i = 0; i < 24; i++) await page.mouse.wheel(0, -Math.ceil((three + h) / 24)); expect(await rest(page), "fast up").toBeLessThan(5);
  // Keys and the markers go where they were sent, and nothing pulls afterwards.
  await put(page, one + h * 0.1); await page.keyboard.press("ArrowDown"); const key = await rest(page); await page.waitForTimeout(500); expect(Math.abs(await y(page) - key), "after a key").toBeLessThan(3); expect(key).toBeGreaterThan(one + h * 0.1 - 1);
  await page.getByRole("button", { name: /^Step 3/ }).click(); expect(Math.abs(await rest(page) - three), "a marker").toBeLessThan(4);
  await page.keyboard.press("End"); expect(await rest(page)).toBeGreaterThan(end);
});

test("on a phone the hold is lighter", async ({ page, browserName, isMobile }) => {
  test.skip(!isMobile || browserName !== "chromium", "touches are sent through Chromium"); test.setTimeout(120_000);
  await open(page); test.skip(await isStill(page), "no WebGL here");
  const [, one, two] = await stops(page) as [number, number, number], h = page.viewportSize()!.height, cdp = await page.context().newCDPSession(page);
  // A finger: down, across in small moves, and a short rest before it lifts, unless it's a flick.
  const swipe = async (d: number, flick = false) => { const x = 150, from = Math.round(h * 0.8), at = (yy: number) => ({ touchPoints: [{ x, y: yy }] }); await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", ...at(from) }); const n = flick ? 5 : 20; for (let i = 1; i <= n; i++) { await cdp.send("Input.dispatchTouchEvent", { type: "touchMove", ...at(Math.round(from - (d * i) / n)) }); await page.waitForTimeout(flick ? 8 : 16); } if (!flick) await page.waitForTimeout(200); await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] }); };
  await put(page, one - h * 0.3); await swipe(Math.round(h * 0.27)); expect(Math.abs(await rest(page) - one), "close: eases in").toBeLessThan(6);
  await put(page, one - h * 0.5); await swipe(Math.round(h * 0.3)); expect(await rest(page), "not close: stays").toBeLessThan(one - h * 0.12);
  await put(page, one - h * 0.3); await swipe(Math.round(h * 0.5), true); await swipe(Math.round(h * 0.5), true); expect(await rest(page), "a firm swipe goes through").toBeGreaterThan(one + h * 0.3); expect(two).toBeGreaterThan(one + h);
});
