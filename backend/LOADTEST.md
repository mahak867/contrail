# Load test of the flight feed

How much the photo feed costs per request, how it behaves with many people using it at once, and how many daily
users the free Cloudflare plans can carry. Everything here was measured on one computer; nothing was sent to the live
server or anywhere else.

## Short answer

- **On the free plans, about 550 to 650 daily active users** who each scroll 15 feed pages, like 4 posts and load 25
  photos a day; about 1,500 if they use the app a third as much. A free D1 database also fills up at around 200,000
  posts with their likes, comments and follows, sooner if photos are kept in D1.
- **D1 rows read run out first** (5 million a day), then D1 rows written (100,000 a day), then Workers requests
  (100,000 a day). With the Workers Rate Limiting bindings turned on (check that your plan offers them), writes stop being a
  concern (2,300 people).
- **Two queries were fixed** after this test showed them reading far more rows than they return (below). Before the
  fixes, a server with table statistics would have read about 20,000 rows for each first page of "Everyone", which
  would have limited the free plan to about 50 daily users.
- **Under load nothing failed**: no 5xx at 1 to 128 simultaneous virtual users, and 0 to 2 answers of 429 per level,
  all from the per-account limits. A flood of likes from one client was cut off after 60 a minute.
- **The daily quotas matter far more than speed.** 100,000 requests a day is about 1.2 a second on average; the local
  run served about 220 a second on one CPU core. Speed limits are not what stops this app on the free plan.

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
thousands, 1 in 997 accounts is banned, 2% of people block someone, and five accounts follow the maximum of 1,000.

Three phases:

1. **One request at a time** for each kind of request, to measure what each one costs.
2. **A mix at rising concurrency**: 70% feed pages (45% "Everyone", 30% "Following", 20% "Your routes", 5% "Mine",
   8% of them without an account; page 1, the next page or a jump weeks back), 15% likes, 5% comments, 3% posts with a
   photo (three requests each), 5% profile or comment reads, 2% follows.
3. **Abuse**: one account on one IP sending 200 likes as fast as it can.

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

Seeded: 20,000 accounts, 200,000 posts, 70,058 photo records (1 KB stand-ins for the bytes), 559,778 follows,
824 blocks, 421,665 likes, 168,214 comments. Edge cache off, rate limiting bindings off.

### What one request costs

| Request | Rows read (avg) | Rows read (max) | Rows written | D1 queries | p50 ms | p95 ms | workerd CPU ms |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Feed "Everyone" | 172 | 303 | 4.0 | 4 | 7.4 | 10.4 | 5.6 |
| Feed "Following" | 704 | 2,027 | 3.9 | 4.8 | 7.2 | 11.4 | 5.8 |
| Feed "Following", 1,000 follows | 1,233 | 1,235 | 2.1 | 5 | 6.0 | 11.0 | 5.4 |
| Feed "Your routes" (1 to 8 routes) | 1,632 | 3,227 | 3.9 | 4 | 7.5 | 11.3 | 6.1 |
| Feed "Mine" | 35 | 144 | 3.9 | 3.9 | 4.4 | 6.2 | 3.5 |
| One person's posts (profile) | 142 | 179 | 3.7 | 4 | 5.0 | 8.4 | 3.9 |
| Comments | 11 | 74 | 3.9 | 5 | 4.5 | 5.5 | 3.7 |
| Like or unlike | 13 | 17 | 11.9 | 9 | 9.3 | 17.8 | 7.7 |
| Comment | 12 | 16 | 14.8 | 8 | 8.9 | 15.8 | 6.9 |
| Post with a photo (3 requests) | 33 | | 38.7 | 23 | 26.7 total | | 7.9 each |
| Follow | 65 | 1,011 | 10.1 | 9 | 5.6 | 6.4 | 4.4 |
| Photo, 300 KB, from D1 | 4 | 4 | 1.0 | 3 | 20.3 | 25.3 | 19.5 |

Rows written on read-only requests are the rate-limit counters: one per minute window per IP and per account, two the
first time a window is used. They are why reading the feed costs D1 writes.

### Mixed load

| Virtual users | Requests | Req/s | p50 ms | p95 ms | p99 ms | 429 | Other 4xx | 5xx |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | 4,274 | 142 | 6.0 | 11.3 | 18.4 | 0 | 0 | 0 |
| 4 | 5,771 | 192 | 18.4 | 34.6 | 70.9 | 1 | 0 | 0 |
| 16 | 6,761 | 224 | 64.7 | 120.6 | 153.9 | 2 | 0 | 0 |
| 64 | 6,648 | 220 | 275.9 | 415.0 | 653.5 | 1 | 0 | 0 |
| 128 | 6,704 | 222 | 560.8 | 746.0 | 1,012.7 | 1 | 0 | 0 |

Throughput levels off at about 220 requests a second because the single local workerd process is using a full core
(0.95 cores measured); after that, more users only means longer queues, so latency grows in step. There were no
errors. The few 429s came from the per-account limits (60 requests a minute, 60 follows an hour), which the busiest
virtual accounts brushed against at 40 to 50 requests a minute. Under load, a "Following" page read 1,579 rows on
average and a "Your routes" page 1,565, the rest as above.

