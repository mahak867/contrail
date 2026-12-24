# Load test of the flight feed

How much the photo feed costs per request, how it behaves with many people using it at once, and how many daily
users the free Cloudflare plans can carry. Everything here was measured on one computer; nothing was sent to the live
server or anywhere else.

## Short answer

- **On the free plans, about 530 daily active users** who each scroll 15 feed pages, like 4 posts and load 25
  photos a day; about 1,300 with the Workers Rate Limiting bindings and the edge cache on. A free D1 database also
  fills up at around 150,000 posts with their likes, comments and follows, sooner if photos are kept in D1.
- **D1 rows written run out first** (100,000 a day), then D1 rows read (5 million a day, now about 1,500 people),
  then Workers requests (100,000 a day, about 2,100 people). Reads used to run out first at about 550 people; this
  pass cut the dearest feed pages by four to six times (below). Writes are higher than in the last test because likes,
  comments and follows now also write the Activity rows and profile counts that were added since.
- **Pages that read far more rows than they show were fixed**, first "Everyone" and "Following" (the first pass),
  now "Your routes" (1,632 rows a page on average, now 251), "Following" (704, now 297; about 10,000 for someone
  following 1,000 quiet accounts, now 2,400 on average) and every page for readers who block nobody.
- **A refused request now writes nothing.** Before, each 429 still wrote 1.4 rate-limit rows, so a flood used up the
  day's writes by itself.
- **Under load nothing failed**: no 5xx at 1 to 128 simultaneous virtual users, and 0 to 4 answers of 429 per level,
  all from the per-account limits. A flood of likes from one client was cut off after 60 a minute.
- **The daily quotas matter far more than speed.** 100,000 requests a day is about 1.2 a second on average; the local
  run served about 230 a second on one CPU core. Speed limits are not what stops this app on the free plan.

## How to run it

```sh
cd backend
npm run loadtest -- --quick            # about 25 seconds: 500 accounts, 5,000 posts
npm run loadtest                       # about 2 minutes: 5,000 accounts, 50,000 posts, 1/4/16/64 virtual users
npm run loadtest -- --accounts 20000 --posts 200000 --levels 1,4,16,64,128 --seconds 30   # the run below, about 4 minutes
npm run loadtest -- --limiters on --cache on                                              # with the optional bindings
```

`scripts/loadtest.mjs` bundles the real Worker (`src/index.ts`) with esbuild, wrapped by
`scripts/loadtest-worker.mjs` so that D1's own `rows_read` and `rows_written` for every statement come back with
each response. It runs it in Miniflare (workerd with a local, in-memory D1), seeds a feed straight into that D1 and
sends requests to Miniflare's loopback. No new dependencies; `--json FILE` saves the raw numbers.

The seeded feed is shaped like a real one: who posts and who gets followed follow power laws (a few accounts post and
are followed a lot), newer posts are denser than old ones, most posts get a few likes and comments and a few get
thousands, 1 in 997 accounts is banned, 2% of people block someone, five accounts follow the maximum of 1,000
popular accounts and five more follow 1,000 accounts picked at random, most of them quiet. Posts, comments and upload
tickets carry an `Idempotency-Key`, as the app sends them.

Three phases:

1. **One request at a time** for each kind of request, to measure what each one costs.
2. **A mix at rising concurrency**: 70% feed pages (45% "Everyone", 30% "Following", 20% "Your routes", 5% "Mine",
   8% of them without an account; page 1, the next page or a jump weeks back), 15% likes, 5% comments, 3% posts with a
   photo (three requests each), 5% profile or comment reads, 2% follows.
3. **Abuse**: one account on one IP sending 200 likes as fast as it can.

(The script read the migrations by splitting on `;`, which broke on the triggers in `0005_profiles.sql`, so it
hadn't run since that migration landed. It now keeps a trigger's `BEGIN ... END` together.)

### What these numbers are and aren't

- **Rows read and written are D1's own counters** from the same SQLite engine D1 runs, so they carry over to
  Cloudflare closely. They are what the daily quotas count, and the capacity estimate is built only on them.
