# Keepsky server (optional)

A small Cloudflare Worker you can run on your own free Cloudflare account. The app works without it. When you paste its address into **Settings > Sync and email import**, it adds these:

1. **Device sync without an account.** Your devices share a random 256-bit sync key (QR code or copy and paste). Flights and settings are encrypted on the device with AES-GCM before they leave it. The server stores only ciphertext, filed under a hash of a value derived from the key. It never sees the key, your flights or your settings.
2. **Server flight checks.** Devices tell the server which flights to check (flight number and date only, no seat or booking code). A Cron Trigger calls AeroDataBox for due flights and keeps one fresh copy that every device reads, so an update doesn't wait for iOS to wake each phone.
3. **Email import.** Forward a booking confirmation to `trips+<code>@your-domain`. The Worker reads the flights out of it, encrypts them to your devices' public key, throws the email away and keeps only the sealed result until a device picks it up. The flights then show up in the app's existing import sheet.
4. **Live pages.** Share one flight as a web page anyone can open in a browser, without the app: open a flight, then **⋯ > Share live page**. The page lives at `https://<your-worker>/s/<id>#<key>` (see [Live pages](#live-pages) below). Only the server address is needed, not a sync key.
5. **Flight feed (optional).** A public feed of flight photos with captions, likes and comments, each post tied to a Keepsky flight (route, aircraft and date filled in from the flight). Off until you set `FEED_SECRET`. See [Flight feed](#flight-feed) below.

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
- What this means: an account belongs to the devices that hold a key to it. A new device starts without an account; to use the one you have, link it with a code ([Linked devices](#linked-devices)). Deleting the app (or the Keychain item) loses that device's key, and with the last key goes the way back in, so a second linked device is also a spare. **Delete my feed account** in the app removes the account with every post, photo, comment and like, on every linked device.
- Ready for later: accounts live in `accounts`, and the keys that open them in `account_keys` with a `kind` column. Adding Sign in with Apple is a new route that verifies Apple's identity token and adds a row with `kind = 'apple'` to the same account; posts, likes and follows don't change.

### Linked devices

A browser, an Android phone or another iPhone can join the feed account you already have (`src/links.ts`, `migrations/0011_links.sql`; apply the migration before deploying the version with this, because deleting an account reads its table).

1. On a device that is signed in: feed menu → **Linked devices** → **Link a browser or phone**. The server answers with a code like `K7QM-3XVD`.
2. On the new device, type the code. The device makes its own random key as every device does, and the server adds that key to the account. No key ever travels between devices, and a signed-out device's key opens nothing.

- **The code** is 8 characters from 31 (no 0, O, 1, I or L), works once and for 5 minutes, and there is one per account: a new one replaces the last. Case, spaces and dashes don't matter when typing it. The server stores only a SHA-256 of it that `FEED_SECRET` goes into, so reading the database doesn't give it away.
- **Guessing is hopeless.** 10 tries an hour per key and per network (an IPv6 /64 counts as one), and 1,000 failed tries an hour from everyone together, against 8.5 × 10¹¹ codes; the sum is at the top of `src/links.ts`. Someone with many networks could use that ceiling up and keep others from linking until the hour ends, and nothing else. A wrong, used, expired or malformed code gets the same answer.
- **The first device signs others out.** A linked device can post, link and delete the account, but only the device that made the account (`kind = 'device'`) can sign other devices out, so a leaked code can't lock the owner out. Any device can sign itself out; when the first one does, the oldest device left takes its place. A code still gives posting access for its five minutes: never give one to anyone. At most 10 devices per account.
- **Signing out** another device (`DELETE /v1/social/links/<id>`) works at once and also drops a code it may have made. A device leaves by itself with `DELETE /v1/social/links/current`; its own `<id>` gets 400 `use_sign_out`, so a tap on the wrong row can't lock anyone out, and the last device gets 409 `last_device`, because nobody could reach the account's posts any more. For that there is `DELETE /v1/social/me`.
- **Names** are what each device called itself, up to 40 characters, seen only by the account's own devices. A device without one shows as "First device" or "Linked device".
- **Limits** can be changed like the others: `RATE_LINK_CODES_PER_HOUR` (10 per account), `RATE_LINK_CODES_PER_HOUR_PER_IP` (30), `RATE_LINK_TRIES_PER_HOUR` (10), `RATE_LINK_TRIES_PER_HOUR_PER_IP` (10), `RATE_LINK_FAILURES_PER_HOUR` (1,000, for the whole server).

### What is stored, and where

| Data | Where |
| --- | --- |
| Accounts, posts, comments, likes, follows, blocks, reports | D1 (`migrations/0003_social.sql`, indexes in `0004_feed_scale.sql`, each photo's placeholder colour in `0008_media.sql`) |
| Friends' codes and requests, who compares with whom, and the totals of people who compare (never their flights; deleted when they stop) | D1 (`migrations/0014_friends.sql`) |
| Linked devices' names, and codes waiting to be typed in (hashed, gone once used or within 10 minutes of expiring) | D1 (`migrations/0011_links.sql`) |
| Photos | R2 bucket `PHOTOS` if you bind one, otherwise D1 (see [Photo storage: D1 or R2](#photo-storage-d1-or-r2)). The app sends a JPEG at most 2,048 pixels on the long side, upright, with no location or camera details, usually 300-900 KB (1.5 MB cap, under D1's 2 MB per row). R2's free tier is 10 GB, but Cloudflare may ask for a payment method before it turns R2 on, so D1 is the default. A free D1 database is capped in size (500 MB when this was written; check developers.cloudflare.com), which is roughly 600 feed photos with their feed-sized copies next to everything else. |
| Thumbnails | Sent by the app with the photo (a feed-sized copy, 1,080 pixels on the long side, usually 80-180 KB, 250 KB cap), stored next to the photo as its `thumb`. For photos from older apps, the optional background helper (`../oracle/`) makes one; without either the app shows the full photo. |

Every photo URL is signed with HMAC-SHA256 under `FEED_SECRET` and expires: uploads after 15 minutes, reads after 6 to 12 hours. An upload URL works only with its owner's bearer token, and the Worker checks the bytes really are a JPEG or WebP (HEIC is turned into JPEG on the phone). Photos posted earlier as PNG are still served.

### Photo storage: D1 or R2

Where photo bytes go is chosen by one binding, with no code change:

- **No `PHOTOS` binding (the default):** photos and thumbnails go into D1's `photo_blobs` table. Free, nothing to set up, fine for a small group (D1's free 500 MB holds roughly 600 photos with their feed-sized copies next to everything else).
- **`PHOTOS` bound to an R2 bucket:** new photos and thumbnails go to R2 under `feed/<photo id>/full` and `feed/<photo id>/thumb`. Uncomment the `[[r2_buckets]]` block in `wrangler.toml` after `npx wrangler r2 bucket create contrail-photos`, and deploy. `GET /v1/info` then reports `socialPhotos: "r2"`.

Each photo row remembers where its bytes went (`photos.storage`, `d1` or `r2`), so switching is safe in either direction for what is already posted:

- **D1 → R2:** older photos keep being read from D1; only new uploads go to R2. Nothing needs copying. (To move old ones, copy each `photo_blobs` row to its R2 key and set `storage = 'r2'`; there is no script for this yet.)
- **R2 → D1:** keep the bucket bound until the photos stored there are gone, because a photo whose row says `r2` can only be read through the binding. Remove it and those photos answer 404 while new ones go to D1.

Deleting a post, an account or a stale upload removes the bytes from wherever they are, R2 keys in batches of up to 1,000.

### Safety

- **Word filter.** Common swear words are masked (`f***`); slurs are refused (they are stored as SHA-256 hashes in `src/moderation.ts`, not spelled out). Web addresses are refused in posts and comments to keep spam out. Display names can't contain any of these.
- **Reports.** Report a post or comment as spam, offensive, unsafe or other. Once `REPORT_HIDE_THRESHOLD` different people (default 3) have reported it, it is **held**: hidden from everyone but its author until you review it.
- **Account reports.** An account can be reported the same way (`kind: "account"`), for what its profile shows next to everything it posts: the avatar and the bio. The first report puts it in the moderation queue; at the threshold its avatar is **held** (no longer served, so the app shows the initial) until you approve it or clear it.
- **Blocks.** Blocking someone hides their posts and comments from you and yours from them, and ends following both ways.
- **Rate limits** (per account): 10 posts an hour and 30 a day, 20 uploads an hour, 60 comments an hour, 300 likes or unlikes an hour, 20 reports a day, 60 follows, blocks or undoing either an hour. Per IP, so one network can't get round them with many accounts: 60 posts, 120 uploads, 300 comments, 1,500 likes and 300 follows an hour, 100 reports a day, 5 new accounts an hour, and 600 photo reads a minute that miss the edge cache. Every one can be changed with a `RATE_*` variable (see [Scaling the flight feed](#scaling-the-flight-feed)); an answer of 429 carries `Retry-After` with the seconds left in the window. A refused request is counted nowhere and writes nothing, so a client that keeps knocking can't use up the day's D1 writes.
- **Caps.** 1,000 follows and 1,000 blocks per account, 10 uploads not yet posted, 50 posts per page, 40 routes per "Your routes" request, and 200,000 D1 rows a day per account for the dearest "Following" pages (below).
- **Repeats.** A new post, comment or upload ticket sent with an `Idempotency-Key` header (up to 64 letters, digits and dashes; the app sends its outbox item's id) is done once: a repeat with the same key within 24 hours gets the first answer back, with `Idempotent-Replayed: true`. A repeat while the first is still running gets 409 `request_in_progress`; the same key used for something else gets 422 `idempotency_key_reused`.
- **Background checks (optional).** With the helper running, each new post is checked too, and a flagged one is held for review. Every image people see gets its own check: a post's photo and, when the app sent one, its thumbnail (the image small feed cards and the profile grid show), and a new avatar with its thumbnail, together with the bio. A flagged avatar is held and the account goes to the queue with a report from the check. A check never deletes anything. The app's own thumbnail is taken only until its photo is put on a post or an avatar (after that, 409 `photo_attached`), so nothing can swap it once the check is queued.

### Moderating

Set a moderator key and call the routes with curl (there is no web page for this yet):

```sh
openssl rand -hex 32            # keep this somewhere safe
npx wrangler secret put MOD_TOKEN

curl -H "Authorization: Bearer $MOD_TOKEN" "https://<your-worker>/v1/mod/queue?limit=50"   # then &postsAfter=<nextPosts>, &commentsAfter=<nextComments>, &accountsAfter=<nextAccounts>
curl -H "Authorization: Bearer $MOD_TOKEN" -H "content-type: application/json" \
  -d '{"kind":"post","id":"<post id>","action":"approve"}' https://<your-worker>/v1/mod/review     # or "remove"
curl -H "Authorization: Bearer $MOD_TOKEN" -H "content-type: application/json" \
  -d '{"kind":"account","id":"<account id>","action":"clear"}' https://<your-worker>/v1/mod/review  # or "approve"
curl -H "Authorization: Bearer $MOD_TOKEN" -H "content-type: application/json" \
  -d '{"accountId":"<account id>","suspended":true}' https://<your-worker>/v1/mod/suspend
```

`remove` deletes the photo at once and the post's row after 30 days. For an account (listed under `accounts` in the queue, with its bio, whether it has an avatar and whether that is held), `approve` keeps the profile as it is and serves a held avatar again, and `clear` deletes the avatar with its bytes and empties the bio; both resolve its reports. `suspended` hides everything an account posted and stops it posting; `false` undoes it.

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
| `POST /v1/social/links` | `{code, expiresAt}`: a code for another device to join this account with, `expiresAt` in milliseconds. 409 `too_many_devices` at 10. |
| `POST /v1/social/links/claim` | `{code, name}` with the new device's own key → `{account}`, as `GET /v1/social/me` gives it. 404 `link_code_invalid` (wrong, used or expired), 409 `already_has_account` (this key has one), 409 `too_many_devices`. |
| `GET /v1/social/friends` | `{friends: [{id, displayName, avatar, comparing: on\|asked\|asks\|off, totals}], requests, invite, mayAsk, sharing}`. A friend is someone you follow who follows you. `totals` only while `comparing` is `on`. |
| `POST /v1/social/friends/invite` | `{invite: {code, expiresAt, url}}`: a code friends can ask to connect with for 7 days. The one before stops working. `url` opens it in the web app and is there only when `WEB_APP_URL` is set. |
| `GET /v1/social/friends/invites/<code>` | `{person, friends}`: whose code it is. 404 `invite_invalid` for a wrong, expired or replaced code, and when either of you blocked the other. |
| `POST /v1/social/friends/requests` | `{code, via: link\|code}` → `{state: asked\|friends}`. `PUT` or `DELETE /v1/social/friends/requests/<account>` accepts or declines; accepting makes you follow each other. |
| `PUT`, `DELETE /v1/social/friends/<account>/compare` | `{card}` asks a friend to compare totals, or says yes to being asked → `{comparing: asked\|on}`; `DELETE` says no or stops. Starting one gets 402 `premium_needed` without Premium once plans are on; answering never does. |
| `GET /v1/social/friends/<account>/compare` | `{friend, year, me, them, bothBeenTo}`. 404 `not_comparing` until both said yes. |
| `PUT /v1/social/friends/card` | `{card}`: new totals after a flight → `{saved}`. Kept only while you compare with someone, and only from the device whose flights they are. |
| `GET /v1/social/links` | `{devices: [{id, name, kind: device\|linked, createdAt, current}]}`, oldest first. |
| `DELETE /v1/social/links/<id>`, `/v1/social/links/current` | Sign another device out, or this one → `{signedOut: true}`. 404 `device_not_found`, 400 `use_sign_out`, 409 `last_device`. |
| `POST /v1/social/uploads` | `{type, bytes, width, height, tint?}` → `uploadURL` and `thumbUploadURL`, both signed. Takes `Idempotency-Key`: a repeat gets the same photo with fresh URLs until its bytes are in. Sides 16 to 4,096 pixels, at most 4,096 × 3,072 pixels in all. `tint` is the photo's main colour as `#rrggbb`, shown while it loads. |
| `PUT /v1/social/uploads/<id>?exp&sig` | The photo's bytes (`image/jpeg` or `image/webp`, at most 1.5 MB; a larger `Content-Length` is refused with 413 before anything is read). |
| `PUT /v1/social/uploads/<id>/thumb?exp&sig` | The app's feed-sized thumbnail (`image/jpeg`, at most 250 KB and 1,080 pixels on the long side, the same shape as the photo). One per photo: a second gets 409, and so does one sent after the photo is on a post or avatar (`photo_attached`). Closes the helper's thumbnail job for that photo. Code in `src/media.ts`. |
| `GET /v1/social/posts` | `scope=all\|following\|mine`, `author=<id>`, `routes=LHR-DEL,…` (either direction), `before=<cursor>`, `limit` (up to 50). Newest first; `next` is the cursor for the next page. |
| `GET /v1/social/posts?scope=foryou` | Ranked for the reader ("For you"): `airport=DEL` or `aircraft=A350` narrows it, `before=<cursor>`, `limit`. See [For you and trending](#for-you-and-trending). |
| `GET /v1/social/trending` | `{airports, aircraft, hours, computedAt}`: the last day's top airports and aircraft families, recounted by the cron. |
| `POST /v1/social/posts` | `{caption, photoId?, flight?: {number, airline, from, to, date, aircraft, registration}}`. Takes `Idempotency-Key`. |
| `GET`, `DELETE /v1/social/posts/<id>` | One post; delete your own. |
| `PUT`, `DELETE /v1/social/posts/<id>/like` | Like and unlike. |
| `GET`, `POST /v1/social/posts/<id>/comments` | Comments, oldest first (`after=<cursor>`); add one (`{text}`, up to 300 characters; takes `Idempotency-Key`). |
| `DELETE /v1/social/comments/<id>` | Your comment, or any comment on your post. |
| `POST /v1/social/reports` | `{kind: post\|comment\|account, id, reason: spam\|offensive\|unsafe\|other, note?}`. An account report is about its avatar and bio. |
| `PUT`, `DELETE /v1/social/follows/<account>`, `GET /v1/social/follows` | Follow, stop, list. |
| `PUT`, `DELETE /v1/social/blocks/<account>`, `GET /v1/social/blocks` | Block, unblock, list. |
| `GET /v1/social/profiles/<account>` | A profile: name, bio, home airport, avatar photo URLs, `isPrivate`, counts (posts, followers, following, flights, airports, routes, countries) and `viewer` (`isMe`, `following`, `followsMe`, `blockedByMe`, `canSeeDetails`). Without `canSeeDetails` the travel counts and the home airport are `null`. |
| `PUT /v1/social/me/profile` | `{displayName?, bio?, homeAirport?, avatarPhotoId?, isPrivate?}`; only the fields sent change, `null` clears one. Bio up to 160 characters and 4 lines, no links. The avatar is a photo from `POST /v1/social/uploads` that isn't in a post. |
| `GET /v1/social/profiles/<account>/posts` | The photo grid: `before=<cursor>`, `limit` (24, up to 48). |
| `GET /v1/social/profiles/<account>/followers`, `/following` | Newest first: `after=<cursor>`, `limit` (30, up to 50). |
| `GET /v1/social/profiles/<account>/places` | Airports and routes in the account's flight posts, for the routes map (300 of each at most). |
| `GET /v1/social/profiles/suggested` | Up to 12 accounts to follow, each with `reason` (`home`, `airport`, `route`, `popular`) and `reasonCode`: active people based at your home airport, active people posting from it, people on your routes, then the most followed. |
| `GET /ph/<photo>/<full\|thumb>?exp&sig` | A photo, by the signed URL in a post. |
| `POST /v1/early` | Joins the early access list: `{email, price?, currency?}`. No key needed. |
| `POST /v1/early/remove` | Takes an email off it: `{email}`. Always the same answer, on the list or not. |
| `GET /v1/early/list` | The count, the price answers and the newest 5,000 emails, for the owner (`EARLY_LIST_KEY`). |
| `/v1/mod/...` | Moderation (`MOD_TOKEN`), above. |
| `/v1/jobs/...` | The background helper (`JOBS_TOKEN`), see `../oracle/README.md`. |

## Scaling the flight feed

The feed is built to stay on Cloudflare's free plans for as long as it can, and to fail politely (429 with
`Retry-After`, never a full-table read) when a free limit gets close. Apply `migrations/0004_feed_scale.sql` before
deploying this version (`npx wrangler d1 migrations apply contrail --remote`); it only adds indexes, so it is safe on a
server that already runs the feed. Apply `migrations/0008_media.sql` before deploying the version with app thumbnails
(it adds one column, `photos.tint`, which the feed queries read), and `migrations/0009_idempotency.sql` before deploying
the version that keeps idempotency keys (it adds one small table, `idempotency`).

### Free plan limits that matter here

Checked against developers.cloudflare.com in December 2026; check again before relying on them.

| Limit (free plan) | Value |
| --- | --- |
| Workers requests | 100,000 a day, across every route, photos included |
| Workers CPU | 10 ms per request and per cron run |
| D1 queries per Worker invocation | 50 (a batch is one round trip) |
| D1 rows read / written | 5 million / 100,000 a day (index entries count as rows written) |
| D1 storage | 500 MB per database, 5 GB per account |
| D1 row or BLOB size | 2 MB |
| D1 bound parameters per query | 100 |
| Cache API | Free, but only on a custom domain on Cloudflare: on a `workers.dev` address it stores nothing |

### What the code does

- **Every list is a keyset page on an index.** Posts are read newest first with a `(created_at, id)` row-value cursor that the index seeks to directly, so page 50 costs what page 1 costs. "Everyone" uses `posts_feed (status, created_at, post_id)`, "Mine" and one author's page `posts_author_feed`. "Your routes" merges one `posts_route_feed` range per route and direction, newest first, and stops after a page: a recursive query whose queue starts with each range's newest post and takes the next older one from whichever range gave the last post, so a page reads about a page of posts plus one per range (a `UNION` per route would do the same, but D1 allows only 5 terms in a compound `SELECT`). "Following" first walks the newest 500 posts and keeps the followed ones; when that finds less than a page, it does the same merge over the followed accounts' `posts_author_feed` ranges, about two rows per followed account plus the page. Comments use `comments_post_feed`, the moderation queue `posts_feed` and `comments_status`. No `OFFSET` and no `COUNT(*)` on a hot path. `test/feedscale.test.ts` checks every shape with `EXPLAIN QUERY PLAN`.
- **Ties are stable.** The post or comment id breaks ties on the same millisecond, in the index and in the cursor, so no post is skipped or shown twice between pages.
- **Hard caps.** 50 posts and 50 comments per page, 40 routes, 1,000 follows and 1,000 blocks per account (both lists are read on feed pages), 10 unposted uploads, 100 held items per moderation page.
- **Counters move by one in the same batch as the row.** A like inserts one row and adds one to `like_count` only if the row was new (`changes()`), so a repeated like or unlike writes nothing more and no `COUNT(*)` over a popular post's likes ever runs. Comments do the same. Deleting an account adjusts only the posts it liked or commented on.
- **Edge cache.** The first page of "Everyone" as someone without an account sees it is the same for everybody, so it is kept for `FEED_CACHE_SECONDS` (default 30, `0` turns it off). Nothing personal is cached: for a reader with an account, three small indexed reads add their likes, their blocks both ways and their own newest posts (so their new post shows, and a deleted one goes, at once), and the response stays `no-store`. Other scopes, filters and later pages are never cached. A post someone else deletes, or a moderator holds, can stay on that cached page for up to 30 seconds.
- **Photos.** Read URLs stay the same for 6 to 12 hours and are served with `Cache-Control: private, max-age=<until the URL expires>, immutable`, so the app's image cache keeps them. Each photo also carries a strong `ETag` (`"<photo id>.<full|thumb>"`, since the bytes behind an id never change); a request with a matching `If-None-Match` gets a 304 straight after the signature check, with no cache lookup, D1 read or rate-limit write. The Worker also keeps each photo in the edge cache for 10 minutes; a hit costs no D1 read and no rate-limit write. A photo a moderator removes can linger in that cache for up to 10 minutes.
- **Photo limits.** `image/jpeg` and `image/webp` only (checked against the file's first bytes), 1.5 MB at most (D1 caps a row at 2 MB), sides 16 to 4,096 pixels, at most 4,096 × 3,072 in all and no longer than 8:1 (`odd_shape`), a JPEG's own frame header matching the size it was declared at (`dimensions_mismatch`; either orientation), thumbnails 300 KB from the helper and 250 KB from the app (JPEG only, at most 1,080 pixels, checked against the JPEG's own frame header and the photo's shape). An upload whose `Content-Length` is too big or whose type is wrong is refused before D1 is touched, and the body is never read past 1.5 MB whatever the header says.
- **Rate limits per account and per IP** for posts, uploads, comments, likes, follows and blocks, reports and new accounts, counted in one D1 batch per action, all or nothing: a refused request is counted in no bucket and writes no row (it reads about 11). A request's per-minute IP and key limits are counted together the same way, and a request without a valid token is refused before D1 is touched. Every limit can be changed with a variable `RATE_<NAME>` (for example `RATE_POSTS_PER_HOUR = "20"`, `RATE_LIKES_PER_HOUR_PER_IP = "3000"`, `RATE_IP_PER_MINUTE = "200"`); the names and defaults are `LIMITS` in `src/ratelimit.ts` and `SOCIAL_LIMITS` in `src/social.ts`. Optional Workers Rate Limiting bindings (`IP_LIMITER`, `KEY_LIMITER`, `PHOTO_LIMITER`, commented out in `wrangler.toml`) take the per-minute limits off D1.
- **A daily budget for the dearest page.** "Following" for someone who follows hundreds of accounts that rarely post is the one page whose cost grows with the reader's own choices (about two rows per followed account when the walk of the newest posts falls short, so 2,000 to 6,000 rows a page at the 1,000 cap). The rows those pages read are added to a per-account counter for the day (`RATE_FEED_ROWS_PER_DAY`, default 200,000, 4% of the free plan's reads): about 35 to 80 such pages at the worst case and hundreds for most people, far more than anyone reads by hand. Past it, "Following" answers 429 `feed_budget` until midnight UTC; every other tab keeps working. Pages the walk answers, and readers who follow fewer than 20 accounts, are never counted and cost no extra write. A lower follow cap was the other option, but it would take something away from everyone to guard against a few, and the budget bounds the cost whatever the cap.
- **Idempotency keys** (`src/idempotency.ts`, `migrations/0009_idempotency.sql`). A claim is one row written, marking it done one more in the same batch as the post, comment or upload it guards (so a key is never marked done for a write that didn't happen), and the hourly clean-up deletes it after 24 hours, up to 5,000 a run. A repeat costs a couple of reads and no write. The claim's time is its token: if a request was so slow that a repeat took its claim over (after 60 seconds), the slow one's write fails as a whole and it answers 409 `request_in_progress`, so the two can't both post. Deleting an account deletes its keys with it, since a stored answer can hold its comments and name. Likes take no key: `PUT` and `DELETE` on a like already set its state, so a repeat changes nothing, and a key would add writes to the most common write in the app.
- **Bounded clean-ups.** Each feed clean-up deletes at most 50 stale uploads of each kind, 50 long-removed posts, and 500 old jobs and removed comments, through indexes, in a handful of D1 round trips. Rate-limit rows and idempotency keys (at most 5,000 of each a run) and the other slow tables are cleaned once an hour instead of every ten minutes, because those deletes read their whole table and an index on them would cost a write on every request. The idempotency delete runs on its own after the rest, so a database without its table (the Worker deployed before `0009`) skips only that step.
- **Cron CPU.** A cron run gets 10 ms of CPU on the free plan, and a run that hits it stops before its later steps. Waiting on D1, R2 or AeroDataBox doesn't count; parsing their answers and counting in JavaScript does. Measured on Node, first call in a fresh process (closest to a cold isolate; Cloudflare's machines differ, so take these as a guide): the trending recount (2,000 posts parsed and tallied) about 6.5 ms, eight 95 KB flight answers about 5.5 ms (a usual answer is a few KB, well under 1 ms for eight), the clean-ups well under 1 ms. In Miniflare a whole run took 6 ms of wall time with the clean-ups and 10 to 12 ms with the recount, D1 included. So every run does the flight poll and the light clean-up and at most one heavier feed step, by its ten-minute slot (`src/cron.ts`): the hourly clean-up and the feed and activity clean-ups at xx:00, the trending recount at xx:10 and xx:40, the feed and activity clean-ups (with the push drain) at xx:20, xx:30 and xx:50. A run whose flight answers came to more than 150 KB leaves the recount to a later run, which makes it up once the count is 45 minutes old. If the dashboard still shows cron runs near 10 ms, lower `TRENDING_POSTS_READ` in `src/ranking.ts`.
- **Moderation queue pages.** `GET /v1/mod/queue?limit=&postsAfter=&commentsAfter=&accountsAfter=` returns held items oldest first with `nextPosts` and `nextComments`, reported accounts by id with `nextAccounts` (through the reports primary key), and their reports in one query per list instead of one per item.

### For you and trending

Apply `migrations/0007_ranking.sql` first. It adds one generated column and one index to `posts` and a small
`trending` table; nothing has to be backfilled.

- **A stored score that never needs a refresh.** `posts.hot_score` is engagement on a log scale (likes + 2 × comments)
  plus the post's own age, where 12.5 hours newer counts as much as ten times the engagement. SQLite keeps it, and
  its index entry, in step in the same statement that moves a like or comment counter, so a like costs one more
  index write and nothing else. Because age is counted from the post's creation time, every post decays at the same
  rate and the order only changes on a like or a comment: no cron pass is needed for recency.
- **Candidates from one index read.** Page one reads the top `FORYOU_CANDIDATES` (default 200, 50 to 500) visible
  posts from `posts_hot`, kept in the edge cache for `FORYOU_CACHE_SECONDS` (default 60, `0` off; unset it follows
  `FEED_CACHE_SECONDS = "0"`). The reader's follows, blocks, own recent posts and recent likes come in one batch.
- **Ranking in the Worker.** The score at the snapshot's time, plus a light boost for people you follow or like and
  for routes, airports and aircraft families you posted (or, at half weight, liked), plus a little for the last three
  hours, minus fatigue for an author's or route's later posts. Then the whole set is laid out so no author shows three
  times in a row or more than three times in any ten posts. `airport=` and `aircraft=` narrow within the same set.
- **Paging.** The cursor carries the snapshot time, the cache bucket and the (score, id) of the last post, so later
  pages are slices of the same order. Past the candidates the feed carries on down `posts_hot` with a plain
  `(hot_score, id)` keyset cursor, one page's worth of rows at a time, so it never ends early and never scans.
- **Trending.** Every 30 minutes (the xx:10 and xx:40 cron runs) the cron reads the last day's newest 2,000 visible posts through `posts_feed`, counts
  them per airport and per aircraft family, ranks by how many different people posted (so one account can't make
  something trend), and rewrites the 16-row `trending` table. `GET /v1/social/trending` reads that table, edge-cached
  for 5 minutes.
- **Cost.** A first page on a cache miss reads about the candidate count plus the reader's own rows (a few hundred);
  on a cache hit only the reader's rows and one primary-key probe per post shown. The trending recount reads up to
  about 4,000 rows every 30 minutes (under 200,000 a day) and writes about 17.

### Profiles and the follow graph

`migrations/0005_profiles.sql` adds a `profiles` row per account and keeps its counts with SQLite triggers, so a count
moves by one in the same statement as the follow, unfollow, block, post, delete, moderation decision or account
deletion it counts, whichever code path made it. A profile view is one round trip of primary-key reads (about 7
rows); no page view counts with `COUNT(*)`. Countries are worked out from the account's airports only after they changed.
Someone who blocked you is not found to you, profile and lists alike; someone you blocked shows only their header.
A private profile keeps its followers and following lists, routes map, travel counts and home airport to itself and the
people it follows (a list row leaves a private account's home airport out for everyone but itself), and is never
suggested. Its posts stay in the public feed with their flights, so its grid and `?author=` feed show the same posts
with the same flight number and airports a feed card shows, and no more.
Followers and following page newest first on `follows_followee_time` and `follows_follower_time`, the grid on
`posts_author_feed`, all with `(created_at, id)` cursors. Suggested accounts read one seek on `profiles_home` (active people based at your
home airport, by `last_post_at`), at most 100 `profile_places` rows at that airport, a few per route and the top of
`profiles_popular`; the candidates stay in the edge cache for 10 minutes per reader and home airport (5
for the most-followed list), and who you follow, blocked or went private is checked fresh on every call. An avatar is
an uploaded photo marked `attached`, so the clean-up keeps it; the one it replaces is deleted at once. A new avatar
queues the helper's check of it and its thumbnail, with the bio (a bio edit queues one too). Profile edits are limited to 20 an
hour per account and 120 per IP (`RATE_PROFILE_EDITS_PER_HOUR`, `RATE_PROFILE_EDITS_PER_HOUR_PER_IP`). A follow
costs about 15 rows written with the rate counters (the triggers add two profile rows and one index entry).
`test/profiles.test.ts` checks the counts against a full recount, the query plans and these costs.

### What one action costs

Measured with D1's own counters in `test/feedscale.test.ts` ("D1 rows per action") and `npm run loadtest` on a feed of
200,000 posts (LOADTEST.md); writes include index entries and the rate-limit counters (two rows the first time a
bucket is used in a window, one after).

| Action | Rows read | Rows written |
| --- | --- | --- |
| Feed page of 20, any depth: "Everyone" | about 140 | 2-3 (rate counters) |
| "Following" or "Your routes" | about 250-300 on average | 2-3 |
| "Following", 1,000 mostly quiet follows | about 2,400 on average, 5,700 at most | 2-3, plus 1 for the daily budget |
| First page of "Everyone" from the edge cache | about 35 | 2-3 |
| Like or unlike | about 19 | 14-18 (4 rate counters, the like and its 2 index entries, the counter, the Activity row) |
| Comment | about 21 | 19-23 (with 2 for its `Idempotency-Key`) |
| New post | about 46 | about 30 (7 index entries on posts, the background job, Activity, rate counters, the key) |
| Photo from D1, edge-cache miss | 2 | 1-2 |
| Photo from the edge cache | 0 | 0 |
| A request refused with 429 | about 11 | 0 |
| A repeat with the same `Idempotency-Key` | about 11 | 2 (the per-minute counters) |

Roughly, on the free plan: about 5,000 likes, comments and posts a day (D1 writes), about 20,000 to 35,000 uncached
feed pages a day (D1 reads, more with the edge cache), and 100,000 Worker requests a day for everything, photos included. Photos
are the first wall: a fresh feed screen can be 1 request for the posts plus up to 20 for photos, which is why photo
URLs stay stable for hours and the app's image cache matters.

`npm run loadtest` measures all of this under load on your own computer (Miniflare, nothing is sent anywhere); the
results and what they mean for daily users are in [LOADTEST.md](LOADTEST.md).

### What would need a paid plan at scale

- **Photos in R2.** D1's 500 MB per database holds roughly 600 photos (with their feed-sized copies) next to everything else. R2 has a free tier (10 GB) but Cloudflare asks for a payment method on file before turning it on, even on the free tier. Bind `PHOTOS` (see `wrangler.toml`); with a public R2 custom domain, photos could also skip the Worker and its 100,000-request limit.
- **Workers Paid** for more than 100,000 requests a day, more than 10 ms of CPU per request, and up to 1,000 D1 queries per invocation (and a higher subrequest limit for bigger clean-up batches).
- **D1 beyond the free limits.** Past 5 million rows read or 100,000 written a day, or 500 MB of data, D1 needs the paid Workers plan; until then requests fail with an error once a daily limit is used up, until midnight UTC.
- **Cloudflare Images** (paid) to resize photos and make thumbnails on Cloudflare instead of the optional background helper (`../oracle/`).
- **Rate limiting.** The Workers Rate Limiting bindings save one or two D1 writes per request; check that your plan includes them before uncommenting them in `wrangler.toml`.

### Activity

The app's Activity screen ("Ana and 12 others liked your post", new comments, new followers and @mentions) and the
unread badge on the feed. Apply `migrations/0006_activity.sql` first; it only adds tables and indexes. The code is in
`src/activity.ts`, the tests in `test/activity.test.ts`.

| Endpoint | What it does |
| --- | --- |
| `GET /v1/social/activity?before=&limit=` | Grouped activity, newest first, up to 100 rows a page (200 at most); `next` is the cursor for the next page |
| `GET /v1/social/activity/unread` | `{unread, more}` for the badge (shows "99+" past 99) |
| `POST /v1/social/activity/seen` | `{upTo?}` marks everything up to that id (default: all) as read |
| `PUT` / `DELETE /v1/social/push` | This device's push token, only when push is on (see below) |

- **One row per thing that happened**, written in the same D1 batch as the like, comment, follow or post, so it can't go missing. Nothing is written for your own actions or between people who block each other, and a new block deletes what was there, both ways.
- **Repeats collapse.** A unique index makes a repeated like, follow or mention write nothing: like, unlike and like again is one row and one notification. An undone like or follow keeps its row but is hidden until it is done again.
- **Grouping happens when the list is read**, over one keyset window of the reader's own rows (`activity_inbox`): likes by post, new followers within a day of each other, comments and mentions one by one. A popular post never rewrites a summary row on every like.
- **The badge is a counter**, not a count: `activity_seen.unread` moves by one in the same batch as the row (and back when an unread like or follow is undone), so reading it is one primary-key lookup. Marking read sets it again from at most 100 rows of the index, and nothing at all when everything is marked read. It can run one or two high for a while after a comment is deleted or an account goes; the next look at the screen puts it right.
- **Mentions** only reach people connected to the writer or the post (follows both ways, the post's author and its recent commenters), a name two of them share mentions nobody, and the notifying is limited per hour (`RATE_MENTIONS_PER_HOUR`, `RATE_MENTIONS_PER_HOUR_PER_IP`); the text still posts past the limit.
- **Clean-up.** The cron deletes activity older than 90 days, 500 rows a run, reading the oldest ids first instead of scanning.
- **Cost.** A like or comment writes up to six more rows than before (the activity row, its two index entries, the id counter and the unread counter); the badge is one indexed read; a page reads only the reader's own window of rows, through the index, plus a key lookup per row for who did it and on which post.

**Push notifications need a paid plan, so they are off by default.** Apple's push service (APNs) needs the paid Apple
Developer Program. With it, set `PUSH_ENABLED = "1"` under `[vars]` and the secrets `APNS_KEY_ID`, `APNS_TEAM_ID`,
`APNS_PRIVATE_KEY` (the .p8 file) and `APNS_TOPIC` (the app's bundle id); add `APNS_SANDBOX = "1"` for builds run from
Xcode. Without all of them nothing is stored, queued or sent, and `/v1/info` says `socialPush: false`. When on, each
new activity row queues one push in the same batch, sent after the response and by the cron, 20 at a time, at most
three tries, with tokens Apple says are gone deleted. `src/push.ts` signs the APNs token with WebCrypto, so no extra
package is needed.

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

When updating a server that already runs, apply the migrations first and deploy straight after, in the same sitting: `npx wrangler d1 migrations apply contrail --remote`, then `npx wrangler deploy`. A Worker deployed onto a database without its migrations answers 500 on the feed.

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
10. **Connect the app:** in Keepsky, open **Settings > Sync and email import**, paste the Worker address and tap **Connect**. Tap **Create a sync key** on the first device and **Join** (scan or paste) on the others. The import address shows after the next sync.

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

- `src/index.ts`, `src/cron.ts`: the Worker's `fetch`, `scheduled` and `email` handlers, and what each cron run does.
- `src/api.ts`, `src/http.ts`, `src/ratelimit.ts`: the HTTP API, caps and limits.
- `src/crypto.ts`: HKDF, AES-GCM, X25519 sealing and key wrapping. The fixed test vectors match `KeepskyTests/BackendClientTests.swift`.
- `src/poller.ts`, `src/schedule.ts`: when to check each flight, and the AeroDataBox calls.
- `src/share.ts`, `src/sharePage.ts`: live pages, and the page itself. The fixed test vector matches `KeepskyTests/LiveShareTests.swift`.
- `src/shareMap.ts`, `src/shareLand.ts`: the map's coastline, generated from Natural Earth 1:50m land (public domain) by `scripts/gen-land.mjs`.
- `scripts/share-page-demo.mjs`: serves the live page on your computer with made-up flights, for a look or screenshots.
- `src/email.ts`, `src/importParser.ts`: email decoding (postal-mime) and a TypeScript port of the app's `ImportParser.swift`.
- `src/airports.ts`: IATA codes from OpenFlights (ODbL), generated by `npm run airports`.
- `src/social.ts`, `src/photos.ts`, `src/moderation.ts`, `src/modqueue.ts`, `src/jobs.ts`, `src/idempotency.ts`: the flight feed, its photos, word filter, moderation queue, background jobs and idempotency keys.
- `src/links.ts`: linked devices and their codes.
- `src/friends.ts`: friends, and comparing totals. Apply `migrations/0014_friends.sql` before deploying the version with it.
- `src/profiles.ts`, `src/airportCountries.ts`: profiles, followers and following, the post grid and suggested accounts; airport countries generated by `scripts/gen-airport-countries.mjs`.
- `migrations/`: the D1 schema. Once a migration is applied on a live server it is never edited; changes go in a new, additive file.