On Cloudflare, Worker instances scale out by themselves, but one D1 database runs one query at a time. These
requests spent 0.3 to 2.2 ms in SQL each locally, which puts a single database's ceiling somewhere in the hundreds of
requests a second. The free plan's 100,000 requests a day average about 1.2 a second, so the quotas end the day long
before speed does.

### Abuse: one client flooding likes

200 likes from one account on one IP: 60 accepted, then 140 refused with 429 and `Retry-After` (the 60-a-minute
account limit). A refused request still costs 2.9 rows read and 1.4 rows written in D1 (the counters), and every
request, refused or not, counts against the 100,000 Workers requests a day. See [Risks](#risks).

### With the rate limiting bindings and the edge cache

The same run with `--limiters on --cache on` (the `[[ratelimits]]` blocks from `wrangler.toml`, and a custom domain
so the Cache API works): every read-only request writes 0 rows, a like writes 8 instead of 12, a refused request costs
0 rows, a cached photo costs 0 to 2 rows, and a cached first page of "Everyone" about 35 (README). One person's day drops to
43 rows written. Rows read barely change, because "Following" and "Your routes" are never cached.

## What the free plan can carry

A typical person's day, an assumption (edit `DAY_OF_USE` in `scripts/loadtest.mjs` and the estimate follows): 15 feed
pages (weighted as in the mix above), 4 likes, half a comment, 0.15 posts with a photo, 2 profile or comment reads,
0.1 follows, and 25 photo loads that miss the app's image cache.

| | Requests | Rows read | Rows written |
| --- | --- | --- | --- |
| One person a day, as the server runs now | 47 | 9,036 | 154 |
| ... with the rate limiting bindings and edge cache | 47 | 8,468 | 43 |
| A lighter person (5 feed pages, 2 likes, 10 photo loads) | about 19 | about 3,100 | about 67 |

| Free limit | Per day | People, as now | With bindings and cache | Lighter people, as now |
| --- | --- | --- | --- | --- |
| Workers requests | 100,000 | 2,125 | 2,125 | about 5,000 |
| D1 rows read | 5,000,000 | **553** | **590** | about 1,600 |
| D1 rows written | 100,000 | 648 | 2,349 | **about 1,500** |

So: **about 550 daily active users** at the typical pattern, **about 1,500** if people open the app briefly (then
writes and reads run out at about the same point). Feed
pages are 96% of the rows read; a "Your routes" page reads about ten times what an "Everyone" page does and a
"Following" page four to nine times. Photos are 25 of the 47 requests: serving them from R2 on a public custom domain,
or keeping the app's image cache warm, is what keeps the requests quota out of reach.

**Storage.** The seeded database was about 454 MB, roughly 110 MB of it the 1 KB stand-ins for photo bytes. D1's free
plan allows 500 MB per database (5 GB per account), so one free database holds roughly 200,000 to 250,000 posts with
this many likes, follows and comments. Real photos are 100 to 300 KB each, so with photos in D1 it fills after a few
thousand photos (README: about 1,500). Photos belong in R2 (10 GB free, but Cloudflare asks for a payment method).

**CPU.** Locally, requests used 3.5 to 8 ms of workerd CPU, including SQLite's own work, which on Cloudflare runs in
D1 and is not counted. The exception is a photo served from D1 (19.5 ms locally for 300 KB). Whether that stays under
the free plan's 10 ms on Cloudflare can't be shown here; watch the CPU time chart in the dashboard, and R2 or the edge
cache takes it off the Worker.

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

At the typical pattern (and assuming about 5 ms of CPU a request), what is included covers about 7,000 daily users (requests run out first, then writes at about
10,800; reads not until about 92,000). Past that the bill grows slowly:

| Daily users | Requests a month | Rows written a month (as now / with bindings) | Rough bill a month |
| --- | --- | --- | --- |
| 10,000 | 14 million | 46 million / 13 million | about $7 |
| 100,000 | 141 million | 462 million / 129 million | about $470 / about $140 |

Rows written are the expensive line at scale, and most of them are rate-limit counters on read requests, so the
Workers Rate Limiting bindings (or a rate limit in front of the Worker) are the first thing to turn on with a paid
plan. Photos in R2 are billed separately (storage and operations).

## Fixed in this change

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

## Risks

- **One client can use up a free day.** Rate limits answer 429, but each refused request is still a Workers request
  and, without the bindings, 1.4 D1 rows written. A script sending 2 requests a second all day sends 172,800 requests
  and about 240,000 counter writes: more than both free quotas on its own. The bindings remove the writes but not the
  request count; only a limit in front of the Worker (Cloudflare's WAF rate limiting rules, on a custom domain) stops
  requests from counting.
- **"Following" is still expensive for someone who follows hundreds of quiet accounts.** In the unkind case above a
  page for 1,000 follows reads about 10,000 rows, and the account limit allows 60 pages a minute, so one such account
  paging on purpose could use the 5 million reads a day in under 10 minutes (it was worse before: about 100,000 rows a
  page). Lowering the follow cap from 1,000, a daily budget for "Following" pages, or a precomputed timeline table
  (which costs writes) would close it.
- **"Your routes" is now the most expensive page**: it reads up to 20 posts for each route and direction (80 index ranges
  for 40 routes), about 1,600 rows for a typical 1 to 8 routes. The same walk as "Following" would likely cut it, with
  the same caveats.
- The usage pattern is an assumption. Halving or doubling the feed pages a person reads moves every number above
  about in proportion.
