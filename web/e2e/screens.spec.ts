// Pictures of every screen at phone and computer size, light and dark, into web/screens. Sample trips and made-up posts.
import { expect, test, type Page } from "@playwright/test";
import { stubFeed } from "./stub";

const only = process.env.SHOTS ? new RegExp(process.env.SHOTS) : /./;
const PLAN = { enabled: true, plan: "free", features: [], state: "none", source: null, period: null, expiresAt: null, renews: false, offlineUntil: null, badge: false, test: true };
type Shot = [name: string, path: string, act?: (p: Page) => Promise<unknown>];
const SHOTS: Shot[] = [
  ["01-flights", "/"],
  ["02-flight", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await p.waitForTimeout(1600); }],
  ["03-boarding", "/", async (p) => { await p.getByRole("link", { name: /HY 431/ }).first().click(); await p.waitForTimeout(1600); }],
  ["04-add", "/?add=1", async (p) => { const d = p.getByRole("dialog"); await d.getByLabel("Flight number").fill("AI 302"); await d.getByRole("combobox", { name: "From" }).fill("del"); }],
  ["05-feed", "/feed"], ["06-post", "/feed/POST"], ["07-profile", "/people/PROFILE"], ["08-activity", "/activity"],
  ["09-new-post", "/feed?compose=1"],
  ["10-sky", "/sky"], ["11-passport", "/passport"], ["12-settings", "/settings"], ["13-connect", "/link"], ["14-premium", "/premium"],
  ["16-early", "/early-access"],
  ["17-early-joined", "/early-access", async (p) => { await p.getByLabel(/Leave your email/).fill("asha@example.com"); await p.getByRole("button", { name: "I want early access" }).click(); await p.getByLabel(/100 to/).check(); }],
  ["18-early-list", "/early-access-list", async (p) => {
    const people = Array.from({ length: 8 }, (_, i) => ({ email: `person${i + 1}@example.com`, price: ["mid", "low", null, "free"][i % 4], currency: i % 4 < 2 ? (i % 3 ? "INR" : "USD") : null, joinedAt: 1798000000 - i * 5400 }));
    await p.route("**/v1/early/list", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify({ count: 41, answers: [{ price: "mid", currency: "INR", people: 14 }, { price: "mid", currency: "USD", people: 5 }, { price: "low", currency: "INR", people: 9 }, { price: "free", currency: null, people: 7 }, { price: null, currency: null, people: 6 }], people }) }));
    await p.getByLabel("Your list key").fill("x"); await p.getByRole("button", { name: "Open the list" }).click(); await p.getByText("want early access").waitFor();
  }],
  ["20-map", "/", async (p) => { await p.getByRole("radio", { name: "Map" }).click(); await p.waitForTimeout(1500); }],
  ["21-map-flight", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await p.getByRole("radio", { name: "Map" }).click(); await p.waitForTimeout(1800); }],
  ["22-map-close", "/", async (p) => { await p.getByRole("link", { name: /HY 702/ }).first().click(); await p.getByRole("radio", { name: "Map" }).click(); await p.locator(".rmap-top").focus(); await p.keyboard.press("+"); await p.keyboard.press("+"); await p.waitForTimeout(2200); }],
  ["23-satellite", "/", async (p) => { await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(4000); }],
  ["24-satellite-me", "/", async (p) => { await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); await p.getByRole("button", { name: "Show where I am" }).click(); await p.waitForTimeout(5000); }],
  ["25-satellite-refused", "/", async (p) => { await p.evaluate(() => Object.defineProperty(navigator, "geolocation", { value: { getCurrentPosition: (_: unknown, no: (e: unknown) => void) => no({ code: 1 }) } })); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); await p.getByRole("button", { name: "Show where I am" }).click(); await p.waitForTimeout(1500); }],
  // The same view a while apart, to show that it turns.
  ["27-turning-a", "/", async (p) => { await p.emulateMedia({ reducedMotion: "no-preference" }); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); }],
  ["28-turning-b", "/", async (p) => { await p.emulateMedia({ reducedMotion: "no-preference" }); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(16_000); }],
  ["26-satellite-flight", "/", async (p) => { await p.getByRole("link", { name: /CB 515/ }).first().click(); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(5000); }],
  // The picture that shows beside a shared link: saved as web/public/early/share.jpg.
  ["19-early-share", "/early-access", async (p) => { await p.setViewportSize({ width: 1200, height: 630 }); }],
  ["15-empty", "/", async (p) => { await p.evaluate(() => localStorage.setItem("contrail.settings", JSON.stringify({ samplesHidden: true }))); await p.reload(); await p.waitForTimeout(600); }],
];
const SIZES = { phone: { width: 390, height: 844, scale: 2, touch: true }, computer: { width: 1440, height: 900, scale: 1, touch: false } } as const;

