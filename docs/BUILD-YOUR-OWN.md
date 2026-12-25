# Build your own copy of Contrail

This guide takes you from a fresh copy of this repository to your own Contrail: the iPhone app, the server and its
database on your own Cloudflare account, and the web app. Everything here runs on free plans. Your copy never talks to
the original developer's server: every address, id and name below is a setting you replace with your own.

The [licence](../LICENSE) lets you copy, change, build and share Contrail for non-commercial purposes only. Before you
share your copy with other people, read [What you can't reuse](#what-you-cant-reuse) and [Data sources](#data-sources).

## What you need

- A GitHub account, to fork or clone this repository.
- A free Cloudflare account, for the server, its database and the web app.
- Node.js 22 or newer and npm, for the server and the web app.
- For the iPhone app: a Mac with Xcode, or Windows with xtool ([WINDOWS.md](../WINDOWS.md)). A free Apple ID is enough
  to run it on your own iPhone ([INSTALL.md](../INSTALL.md)); the App Store needs a paid Apple Developer account.

The server and the web app are optional. The iPhone app works on its own, with your flights kept on the device.

## 1. Get the code

```sh
git clone https://github.com/<you>/contrail.git
cd contrail
```

## 2. The server and its database (optional)

Full details, including every secret and limit, are in [backend/README.md](../backend/README.md). The short version:

```sh
cd backend
npm ci
npm test                      # the server's tests, no account needed
npx wrangler login            # your own Cloudflare account
npx wrangler d1 create contrail
```

Then change these settings in `backend/wrangler.toml`:

| Setting | Change it to |
|---|---|
| `database_id` | The id that `wrangler d1 create` printed for your database |
| `name` | Any name for your Worker; `contrail-backend` is fine on your own account |
| `EMAIL_DOMAIN` | Your own domain, or leave it empty to turn email import off |

Then:

```sh
npx wrangler d1 migrations apply contrail --remote
npx wrangler secret put KEY_WRAP_SECRET   # a long random string, e.g. from: openssl rand -hex 32
npx wrangler secret put FEED_SECRET       # only if you want the flight feed; another long random string
npx wrangler deploy
```

Wrangler prints your server's address, such as `https://contrail-backend.<your-subdomain>.workers.dev`. You'll type
it into the iPhone app and the helper. Other secrets (`AERODATABOX_KEY`, `MOD_TOKEN`, `EARLY_LIST_KEY`, `JOBS_TOKEN`)
are optional and listed at the bottom of `wrangler.toml`. Never put a secret in a file you commit.

To try the server without an account first: `npx wrangler d1 migrations apply contrail --local`, then
`npx wrangler dev`, then open `http://localhost:8787/v1/info`.

The optional background helper (feed thumbnails) is in [oracle/](../oracle/README.md); copy `oracle/.env.example` to
`.env` and put your own server address and `JOBS_TOKEN` in it.

## 3. The web app (optional)

Full details are in [web/README.md](../web/README.md). The web app needs your server from step 2 on the same
Cloudflare account.

Change these settings first:

| Where | Setting | Change it to |
|---|---|---|
| `web/wrangler.toml` | `name` | Any name for your site's Worker |
| `web/wrangler.toml` | `service` under `[[services]]` | The `name` of your server's Worker from step 2 |
| `web/src/feed/Overlays.tsx` | `CONTACT` | Your own email address |
| Build setting | `SITE_URL` | Your site's address, for share previews (see web/README.md) |
| `web/src/app/preview.ts` | the preview switch | Leave it on until your copy is ready to launch |

Then:

```sh
cd web
npm ci
npm run build
npx vitest run                # unit tests
npx wrangler deploy
```

The browser tests (`npx playwright install`, then `npx playwright test`) need Playwright's browsers.

## 4. The iPhone, Watch and Mac apps

Change these settings before you build:

| Where | Setting | Change it to |
|---|---|---|
| `Config/Base.xcconfig` | `BUNDLE_PREFIX` | Your own reverse domain, e.g. `com.yourname` |
| `Config/Base.xcconfig` | `DEVELOPMENT_TEAM` | Your Apple team id, or leave it empty and pick a team in Xcode |
| `Contrail/App/AppLinks.swift` | `privacyPolicy`, `support`, `contactEmail` | Your own privacy page, support page and email |

Then generate the project and build it as [INSTALL.md](../INSTALL.md) describes (Mac with Xcode, or Windows with
xtool). Running the tests needs a Mac: open `Contrail.xcodeproj` and choose **Product > Test**, or let GitHub Actions
run `.github/workflows/ios-tests.yml` on your fork.

The app has no server address built in. To use your server from step 2, open **Settings > Sync and email import** in
the app and type your server's address there.

## Data sources

You may use Contrail's code for non-commercial purposes under its licence, but the live data it fetches belongs to other services, each with
its own terms. A licence for the code gives you no rights to their data. Read
[docs/DATA-SOURCES.md](DATA-SOURCES.md) before you share your copy: several sources allow only personal,
non-commercial use, or need written permission or a paid plan for a public app. Use your own keys and accounts, and
ask each service yourself.

## What you can't reuse

The licence covers the code, for non-commercial use only. It doesn't give you the name **Contrail** or its icons (the app icons in `Contrail/Assets.xcassets`,
`ContrailWatch/Assets.xcassets` and `web/public/icons`). If you publish your copy, give it your own name and icon, so nobody mistakes it for the original.

Third-party material keeps its own licence: see [THIRD_PARTY_NOTICES.md](../THIRD_PARTY_NOTICES.md) and the airport
data note in the README.

## Checked from a fresh clone

On December 25, 2026, from a fresh clone on Linux:

- Server: `npm ci`, `npm test` (311 tests passed), `npm run typecheck`, local database migrations (all 11 applied) and
  `wrangler dev` answering `/v1/info`.
- Web app: `npm ci`, `npm run build`, unit tests (188 passed).

Not tried from a fresh clone: deploying to a new Cloudflare account, the browser tests, and the iPhone, Watch and Mac
builds (no Mac here; GitHub Actions builds and tests them on every change).
