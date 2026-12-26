import { expect, test } from "@playwright/test";
import { PRIYA_ID } from "./fixtures/friends";
import { stubFeed } from "./stub";

// WebKit doesn't let a test answer for what a service worker fetches, so the second page would ask the real server.
test.use({ serviceWorkers: "block" });
test("friends and comparing fit the narrowest phones", async ({ page }) => {
  await page.setViewportSize({ width: 360, height: 740 });
  await stubFeed(page, true);
  const fits = async (what: string) => expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), what).toBeLessThanOrEqual(0);
  await page.goto("/friends");
  await expect(page.getByRole("button", { name: "Accept Omar Haddad" })).toBeInViewport();
  await fits("list");
  await page.getByRole("button", { name: "Look at what Ana asks" }).click();
  await expect(page.getByRole("dialog").getByRole("button", { name: "Compare", exact: true })).toBeInViewport();
  await fits("what comparing shares");
  await page.goto(`/friends/${PRIYA_ID}`);
  await expect(page.getByRole("heading", { name: "Longest flight" })).toBeAttached();
  await fits("comparison");
  await page.goto("/f/HR7M2QXK");
  await expect(page.getByRole("button", { name: "Ask to connect" })).toBeInViewport();
  await fits("invite");
});