for (const [size, s] of Object.entries(SIZES)) for (const scheme of ["light", "dark"] as const) for (const [name, path, act] of SHOTS) {
  const file = `${name}-${size}-${scheme}`;
  if (!only.test(file)) continue;
  test(file, async ({ browser }) => {
    const c = await browser.newContext({ baseURL: "http://localhost:8787", viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.scale, hasTouch: s.touch, isMobile: s.touch, colorScheme: scheme, reducedMotion: "reduce", locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block", permissions: ["geolocation"], geolocation: { latitude: 13.05, longitude: 80.2, accuracy: 900 } });
    const p = await c.newPage(), ids = await stubFeed(p, true, name === "14-premium" ? PLAN : undefined);
    await p.addInitScript(() => { if (!localStorage.getItem("contrail.settings")) localStorage.setItem("contrail.settings", JSON.stringify({ feedRules: 1 })); });
    await p.goto(path.replace("POST", ids.post).replace("PROFILE", ids.profile));
    await expect(p.locator("main h1").first()).toBeAttached();
    await p.waitForTimeout(1500);
    if (act) await act(p);
    await p.waitForFunction(() => [...document.images].filter((i) => { const b = i.getBoundingClientRect(); return b.width > 1 && b.top < innerHeight && b.bottom > 0; }).every((i) => i.complete && i.naturalWidth > 0));
    await p.waitForTimeout(900);
    // What a person sees; SHOTS_FULL=1 takes the whole page.
    const full = Boolean(process.env.SHOTS_FULL) || /^1[678]-early/.test(name);
    await p.screenshot({ path: `screens/${file}.jpg`, type: "jpeg", quality: 78, fullPage: full });
    await c.close();
  });
}

// The launch page's scenes at the moments that matter, with motion on.
const MOMENTS: [string, number][] = [["window", 0], ["window", 0.75], ["logbook", 0.12], ["logbook", 0.5], ["logbook", 0.95], ["close", 0.06], ["close", 0.22], ["close", 0.4], ["close", 0.6], ["close", 0.74], ["close", 0.95]];
const LAUNCH = { ...SIZES, small: { width: 393, height: 659, scale: 2, touch: true }, laptop: { width: 1366, height: 641, scale: 1, touch: false } };
for (const [size, s] of Object.entries(LAUNCH)) if (only.test(`21-launch-${size}`)) test(`21-launch-${size}`, async ({ browser }) => {
  test.setTimeout(120_000);
  const p = await (await browser.newContext({ baseURL: "http://localhost:8787", viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.touch ? 1.5 : 1, hasTouch: s.touch, isMobile: s.touch, locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block" })).newPage();
  await p.goto("/early-access"); await p.waitForTimeout(2000);
  for (const [i, [name, at]] of MOMENTS.entries()) {
    await p.evaluate(([n, q]) => { const e = document.querySelector<HTMLElement>(`[data-scene="${n}"]`)!; scrollTo(0, e.getBoundingClientRect().top + scrollY + (e.offsetHeight - innerHeight) * (q as number)); }, [name, at] as const);
    await p.waitForTimeout(1100);
    await p.screenshot({ path: `screens/21-launch-${size}-${String(i).padStart(2, "0")}-${name}.jpg`, type: "jpeg", quality: 72 });
  }
  for (const id of ["everything", "your-email"]) { await p.evaluate((q) => document.getElementById(q)!.scrollIntoView(), id); await p.waitForTimeout(500); await p.screenshot({ path: `screens/21-launch-${size}-3-${id}.jpg`, type: "jpeg", quality: 72 }); }
  console.log(`FLAT ${size}: ${await p.evaluate(() => [...document.querySelectorAll<HTMLElement>(".scene.flat")].map((e) => e.dataset.scene).join(",") || "none")}`);
});

// The launch page from top to bottom, frame by frame, for a short recording. Only when asked for: SHOTS=22-film.
for (const [size, s] of Object.entries({ computer: { width: 1280, height: 720, touch: false }, phone: { width: 390, height: 844, touch: true } })) if (process.env.SHOTS?.includes("22-film")) test(`22-film-${size}`, async ({ browser }) => {
  test.setTimeout(400_000);
  const p = await (await browser.newContext({ baseURL: "http://localhost:8787", viewport: { width: s.width, height: s.height }, deviceScaleFactor: 1, hasTouch: s.touch, isMobile: s.touch, locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block" })).newPage();
  await p.goto("/early-access"); await p.waitForTimeout(2000);
  const end = await p.evaluate(() => document.documentElement.scrollHeight - innerHeight), frames = 420;
  for (let i = 0; i <= frames; i++) {
    await p.evaluate((y) => new Promise((done) => { scrollTo(0, y); requestAnimationFrame(() => requestAnimationFrame(done)); }), (end * i) / frames);
    await p.screenshot({ path: `screens/22-film-${size}-${String(i).padStart(3, "0")}.jpg`, type: "jpeg", quality: 60 });
  }
});

// The demo of the next launch page (web/demo): not part of the site, served to the test from its folder.
const DEMO: [string, number | string][] = [["load", -1], ["open", 0], ["one", 0.2], ["two-a", 0.45], ["two-b", 0.54], ["three", 0.7], ["front", 0.9], ["band", 1], ["claims", ".claims"], ["inside", ".cards"], ["figures", ".figures"], ["views", ".views"], ["faq", ".faq"], ["end", ".closing"], ["foot", "bottom"]];
for (const [size, s] of Object.entries({ computer: { width: 1440, height: 900, scale: 1, touch: false }, laptop: { width: 1366, height: 641, scale: 1, touch: false }, phone: { width: 390, height: 844, scale: 1.5, touch: true }, narrow: { width: 360, height: 640, scale: 1.5, touch: true }, still: { width: 1440, height: 900, scale: 1, touch: false } })) if (only.test(`30-demo-${size}`)) test(`30-demo-${size}`, async ({ browser }) => {
  test.setTimeout(240_000);
  const c = await browser.newContext({ viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.scale, hasTouch: s.touch, isMobile: s.touch, reducedMotion: size === "still" ? "reduce" : "no-preference" }), p = await c.newPage();
  p.on("console", (m) => { if (m.type() !== "log") console.log(`DEMO ${size} ${m.type()}: ${m.text()}`); }); p.on("pageerror", (e) => console.log(`DEMO ${size} error: ${e.message}`));
  await p.route("http://demo.localhost/**", (r) => r.fulfill({ path: `demo/${new URL(r.request().url()).pathname.slice(1) || "index.html"}` }));
  await p.goto("http://demo.localhost/", { waitUntil: "commit" });
  const shot = (n: string, i: number) => p.screenshot({ path: `screens/30-demo-${size}-${String(i).padStart(2, "0")}-${n}.jpg`, type: "jpeg", quality: 76, timeout: 60_000 });
  for (const [i, [n, at]] of DEMO.entries()) {
    if (at === -1) { await p.waitForTimeout(900); await shot(n, i); await p.waitForFunction(() => !document.documentElement.classList.contains("loading"), undefined, { timeout: 90_000 }); await p.waitForTimeout(3500); continue; }
    if (size === "still" && typeof at === "number" && at > 0 && at < 1) continue;
    await p.evaluate((q) => { const d = document.querySelector<HTMLElement>("#dark")!, y = typeof q === "number" ? q * (d.offsetHeight - innerHeight) : q === "bottom" ? document.body.scrollHeight : document.querySelector(q as string)!.getBoundingClientRect().top + scrollY - (q === ".cards" ? innerHeight * 0.1 : 0); const w = window as unknown as { demo?: { lenis: { scrollTo(y: number, o: object): void } } }; if (w.demo) w.demo.lenis.scrollTo(y, { immediate: true }); else scrollTo(0, y); }, at);
    await p.waitForTimeout(3000); await shot(n, i);
  }
  console.log(`DEMO ${size}: ${await p.evaluate(() => `${document.documentElement.scrollWidth - innerWidth} px too wide, ${document.documentElement.className}`)}`);
});
