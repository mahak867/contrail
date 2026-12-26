// Pictures of every screen at phone and computer size, light and dark, into web/screens. Sample trips and made-up posts.
import { expect, test, type Page } from "@playwright/test";
import { stubFeed } from "./stub";

const only = process.env.SHOTS ? new RegExp(process.env.SHOTS) : /./;
const PLAN = { enabled: true, plan: "free", features: [], state: "none", source: null, period: null, expiresAt: null, renews: false, offlineUntil: null, badge: false, test: true };
type Shot = [name: string, path: string, act?: (p: Page) => Promise<unknown>];
/** On a phone an open flight shows its window; the map is behind this button. */
const toMap = async (p: Page) => { const b = p.getByRole("button", { name: "Show the map" }); if (await b.isVisible()) await b.click(); };
const SHOTS: Shot[] = [
  ["01-flights", "/"],
  ["01-globe", "/", async (p) => { await p.getByRole("radio", { name: "Globe" }).click(); await p.waitForTimeout(1200); }],
  ["02-flight", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await p.waitForTimeout(1600); }],
  ["02-flight-map", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await toMap(p); await p.waitForTimeout(1600); }],
  ["02-flight-shade", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await p.getByRole("button", { name: /^Window shade/ }).click(); await p.waitForTimeout(900); }],
  ["02-flight-ahead", "/", async (p) => { await p.getByRole("link", { name: /HY 88/ }).first().click(); await p.waitForTimeout(900); }],
  ["03-pass", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await p.getByRole("button", { name: /^Keepsake pass/ }).click(); for (let i = 0; i < 6; i++) { console.log(`SHOT pass open: ${await p.locator("dialog[open]").count()}, ${await p.evaluate(() => scrollY)}`); await p.waitForTimeout(250); } }],
  ["03-pass-stamped", "/", async (p) => { await p.getByRole("link", { name: /CB 907/ }).first().click(); await p.getByRole("button", { name: /^Keepsake pass/ }).click(); await p.waitForTimeout(1500); }],
  ["03-plane", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); const v = p.getByRole("slider", { name: /in 3D/ }); await v.scrollIntoViewIfNeeded(); await p.locator(".plane-stage.ready").waitFor({ timeout: 40_000 }); await v.evaluate((e) => e.scrollIntoView({ block: "center" })); await p.waitForTimeout(2500); }],
  ["03-boarding", "/", async (p) => { await p.getByRole("link", { name: /HY 431/ }).first().click(); await p.waitForTimeout(1600); }],
  ["04-add", "/?add=1", async (p) => { const d = p.getByRole("dialog"); await d.getByLabel("Flight number").fill("AI 302"); await d.getByRole("combobox", { name: "From" }).fill("del"); }],
  ["05-feed", "/feed"], ["05b-feed-further", "/feed", async (p) => { await p.locator("article").nth(1).scrollIntoViewIfNeeded(); await p.evaluate(() => document.querySelectorAll("article")[2]!.scrollIntoView()); await p.waitForTimeout(1500); }], ["05c-feed-words", "/feed", async (p) => { await p.getByRole("radio", { name: "Everyone" }).click(); await p.waitForTimeout(800); await p.locator("article.words").first().scrollIntoViewIfNeeded(); await p.waitForTimeout(800); }], ["05d-feed-loading", "/feed", async (p) => { await p.route("**/v1/social/feed**", () => undefined); await p.evaluate(() => { localStorage.removeItem("contrail.feed"); sessionStorage.clear(); }); await p.reload(); await p.waitForTimeout(1200); }], ["06-post", "/feed/POST"], ["07-profile", "/people/PROFILE"], ["08-activity", "/activity"],
  ["09-new-post", "/feed?compose=1"],
  ["10-sky", "/sky"], ["11-passport", "/passport"], ["12-settings", "/settings"], ["13-connect", "/link"], ["14-premium", "/premium"],
  ["16-early", "/early-access"],
  ["17-early-joined", "/early-access", async (p) => { await p.getByRole("banner").getByRole("button", { name: "Early access" }).click(); await p.getByLabel(/Leave your email/).fill("asha@example.com"); await p.getByRole("button", { name: "I want early access" }).click(); await p.getByLabel(/100 to/).check(); }],
  ["18-early-list", "/early-access-list", async (p) => {
    const people = Array.from({ length: 8 }, (_, i) => ({ email: `person${i + 1}@example.com`, price: ["mid", "low", null, "free"][i % 4], currency: i % 4 < 2 ? (i % 3 ? "INR" : "USD") : null, joinedAt: 1798000000 - i * 5400 }));
    await p.route("**/v1/early/list", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify({ count: 41, answers: [{ price: "mid", currency: "INR", people: 14 }, { price: "mid", currency: "USD", people: 5 }, { price: "low", currency: "INR", people: 9 }, { price: "free", currency: null, people: 7 }, { price: null, currency: null, people: 6 }], people }) }));
    await p.getByLabel("Your list key").fill("x"); await p.getByRole("button", { name: "Open the list" }).click(); await p.getByText("want early access").waitFor();
  }],
  ["20-map", "/", async (p) => { await p.getByRole("radio", { name: "Map" }).click(); await p.waitForTimeout(1500); }],
  ["21-map-flight", "/", async (p) => { await p.getByRole("link", { name: /VL 12/ }).first().click(); await toMap(p); await p.getByRole("radio", { name: "Map" }).click(); await p.waitForTimeout(1800); }],
  ["22-map-close", "/", async (p) => { await p.getByRole("link", { name: /HY 702/ }).first().click(); await toMap(p); await p.getByRole("radio", { name: "Map" }).click(); await p.locator(".rmap-top").focus(); await p.keyboard.press("+"); await p.keyboard.press("+"); await p.waitForTimeout(2200); }],
  ["23-satellite", "/", async (p) => { await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(4000); }],
  ["24-satellite-me", "/", async (p) => { await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); await p.getByRole("button", { name: "Show where I am" }).click(); await p.waitForTimeout(5000); }],
  ["25-satellite-refused", "/", async (p) => { await p.evaluate(() => Object.defineProperty(navigator, "geolocation", { value: { getCurrentPosition: (_: unknown, no: (e: unknown) => void) => no({ code: 1 }) } })); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); await p.getByRole("button", { name: "Show where I am" }).click(); await p.waitForTimeout(1500); }],
  // The same view a while apart, to show that it turns.
  ["27-turning-a", "/", async (p) => { await p.emulateMedia({ reducedMotion: "no-preference" }); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(1500); }],
  ["28-turning-b", "/", async (p) => { await p.emulateMedia({ reducedMotion: "no-preference" }); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(16_000); }],
  ["26-satellite-flight", "/", async (p) => { await p.getByRole("link", { name: /CB 515/ }).first().click(); await toMap(p); await p.getByRole("radio", { name: "Satellite" }).click(); await p.waitForTimeout(5000); }],
  ["15-empty", "/", async (p) => { await p.evaluate(() => localStorage.setItem("contrail.settings", JSON.stringify({ samplesHidden: true }))); await p.reload(); await p.waitForTimeout(600); }],
];
const SIZES = { phone: { width: 390, height: 844, scale: 2, touch: true }, computer: { width: 1440, height: 900, scale: 1, touch: false } } as const;

