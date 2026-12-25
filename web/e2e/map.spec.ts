// The detailed map beside the globe: the switch, what it keeps, moving about, and what happens without its files.
import { expect, test, type Page } from "@playwright/test";

// The service worker would answer for the files these tests watch and withhold.
test.use({ serviceWorkers: "block" });

/** How many different colours the map's own canvas shows: a blank map has one or two. */
const colours = (page: Page) => page.locator(".rmap canvas").first().evaluate((c: HTMLCanvasElement) => { const d = c.getContext("2d")!.getImageData(0, 0, c.width, c.height).data, s = new Set<number>(); for (let i = 0; i < d.length; i += 1600) s.add((d[i]! << 16) | (d[i + 1]! << 8) | d[i + 2]!); return s.size; });
const open = (page: Page) => page.getByRole("button", { name: "Show the detailed map" }).click();

test("switches a flight's globe to the detailed map and back, and remembers it", async ({ page, browserName }) => {
  test.slow(browserName === "webkit", "WebKit draws the globe in software here");
  const asked: string[] = [];
  page.on("request", (r) => { if (r.url().includes("/data/map/")) asked.push(new URL(r.url()).pathname); });
  await page.goto("/");
  await page.getByRole("link", { name: /VL 12/ }).first().click();
  await expect(page).toHaveURL(/\/flights\//);
  const flight = page.url();
  await open(page);
  await expect(page.getByRole("application", { name: /^Detailed map/ })).toBeVisible();
  await expect.poll(() => colours(page)).toBeGreaterThan(12);
  expect(page.url()).toBe(flight);
  expect(asked.some((x) => /^\/data\/map\/[0246]\/\d+-\d+\.json$/.test(x))).toBe(true);
  await page.reload();
  await expect(page.getByRole("application", { name: /^Detailed map/ })).toBeVisible();
  await page.getByRole("button", { name: "Show the globe" }).click();
  await expect(page.getByRole("application", { name: /^Globe/ })).toBeVisible();
});

test("moves and zooms with the keyboard and the pointer, asking for closer tiles", async ({ page, browserName }, info) => {
  test.slow(browserName === "webkit", "WebKit draws the map in software here");
  const asked = new Set<string>();
  page.on("request", (r) => { const m = /\/data\/map\/(\d)\//.exec(r.url()); if (m) asked.add(m[1]!); });
  await page.goto("/");
  // Over India, since open sea has no tiles to ask for.
  await page.getByRole("link", { name: /CB 515/ }).first().click();
  await open(page);
  const map = page.getByRole("application", { name: /^Detailed map/ });
  await map.focus();
  for (let i = 0; i < 7; i++) await page.keyboard.press("+");
  await expect.poll(() => [...asked]).toContain("6");
  const box = (await map.boundingBox())!, x = box.x + box.width * 0.75, y = box.y + Math.min(box.height, 300) / 2;
  const before = await colours(page);
  expect(before).toBeGreaterThan(4);
  // Time from asking for a frame to having it, while a hand drags the map.
  const slow = await page.evaluate(async ({ x, y }) => {
    const el = document.querySelector(".rmap-top")!, send = (type: string, dx: number) => el.dispatchEvent(new PointerEvent(type, { bubbles: true, pointerId: 1, pointerType: "mouse", button: 0, clientX: x + dx, clientY: y }));
    const times: number[] = []; let last = performance.now();
    send("pointerdown", 0);
    for (let i = 1; i <= 30; i++) { send("pointermove", -i * 6); await new Promise(requestAnimationFrame); const t = performance.now(); times.push(t - last); last = t; }
    send("pointerup", -180);
    return times.sort((a, b) => a - b)[Math.floor(times.length / 2)]!;
  }, { x, y });
  console.log(`map frame, ${info.project.name}: ${slow.toFixed(1)} ms`);
  expect(slow).toBeLessThan(400);
});

test("goes back to the globe and says so when the map's files can't be had", async ({ page }) => {
  await page.route("**/data/map/**", (r) => r.abort());
  await page.goto("/");
  await open(page);
  await expect(page.getByText(/detailed map couldn't load/)).toBeVisible();
  await expect(page.getByRole("application", { name: /^Globe/ })).toBeVisible();
});
