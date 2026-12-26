// The detailed map beside the globe: the switch, what it keeps, moving about, and what happens without its files.
import { expect, test, type Page } from "@playwright/test";

// The service worker would answer for the files these tests watch and withhold.
test.use({ serviceWorkers: "block" });

/** How many different colours the map's own canvas shows: a blank map has one or two. */
const colours = (page: Page) => page.locator(".rmap canvas").first().evaluate((c: HTMLCanvasElement) => { const d = c.getContext("2d")!.getImageData(0, 0, c.width, c.height).data, s = new Set<number>(); for (let i = 0; i < d.length; i += 1600) s.add((d[i]! << 16) | (d[i + 1]! << 8) | d[i + 2]!); return s.size; });
const pick = (page: Page, kind: "Globe" | "Map" | "Satellite") => page.getByRole("radiogroup", { name: "Kind of map" }).getByRole("radio", { name: kind }).click();
const open = (page: Page) => pick(page, "Map");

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
  // The night alone gives a map many colours, before its tiles are asked for.
  await expect.poll(() => asked.some((x) => /^\/data\/map\/[0246]\/\d+-\d+\.json$/.test(x))).toBe(true);
  await page.reload();
  await expect(page.getByRole("application", { name: /^Detailed map/ })).toBeVisible();
  await pick(page, "Globe");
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
  // Real browsers have a graphics card; this only catches a map that has become far slower.
  expect(slow).toBeLessThan(browserName === "webkit" ? 1_500 : 400);
});

