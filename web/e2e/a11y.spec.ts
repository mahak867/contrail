import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "@playwright/test";
import { openOwner, stubOwner } from "./owner-stub";
import { stubFeed } from "./stub";

// Axe finds what a rule can find: names, roles, contrast, order. Chromium only, since the page is the same.
test.skip(({ browserName }) => browserName !== "chromium", "one engine is enough for the rules");
const PAGES: [string, string][] = [["flights", "/"], ["feed", "/feed"], ["sky", "/sky"], ["passport", "/passport"], ["settings", "/settings"], ["link", "/link"], ["activity", "/activity"], ["premium", "/premium"], ["profile", "/people/PROFILE"], ["add", "/?add=1"], ["early access", "/early-access"], ["owner, locked", "/owner"], ["owner", "/owner"], ["owner, asking", "/owner"]];
for (const scheme of ["light", "dark"] as const) for (const [name, path] of PAGES) {
  test(`${name}, ${scheme}`, async ({ page }) => {
    await page.emulateMedia({ colorScheme: scheme, reducedMotion: "reduce" });
    const { profile } = await stubFeed(page, true);
    await page.goto(path.replace("PROFILE", profile));
    await expect(page.locator("main h1").first()).toBeAttached();
    if (name === "owner" || name === "owner, asking") {
      await stubOwner(page); await openOwner(page);
      await page.getByRole("button", { name: "Show the photo from Sample Ravi" }).click();
      await page.getByAltText("Sample Ravi's photo", { exact: true }).waitFor();
      if (name !== "owner") await page.getByRole("button", { name: "Remove Sample Ravi's post" }).click();
    }
    await page.waitForTimeout(900);
    const { violations } = await new AxeBuilder({ page }).withTags(["wcag2a", "wcag2aa", "wcag21a", "wcag21aa", "best-practice"]).analyze();
    expect(violations.map((v) => `${v.id}: ${v.nodes.slice(0, 4).map((n) => `${n.target.join(" ")} ${n.any[0]?.message ?? ""}`).join(" | ")}`)).toEqual([]);
  });
}
