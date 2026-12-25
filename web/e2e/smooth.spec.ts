// How much the launch page loads and how it keeps up. Run it alone for figures worth quoting: npx playwright test smooth
import { expect, test } from "@playwright/test";

test("how heavy and how smooth", async ({ browser, browserName }, info) => {
  test.setTimeout(150_000);
  test.skip(browserName !== "chromium" || info.project.name !== "chromium", "measured in one engine");
  for (const [who, size, slower] of [["phone, 4x slower processor", { width: 390, height: 844 }, 4], ["computer", { width: 1440, height: 900 }, 1]] as const) {
    const c = await browser.newContext({ baseURL: "http://localhost:8787", viewport: size, deviceScaleFactor: slower > 1 ? 2 : 1, isMobile: slower > 1, hasTouch: slower > 1 }), page = await c.newPage(), cdp = await c.newCDPSession(page);
    let first = 0, all = 0; const sizes = new Map<string, number>();
    await cdp.send("Network.enable");
    cdp.on("Network.responseReceived", (e) => sizes.set(e.requestId, 0)); cdp.on("Network.loadingFinished", (e) => { all += e.encodedDataLength; });
    await page.goto("/early-access"); await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 }); await page.waitForLoadState("networkidle"); first = all;
    if (await page.locator("html.still").count()) { console.log(`LAUNCH ${who}: no WebGL here`); await c.close(); continue; }
    await cdp.send("Emulation.setCPUThrottlingRate", { rate: slower });
    const r = await page.evaluate(async () => {
      const w = window as unknown as { launch: { frames: number[] } }, end = document.documentElement.scrollHeight - innerHeight;
      w.launch.frames.length = 0; const by: Record<string, number[]> = {}; let was = performance.now();
      await new Promise<void>((done) => { let y = 0; const go = () => { y += innerHeight * 0.05; scrollTo(0, y); const t = performance.now(); const part = document.elementFromPoint(innerWidth / 2, innerHeight / 2)?.closest("#dark, .claims, .inside, .figures, .views, .everything, .soon, .faq, .mail, #end, footer"); const k = part ? part.id || part.className.split(" ")[0]! : "?"; (by[k] ??= []).push(t - was); was = t; if (y < end) requestAnimationFrame(go); else done(); }; go(); });
      const sort = (a: number[]) => [...a].sort((x, z) => x - z), f = sort(w.launch.frames), at = (a: number[], q: number) => Math.round((a[Math.floor(a.length * q)] ?? 0) * 10) / 10;
      return { frames: f.length, median: at(f, 0.5), p95: at(f, 0.95), over50: f.filter((x) => x > 50).length, parts: Object.fromEntries(Object.entries(by).map(([k, v]) => [k, `${v.length} frames, ${at(sort(v), 0.5)} / ${at(sort(v), 0.95)} ms`])) };
    });
    await page.waitForLoadState("networkidle");
    console.log(`LAUNCH ${who}: first load ${Math.round(first / 1024)} KB, whole page ${Math.round(all / 1024)} KB, ${JSON.stringify(r)}`);
    expect(r.median).toBeLessThan(80); expect(first / 1024).toBeLessThan(1400);
    await c.close();
  }
});
