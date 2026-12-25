// The demo of the next launch page (web/demo), which isn't part of the site: it starts, tells its story and says that sign-up is off.
import { expect, test, type Page } from "@playwright/test";

async function open(page: Page): Promise<string[]> {
  const errors: string[] = []; page.on("pageerror", (e) => errors.push(e.message)); page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
  await page.route("http://demo.localhost/**", (r) => r.fulfill({ path: `demo/${new URL(r.request().url()).pathname.slice(1) || "index.html"}` }));
  await page.goto("http://demo.localhost/"); await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 });
  return errors;
}
const to = (page: Page, p: number) => page.evaluate((q) => { const d = document.querySelector<HTMLElement>("#dark")!; (window as unknown as { demo: { lenis: { scrollTo(y: number, o: object): void } } }).demo.lenis.scrollTo(q * (d.offsetHeight - innerHeight), { immediate: true }); }, p);

test("the demo runs through its steps with the 3D phone", async ({ page }) => {
  test.setTimeout(120_000);
  const errors = await open(page);
  if (await page.locator("html.still").count()) { test.info().annotations.push({ type: "note", description: "no WebGL here: the ordinary page" }); await expect(page.getByRole("heading", { name: "Follow it gate to gate." })).toBeVisible(); return; }
  for (const [p, name] of [[0.2, "Add your flight."], [0.45, "Follow it gate to gate."], [0.62, "Keep all of it."]] as const) { await to(page, p); await expect(page.locator(".step.in h2")).toContainText(name, { timeout: 15_000 }); }
  await to(page, 1); await expect(page.locator(".band p")).toHaveClass(/in/, { timeout: 15_000 });
  await page.getByRole("banner").getByRole("button", { name: "Early access" }).click(); await expect(page.getByRole("dialog")).toContainText("Sign-up is off in this demo");
  await page.keyboard.press("Escape"); await expect(page.getByRole("dialog")).toBeHidden();
  expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(0);
  expect(errors).toEqual([]);
});

test("without motion the demo is an ordinary page", async ({ browser }) => {
  const page = await (await browser.newContext({ reducedMotion: "reduce" })).newPage(), errors = await open(page);
  await expect(page.locator("html")).toHaveClass(/still/); await expect(page.locator("#hero .still-phone")).toBeVisible();
  await page.locator("#questions").scrollIntoViewIfNeeded(); await page.getByText("What works today?").click(); await expect(page.getByText("neither is in a store yet")).toBeVisible();
  expect(errors).toEqual([]);
});

type Demo = { demo: { lenis: { scrollTo(y: number, o: object): void }; stops(): number[] } };
const stops = (page: Page) => page.evaluate(() => (window as unknown as Demo).demo.stops()), y = (page: Page) => page.evaluate(() => Math.round(scrollY));
const put = async (page: Page, at: number) => { await page.evaluate((q) => (window as unknown as Demo).demo.lenis.scrollTo(q, { immediate: true }), at); await page.waitForTimeout(500); };
/** Waits until the page has been still for a while, and says where it is. */
async function rest(page: Page): Promise<number> { let a = -1, same = 0; for (let i = 0; i < 120 && same < 16; i++) { const b = await y(page); same = Math.abs(a - b) < 1 ? same + 1 : 0; a = b; await page.waitForTimeout(100); } return a; }

test("the hold is gentle with a wheel, a trackpad and keys", async ({ page, isMobile }) => {
  test.skip(!!isMobile, "a phone has no wheel"); test.setTimeout(150_000);
  await open(page); test.skip(await page.locator("html.still").count() > 0, "no WebGL here");
  const [, one, two, three, end] = await stops(page) as [number, number, number, number, number], h = page.viewportSize()!.height;
  await page.mouse.move(400, 300);
  // Stopping just short of a scene, from above or from below: it eases into place.
  await put(page, one - h * 0.4); await page.mouse.wheel(0, Math.round(h * 0.28)); expect(Math.abs(await rest(page) - one), "wheel down").toBeLessThan(5);
  await put(page, two + h * 0.4); await page.mouse.wheel(0, -Math.round(h * 0.28)); expect(Math.abs(await rest(page) - two), "wheel up").toBeLessThan(5);
  await put(page, end - h * 0.4); await page.mouse.wheel(0, Math.round(h * 0.28)); expect(Math.abs(await rest(page) - end), "the ending").toBeLessThan(5);
  // Stopping between scenes: it stays where you stopped.
  const between = Math.round((one + two) / 2); await put(page, between - 200); await page.mouse.wheel(0, 200); expect(Math.abs(await rest(page) - between), "between scenes").toBeLessThan(6);
  // The white part is never pulled.
  const white = await page.evaluate(() => document.querySelector(".figures")!.getBoundingClientRect().top + scrollY); await put(page, white - 150); await page.mouse.wheel(0, 150); expect(Math.abs(await rest(page) - white), "the white part").toBeLessThan(6);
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
  await open(page); test.skip(await page.locator("html.still").count() > 0, "no WebGL here");
  const [, one, two] = await stops(page) as [number, number, number], h = page.viewportSize()!.height, cdp = await page.context().newCDPSession(page);
  // A finger: down, across in small moves, and a short rest before it lifts, unless it's a flick.
  const swipe = async (d: number, flick = false) => { const x = 150, from = Math.round(h * 0.8), at = (yy: number) => ({ touchPoints: [{ x, y: yy }] }); await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", ...at(from) }); const n = flick ? 5 : 20; for (let i = 1; i <= n; i++) { await cdp.send("Input.dispatchTouchEvent", { type: "touchMove", ...at(Math.round(from - (d * i) / n)) }); await page.waitForTimeout(flick ? 8 : 16); } if (!flick) await page.waitForTimeout(200); await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] }); };
  await put(page, one - h * 0.3); await swipe(Math.round(h * 0.27)); expect(Math.abs(await rest(page) - one), "close: eases in").toBeLessThan(6);
  await put(page, one - h * 0.5); await swipe(Math.round(h * 0.3)); expect(await rest(page), "not close: stays").toBeLessThan(one - h * 0.12);
  await put(page, one - h * 0.3); await swipe(Math.round(h * 0.5), true); await swipe(Math.round(h * 0.5), true); expect(await rest(page), "a firm swipe goes through").toBeGreaterThan(one + h * 0.3); expect(two).toBeGreaterThan(one + h);
});
