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
  for (const name of ["window", "gate", "logbook", "sky", "aisle", "pocket", "ways", "landing"]) { await through(page, name, 0.5); expect(await pinTop(page, name), name).toBe(0); }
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
  await page.getByRole("button", { name: "Turn motion off" }).click();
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