- **Timings and CPU are not Cloudflare's.** Everything ran in one workerd process on a 4-core laptop-class machine,
  sharing it with the load generator and SQLite. Locally, "workerd CPU" includes D1's own SQLite work and
  Miniflare's plumbing; on Cloudflare, D1 runs elsewhere and its time is not the Worker's CPU time. Read the
  latencies as relative (which request is slower), not as what people will see.
- The edge cache was off for the main run, as on the live server: it runs on `workers.dev`, where the Cache API stores
  nothing.

## Main run (20,000 accounts, 200,000 posts)

Seeded: 20,000 accounts, 200,000 posts, 70,056 photo records (1 KB stand-ins for the bytes), 563,835 follows,
830 blocks, 421,571 likes, 168,255 comments. Edge cache off, rate limiting bindings off. Run on December 23, 2026.

### What one request costs

| Request | Rows read (avg) | Rows read (max) | Rows written | D1 queries | p50 ms | p95 ms | workerd CPU ms |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Feed "Everyone" | 138 | 266 | 4.0 | 4 | 7.7 | 11.1 | 5.3 |
| Feed "Following" | 297 | 1,232 | 3.9 | 4.8 | 8.8 | 12.3 | 6.3 |
| Feed "Following", 1,000 popular follows | 1,204 | 1,240 | 2.1 | 5 | 7.1 | 9.0 | 5.4 |
| Feed "Following", 1,000 mostly quiet follows | 2,432 | 5,724 | 2.4 | 5.7 | 8.2 | 20.3 | 8.8 |
| Feed "Your routes" (1 to 8 routes) | 251 | 354 | 3.9 | 4 | 7.1 | 9.5 | 5.2 |
| Feed "Mine" | 37 | 146 | 3.9 | 3.9 | 5.6 | 7.6 | 4.0 |
| One person's posts (profile) | 110 | 179 | 3.8 | 4 | 5.7 | 7.4 | 4.3 |
| Comments | 14 | 160 | 3.8 | 5 | 5.6 | 7.5 | 4.2 |
| Like or unlike | 19 | 27 | 18.4 | 12 | 7.6 | 11.6 | 5.9 |
| Comment | 21 | 27 | 23.1 | 13 | 9.4 | 15.9 | 7.0 |
| Comment repeated with the same Idempotency-Key | 11 | 11 | 2.0 | 5 | 5.3 | 8.1 | |
| Post with a photo (3 requests) | 73 | | 53.5 | 29 | 34.4 total | | 8.9 each |
| Follow | 71 | 1,014 | 19.3 | 12 | 8.6 | 15.2 | 6.1 |
| Photo, 300 KB, from D1 | 5 | 5 | 1.0 | 3 | 21.9 | 52.2 | 21.5 |

Rows written on read-only requests are the rate-limit counters: one per minute window per IP and per account, two the
first time a window is used. They are why reading the feed costs D1 writes. A like now writes 18 rows (12 in the last
test): the Activity row with its index entries and counters (README, "Activity") came since. A repeated comment writes
only the two counters and makes no second comment.

### Mixed load

| Virtual users | Requests | Req/s | p50 ms | p95 ms | p99 ms | 429 | Other 4xx | 5xx |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 3,875 | 129 | 6.9 | 12.3 | 19.1 | 0 | 0 | 0 |
| 4 | 5,426 | 181 | 20.0 | 36.4 | 62.4 | 1 | 0 | 0 |
| 16 | 6,867 | 228 | 65.2 | 115.2 | 148.1 | 0 | 0 | 0 |
| 64 | 6,985 | 231 | 259.9 | 379.8 | 488.6 | 4 | 1 | 0 |
| 128 | 7,355 | 241 | 513.9 | 627.3 | 900.9 | 1 | 0 | 0 |

Throughput levels off at about 230 requests a second (220 in the last test) because the single local workerd process
is using a full core (0.9 cores measured); after that, more users only means longer queues, so latency grows in step.
There were no errors. The few 429s came from the per-account limits, which the busiest virtual accounts brushed
against at 40 to 55 requests a minute; the one other 4xx was a follow of someone who had blocked the follower. Under
load a "Following" page read 428 rows on average (1,579 in the last test) and a "Your routes" page 255 (1,565).

