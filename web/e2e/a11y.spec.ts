import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "@playwright/test";
import { stubFeed } from "./stub";

// Axe finds what a rule can find: names, roles, contrast, order. Chromium only, since the page is the same.
test.skip(({ browserName }) => browserName !== "chromium", "one engine is enough for the rules");
const PAGES: [string, string][] = [["flights", "/"], ["feed", "/feed"], ["sky", "/sky"], ["passport", "/passport"], ["settings", "/settings"], ["link", "/link"], ["activity", "/activity"], ["premium", "/premium"], ["profile", "/people/PROFILE"], ["add", "/?add=1"], ["early access", "/early-access"], ["early access list", "/early-access-list"]];
for (const scheme of ["light", "dark"] as const) for (const [name, path] of PAGES) {
  test(`${name}, ${scheme}`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: scheme, reducedMotion: "reduce" });
    const { profile } = await stubFeed(page, true);
    await page.goto(path.replace("PROFILE", profile));
    await expect(page.locator("main h1").first()).toBeAttached();
    await page.waitForTimeout(900);
    const { violations } = await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "best-practice"]).analyze();
    expect(violations.map((v) => `${v.id}: ${v.nodes.slice(0, 4).map((n) => `${n.target.join(" ")} ${n.any[0]?.message ?? ""}`).join(" | ")}`)).toEqual([]);
  });
}

for (const scheme of ["light", "dark"] as const) test(`an open flight and its pass, ${scheme}`, async ({ page }) => {
  await page.emulateMedia({ colorScheme: scheme, reducedMotion: "reduce" });
  await page.goto("/");
  await page.getByRole("link", { name: /VL 12/ }).first().click();
  for (const step of ["flight", "pass"]) {
    if (step === "pass") await page.getByRole("button", { name: /^Keepsake pass/ }).click();
    await page.waitForTimeout(900);
    const { violations } = await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "best-practice"]).analyze();
    expect(violations.map((v) => `${step}, ${v.id}: ${v.nodes.slice(0, 4).map((n) => `${n.target.join(" ")} ${n.any[0]?.message ?? ""}`).join(" | ")}`)).toEqual([]);
  }
});
