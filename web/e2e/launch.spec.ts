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
  await expect(page.locator(".scene.flat")).toHaveCount(0);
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

test("how heavy and how smooth", async ({ browser, browserName }, info) => {
  test.setTimeout(150_000);
  test.skip(browserName !== "chromium" || info.project.name !== "chromium", "measured in one engine");
  for (const [who, size, slower] of [["phone, 4x slower processor", { width: 390, height: 844 }, 4], ["computer", { width: 1440, height: 900 }, 1]] as const) {
    const c = await browser.newContext({ baseURL: "http://localhost:8787", viewport: size, deviceScaleFactor: slower > 1 ? 2 : 1, isMobile: slower > 1, hasTouch: slower > 1 }), page = await c.newPage(), cdp = await c.newCDPSession(page);
    let first = 0, all = 0; const sizes = new Map<string, number>();
    await cdp.send("Network.enable");
    cdp.on("Network.responseReceived", (e) => sizes.set(e.requestId, 0)); cdp.on("Network.loadingFinished", (e) => { all += e.encodedDataLength; });
    await page.goto("/early-access", { waitUntil: "networkidle" }); first = all;
    await cdp.send("Emulation.setCPUThrottlingRate", { rate: slower });
    const r = await page.evaluate(async () => {
      const w = window as unknown as { launch: { frames: number[]; world: { cost: number } } }, draws: number[] = [], end = document.documentElement.scrollHeight - innerHeight;
      w.launch.frames.length = 0;
      await new Promise<void>((done) => { let y = 0; const go = () => { y += innerHeight * 0.05; scrollTo(0, y); draws.push(w.launch.world.cost); if (y < end) requestAnimationFrame(go); else done(); }; go(); });
      const sort = (a: number[]) => [...a].sort((x, z) => x - z), f = sort(w.launch.frames), d = sort(draws), at = (a: number[], q: number) => Math.round((a[Math.floor(a.length * q)] ?? 0) * 10) / 10;
      return { frames: f.length, median: at(f, 0.5), p95: at(f, 0.95), over50: f.filter((x) => x > 50).length, drawMedian: at(d, 0.5), drawP95: at(d, 0.95) };
    });
    await page.waitForLoadState("networkidle");
    console.log(`LAUNCH ${who}: first load ${Math.round(first / 1024)} KB, whole page ${Math.round(all / 1024)} KB, ${JSON.stringify(r)}`);
    expect(r.median).toBeLessThan(50); expect(first / 1024).toBeLessThan(900);
    await c.close();
  }
});
