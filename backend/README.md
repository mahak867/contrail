# Contrail server (optional)

A small Cloudflare Worker you can run on your own free Cloudflare account. The app works without it. When you paste its address into **Settings > Sync and email import**, it adds these:

1. **Device sync without an account.** Your devices share a random 256-bit sync key (QR code or copy and paste). Flights and settings are encrypted on the device with AES-GCM before they leave it. The server stores only ciphertext, filed under a hash of a value derived from the key. It never sees the key, your flights or your settings.
2. **Server flight checks.** Devices tell the server which flights to check (flight number and date only, no seat or booking code). A Cron Trigger calls AeroDataBox for due flights and keeps one fresh copy that every device reads, so an update doesn't wait for iOS to wake each phone.
3. **Email import.** Forward a booking confirmation to `trips+<code>@your-domain`. The Worker reads the flights out of it, encrypts them to your devices' public key, throws the email away and keeps only the sealed result until a device picks it up. The flights then show up in the app's existing import sheet.
4. **Live pages.** Share one flight as a web page anyone can open in a browser, without the app: open a flight, then **⋯ > Share live page**. The page lives at `https://<your-worker>/s/<id>#<key>` (see [Live pages](#live-pages) below). Only the server address is needed, not a sync key.
5. **Flight feed (optional).** A public feed of flight photos with captions, likes and comments, each post tied to a Contrail flight (route, aircraft and date filled in from the flight). Off until you set `FEED_SECRET`. See [Flight feed](#flight-feed) below.

## What it is not

- **Not instant push.** Real push needs Apple's push service (APNs), which needs a paid Apple Developer account, so this server doesn't send pushes. Devices pick up the fresh copy when they next refresh (foreground, pull to refresh or background refresh). The `statuses` table records `changed_at` for each flight, so an APNs sender could later be added to the cron job without changing the store (see the comment in `src/poller.ts`).
- **Email import needs a domain on Cloudflare.** Email Routing only works for a domain whose DNS is on Cloudflare. A `workers.dev` address alone can't receive mail. Without a domain, leave `EMAIL_DOMAIN` empty: sync and flight checks still work.
- **The free plan has hard limits.** On the free plan nothing is billed: once a daily limit is used up, requests fail until it resets at midnight UTC. A personal setup stays far below the limits (see below).

## Free plan limits it is built for

Checked against developers.cloudflare.com in December 2026:

| Limit (free plan) | How this server stays inside it |
| --- | --- |
| Workers: 100,000 requests a day, 10 ms CPU per request and per cron run, 50 subrequests per run | The app syncs at most once a minute while open. The cron job runs every 10 minutes and makes at most 8 AeroDataBox calls per run. |
| Cron Triggers: 5 per account | Uses 1. |
| D1: 5 million rows read and 100,000 rows written a day, 5 GB storage | All state is in one small D1 database. KV was skipped because its free tier allows only 1,000 writes a day. |
| Email Routing: free | One routing rule sends `trips@` (and, with subaddressing, `trips+anything@`) to the Worker. |

Durable Objects, Queues and paid add-ons aren't used.

## Live pages

- **End-to-end encrypted.** The app makes a random share id, a random 256-bit page key and a random write token for each page. It seals a small summary of the flight with AES-256-GCM (additional data `contrail-share-v1:<id>`) and uploads only the ciphertext. The key travels in the link's `#fragment`, which browsers never send to a server, so the Worker can't read the page it serves.
- **What the page shows.** Flight number, airline, route, scheduled, expected and actual times in each airport's local time, terminals, gates and the baggage belt, status, delay, a countdown, the position while airborne, a landing estimate from the plane's own speed and distance, and a map: the planned great circle, the path the plane actually flew (the app's recorded ADS-B track, thinned to at most 120 points) and the plane. Never the seat, cabin, booking code, notes, travel reason or anyone's name.
- **The map** is drawn on a canvas in the page from a simplified [Natural Earth](https://www.naturalearthdata.com) coastline (public domain) that this Worker serves at `/s/map/land-v1.json` (about 30 KB compressed, cached for a week). No map tiles and no third parties, so nobody else learns that someone is following a flight. A legend and a sentence under the map say the same things in words.
- **Kept up to date.** While a page is live the app uploads the flight again after each refresh in which it changed. The page reloads its data every minute and says how long ago the flight was last confirmed. Between uploads it moves the plane on along the route at its last ground speed (for up to 45 minutes) and marks it "Estimated", and after 30 minutes without news it says so.
- **Ends by itself.** A page expires 6 hours after the flight lands (the app sends the landing time with each upload; the server refuses landing times more than 30 days ahead). After that `/s/<id>/data` answers 404 and the cron job deletes the row. **Stop sharing** in the app deletes it at once.
- **Only its maker can change it.** The write token never leaves the device that made the page; the server stores only `SHA-256(token)`. The token isn't the sync key, so a page isn't linked to your synced data.
- **The page itself** is one static HTML document with inline CSS and JS, allowed by hash in a strict `Content-Security-Policy` (`default-src 'none'`, `connect-src 'self'`). No external scripts, fonts or images, no cookies, no storage, no analytics, `Referrer-Policy: no-referrer`, `X-Robots-Tag: noindex`, and it can't be framed. It follows the reader's light or dark setting.
- **Limits.** 8 KB per sealed summary, 20 new pages an hour per IP, at most 500 live pages on one server, and the usual 120 requests a minute per IP (the page's once-a-minute reload stays far below that).

Live pages need no new setup: after `git pull`, apply the migration and redeploy (steps 5 and 8 below). To look at the page without deploying anything, run `node scripts/share-page-demo.mjs` (Node 22.18 or later) and open one of the links it prints: it serves the page with made-up, encrypted flights on `localhost`.

## Flight feed

Friends → **Flight feed** in the app. People post a photo (or just a caption) from one of their flights; the flight number, route, aircraft, registration and date are filled in from the flight. Others can like, comment, follow, report and block.

### Accounts: no Sign in with Apple yet

Sign in with Apple needs the paid Apple Developer Program, so it isn't used yet. Instead:

- Each device makes its own random 256-bit **feed key** and keeps it in the Keychain. The app sends it as `Authorization: Bearer <64 hex>`, like sync and live pages; the server stores only `SHA-256` of it.
- The person picks a **display name** (2 to 30 characters). That is all anyone else sees.
- The feed key is **not** the sync key, so a public post can't be linked to anyone's synced flights.
- What this means: an account belongs to one device. Deleting the app (or the Keychain item) loses access to it, and a second device makes a second account. **Delete my feed account** in the app removes the account with every post, photo, comment and like.
- Ready for later: accounts live in `accounts`, and the keys that open them in `account_keys` with a `kind` column. Adding Sign in with Apple is a new route that verifies Apple's identity token and adds a row with `kind = 'apple'` to the same account; posts, likes and follows don't change.

### What is stored, and where

| Data | Where |
| --- | --- |
| Accounts, posts, comments, likes, follows, blocks, reports | D1 (`migrations/0003_social.sql`) |
| Photos | R2 bucket `PHOTOS` if you bind one, otherwise D1. The app sends a JPEG at most 1600 points on the long side (usually 200-600 KB; 1.5 MB cap). R2's free tier is 10 GB, but Cloudflare may ask for a payment method before it turns R2 on, so D1 is the default. A free D1 database is capped in size (500 MB when this was written; check developers.cloudflare.com), which is roughly 1,500 feed photos next to everything else. |
| Thumbnails | Made by the optional background helper (`../oracle/`). Without it the app shows the full photo. |

Every photo URL is signed with HMAC-SHA256 under `FEED_SECRET` and expires: uploads after 15 minutes, reads after one to two hours. An upload URL works only with its owner's bearer token, and the Worker checks the bytes really are a JPEG or PNG.

### Safety

- **Word filter.** Common swear words are masked (`f***`); slurs are refused (they are stored as SHA-256 hashes in `src/moderation.ts`, not spelled out). Web addresses are refused in posts and comments to keep spam out. Display names can't contain any of these.
- **Reports.** Report a post or comment as spam, offensive, unsafe or other. Once `REPORT_HIDE_THRESHOLD` different people (default 3) have reported it, it is **held**: hidden from everyone but its author until you review it.
- **Blocks.** Blocking someone hides their posts and comments from you and yours from them, and ends following both ways.
- **Rate limits** (per account): 10 posts an hour and 30 a day, 20 uploads an hour, 60 comments an hour, 300 likes an hour, 20 reports a day, 60 follows or blocks an hour; 5 new accounts an hour per IP; 600 photo reads a minute per IP.
- **Background checks (optional).** With the helper running, each new post is checked too, and a flagged one is held for review. A check never deletes anything.

### Moderating

Set a moderator key and call the routes with curl (there is no web page for this yet):

```sh
openssl rand -hex 32            # keep this somewhere safe
npx wrangler secret put MOD_TOKEN

curl -H "Authorization: Bearer $MOD_TOKEN" https://<your-worker>/v1/mod/queue
curl -H "Authorization: Bearer $MOD_TOKEN" -H "content-type: application/json" \
  -d '{"kind":"post","id":"<post id>","action":"approve"}' https://<your-worker>/v1/mod/review     # or "remove"
curl -H "Authorization: Bearer $MOD_TOKEN" -H "content-type: application/json" \
  -d '{"accountId":"<account id>","suspended":true}' https://<your-worker>/v1/mod/suspend
```

`remove` deletes the photo at once and the post's row after 30 days. `suspended` hides everything an account posted and stops it posting; `false` undoes it.

### Turning it on

After the steps in [Deploy it](#deploy-it-to-your-own-cloudflare-account) (or `git pull` on an existing server):

```sh
openssl rand -base64 48         # paste when asked
npx wrangler secret put FEED_SECRET
npx wrangler d1 migrations apply contrail --remote
npx wrangler deploy
```

Optional: R2 photos (uncomment `[[r2_buckets]]` in `wrangler.toml` after `npx wrangler r2 bucket create contrail-photos`), a moderator key (above), and the background helper (`../oracle/INSTALL.md`, which also needs `npx wrangler secret put JOBS_TOKEN`).

### Feed API

All need the device's `Authorization: Bearer <64 hex>` except `/ph/`.

| Route | What it does |
| --- | --- |
| `PUT /v1/social/me`, `GET`, `DELETE` | Make or rename this device's account (`displayName`), read it, delete it and everything it posted. |
| `POST /v1/social/uploads` | `{type, bytes, width, height}` → a signed upload URL. |
| `PUT /v1/social/uploads/<id>?exp&sig` | The photo's bytes (`image/jpeg` or `image/png`). |
| `GET /v1/social/posts` | `scope=all\|following\|mine`, `author=<id>`, `routes=LHR-DEL,…` (either direction), `before=<cursor>`, `limit` (up to 50). Newest first; `next` is the cursor for the next page. |
| `POST /v1/social/posts` | `{caption, photoId?, flight?: {number, airline, from, to, date, aircraft, registration}}`. |
| `GET`, `DELETE /v1/social/posts/<id>` | One post; delete your own. |
| `PUT`, `DELETE /v1/social/posts/<id>/like` | Like and unlike. |
| `GET`, `POST /v1/social/posts/<id>/comments` | Comments, oldest first (`after=<cursor>`); add one (`{text}`, up to 300 characters). |
| `DELETE /v1/social/comments/<id>` | Your comment, or any comment on your post. |
| `POST /v1/social/reports` | `{kind: post\|comment, id, reason: spam\|offensive\|unsafe\|other, note?}`. |
| `PUT`, `DELETE /v1/social/follows/<account>`, `GET /v1/social/follows` | Follow, stop, list. |
| `PUT`, `DELETE /v1/social/blocks/<account>`, `GET /v1/social/blocks` | Block, unblock, list. |
| `GET /ph/<photo>/<full\|thumb>?exp&sig` | A photo, by the signed URL in a post. |
| `/v1/mod/...` | Moderation (`MOD_TOKEN`), above. |
| `/v1/jobs/...` | The background helper (`JOBS_TOKEN`), see `../oracle/README.md`. |

## Privacy and abuse protection

- Every request except `GET /v1/info`, the live pages under `/s/` and signed feed photos under `/ph/` needs `Authorization: Bearer <token>`. The token is derived from the sync key with HKDF. The server stores only `SHA-256(token)`.
- Synced data is AES-256-GCM ciphertext made on the device. Email results are sealed to an X25519 public key derived from the sync key, so only your devices can open them.
- Request and email bodies are never logged, and Workers Logs is off in `wrangler.toml`.
- Browsers are refused: any request with an `Origin` header gets 403 and there are no CORS headers, so a web page can't call the API. The only exception is a live page reading its own data from `/s/<id>/data` on the same origin.
- Size caps: 1 MB for the sync document, 16 KB for other requests, 2 MB per email. Only `application/json` bodies are accepted.
- Rate limits (fixed windows in D1): 120 requests a minute per IP, 60 a minute per sync key, 25 emails a day per import address, 10 new import addresses an hour per IP. AeroDataBox calls are capped per key per day (`DAILY_POLL_BUDGET`).
- Clean-up: finished flights after 6 hours, live pages 6 hours after landing, email results after 30 days, sync data untouched for 400 days.

### Your AeroDataBox key

Pick one of these, or neither (then server flight checks stay off and the app works as before):

- **Server key:** store your own key as a Worker secret (`AERODATABOX_KEY`). It never leaves Cloudflare.
- **Device key:** set `KEY_WRAP_SECRET` instead, and turn on **Share my AeroDataBox key with my server** in the app. The key goes to your server over HTTPS and is stored encrypted with a key derived from `KEY_WRAP_SECRET`. This is encryption at rest on your own server, not end-to-end: the Worker has to read the key to call AeroDataBox. Turning the switch off deletes it.

## API

| Route | What it does |
| --- | --- |
| `GET /v1/info` | API version, which features are on, and the import address domain. No auth. |
| `GET /v1/sync`, `PUT /v1/sync` | Read or replace the encrypted sync document. `PUT` sends `baseVersion`; if another device saved first you get `409` with the current document, merge, and retry. |
| `DELETE /v1/data` | Deletes everything stored for this key. |
| `PUT /v1/watch` | The flights to check (up to 30): `fkey` (`UA841\|2030-03-17`), departure and arrival times. |
| `PUT /v1/provider-key`, `DELETE /v1/provider-key` | Share or remove your AeroDataBox key (needs `KEY_WRAP_SECRET`). |
| `GET /v1/feed?since=<ms>` | Flight statuses that changed since a time. |
| `PUT /v1/inbox`, `GET /v1/inbox`, `POST /v1/inbox/ack` | Register the email code and public key, fetch sealed email results, and delete them once imported. |
| `PUT /v1/share/<id>`, `DELETE /v1/share/<id>` | Create or update a live page (`blob`, `arrival` in Unix seconds), or stop it. The bearer token is the page's own write token; the first upload claims the id. |
| `GET /s/<id>` | The live page. No auth. |
| `GET /s/map/land-v1.json` | The coastline the live page draws its map on. No auth, same origin only. |
| `GET /s/<id>/data` | The page's ciphertext, `updatedAt` and `expiresAt`, until 6 hours after landing. No auth. |

## Run the tests

Node 22 or newer:

```sh
cd backend
npm ci
npm test            # vitest inside the real Workers runtime (workerd), with a local D1
npm run typecheck
```

GitHub Actions runs the same on every pull request that changes `backend/` (`.github/workflows/backend-tests.yml`). It never deploys.

## Deploy it to your own Cloudflare account

Everything below runs on your own machine and uses only the free plan. Nothing in this repository deploys by itself.

1. **Install Node.js** 22 LTS or newer from https://nodejs.org (or `brew install node`).
2. **Get the code and install:**
   ```sh
   git clone https://github.com/mahak867/contrail.git
   cd contrail/backend
   npm ci
   ```
3. **Sign in to Cloudflare** (opens the browser; create a free account there first if you don't have one):
   ```sh
   npx wrangler login
   ```
4. **Create the database** and copy the `database_id` it prints into `wrangler.toml`, replacing `00000000-0000-0000-0000-000000000000`:
   ```sh
   npx wrangler d1 create contrail
   ```
5. **Create the tables:**
   ```sh
   npx wrangler d1 migrations apply contrail --remote
   ```
6. **Optional: server flight checks.** Either store your own AeroDataBox key:
   ```sh
   npx wrangler secret put AERODATABOX_KEY
   ```
   or let devices share theirs. Make a long random secret and paste it when asked:
   ```sh
   openssl rand -base64 48
   npx wrangler secret put KEY_WRAP_SECRET
   ```
7. **Optional: email import.** If you have a domain on Cloudflare, set `EMAIL_DOMAIN = "your-domain.com"` in `wrangler.toml`. If you read dates like 03/04/2025 as March 4, also set `DATE_ORDER = "MDY"`. To accept mail only from yourself, set `ALLOWED_SENDERS = "you@example.com"`.
8. **Deploy:**
   ```sh
   npx wrangler deploy
   ```
   The first time, Wrangler asks you to choose a free `workers.dev` subdomain. It prints the address, like `https://contrail-backend.<your-subdomain>.workers.dev`.
9. **Email Routing** (only with a domain, after step 8, because the rule needs the deployed Worker). In the Cloudflare dashboard, open your domain, then **Email > Email Routing**:
   1. Turn on Email Routing and let it add the DNS records it suggests.
   2. In **Settings**, turn on **Subaddressing**, so `trips+code@` reaches the `trips@` rule.
   3. In **Routing rules**, create a custom address `trips` with the action **Send to a Worker** and choose `contrail-backend`.
10. **Connect the app:** in Contrail, open **Settings > Sync and email import**, paste the Worker address and tap **Connect**. Tap **Create a sync key** on the first device and **Join** (scan or paste) on the others. The import address shows after the next sync.

To update later: `git pull`, then steps 5 and 8 again. To remove everything: `npx wrangler delete` and `npx wrangler d1 delete contrail`.

### Optional: deploy from GitHub Actions

Only if you want a button in GitHub instead of running step 8 yourself. You create the token; it isn't part of this repository.

1. Commit your `database_id` in `wrangler.toml` (it is an identifier, not a secret).
2. In the Cloudflare dashboard, open **My Profile > API Tokens > Create Token**, start from the **Edit Cloudflare Workers** template, add the permission **Account > D1 > Edit**, limit it to your account, and create it.
3. In the GitHub repository, open **Settings > Secrets and variables > Actions** and add `CLOUDFLARE_API_TOKEN` (the token) and `CLOUDFLARE_ACCOUNT_ID` (shown on the Workers overview page).
4. Add `.github/workflows/backend-deploy.yml`:
   ```yaml
   name: Deploy backend
   on: workflow_dispatch
   jobs:
     deploy:
       runs-on: ubuntu-latest
       defaults:
         run:
           working-directory: backend
       env:
         CLOUDFLARE_API_TOKEN: ${{ secrets.CLOUDFLARE_API_TOKEN }}
         CLOUDFLARE_ACCOUNT_ID: ${{ secrets.CLOUDFLARE_ACCOUNT_ID }}
       steps:
         - uses: actions/checkout@v4
         - uses: actions/setup-node@v4
           with:
             node-version: 22
         - run: npm ci
         - run: npx wrangler d1 migrations apply contrail --remote
         - run: npx wrangler deploy
   ```
   Run it from the **Actions** tab. Secrets set with `wrangler secret put` stay on Cloudflare and aren't touched by a deploy.

## Files

- `src/index.ts`: the Worker's `fetch`, `scheduled` and `email` handlers.
- `src/api.ts`, `src/http.ts`, `src/ratelimit.ts`: the HTTP API, caps and limits.
- `src/crypto.ts`: HKDF, AES-GCM, X25519 sealing and key wrapping. The fixed test vectors match `ContrailTests/BackendClientTests.swift`.
- `src/poller.ts`, `src/schedule.ts`: when to check each flight, and the AeroDataBox calls.
- `src/share.ts`, `src/sharePage.ts`: live pages, and the page itself. The fixed test vector matches `ContrailTests/LiveShareTests.swift`.
- `src/shareMap.ts`, `src/shareLand.ts`: the map's coastline, generated from Natural Earth 1:50m land (public domain) by `scripts/gen-land.mjs`.
- `scripts/share-page-demo.mjs`: serves the live page on your computer with made-up flights, for a look or screenshots.
- `src/email.ts`, `src/importParser.ts`: email decoding (postal-mime) and a TypeScript port of the app's `ImportParser.swift`.
- `src/airports.ts`: IATA codes from OpenFlights (ODbL), generated by `npm run airports`.
- `src/social.ts`, `src/photos.ts`, `src/moderation.ts`, `src/modqueue.ts`, `src/jobs.ts`: the flight feed, its photos, word filter, moderation queue and background jobs.
- `migrations/`: the D1 schema.
