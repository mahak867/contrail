// Answers the feed's requests with made-up people and drawn pictures, for the accessibility checks and pictures.
import type { Page } from "@playwright/test";
import { ANA, answer, feedData, pictureFor } from "./fixtures/feed";
import { friendsAnswer } from "./fixtures/friends";

export async function stubFeed(page: Page, signedIn: boolean, plan?: object): Promise<{ profile: string; post: string }> {
  const data = feedData(Date.now());
  // Photo addresses in the made-up posts point at another host, which the page's own rules allow for pictures only.
  await page.route(/\/ph\//, (r) => { const svg = pictureFor(new URL(r.request().url()).pathname); return svg ? r.fulfill({ contentType: "image/svg+xml", body: svg }) : r.fulfill({ status: 404 }); });
  await page.route("**/v1/social/**", (r) => {
    const q = r.request(), u = new URL(q.url()), text = q.postData();
    const a = answer(data, q.method(), u.pathname + u.search, text ? JSON.parse(text) : undefined, signedIn);
    return r.fulfill({ status: a?.status ?? 404, contentType: "application/json", body: JSON.stringify(a?.body ?? { error: "not_found" }) });
  });
  await page.route("**/v1/social/links", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify(r.request().method() === "POST" ? { code: "K7QM-3XVD", expiresAt: Date.now() + 292_000 } : { devices: [{ id: "a", name: "First device", kind: "device", createdAt: Date.now() - 5e9, current: false }, { id: "b", name: "Safari on Mac", kind: "linked", createdAt: Date.now() - 6e7, current: true }] }) }));
  await page.route("**/v1/social/friends**", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify(friendsAnswer(new URL(r.request().url()).pathname, Date.now())) }));
  await page.route("**/v1/social/friends/**", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify(friendsAnswer(new URL(r.request().url()).pathname, Date.now())) }));
  if (plan) {
    await page.route("**/v1/plan", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify(plan) }));
    await page.route("**/v1/plan/offers", (r) => r.fulfill({ contentType: "application/json", body: JSON.stringify({ offers: [{ provider: "razorpay", period: "yearly", amount: 99900, currency: "INR" }, { provider: "razorpay", period: "monthly", amount: 9900, currency: "INR" }] }) }));
  }
  return { profile: ANA.id, post: data.posts[0]!.id };
}
