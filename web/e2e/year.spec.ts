// The year in one picture and the sunny side of the plane, with a person's own trips.
import { readFileSync } from "node:fs";
import AxeBuilder from "@axe-core/playwright";
import { expect, test } from "@playwright/test";
import { saveTrips } from "./fixtures/trips";

test.beforeEach(async ({ page }) => { await page.clock.setFixedTime("2026-12-26T05:00:00Z"); });

test("the year card is made from your own flights and saves as a picture", async ({ page }) => {
  await saveTrips(page);
  const sent: string[] = [];
  await page.goto("/passport");
  await page.getByRole("button", { name: "Open your 2026 card" }).click();
  page.on("request", (r) => { if (r.method() !== "GET") sent.push(r.url()); });
  const card = page.getByRole("dialog", { name: "Your 2026 card" });
  await expect(card.getByRole("img", { name: /^2026 in review\. 12 flights\..*Longest flight: LHR to MAA.*New this year: 6 new airports/ })).toBeVisible();
  const save = card.getByRole("button", { name: "Save picture" });
  const saved = async () => { await expect(save).toBeEnabled({ timeout: 20_000 }); const [f] = await Promise.all([page.waitForEvent("download"), save.click()]); return f; };
  const dark = readFileSync(await (await saved()).path());
  await card.getByRole("radio", { name: "Light" }).click();
  const file = await saved();
  expect(file.suggestedFilename()).toBe("keepsky-2026.png");
  const png = readFileSync(await file.path());
  expect([png.readUInt32BE(16), png.readUInt32BE(20)]).toEqual([1080, 1920]);
  expect(png.length).toBeGreaterThan(60_000); expect(png.equals(dark)).toBe(false);
  expect(sent).toEqual([]);
  expect((await new AxeBuilder({ page }).include("dialog").analyze()).violations).toEqual([]);
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: "2025", exact: true }).click();
  await expect(page.getByRole("button", { name: "Open your 2025 card" })).toBeVisible();
});

test("sample trips show the card, marked, and can't be saved", async ({ page }) => {
  await page.goto("/passport");
  await page.getByRole("button", { name: /^Open your \d+ card$/ }).click();
  const card = page.getByRole("dialog");
  await expect(card.getByText(/shows sample trips/)).toBeVisible();
  await expect(card.getByRole("button", { name: "Save picture" })).toHaveCount(0);
});

test("a flight says which side gets the sun, and what that means for your seat", async ({ page }) => {
  await saveTrips(page);
  await page.goto("/");
  await page.getByRole("link", { name: /VL 330/ }).first().click();
  const sun = page.locator(".sun");
  await expect(sun.getByText("Sun mostly on the right side")).toBeVisible();
  await expect(sun.getByText("Seat 14A is a window on the left, the shady side.")).toBeVisible();
  expect((await new AxeBuilder({ page }).include(".sun").analyze()).violations).toEqual([]);
});
