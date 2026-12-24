// Pictures of every screen at phone and computer size, light and dark, into web/screens. Sample trips and made-up posts.
import { expect, test, type Page } from "@playwright/test";
import { SCENES } from "./fixtures/scenes";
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
  // The picture that shows beside a shared link: saved as web/public/early/share.jpg.
  ["19-early-share", "/early-access", async (p) => { await p.setViewportSize({ width: 1200, height: 630 }); }],
  ["15-empty", "/", async (p) => { await p.evaluate(() => localStorage.setItem("contrail.settings", JSON.stringify({ samplesHidden: true }))); await p.reload(); await p.waitForTimeout(600); }],
];
const SIZES = { phone: { width: 390, height: 844, scale: 2, touch: true }, computer: { width: 1440, height: 900, scale: 1, touch: false } } as const;

for (const [size, s] of Object.entries(SIZES)) for (const scheme of ["light", "dark"] as const) for (const [name, path, act] of SHOTS) {
  const file = `${name}-${size}-${scheme}`;
  if (!only.test(file)) continue;
  test(file, async ({ browser }) => {
    const c = await browser.newContext({ baseURL: "http://localhost:8787", viewport: { width: s.width, height: s.height }, deviceScaleFactor: s.scale, hasTouch: s.touch, isMobile: s.touch, colorScheme: scheme, reducedMotion: "reduce", locale: "en-GB", timezoneId: "Asia/Kolkata", serviceWorkers: "block" });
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

// The views through the launch page's cabin windows (public/early/view-*.webp), drawn from the made-up posts' pictures.
for (const [name, s] of Object.entries(SCENES)) if (only.test(`20-view-${name}`)) test(`20-view-${name}`, async ({ browser }) => {
  const p = await (await browser.newContext({ viewport: { width: 640, height: 900 } })).newPage();
  await p.setContent(`<body style="margin:0"><img style="width:640px;height:900px;object-fit:cover;display:block" src="data:image/svg+xml;base64,${Buffer.from(s.svg).toString("base64")}">`);
  await p.waitForTimeout(500);
  await p.screenshot({ path: `screens/20-view-${name}.jpg`, type: "jpeg", quality: 92 });
});

// The launch page's scenes at the moments that matter, with motion on.
const MOMENTS: [string, number][] = [["window", 0], ["window", 0.36], ["window", 0.66], ["window", 1], ["gate", 0.12], ["gate", 0.3], ["gate", 0.6], ["gate", 0.96], ["logbook", 0.2], ["logbook", 0.55], ["logbook", 0.95], ["sky", 0.5], ["aisle", 0.06], ["aisle", 0.6], ["pocket", 0.1], ["pocket", 0.5], ["pocket", 0.95], ["ways", 0.15], ["ways", 0.9], ["landing", 0.35], ["landing", 0.95]];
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
  const end = await p.evaluate(() => document.documentElement.scrollHeight - innerHeight), frames = 480;
  for (let i = 0; i <= frames; i++) {
    await p.evaluate((y) => new Promise((done) => { scrollTo(0, y); requestAnimationFrame(() => requestAnimationFrame(done)); }), (end * i) / frames);
    await p.screenshot({ path: `screens/22-film-${size}-${String(i).padStart(3, "0")}.jpg`, type: "jpeg", quality: 60 });
  }
});