On Cloudflare, Worker instances scale out by themselves, but one D1 database runs one query at a time. These
requests spent 0.4 to 3.3 ms in SQL each locally, which puts a single database's ceiling somewhere in the hundreds of
requests a second. The free plan's 100,000 requests a day average about 1.2 a second, so the quotas end the day long
before speed does.

### Abuse: one client flooding likes

200 likes from one account on one IP: 60 accepted, then 140 refused with 429 and `Retry-After` (the 60-a-minute
account limit). A refused request now costs 11 rows read and **0 rows written** (it was 2.9 read and 1.4 written):
every limit a request checks is counted all or nothing, so a refused one is counted nowhere. Every request, refused or
not, still counts against the 100,000 Workers requests a day. See [Risks](#risks).

### With the rate limiting bindings and the edge cache

The same seed with `--limiters on --cache on` (the `[[ratelimits]]` blocks from `wrangler.toml`, and a custom domain
so the Cache API works): every read-only request writes 0 rows, a like writes 14.5 instead of 18.4, a refused request
costs 0 rows, a cached photo 0 to 2 rows, and a cached first page of "Everyone" about 90. One person's day drops to 76
rows written. Rows read barely change, because "Following" and "Your routes" are never cached.

## What the free plan can carry

A typical person's day, an assumption (edit `DAY_OF_USE` in `scripts/loadtest.mjs` and the estimate follows): 15 feed
pages (weighted as in the mix above), 4 likes, half a comment, 0.15 posts with a photo, 2 profile or comment reads,
0.1 follows, and 25 photo loads that miss the app's image cache.

| | Requests | Rows read | Rows written |
| --- | --- | --- | --- |
| One person a day, as the server runs now | 47 | 3,321 | 188 |
| ... with the rate limiting bindings and edge cache | 47 | 2,811 | 76 |
| ... in the last test (before this pass, and before Activity and profiles) | 47 | 9,036 | 154 |

| Free limit | Per day | People, as now | With bindings and cache |
| --- | --- | --- | --- |
| Workers requests | 100,000 | 2,125 | 2,125 |
| D1 rows read | 5,000,000 | 1,506 | 1,779 |
| D1 rows written | 100,000 | **533** | **1,314** |

So: **about 530 daily active users** at the typical pattern, **about 1,300** with the bindings and the edge cache.
Feed pages are now 90% of the rows read and the rate-limit counters on them about a third of the rows written; likes
are another 40% of the writes (four counters, the like, the post's count and its Activity row). Photos are 25 of the
47 requests: serving them from R2 on a public custom domain, or keeping the app's image cache warm, is what keeps the
requests quota out of reach.

**Storage.** The database after the main run was about 636 MB, roughly 110 MB of it the 1 KB stand-ins for photo
bytes (the Activity and profile tables added since the last test account for most of the growth from 454 MB). D1's
free plan allows 500 MB per database (5 GB per account), so one free database holds roughly 150,000 posts with this
many likes, follows and comments. Real photos are 100 to 300 KB each, so with photos in D1 it fills after a few
thousand photos (README: about 600 with their feed-sized copies). Photos belong in R2 (10 GB free, but Cloudflare asks
for a payment method).

**CPU.** Locally, requests used 4 to 9 ms of workerd CPU, including SQLite's own work, which on Cloudflare runs in
D1 and is not counted. The exception is a photo served from D1 (about 20 ms locally for 300 KB). Whether that stays
under the free plan's 10 ms on Cloudflare can't be shown here; watch the CPU time chart in the dashboard, and R2 or the
edge cache takes it off the Worker.

When a daily quota runs out, requests fail until midnight UTC: for everyone, not only for the heaviest user.

## What the paid plans change

Checked from Cloudflare's published pricing as of late 2026; check again before relying on it. Workers Paid is
$5 a month and includes D1's paid tier.

| | Free | Paid: included each month | Paid: beyond that |
| --- | --- | --- | --- |
| Workers requests | 100,000 a day | 10 million | $0.30 per million |
| Workers CPU | 10 ms per request | 30 million CPU-ms (up to 5 minutes per request) | $0.02 per million CPU-ms |
| D1 rows read | 5 million a day | 25 billion | $0.001 per million |
| D1 rows written | 100,000 a day | 50 million | $1.00 per million |
| D1 storage | 500 MB per database, 5 GB in all | 5 GB (10 GB per database) | $0.75 per GB-month |

At the typical pattern (and assuming about 5 ms of CPU a request), what is included covers about 7,000 daily users
(requests run out first, then writes at about 8,900, or 22,000 with the bindings; reads not until about 250,000).
Past that the bill grows slowly:

| Daily users | Requests a month | Rows written a month (as now / with bindings) | Rough bill a month (as now / with bindings) |
| --- | --- | --- | --- |
| 10,000 | 14 million | 56 million / 23 million | about $13 / about $7 |
| 100,000 | 141 million | 564 million / 228 million | about $570 / about $235 |

Rows written are the expensive line at scale, and most of them are rate-limit counters on read requests, so the
Workers Rate Limiting bindings (or a rate limit in front of the Worker) are the first thing to turn on with a paid
plan. Photos in R2 are billed separately (storage and operations).

## Fixed in the first pass

Both fixes are in `src/social.ts` and covered by `test/feedwalk.test.ts`, which seeds a feed, runs `ANALYZE` and checks
the rows read and that the pages are the same as before.

1. **"Everyone" read the whole accounts table once D1 had table statistics.** Each post was checked with
   `EXISTS (SELECT 1 FROM accounts ...)`. After `ANALYZE` (Cloudflare suggests `PRAGMA optimize` after adding
   indexes, which does the same), SQLite chose to build a bloom filter over every account on every page. With 20,000
   accounts, a first page of "Everyone" read **20,128 rows; now 128**. It is now a lookup per post. Without table
   statistics the old query was fine, which is why the earlier tests didn't see it.
2. **"Following" read up to 20 posts from every followed account.** Now someone who follows at least 20 accounts gets
   their page by walking the newest 500 posts and keeping the ones by people they follow; if that finds fewer than 20,
   it falls back to reading each followed account, as before, which now also checks each account's status once
   instead of once per post and passes only the newest 20 on to the joins. Pages are identical to the old query's
   (checked on 405 readers in two scenarios). Average rows the page's queries read for page 1, before and after:

   | Accounts followed | Before | After | After, if the newest posts are mostly by others |
   | --- | --- | --- | --- |
   | 1 to 5 | 606 | 448 | 448 |
   | 6 to 15 | 1,795 | 1,156 | 1,156 |
   | 16 to 50 | 4,790 | 732 | 3,348 |
   | 51 to 200 | 12,924 | 373 | 8,319 |
   | 1,000 | 104,426 | 956 | 10,383 |

   The last column is a deliberately unkind case (1,000 new posts from accounts picked at random, so the walk rarely
   finds 20 posts by people you follow). The walk works best when the people someone follows post often, which is
   what usually happens. Below 20 follows the walk is skipped, since a failed walk would cost more than reading each
   account.

## Fixed in the second pass

Each is covered by `test/feedwalk.test.ts` (rows read before and after on its seed of 2,000 accounts and 10,000 posts
with table statistics, and pages compared with the old query and with a plain definition of the page, through four
pages each) or `test/idempotency.test.ts`. The main run above shows the same changes at full size.

1. **"Your routes" read up to a page from every route and direction**, up to 80 index ranges, then kept the newest
   20. It now merges the ranges: a recursive query whose queue, ordered by time, starts with each range's newest
   post and takes the next older one from the range that gave the last post, stopping after a page. (A `UNION` of one
   arm per range would do the same, but D1 allows only 5 terms in a compound `SELECT`.) Rows the page's query read,
   averaged over four pages:

   | Routes (each read both ways) | Before | After |
   | --- | --- | --- |
   | 1, no account | 323 | 205 |
   | 3 | 1,193 | 222 |
   | 8, reader blocks someone | 3,201 | 340 |
   | 40 | 15,778 | 521 |

2. **"Following", when the walk of the newest 500 posts finds less than a page, read up to a page from every
   followed account.** It now does the same merge over the followed accounts' ranges, and checks an account's status
   and the blocks only for followed accounts that have a post. About two rows per followed account plus the page:

   | Following | Before | After |
   | --- | --- | --- |
   | 3 accounts | 274 | 169 |
   | 60, blocks two and is blocked by one | 6,945 | 535 |
   | 200 busy accounts | 24,003 | 979 |
   | 1,000, of which 960 never post | 8,408 | 2,019 |

3. **Every page probed both block lists for every post it looked at**, two rows each, though most people block
   nobody. The lists are now checked for being empty once per page and probed per post only when they aren't. An
   "Everyone" page went from 174 rows to 138.

4. **A daily budget for the dearest page.** The per-followee read in 2 still costs about two rows per followed
   account, so someone following 1,000 quiet accounts reads a few thousand rows a page, and the per-account limit
   allows 60 pages a minute. The rows those pages read are added to a per-account counter for the day
   (`RATE_FEED_ROWS_PER_DAY`, default 200,000, 4% of the free plan's reads): about 35 to 80 such pages a day at the
   worst case and hundreds for most people. Past it "Following" answers 429 `feed_budget` until midnight UTC, and the
   other tabs keep working. Only these pages are counted (one row written each), never pages the walk answers or
   readers who follow fewer than 20 accounts. A lower follow cap would take something away from everyone to guard
   against a few, and a precomputed timeline would cost writes on every post, the scarcer quota.

5. **A refused request still wrote its rate-limit rows** (1.4 a request). Every limit a request checks is now counted
   in one batch, all or nothing: the first statement counts only when no bucket is at its limit, each later one only
   when the one before it counted. The per-minute IP and key limits are counted together the same way, and a request
   without a valid token is refused before D1 is touched. A refused request now writes 0 rows and reads 11.

6. **Idempotency keys.** The app sends an `Idempotency-Key` with each new post, comment and upload ticket, and repeats
   the request with it after a lost answer; the server ignored it, so a repeat could post twice. Keys are now kept per
   account for 24 hours (`migrations/0009_idempotency.sql`, `src/idempotency.ts`) and a repeat gets the first answer
   back. A key costs two rows written with the request and one more when the hourly clean-up deletes it, about 2.4 rows
   a person a day at the typical pattern; a repeat costs 11 rows read and only the two per-minute counters written.
   Likes take no key: setting a like is already idempotent.

## Risks

- **One client can use up a free day's requests.** Rate limits answer 429, and a refused request no longer writes
  anything, but each one is still a Workers request. A script sending 2 requests a second all day sends 172,800
  requests, more than the free quota on its own. Only a limit in front of the Worker (Cloudflare's WAF rate limiting
  rules, on a custom domain) stops requests from counting.
- **Reads per account are bounded by the per-minute limit, not by a daily one.** 60 pages a minute of even the
  cheapest page add up to millions of rows a day from one account paging on purpose. Only "Following", 10 to 20 times
  dearer than the others at worst, has a daily budget (fix 4). A daily request budget per account would close the rest
  but would cost one more row written on every request.
- **Rows written now run out first**, and about a third of them are the rate-limit counters on feed pages. The
  bindings remove those (1,300 people instead of 530). Without them, the next step would be the like: 18 rows, of
  which 4 are counters (the hourly like limits sit beside the per-minute ones) and about 6 its Activity row.
- **"Following" for many quiet follows** still reads about 2 rows per followed account when the walk fails: 2,000 to
  6,000 rows a page at the 1,000 cap. The budget bounds what one account can spend; a precomputed timeline would
  make it cheap but cost writes on every post.
- The usage pattern is an assumption. Halving or doubling the feed pages a person reads moves every number above
  about in proportion.
