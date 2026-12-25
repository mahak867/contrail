// A made-up server for the owner's page: sample people (example.com), sample reports and a drawn photo.
import type { Page } from "@playwright/test";

export const LIST_KEY = "sample-list-key-sample-list-key-sample", MOD_KEY = "sample-reports-key-sample-reports-key", BOTH_KEY = "sample-owner-key-sample-owner-key-sample";
const HOUR = 3_600_000;

export function sampleQueue(now: number) {
  const who = (id: string, displayName: string, suspended = false) => ({ id: id.padEnd(22, "0"), displayName, suspended });
  const why = (reason: string, hours: number, note: string | null = null) => ({ reason, note, createdAt: now - hours * HOUR });
  return {
    posts: [
      { id: "samplePost1".padEnd(22, "0"), author: who("sampleRavi", "Sample Ravi"), caption: "Sample post: cheap tickets, message me for the link before tonight", hasPhoto: true, flight: "VL 12 MAA-LHR", heldBecause: "reports", createdAt: now - 26 * HOUR, reports: [why("spam", 20, "Sample note: posting this everywhere"), why("spam", 9), why("other", 3)] },
      { id: "samplePost2".padEnd(22, "0"), author: who("sampleNoor", "Sample Noor"), caption: "Sample post: sunset from 34A", hasPhoto: false, flight: null, heldBecause: "check", createdAt: now - 5 * HOUR, reports: [] },
    ],
    comments: [{ id: "sampleComment1".padEnd(22, "0"), postId: "samplePost9".padEnd(22, "0"), author: who("sampleRavi", "Sample Ravi"), text: "Sample comment: this is rude", createdAt: now - 4 * HOUR, reports: [why("offensive", 3), why("offensive", 2), why("offensive", 1, "Sample note: aimed at one person")] }],
    accounts: [{ id: "sampleKit".padEnd(22, "0"), displayName: "Sample Kit", suspended: false, bio: "Sample bio: window seats only", hasAvatar: true, avatarHeld: false, firstReportAt: now - 2 * HOUR, reports: [why("unsafe", 2, "Sample note: shows a boarding pass")] }],
    nextPosts: null, nextComments: null, nextAccounts: null,
  };
}
export function sampleSignUps(shown = 24) {
  const people = Array.from({ length: shown }, (_, i) => ({ email: `person${i + 1}@example.com`, price: ["mid", "low", null, "free"][i % 4], currency: i % 4 < 2 ? (i % 3 ? "INR" : "USD") : null, joinedAt: 1_798_000_000 - i * 5400 }));
  const kinds = [...new Set(people.map((p) => `${p.price}|${p.currency}`))].map((k) => people.filter((p) => `${p.price}|${p.currency}` === k));
  const answers = kinds.map((g) => ({ price: g[0]!.price, currency: g[0]!.currency, people: g.length }));
  return { count: shown, answers, people };
}

/** A small picture made in the browser itself, as JPEG bytes. */
const draw = (page: Page, w: number, h: number): Promise<string> => page.evaluate(async ([w, h]) => {
  const c = document.createElement("canvas"); c.width = w!; c.height = h!; const g = c.getContext("2d")!;
  const s = g.createLinearGradient(0, 0, 0, h!); s.addColorStop(0, "#17336b"); s.addColorStop(0.7, "#e98a5b"); s.addColorStop(1, "#ffd9a0"); g.fillStyle = s; g.fillRect(0, 0, w!, h!);
  g.fillStyle = "#c9d3e2"; g.beginPath(); g.moveTo(0, h! * 0.9); g.lineTo(w! * 0.86, h! * 0.52); g.lineTo(w! * 0.92, h! * 0.54); g.lineTo(w! * 0.3, h!); g.lineTo(0, h!); g.fill();
  const b = await new Promise<Blob>((r) => c.toBlob((x) => r(x!), "image/jpeg", 0.9));
  return btoa(Array.from(new Uint8Array(await b.arrayBuffer()), (x) => String.fromCharCode(x)).join(""));
}, [w, h]);

/** Answers for the owner's page. `writes` collects what it changed, `keys` every key it sent. */
export async function stubOwner(page: Page, o: { reports?: boolean } = {}) {
  const writes: { path: string; body: unknown }[] = [], queue = sampleQueue(Date.now()), list = sampleSignUps();
  await page.route(/\/v1\/(mod\/|early\/list)/, async (r) => {
    const q = r.request(), u = new URL(q.url()), mod = u.pathname.startsWith("/v1/mod/"), auth = await q.headerValue("authorization");
    const say = (status: number, body: unknown) => r.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) });
    if (mod && o.reports === false) return say(404, { error: "not_found" });
    if (auth !== `Bearer ${BOTH_KEY}` && auth !== `Bearer ${mod ? MOD_KEY : LIST_KEY}`) return say(401, { error: "unauthorized" });
    if (!mod) return say(200, list);
    if (u.pathname === "/v1/mod/queue") return say(200, queue);
    if (u.pathname === "/v1/mod/photo") { const small = u.searchParams.has("size"); return r.fulfill({ contentType: "image/jpeg", body: Buffer.from(await draw(page, small ? 320 : 1200, small ? 240 : 900), "base64") }); }
    writes.push({ path: u.pathname, body: q.postDataJSON() });
    return say(200, { reviewed: true });
  });
  return { writes };
}
export async function openOwner(page: Page, key = BOTH_KEY): Promise<void> {
  await page.getByLabel("Your owner key").fill(key);
  await page.getByRole("button", { name: "Open", exact: true }).click();
  await page.getByRole("heading", { name: "Reports", exact: true }).waitFor();
}
