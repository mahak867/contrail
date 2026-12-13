# Contrail server (optional)

A small Cloudflare Worker you can run on your own free Cloudflare account. The app works without it. When you paste its address into **Settings > Sync and email import**, it adds three things:

1. **Device sync without an account.** Your devices share a random 256-bit sync key (QR code or copy and paste). Flights and settings are encrypted on the device with AES-GCM before they leave it. The server stores only ciphertext, filed under a hash of a value derived from the key. It never sees the key, your flights or your settings.
2. **Server flight checks.** Devices tell the server which flights to check (flight number and date only, no seat or booking code). A Cron Trigger calls AeroDataBox for due flights and keeps one fresh copy that every device reads, so an update doesn't wait for iOS to wake each phone.
3. **Email import.** Forward a booking confirmation to `trips+<code>@your-domain`. The Worker reads the flights out of it, encrypts them to your devices' public key, throws the email away and keeps only the sealed result until a device picks it up. The flights then show up in the app's existing import sheet.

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

## Privacy and abuse protection

- Every request except `GET /v1/info` needs `Authorization: Bearer <token>`. The token is derived from the sync key with HKDF. The server stores only `SHA-256(token)`.
- Synced data is AES-256-GCM ciphertext made on the device. Email results are sealed to an X25519 public key derived from the sync key, so only your devices can open them.
- Request and email bodies are never logged, and Workers Logs is off in `wrangler.toml`.
- Browsers are refused: any request with an `Origin` header gets 403 and there are no CORS headers, so a web page can't call the API.
- Size caps: 1 MB for the sync document, 16 KB for other requests, 2 MB per email. Only `application/json` bodies are accepted.
- Rate limits (fixed windows in D1): 120 requests a minute per IP, 60 a minute per sync key, 25 emails a day per import address, 10 new import addresses an hour per IP. AeroDataBox calls are capped per key per day (`DAILY_POLL_BUDGET`).
- Clean-up: finished flights after 6 hours, email results after 30 days, sync data untouched for 400 days.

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
- `src/email.ts`, `src/importParser.ts`: email decoding (postal-mime) and a TypeScript port of the app's `ImportParser.swift`.
- `src/airports.ts`: IATA codes from OpenFlights (ODbL), generated by `npm run airports`.
- `migrations/`: the D1 schema.