for (const [size, s] of Object.entries(SIZES)) for (const scheme of ["light", "dark"] as const) for (const [name, path, act] of SHOTS) {
  const file = `${name}-${size}-${scheme}`;
  if (!only.test(file)) continue;
  test(file, async ({ browser }) => {
    const c = await browser.newContext({ baseURL: "http://localhost:8787", storageState: { cookies: [], origins: [] }, viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.scale, hasTouch: s.touch, isMobile: s.touch, colorScheme: scheme, reducedMotion: "reduce", locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block", permissions: ["geolocation"], geolocation: { latitude: 13.05, longitude: 80.2, accuracy: 900 } });
    const p = await c.newPage(), ids = await stubFeed(p, true, name === "14-premium" ? PLAN : undefined);
    p.on("pageerror", (e) => console.log(`SHOT ${file}: ${e.message}`)); p.on("console", (m) => { if (m.type() === "error" || m.type() === "warning") console.log(`SHOT ${file}: ${m.text().slice(0, 300)}`); }); p.on("framenavigated", (f) => console.log(`SHOT ${file}: at ${f.url()}`));
    await p.addInitScript(() => { if (!localStorage.getItem("contrail.settings")) localStorage.setItem("contrail.settings", JSON.stringify({ feedRules: 1 })); });
    await p.goto(path.replace("POST", ids.post).replace("PROFILE", ids.profile));
    await expect(p.locator("main h1").first()).toBeAttached();
    await p.waitForTimeout(1500);
    if (act) await act(p);
    await p.waitForFunction(() => ![...document.querySelectorAll(".rmap[data-wait]")].some((e) => e.checkVisibility()), undefined, { timeout: 20_000 });
    await p.waitForFunction(() => [...document.images].filter((i) => { const b = i.getBoundingClientRect(); return b.width > 1 && b.top < innerHeight && b.bottom > 0; }).every((i) => i.complete && i.naturalWidth > 0));
    await p.waitForTimeout(900);
    // What a person sees; SHOTS_FULL=1 takes the whole page.
    const full = Boolean(process.env.SHOTS_FULL) || /^1[678]-early/.test(name);
    await p.screenshot({ path: `screens/${file}.jpg`, type: "jpeg", quality: 78, fullPage: full });
    await c.close();
  });
}

// The launch page from top to bottom, at the sizes people have. "share" is the picture that shows beside a shared link:
// saved as web/public/early/share.jpg.
const SCENES: [string, number | string][] = [["load", -1], ["open", 0], ["one", 0.2], ["two-a", 0.45], ["two-b", 0.54], ["three", 0.7], ["front", 0.9], ["band", 1], ["claims", ".claims"], ["inside", ".cards"], ["figures", ".figures"], ["views", ".views"], ["everything", "#everything"], ["soon", "#not-yet"], ["faq", ".faq"], ["mail", "#your-email"], ["end", ".closing"], ["foot", "bottom"], ["join", "join"], ["error", "error"], ["joined", "joined"]];
const LAUNCH = { computer: { width: 1440, height: 900, scale: 1, touch: false }, laptop: { width: 1366, height: 641, scale: 1, touch: false }, tablet: { width: 768, height: 1024, scale: 1, touch: true }, phone: { width: 390, height: 844, scale: 1.5, touch: true }, narrow: { width: 360, height: 640, scale: 1.5, touch: true }, still: { width: 1440, height: 900, scale: 1, touch: false }, stillphone: { width: 390, height: 844, scale: 1.5, touch: true }, share: { width: 1200, height: 630, scale: 1, touch: false } };
for (const [size, s] of Object.entries(LAUNCH)) if (only.test(`30-launch-${size}`)) test(`30-launch-${size}`, async ({ browser }) => {
  test.setTimeout(240_000);
  const c = await browser.newContext({ baseURL: "http://localhost:8787", storageState: { cookies: [], origins: [] }, viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.scale, hasTouch: s.touch, isMobile: s.touch, locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block", reducedMotion: size.startsWith("still") ? "reduce" : "no-preference" }), p = await c.newPage();
  p.on("console", (m) => { if (m.type() !== "log") console.log(`LAUNCH ${size} ${m.type()}: ${m.text()}`); }); p.on("pageerror", (e) => console.log(`LAUNCH ${size} error: ${e.message}`));
  await p.route("**/v1/early", (r) => r.fulfill({ json: { ok: true } }));
  await p.goto("/early-access", { waitUntil: "commit" });
  const shot = (n: string, i: number) => p.screenshot({ path: `screens/30-launch-${size}-${String(i).padStart(2, "0")}-${n}.jpg`, type: "jpeg", quality: 76, timeout: 60_000 });
  for (const [i, [n, at]] of SCENES.entries()) {
    if (at === -1) { await p.waitForTimeout(900); if (size !== "share") await shot(n, i); await p.waitForFunction(() => !document.documentElement.classList.contains("loading"), undefined, { timeout: 90_000 }); await p.waitForTimeout(3500); continue; }
    if (size.startsWith("still") && typeof at === "number" && at > 0 && at < 1) continue;
    if (at === "join") { await p.getByRole("banner").getByRole("button", { name: "Early access" }).click(); await p.waitForTimeout(900); await shot(n, i); continue; }
    if (at === "error") { await p.getByLabel(/Leave your email/).fill("asha@"); await p.getByRole("button", { name: "I want early access" }).click(); await p.waitForTimeout(400); await shot(n, i); continue; }
    if (at === "joined") { await p.getByLabel(/Leave your email/).fill("asha@example.com"); await p.getByRole("button", { name: "I want early access" }).click(); await p.getByLabel(/100 to/).check(); await p.waitForTimeout(500); await shot(n, i); continue; }
    await p.evaluate((q) => { const d = document.querySelector<HTMLElement>("#dark")!, y = typeof q === "number" ? q * (d.offsetHeight - innerHeight) : q === "bottom" ? document.body.scrollHeight : document.querySelector(q as string)!.getBoundingClientRect().top + scrollY - (q === ".cards" ? innerHeight * 0.1 : 0); const w = window as unknown as { launch?: { lenis: { scrollTo(y: number, o: object): void } } }; if (w.launch) w.launch.lenis.scrollTo(y, { immediate: true }); else scrollTo(0, y); }, at);
    await p.waitForTimeout(size === "share" ? 1500 : 2600); await shot(n, i);
    if (size === "share") break;
  }
  console.log(`LAUNCH ${size}: ${await p.evaluate(() => `${document.documentElement.scrollWidth - innerWidth} px too wide, ${document.documentElement.className}`)}`);
});

// Opening a flight, one frame at a time. The test machines have no graphics card and manage a few frames a second, so
// every animation is held and moved on by a thirtieth of a second between pictures: this shows the motion as designed,
// and says nothing about how smooth it is on a phone.
for (const [size, s] of Object.entries(SIZES)) for (const scheme of ["light", "dark"] as const) if (only.test(`40-open-${size}-${scheme}`)) test(`40-open-${size}-${scheme}`, async ({ browser }) => {
  test.setTimeout(240_000);
  const c = await browser.newContext({ baseURL: "http://localhost:8787", storageState: { cookies: [], origins: [] }, viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.touch ? 2 : 1, hasTouch: s.touch, isMobile: s.touch, colorScheme: scheme, locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block" });
  const p = await c.newPage(); await stubFeed(p, true);
  await p.goto("/"); await expect(p.locator(".fl-hero")).toBeVisible(); await p.locator(".rmap:not([data-wait])").first().waitFor({ timeout: 40_000 }); await p.waitForTimeout(2500);
  await p.evaluate(() => {
    const held = new WeakSet<Animation>(), w = window as unknown as { step: (ms: number) => void };
    const hold = () => { for (const a of document.getAnimations()) if (!held.has(a) && a.playState !== "finished") { held.add(a); a.pause(); a.currentTime = 0; } };
    w.step = (ms) => { for (const a of document.getAnimations()) if (held.has(a) && a.playState === "paused") { const end = Number(a.effect?.getComputedTiming().endTime), to = Number(a.currentTime) + ms; if (to >= end) a.finish(); else a.currentTime = to; } };
    setInterval(hold, 1);
    document.querySelectorAll<HTMLElement>(".fl-row")[1]!.click(); hold();
  });
  for (let i = 0; i < 52; i++) {
    await p.screenshot({ path: `screens/40-open-${size}-${scheme}-${String(i).padStart(3, "0")}.jpg`, type: "jpeg", quality: 74 });
    await p.evaluate(() => (window as unknown as { step: (ms: number) => void }).step(1000 / 30));
    await p.waitForTimeout(30);
  }
  await c.close();
});
