// The launch page's scenes: they stick, they move, they never trap or hide anything, and they stay quick.
import { expect, test, type Page } from "@playwright/test";

/** Scrolls to `p` (0 to 1) of the way through a scene and waits for the page to settle there. */
async function through(page: Page, name: string, p: number): Promise<void> {
  await page.evaluate(([n, at]) => { const e = document.querySelector<HTMLElement>(`[data-scene="${n}"]`)!; scrollTo(0, e.getBoundingClientRect().top + scrollY + (e.offsetHeight - innerHeight) * (at as number)); }, [name, p] as const);
  await page.waitForTimeout(500);
}
const pinTop = (page: Page, name: string) => page.evaluate((n) => Math.round(document.querySelector(`[data-scene="${n}"] .pin`)!.getBoundingClientRect().top), name);

test("scenes stick to the screen and scrolling plays them", async ({ page }) => {
  const errors: string[] = []; page.on("pageerror", (e) => errors.push(e.message)); page.on("console", (m) => { if (m.type() === "error") errors.push(m.text()); });
  await page.goto("/early-access");
  await expect(page.locator("html")).toHaveClass(/moving/);
  // Also on a phone with its browser bars showing (393 by 659).
  expect(await page.evaluate(() => [...document.querySelectorAll<HTMLElement>(".scene.flat")].map((e) => e.dataset.scene))).toEqual([]);
  // The view fills the cabin window from the first moment.
  const box = (q: string) => page.evaluate((x) => { const r = document.querySelector(x)!.getBoundingClientRect(); return [r.left, r.top, r.right, r.bottom]; }, q);
  const [glass, sight] = [await box(".pane"), await box(".outside img")];
  expect(sight[0]! <= glass[0]! + 1 && sight[1]! <= glass[1]! + 1 && sight[2]! >= glass[2]! - 1 && sight[3]! >= glass[3]! - 1).toBe(true);
  expect(sight[3]! - sight[1]!, "the whole wing, not a corner of it").toBeLessThan((glass[3]! - glass[1]!) * 1.5);
  for (const name of ["window", "gate", "logbook", "sky", "aisle", "pocket", "ways", "landing"]) { await through(page, name, 0.5); expect(await pinTop(page, name), name).toBe(0); }
  // It keeps up from the very first scroll.
  await page.reload(); await through(page, "window", 0.4);
  await page.waitForTimeout(1000);
  const where = await page.evaluate(async () => ({ p: document.querySelector<HTMLElement>(".s-window .pin")!.style.getPropertyValue("--p"), at: Math.round((scrollY / innerHeight) * 100), alive: await Promise.race([new Promise((r) => requestAnimationFrame(() => r(true))), new Promise((r) => setTimeout(() => r(false), 500))]) }));
  expect(Number(where.p), JSON.stringify(where)).toBeCloseTo(0.4, 1);
  await through(page, "gate", 0.05); await expect(page.locator("#status")).toHaveText("Check-in open");
  await through(page, "gate", 0.95); await expect(page.locator("#status")).toHaveText("Arrived");
  await through(page, "logbook", 0.98); await expect(page.locator("#t-flights")).toHaveText("9"); await expect(page.locator("#t-airports")).toHaveText("9");
  await through(page, "pocket", 0.97); await expect(page.locator("#feats li").last()).toHaveClass(/on/);
  expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
  expect(errors).toEqual([]);
});

test("the sign-up opens from anywhere and gives the keyboard back", async ({ page }) => {
  await page.goto("/early-access");
  await through(page, "sky", 0.5);
  const open = page.getByRole("banner").getByRole("link", { name: "Early access" });
  await open.focus(); await page.keyboard.press("Enter");
  await expect(page.getByLabel(/Leave your email/)).toBeFocused();
  await page.getByLabel(/Leave your email/).fill("nope"); await page.keyboard.press("Enter");
  await expect(page.getByRole("dialog").getByText("doesn't look like an email")).toBeVisible();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("dialog")).toBeHidden(); await expect(open).toBeFocused();
  await expect(page.locator("#join-home #join")).toHaveCount(1);
});

test("with motion off, and where the words don't fit, it is an ordinary page", async ({ page, browser }) => {
  await page.goto("/early-access");
  const tall = await page.evaluate(() => document.documentElement.scrollHeight);
  await page.getByRole("button", { name: "Turn motion off" }).first().click();
  await expect(page.locator("html")).not.toHaveClass(/moving/);
  expect(await page.evaluate(() => document.documentElement.scrollHeight)).toBeLessThan(tall * 0.75);
  await page.reload(); await expect(page.locator("html")).not.toHaveClass(/moving/);
  const still = await (await browser.newContext({ baseURL: "http://localhost:8787", reducedMotion: "reduce" })).newPage();
  await still.goto("/early-access"); await expect(still.locator("#t-flights")).toHaveText("9"); await expect(still.locator("html")).not.toHaveClass(/moving/);
  const small = await (await browser.newContext({ baseURL: "http://localhost:8787", viewport: { width: 740, height: 340 } })).newPage();
  await small.goto("/early-access"); await expect(small.locator("html")).toHaveClass(/moving/);
  await expect(small.locator(".s-gate, .s-pocket").first()).toHaveClass(/flat/);
  expect(await small.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
});

test("a window that gets a little shorter doesn't leave the scenes behind", async ({ page, isMobile }) => {
  test.skip(!!isMobile, "a phone's window keeps its size");
  await page.goto("/early-access");
  const size = page.viewportSize()!; await page.setViewportSize({ width: size.width, height: size.height - 100 });
  await page.waitForTimeout(400);
  await through(page, "logbook", 0.98); await expect(page.locator("#t-flights")).toHaveText("9");
  await through(page, "pocket", 0.97); await expect(page.locator("#feats li").last()).toHaveClass(/on/);
});

test("joining on the first screen asks the next question in the dialog, and closing it keeps your place", async ({ page }) => {
  await page.route("**/v1/early", (r) => r.fulfill({ json: { ok: true } }));
  await page.goto("/early-access");
  await page.getByLabel(/Leave your email/).fill("asha@example.com"); await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByRole("dialog").getByRole("heading", { name: "You're on the list" })).toBeFocused();
  await page.keyboard.press("Escape");
  await expect(page.getByRole("banner").getByRole("link", { name: "Early access" })).toBeFocused();
});

test("every scene fits a small laptop's window and a phone with its bars showing", async ({ page, isMobile }) => {
  test.skip(!!isMobile, "sizes are set here");
  for (const [width, height] of [[1366, 641], [1536, 730], [1280, 720], [1920, 950], [393, 659], [360, 640]] as const) {
    await page.setViewportSize({ width, height }); await page.goto("/early-access"); await page.waitForTimeout(300);
    expect(await page.evaluate(() => [...document.querySelectorAll<HTMLElement>(".scene.flat")].map((e) => e.dataset.scene)), `${width} by ${height}`).toEqual([]);
  }
});
