# Contrail on the web

Contrail in Safari, Chrome, Edge and Firefox, on phones and computers: flights with a live map, What's that plane?, Passport, the flight feed with profiles and activity, and Premium. It installs to a Home Screen or Dock and opens without a connection.

It uses the same server as the phone app ([../backend](../backend/README.md)), so one person can have the same feed account, flights and plan on both.

## How it fits

```
browser ──HTTPS──▶ contrail-web (this folder) ──service binding──▶ contrail-backend ──▶ D1
                   pages, cookie, live-data switch                 feed, sync, plans
```

- **One address.** The browser only ever talks to `contrail-web`. The server keeps refusing requests from every other website, and needed no change for this.
- **The feed key stays out of reach.** Like each phone, each browser has its own random key. The Worker makes it and keeps it in an `HttpOnly`, `SameSite=Strict` cookie, so no script on the page can read it.
- **Flights are private.** They live in the browser. If you sync, they are encrypted there with the same key and format as the phone app (`src/sync`), and the server stores only ciphertext.
- **A strict page.** `public/_headers` allows only this site's own scripts, styles and requests. No trackers, ads, map services or outside fonts. The globe and the detailed map are drawn here from public-domain data (Natural Earth) served with the app; `tools/basemap` makes those files, and its README says how.

## Connecting a phone

Two steps, because public posts and private flights are kept apart on purpose:

1. **Flights:** paste or scan the sync key from the phone's **Settings > Sync and email import**.
2. **Feed account and plan:** on the phone, open the feed's account menu, then **Linked devices**, make a code and type it in the browser within five minutes.

## Preview or launch

`src/app/preview.ts` has one switch. While it is on, every page says the site is a preview and nothing is for sale, whatever the server answers. Turn it off for the real launch, and change the title in `index.html`.

## The coming-soon page

`/early-access` (`early-access.html`, `src/early`) says what Contrail is, what works in the preview and what doesn't yet, and collects emails for first access and a founder discount. It loads none of the app, sets no cookie and works without the app being signed in to anything. The server keeps the email, the answer to what they'd pay, and when; an email is deleted after a year, or at once when its owner asks on the page.

1. Apply `../backend/migrations/0013_early_access.sql` and deploy the server. Until then the form says something went wrong.
2. Give the server a list key of your own, 32 characters or more: in the Cloudflare dashboard, **contrail-backend > Settings > Variables and Secrets > Add**, type Secret, name `EARLY_LIST_KEY`. A password manager can make one and keep it.
3. Join once yourself, then look in the database's `rate` table: the `early:ip:` row must hold your own network's address. If it holds the same one for everybody, raise `RATE_EARLY_JOINS_PER_HOUR_PER_IP` and `RATE_EARLY_JOINS_PER_DAY_PER_IP` before posting the link, or the 41st person in an hour is turned away.
4. Open `/owner` on your site and type the key ([below](#the-owners-view)): the count, what people would pay, the emails, and a download for a spreadsheet.
5. Tell the build your address so shared links show a picture: in Cloudflare, **contrail-web > Settings > Build > Variables**, add `SITE_URL` as `https://<your address>` and deploy again. From a terminal: `SITE_URL=https://<your address> npm run deploy`.

Emails aren't confirmed, because nothing here sends mail, so expect a few with typing mistakes.

## The owner's view

`/owner` (`owner.html`, `src/owner`) is one private page for whoever runs the site: reported posts, comments and profiles to approve or remove, the sign-up list, and a link to every part of the app. `/early-access-list`, its older address, leads there.

It opens with either of two server secrets, set as in step 2 above: `EARLY_LIST_KEY` for the sign-ups and `MOD_TOKEN` for the reports, each 32 characters or longer. Give both the same value and one key opens everything; keep them apart and each part asks for its own.

- **The key stays in the page's memory.** It is never saved, never in an address, and sent only in the `Authorization` header. Lock, a reload or leaving the page forgets it with everything it opened. The service worker keeps nothing of this page.
- **The Worker lets four moderation routes through** (`queue`, `photo`, `review`, `suspend`), and only when the request itself carries a key. It never adds this browser's own key to them, so another site can't act through a signed-in browser. Every other `/v1/mod/` route and all of `/v1/jobs/` stay closed.
- **Undoing a suspension** works from the page while the account is in the queue, or until you lock the page after suspending it. After that, use the command in [../backend/README.md](../backend/README.md#moderating) with the account's id.

## Live data

Off until you choose a source, because the free ones don't clearly allow a public app that sells a plan. Read [../docs/DATA-SOURCES.md](../docs/DATA-SOURCES.md) first. Until then lookups say they're off, flights can be added by hand or synced from a phone, and the sky view shows made-up planes marked as samples.

| Variable | Value | What it does |
| --- | --- | --- |
| `FLIGHT_SOURCE` | `aerodatabox` | Flight lookups. Each person adds their own key in Settings, which passes through and isn't stored |
| `FLIGHT_SOURCE_KEY` (secret) | your key | Uses one key for everyone instead, behind the limit of 60 requests a minute per address in `wrangler.toml`. Check your plan allows that |
| `PLANE_SOURCE` | `adsbfi` | Live positions in the sky view. Needs adsb.fi's written permission |

To add another source, add an entry to the table in `worker/live.ts` and, for flights, a reader in `src/data/provider.ts`.

## Trying it on your computer

Node 22 or later:

```sh
cd web
npm ci
npm run build
node e2e/server/start.mjs      # the app and a real server with an empty database, on http://localhost:8787
```

For work on the screens, run `npm run dev` beside it for instant reloads.

## Putting it online

On your own Cloudflare account, free plan. The server (`contrail-backend`) must already be there, with migration `0011_links.sql` applied for linking devices. Two ways:

**From GitHub, in the dashboard.** Every change to `main` then goes live by itself, once it builds.

1. In Cloudflare: **Workers & Pages > Create application > From Git repository**, and pick this repository.
2. Name `contrail-web`, path `web`, build command `npm run build`, deploy command `npx wrangler deploy`. Turn off builds for other branches.

**From a terminal:**

```sh
cd web
npm ci
npx wrangler login
npm run deploy
```

It prints an address like `https://contrail-web.<your-name>.workers.dev`. To use your own domain, open the Worker in the Cloudflare dashboard, then **Settings > Domains & Routes > Add**. Pick the address before people sign in: a browser's saved flights and its feed key belong to one address. Set the server's `PLAN_RETURN_URL` to `https://<your address>/premium` when you turn payments on.

Pages and pictures of the app itself are served free and without limit. Only feed, sync and plan requests count towards the plan's 100,000 a day.

## Tests

```sh
npx vitest run        # maths, sync, merging, the Worker, screens with a stand-in server
npm run e2e           # the built app in Chromium, WebKit and Firefox against the real server
```

`npx playwright install` fetches the browsers the first time. Pictures of every screen: `npx playwright test --project=screens`, saved to `web/screens`.

## Browsers

Safari 17.5, Chrome and Edge 123, Firefox 120, or later. Scanning a QR code needs a browser with a barcode reader (Chrome on Android and Mac); elsewhere, paste the key.

## Not here yet

Alerts, passenger rights, airport pages, friends' flights, weather, flight replay, imports from email or files, and languages other than English are in the phone app only.
