// The owner's private page, with a made-up server for its many states and the real one for a post's whole way through.
import { randomBytes } from "node:crypto";
import { expect, test } from "@playwright/test";
import { LIST_KEY, MOD_KEY, openOwner, stubOwner } from "./owner-stub";

const SITE = "http://localhost:8787";

test("a wrong key opens nothing, and the right one shows the true counts", async ({ page }) => {
  await stubOwner(page);
  await page.goto("/owner");
  await page.getByLabel("Your owner key").fill("not-the-key");
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await expect(page.getByRole("alert")).toHaveText("That key isn't right.");
  await expect(page.getByLabel("Your owner key")).toBeFocused();
  await expect(page.getByText("person1@example.com")).toHaveCount(0);
  await openOwner(page);
  await expect(page.getByRole("link", { name: "4 things are waiting for you" })).toBeVisible();
  await expect(page.getByRole("link", { name: "24 people want early access" })).toBeVisible();
  await expect(page.getByText("person1@example.com")).toBeVisible();
  await expect(page.getByText("The server is answering.")).toBeVisible();
  await expect(page.getByRole("heading", { level: 1 })).toBeFocused();
});

test("approving takes the post away at once, removing asks first", async ({ page }) => {
  const { writes } = await stubOwner(page);
  await page.goto("/owner");
  await openOwner(page, MOD_KEY);
  const items = page.locator(".own-item");
  await expect(items).toHaveCount(4);
  // By keyboard, as well as by pointer below.
  await page.getByRole("button", { name: "Approve Sample Noor's post" }).focus();
  await page.keyboard.press("Enter");
  await expect(items).toHaveCount(3);
  await expect(page.getByText("Post approved")).toBeVisible();
  await expect(page.getByRole("heading", { level: 4, name: "Sample Ravi" }).last()).toBeFocused();

  await page.getByRole("button", { name: "Remove Sample Ravi's post" }).click();
  const ask = page.getByRole("dialog", { name: "Remove this post?" });
  await expect(ask).toContainText("its photo is deleted for good");
  await page.keyboard.press("Escape");
  await expect(ask).toBeHidden();
  await expect(items).toHaveCount(3);
  await page.getByRole("button", { name: "Remove Sample Ravi's post" }).click();
  await ask.getByRole("button", { name: "Remove the post" }).click();
  await expect(items).toHaveCount(2);
  await expect(page.getByRole("link", { name: "2 things are waiting for you" })).toBeVisible();
  expect(writes.map((w) => w.body)).toEqual([{ kind: "post", id: "samplePost2".padEnd(22, "0"), action: "approve" }, { kind: "post", id: "samplePost1".padEnd(22, "0"), action: "remove" }]);
});

test("a key that fits one part opens that part, and the other takes its own", async ({ page }) => {
  await stubOwner(page);
  await page.goto("/owner");
  await openOwner(page, LIST_KEY);
  await expect(page.getByText("person1@example.com")).toBeVisible();
  await expect(page.getByRole("link", { name: "Reports need their own key" })).toBeVisible();
  await page.getByLabel("Your reports key").fill(MOD_KEY);
  await page.getByRole("button", { name: "Open the reports" }).click();
  await expect(page.locator(".own-item")).toHaveCount(4);
});

test("a part the server isn't set up for says which secret is missing", async ({ page }) => {
  await stubOwner(page, { reports: false });
  await page.goto("/owner");
  await openOwner(page, LIST_KEY);
  await expect(page.getByRole("region", { name: "Reports" })).toContainText("MOD_TOKEN");
  await expect(page.getByText("person1@example.com")).toBeVisible();
});

test("locking or leaving the page forgets the key and everything it opened", async ({ page }) => {
  await stubOwner(page);
  await page.goto("/owner");
  await openOwner(page);
  await page.getByRole("button", { name: "Lock" }).click();
  await expect(page.getByLabel("Your owner key")).toHaveValue("");
  await expect(page.getByText("person1@example.com")).toHaveCount(0);
  await openOwner(page);
  expect(await page.evaluate(() => JSON.stringify([{ ...localStorage }, { ...sessionStorage }]) + location.href)).not.toContain("sample-owner-key");
  await page.goto("/passport");
  await page.goBack();
  await expect(page.getByLabel("Your owner key")).toHaveValue("");
  await expect(page.getByText("person1@example.com")).toHaveCount(0);
});