test("goes back to the globe and says so when the map's files can't be had", async ({ page }) => {
  await page.route("**/data/map/**", (r) => r.abort());
  await page.goto("/");
  await open(page);
  await expect(page.getByText(/detailed map couldn't load/)).toBeVisible();
  await expect(page.getByRole("application", { name: /^Globe/ })).toBeVisible();
});

/** Stands in for the browser's own question, which test browsers answer in their own ways. */
const locate = (page: Page, answer: { lat: number; lon: number } | "no") => page.addInitScript((a) => {
  const w = window as unknown as { asked: number }; w.asked = 0;
  Object.defineProperty(navigator, "geolocation", { value: { getCurrentPosition: (yes: (p: unknown) => void, no: (e: unknown) => void) => { w.asked++; setTimeout(() => (a === "no" ? no({ code: 1 }) : yes({ coords: { latitude: a.lat, longitude: a.lon, accuracy: 900 } })), 50); } } });
}, answer);
const asked = (page: Page) => page.evaluate(() => (window as unknown as { asked: number }).asked);
/** Whether this test browser can draw the satellite globe at all: some run without WebGL. */
const canDraw = (page: Page) => page.evaluate(() => Boolean(document.createElement("canvas").getContext("webgl2")));

test("satellite loads its pictures only when opened, turns, and stops when someone takes hold of it", async ({ page, browserName }) => {
  test.slow(browserName === "webkit", "WebKit draws in software here");
  const pictures: string[] = [];
  page.on("request", (r) => { if (r.url().includes("/data/satellite/")) pictures.push(r.url()); });
  await page.goto("/");
  await expect(page.getByRole("application", { name: /^Globe/ })).toBeVisible();
  expect(pictures).toEqual([]);
  await pick(page, "Satellite");
  if (!(await canDraw(page))) { await expect(page.getByText(/can't show the satellite view/)).toBeVisible(); await expect(page.getByRole("application", { name: /^Globe/ })).toBeVisible(); return; }
  await expect.poll(() => pictures.some((x) => x.includes("/base."))).toBe(true);
  // The lights at night come too, once the Earth itself is there.
  await expect.poll(() => pictures.some((x) => x.includes("/lights."))).toBe(true);
  const map = page.getByRole("application", { name: /^Satellite globe/ });
  await expect(page.getByRole("button", { name: "Stop the globe turning" })).toBeVisible();
  await map.focus(); await page.keyboard.press("ArrowLeft");
  await expect(page.getByRole("button", { name: "Turn the globe slowly" })).toBeVisible();
});

test("the Earth has a dark side with lights and a bright side, by the clock", async ({ page, browserName }) => {
  test.slow(browserName === "webkit", "WebKit draws in software here");
  await page.emulateMedia({ reducedMotion: "reduce" });
  await page.goto("/");
  test.skip(!(await canDraw(page)), "this test browser has no WebGL 2");
  /** The middle of the globe as drawn on the page: how bright it is on average, and how much of it glows like a lamp. */
  const look = async (time: string) => {
    await page.clock.setFixedTime(`2026-12-25T${time}:00Z`);
    const lamps = page.waitForResponse((r) => r.url().includes("/lights."));
    await page.goto("/");
    await page.getByRole("radio", { name: "Satellite" }).click();
    await lamps;
    await page.waitForTimeout(2500);
    const box = (await page.locator(".rmap-sat canvas").first().boundingBox())!;
    const shot = await page.screenshot({ clip: { x: box.x + box.width * 0.4, y: box.y + box.height * 0.25, width: box.width * 0.3, height: box.height * 0.3 } });
    return page.evaluate(async (b64) => {
      const i = await createImageBitmap(new Blob([Uint8Array.from(atob(b64), (x) => x.charCodeAt(0))])), c = document.createElement("canvas"); c.width = i.width; c.height = i.height;
      const g = c.getContext("2d")!; g.drawImage(i, 0, 0);
      const d = g.getImageData(0, 0, i.width, i.height).data; let sum = 0, warm = 0;
      for (let n = 0; n < d.length; n += 4) { sum += d[n]! + d[n + 1]! + d[n + 2]!; if (d[n]! > 120 && d[n]! > d[n + 2]! * 1.35) warm++; }
      return { light: (sum / d.length) * (4 / 3), lamps: (warm / d.length) * 4 };
    }, shot.toString("base64"));
  };
  const noon = await look("06:30"), midnight = await look("18:30");
  expect(noon.light).toBeGreaterThan(midnight.light * 1.6);
  // Lit, but only here and there.
  expect(midnight.lamps).toBeGreaterThan(0.002); expect(midnight.lamps).toBeLessThan(0.3);
});

test("shows where someone is only when they ask, names the country, and keeps it to itself", async ({ page, browserName }) => {
  test.slow(browserName === "webkit", "WebKit draws in software here");
  await locate(page, { lat: 13.05, lon: 80.2 });
  const sent: string[] = [];
  page.on("request", (r) => sent.push(r.url() + (r.postData() ?? "")));
  await page.goto("/");
  await pick(page, "Satellite");
  if (!(await canDraw(page))) return;
  await expect(page.getByText("Stays on this device")).toBeVisible();
  expect(await asked(page)).toBe(0);
  await page.getByRole("button", { name: "Show where I am" }).click();
  await expect(page.getByText("You're in India")).toBeVisible();
  expect(await asked(page)).toBe(1);
  expect(sent.filter((x) => /13\.05|80\.2(?!\d)/.test(x))).toEqual([]);
  expect(await page.evaluate(() => JSON.stringify(localStorage))).not.toMatch(/13\.05/);
  await page.getByRole("button", { name: "Hide my location" }).click();
  await expect(page.getByRole("button", { name: "Show where I am" })).toBeVisible();
});

test("says so when location is refused, and the globe goes on", async ({ page, browserName }) => {
  test.slow(browserName === "webkit", "WebKit draws in software here");
  await locate(page, "no");
  await page.goto("/");
  await pick(page, "Satellite");
  if (!(await canDraw(page))) return;
  await page.getByRole("button", { name: "Show where I am" }).click();
  await expect(page.getByText(/Location is off for this site/)).toBeVisible();
  await expect(page.getByRole("button", { name: "Try again" })).toBeVisible();
  await expect(page.getByRole("application", { name: /^Satellite globe/ })).toBeVisible();
});
