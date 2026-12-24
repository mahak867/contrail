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
    const full = Boolean(process.env.SHOTS_FULL);
    await p.screenshot({ path: `screens/${file}.jpg`, type: "jpeg", quality: 78, fullPage: full });
    await c.close();
  });
}