test("nothing scrolls sideways, from a small phone to a computer", async ({ page }) => {
  await stubOwner(page);
  for (const width of [360, 768, 1440]) {
    await page.setViewportSize({ width, height: 800 });
    await page.goto("/owner");
    const over = () => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
    expect(await over(), `${width}, locked`).toBeLessThanOrEqual(0);
    await openOwner(page);
    await page.getByRole("button", { name: "Show the photo from Sample Ravi" }).click();
    await expect(page.getByAltText("Sample Ravi's photo", { exact: true })).toBeVisible();
    expect(await over(), `${width}, open`).toBeLessThanOrEqual(0);
  }
});

test("the old address leads here, and no other site can frame the page or have it listed", async ({ page, request }) => {
  await page.goto("/early-access-list");
  await expect(page).toHaveURL(/\/owner$/);
  await expect(page.getByLabel("Your owner key")).toBeVisible();
  const h = (await request.get("/owner")).headers();
  expect(h["content-security-policy"]).toContain("frame-ancestors 'none'");
  expect(h["x-robots-tag"]).toContain("noindex");
  expect((await request.get("/v1/mod/queue")).status()).toBe(404);
  expect((await request.get("/v1/mod/queue", { headers: { authorization: "Bearer not-the-key-but-long-enough-to-try-it" } })).status()).toBe(401);
});

test("a reported photo reaches the owner on the real server, and is gone once removed", async ({ page, request }) => {
  const words = `Sample caption ${randomBytes(6).toString("hex")}`;
  const person = async () => {
    const headers = { authorization: `Bearer ${randomBytes(32).toString("hex")}`, origin: SITE };
    const r = await request.put("/v1/social/me", { headers, data: { displayName: "Sample Poster" } });
    expect(r.status()).toBe(200);
    return headers;
  };
  await page.goto("/owner");
  const photo = Buffer.from(await page.evaluate(async () => {
    const c = document.createElement("canvas"); c.width = 800; c.height = 600; const g = c.getContext("2d")!; g.fillStyle = "#3d6fb0"; g.fillRect(0, 0, 800, 600);
    const b = await new Promise<Blob>((r) => c.toBlob((x) => r(x!), "image/jpeg", 0.9));
    return btoa(Array.from(new Uint8Array(await b.arrayBuffer()), (x) => String.fromCharCode(x)).join(""));
  }), "base64");
  const author = await person();
  const ticket = await (await request.post("/v1/social/uploads", { headers: author, data: { type: "image/jpeg", bytes: photo.length, width: 800, height: 600 } })).json();
  const up = new URL(ticket.uploadURL, SITE);
  expect((await request.put(up.pathname + up.search, { headers: { ...author, "content-type": "image/jpeg" }, data: photo })).status()).toBe(200);
  const { post } = await (await request.post("/v1/social/posts", { headers: author, data: { caption: words, photoId: ticket.photoId } })).json();
  for (let i = 0; i < 3; i++) expect((await request.post("/v1/social/reports", { headers: await person(), data: { kind: "post", id: post.id, reason: "spam", note: "Sample note" } })).status()).toBe(200);

  await openOwner(page, "browser-tests-only-moderator-browser-tests-only");
  const item = page.locator(".own-item", { hasText: words });
  await expect(item).toContainText("3 reports");
  await item.getByRole("button", { name: "Show the photo from Sample Poster" }).click();
  await expect.poll(() => item.getByAltText("Sample Poster's photo", { exact: true }).evaluate((i: HTMLImageElement) => i.naturalWidth)).toBe(800);
  await item.getByRole("button", { name: "Remove Sample Poster's post" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Remove the post" }).click();
  await expect(item).toHaveCount(0);
  await page.getByRole("button", { name: "Get the latest" }).click();
  await expect(page.getByText("Up to date")).toBeVisible();
  await expect(item).toHaveCount(0);
  expect((await request.get(`/v1/social/posts/${post.id}`, { headers: author })).status()).toBe(404);
});
