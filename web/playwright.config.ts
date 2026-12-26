import { defineConfig, devices } from "@playwright/test";

// Three browser engines, a phone and a computer size. WebKit is the engine Safari uses; Chromium is Chrome's and
// Edge's. The app runs as built, with the real server and an empty local database (e2e/server/start.mjs).
// The app opens on the satellite Earth, which machines without a graphics card draw at a frame or two a second, so the
// tests start with the drawn globe chosen. map.spec.ts has the first visit.
const drawnGlobe = { cookies: [], origins: [{ origin: "http://localhost:8787", localStorage: [{ name: "contrail.settings", value: JSON.stringify({ map: "globe", mapPicked: true }) }] }] };
const desktop = { viewport: { width: 1440, height: 900 } };
export default defineConfig({
  testDir: "e2e",
  timeout: 45_000,
  expect: { timeout: 10_000 },
  retries: process.env.CI ? 1 : 0,
  workers: process.env.CI ? 4 : undefined,
  fullyParallel: true,
  forbidOnly: Boolean(process.env.CI),
  reporter: [["list"]],
  use: { baseURL: "http://localhost:8787", locale: "en-GB", timezoneId: "Asia/Kolkata", trace: "off", storageState: drawnGlobe },
  webServer: { command: "node e2e/server/start.mjs", url: "http://localhost:8787/v1/info", timeout: 90_000, reuseExistingServer: !process.env.CI },
  projects: [
    { name: "chromium", testIgnore: /screens/, use: { ...devices["Desktop Chrome"], ...desktop } },
    { name: "webkit", testIgnore: /screens/, use: { ...devices["Desktop Safari"], ...desktop } },
    { name: "firefox", testIgnore: /screens/, use: { ...devices["Desktop Firefox"], ...desktop } },
    { name: "iphone-webkit", testIgnore: /screens/, use: { ...devices["iPhone 15"] } },
    { name: "android-chromium", testIgnore: /screens/, use: { ...devices["Pixel 7"] } },
    // Pictures for looking at, not a test: `npx playwright test --project=screens`.
    { name: "screens", testMatch: /screens/, use: { ...devices["Desktop Safari"] } },
  ],
});
