// The launch page's sign-up against the real server: joining, the price question, the owner's list and removing an email.
import { expect, test, type Page } from "@playwright/test";
import { EARLY_OFF, NAME } from "../src/early/brand";

const KEY = "browser-tests-only-browser-tests-only";
async function openForm(page: Page): Promise<void> {
  await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 }); await expect(page.getByRole("heading", { level: 1 })).toBeVisible();
  await page.getByRole("banner").getByRole("button", { name: "Early access" }).click();
}
const someone = () => `early${Math.random().toString(36).slice(2, 10)}@example.com`;

test("someone joins, says what they'd pay, shows up in the owner's list and removes their email", async ({ page, browser }) => {
  const email = someone();
  await page.goto("/early-access");
  await openForm(page);
  await page.getByLabel(/Leave your email/).fill(email);
  await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByRole("heading", { name: "You're on the list" })).toBeFocused();
  await expect(page.getByLabel("I'd stay on the free version")).toBeVisible();
  await page.getByRole("button", { name: "Switch to early Premium" }).click();
  await expect(page.getByRole("heading", { name: "You're on the early Premium list" })).toBeFocused();
  await expect(page.getByLabel("I'd stay on the free version")).toHaveCount(0);
  // India's time zone starts in rupees; the answer survives a change of currency.
  await page.getByLabel("₹100 to ₹250").check();
  await page.getByRole("button", { name: "Dollars" }).click();
  await expect(page.getByLabel("$3 to $6")).toBeChecked();
  await page.getByRole("button", { name: "Rupees" }).click();
  await page.getByRole("button", { name: "Send my answer" }).click();
  await expect(page.getByText("Thank you, that helps.")).toBeVisible();
  await page.keyboard.press("Escape");

  const owner = await (await browser.newContext({ baseURL: "http://localhost:8787" })).newPage();
  await owner.goto("/early-access-list");
  await owner.getByLabel("Your list key").fill("not-the-key-but-long-enough-to-try-it");
  await owner.getByRole("button", { name: "Open the list" }).click();
  await expect(owner.getByText("That key isn't right.")).toBeVisible();
  await owner.getByLabel("Your list key").fill(KEY);
  await owner.getByRole("button", { name: "Open the list" }).click();
  await expect(owner.getByRole("row", { name: email })).toContainText("Early Premium₹100 to ₹250");
  const saved = owner.waitForEvent("download");
  await owner.getByRole("button", { name: "Download for a spreadsheet" }).click();
  expect((await saved).suggestedFilename()).toBe(`${NAME.toLowerCase()}-early-access.csv`);

  await page.getByLabel("Remove my email").fill(email);
  await page.getByRole("button", { name: "Remove it" }).click();
  await expect(page.getByText("it's gone now")).toBeVisible();
  await owner.reload();
  await owner.getByLabel("Your list key").fill(KEY);
  await owner.getByRole("button", { name: "Open the list" }).click();
  await expect(owner.locator("#count")).toBeVisible();
  await expect(owner.getByText(email)).toHaveCount(0);
});

test("the early Premium button picks Premium, and joining says nothing is paid now", async ({ page }) => {
  await page.goto("/early-access"); await expect(page.locator("html")).not.toHaveClass(/loading/, { timeout: 60_000 });
  await page.getByRole("banner").getByRole("button", { name: "Early access" }).click(); await expect(page.getByRole("radio", { name: /^Free/ })).toBeChecked(); await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "Join early Premium" }).click(); await expect(page.getByRole("radio", { name: /^Premium/ })).toBeChecked();
  const email = someone(); await page.getByLabel(/Leave your email/).fill(email); await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByRole("heading", { name: "You're on the early Premium list" })).toBeFocused(); await expect(page.locator("#joined-text")).toContainText(`${EARLY_OFF}% off the standard price, which isn't set yet`); await expect(page.locator("#joined-text")).toContainText("You pay nothing now"); await expect(page.getByRole("button", { name: "Switch to early Premium" })).toBeHidden();
  await page.keyboard.press("Escape"); await page.getByLabel("Remove my email").fill(email); await page.getByRole("button", { name: "Remove it" }).click(); await expect(page.getByText("it's gone now")).toBeVisible();
});

test("a mistyped email is caught, nothing scrolls sideways and the preview is one tap away", async ({ page }) => {
  await page.goto("/early-access");
  await openForm(page);
  await page.getByLabel(/Leave your email/).fill("asha@");
  await page.getByRole("button", { name: "I want early access" }).click();
  await expect(page.getByText("doesn't look like an email")).toBeVisible();
  await expect(page.getByLabel(/Leave your email/)).toBeFocused();
  expect(await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth)).toBeLessThanOrEqual(0);
  expect(await page.context().cookies()).toEqual([]);
  await page.keyboard.press("Escape");
  await page.locator("#menu summary").click(); await page.getByRole("navigation", { name: "Page" }).getByRole("link", { name: "Try the preview" }).click();
  await expect(page.getByRole("heading", { level: 1 }).first()).toBeAttached();
  await expect(page).toHaveURL(/\/$/);
});
