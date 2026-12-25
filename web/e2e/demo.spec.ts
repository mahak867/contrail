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
