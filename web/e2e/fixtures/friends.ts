// Made-up friends for tests and pictures only, and the frame that turns a phone picture into a drawing of the iPhone app.
import type { Page } from "@playwright/test";
import type { Card, Comparison, Friend, FriendsList, Totals } from "../../src/friends/types";
import { ANA, JONAS, MEI, OMAR, PRIYA } from "./feed";

export const PRIYA_ID = PRIYA.id;
const t = (flights: number, km: number, hours: number, countries: number, airports: number, longestKm: number): Totals => ({ flights, km, hours, countries, airports, longestKm });
const ME: Card = { all: t(48, 61_480, 84, 16, 22, 6_731), year: t(19, 27_350, 37, 7, 11, 6_731) };
const THEM: Card = { all: t(62, 84_210, 118, 14, 27, 7_190), year: t(23, 24_900, 36, 5, 12, 5_940) };
const friend = (a: typeof PRIYA, comparing: Friend["comparing"], totals: Totals | null = null): Friend => ({ id: a.id, displayName: a.displayName, avatar: a.avatar ?? null, comparing, totals });

export function friendsAnswer(path: string, now: number): FriendsList | Comparison {
  if (path.endsWith("/compare")) return { friend: { id: PRIYA.id, displayName: PRIYA.displayName, avatar: null }, year: 2026, me: ME, them: THEM, bothBeenTo: ["India", "Singapore", "Sri Lanka", "United Arab Emirates", "United Kingdom"] };
  return {
    friends: [friend(PRIYA, "on", THEM.all), friend(JONAS, "on", t(37, 49_300, 66, 9, 15, 5_610)), friend(ANA, "asks"), friend(MEI, "asked")],
    requests: [{ id: OMAR.id, displayName: OMAR.displayName, avatar: OMAR.avatar ?? null, via: "link" }],
    invite: { code: "HR7M-2QXK", url: "https://keepsky.mahakf.xyz/f/HR7M2QXK", expiresAt: now + 7 * 86_400_000 },
  };
}

/** Swaps the web page's own bars for the iPhone's. A drawing, not the app. */
export async function iphone(p: Page): Promise<void> {
  // The page only allows its own style files, so the drawing adds its rules as an object, not as a tag.
  await p.evaluate((css) => { const sheet = new CSSStyleSheet(); sheet.replaceSync(css); document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet]; }, `
    .preview-strip, .tabbar, .page-head .phone-only { display: none !important; }
    .page { padding-top: 62px !important; }
    .page-head h1 { font-size: 2.125rem; letter-spacing: -0.02em; } .fr-title h1 { font-size: 1.375rem; }
    .ip-status { position: fixed; z-index: 90; inset: 0 0 auto; height: 54px; display: flex; align-items: center; justify-content: space-between; padding: 6px 30px 0 44px; font: 650 17px/1 var(--font); background: linear-gradient(var(--ground) 72%, transparent); }
    .ip-status i { width: 27px; height: 13px; border-radius: 4px; border: 1.5px solid currentColor; box-shadow: inset 0 0 0 1.5px var(--ground); background: currentColor; }
    .ip-bar { position: fixed; z-index: 20; left: 16px; right: 16px; bottom: 26px; display: flex; gap: 12px; align-items: center; }
    .ip-tabs { flex: 1; display: grid; grid-template-columns: repeat(3, 1fr); padding: 5px; border-radius: 999px; background: var(--card); border: 1px solid var(--hairline); box-shadow: var(--shadow); }
    .ip-tabs span { display: grid; justify-items: center; gap: 3px; padding: 7px 0 6px; border-radius: 999px; font: 600 11px/1.2 var(--font); } .ip-tabs .on { background: var(--sky-soft); color: var(--sky); }
    .ip-find { display: grid; place-items: center; width: 60px; height: 60px; border-radius: 50%; background: var(--card); border: 1px solid var(--hairline); box-shadow: var(--shadow); }
    .ip-home { position: fixed; z-index: 91; bottom: 8px; left: 50%; width: 136px; height: 5px; margin-left: -68px; border-radius: 9px; background: var(--ink); }
`);
  await p.evaluate(() => {
    const icon = (to: string) => document.querySelector(`.tabs a[href="${to}"] svg`)?.outerHTML ?? "";
    const box = document.createElement("div");
    box.innerHTML = `<div class="ip-status"><span>9:41</span><i></i></div><div class="ip-bar"><div class="ip-tabs"><span>${icon("/")}My Flights</span><span class="on">${icon("/friends")}Friends</span><span>${icon("/passport")}Passport</span></div><div class="ip-find"><svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round"><circle cx="10.8" cy="10.8" r="6.3"/><path d="m15.5 15.5 4.5 4.5"/></svg></div></div><div class="ip-home"></div>`;
    document.body.append(box);
  });
  await p.waitForTimeout(2500);
}
