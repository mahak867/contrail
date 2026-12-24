# Contrail Premium: plans and entitlements

How the iPhone app, the web app and the Android app find out what plan someone has, what each plan unlocks, and how each one sells Premium. The server code is `backend/src/plans.ts` (entitlements) and `backend/src/pay/` (payment providers).

**Everything is off by default.** Until the Worker has `PLAN_MODE = "test"` or `"live"`, every feature is open to everyone, nothing can be bought and no app shows a price or a lock.

## The rules

1. **The server decides.** An app shows a feature as unlocked only because `GET /v1/plan` listed it. A receipt, a checkout redirect or a store callback on the device is something to send to the server, never a reason to unlock.
2. **One plan per account, not per device.** A plan belongs to the feed account (`account_id`), so every device linked to that account has it: buy on the web, use it on the phone.
3. **Each app sells only its own way.** iPhone: Apple in-app purchase. Android: Google Play Billing. Web: Stripe or Razorpay. The iPhone and Android apps never call the checkout route, never show a web price and never link or point to a web checkout. They may unlock a plan bought elsewhere.
4. **Free never shrinks while you travel.** Flight status, cancellations, gates, delays, boarding and passenger rights stay free on every platform.

## What each plan has

| Id | Free | Premium |
|---|---|---|
| (always free) | Flight status, live map, gates, belts, connections, when to leave, airport guide, weather, passenger rights, alerts for announced changes (delay, gate, boarding, cancelled, diverted), sharing, import and export, widgets, and reading, posting, liking and commenting in the feed | The same |
| `early_warnings` | A delay once the airline announces it | The delay forecast with its reasons, and alerts before the airline says so: your plane is running late on an earlier flight, or your flight is holding or going around. A "likely delay" alert that comes from the forecast alone counts as early; a delay the airline announced never does |
| `plane_history` | Your aircraft's type and registration, and where it is coming from | The plane's earlier flights that day, and how often this flight has been on time |
| `full_replays` | Replay of your most recent recorded flight | Replay of every recorded flight |
| `detailed_stats` | Lifetime and yearly totals, route map, badges, year recap | The full flight, delay and aircraft statistics pages, and the monthly charts |
| `feed_extras` | 10 posts an hour and 30 a day | A Premium mark beside your name (you can hide it), 30 posts an hour and 100 a day |

Ids are stable strings. An app ignores an id it doesn't know, and treats a missing id as locked (when `enabled` is true).

`feed_extras` is enforced by the server. The other four are worked out on the device from data it already has, so the app hides them using the server's answer; someone who modifies the app could get round that, and nothing secret or costly to us sits behind it. When flight data moves to a paid server-side source, put these behind the server too.

## Asking for the plan

Every route takes the device's feed token, `Authorization: Bearer <64 hex>`, the same one `/v1/social` uses.

`GET /v1/info` (no token) has `features.plans`: `"off"`, `"test"` or `"live"`, and `features.payments`, the providers that are set up, such as `["apple", "razorpay"]`. An app offers to sell only when its own provider is in that list, so nobody pays for something the server can't confirm.

`GET /v1/plan`

```json
{
  "enabled": true,
  "plan": "premium",
  "features": ["early_warnings", "plane_history", "full_replays", "detailed_stats", "feed_extras"],
  "state": "active",
  "source": "razorpay",
  "period": "yearly",
  "expiresAt": 1829600000000,
  "renews": true,
  "offlineUntil": 1798700000000,
  "badge": true,
  "test": false
}
```

- `enabled: false` (or a `501 plans_off` anywhere) means plans are off: `features` lists all of them, and the app shows no locks, prices or Premium screens.
- `plan`: `free` or `premium`.
- `state`: `none` (never bought), `active`, `grace` (a renewal payment failed; still unlocked, ask them to fix the payment), `cancelled` (won't renew, unlocked until `expiresAt`), `on_hold` (locked: the payment failed and the provider may still collect it, so ask them to fix or cancel it), `paused`, `expired` or `refunded`. Treat a state you don't know by `plan` alone.
- `renews`: something will charge again: the running plan, or one already agreed to that starts when it ends.
- `source`: `apple`, `google`, `stripe`, `razorpay` or null. `period`: `monthly`, `yearly` or null.
- Times are milliseconds since 1970, as elsewhere in the API.
- A device with no feed account gets the free answer, not an error.
- `badge`: whether the Premium mark shows in the feed. `PUT /v1/plan/badge {"show": false}` hides it and answers like `GET /v1/plan`.
- `test`: the plan came from a sandbox or test-mode purchase.

### When to ask, and what to do offline

- Ask at launch, on coming to the foreground if the last answer is over an hour old, and right after a purchase, a restore or a return from checkout.
- Keep the last answer in protected storage (Keychain, EncryptedSharedPreferences or the platform's equivalent). With no connection, use it until `offlineUntil` (at most 7 days ahead), then treat the plan as free until the server answers.
- An app that has never had an answer with `enabled: true` treats plans as off.
- An error (5xx, a timeout, 429) never locks anything: keep the last answer until its `offlineUntil`.

## Buying

`POST /v1/plan/account` first, before any purchase. It answers with the ids to attach to the purchase, and quietly makes an account when the device has none, so nobody has to pick a feed name to buy:

```json
{ "appleAccountToken": "7f0c…-uuid", "googleAccountId": "fwyT…22 characters" }
```

Both ids are the same billing id in the form each store wants. Treat them as opaque: they are not the account id the feed shows, so nobody can work out from a profile who bought what.

An account made this way has no name (`accounts.status` is `unnamed`). On the server, `planAccountFor` in `backend/src/plans.ts` finds it. The feed treats it as "no account yet" (`404 no_account` from `GET /v1/social/me`) until `PUT /v1/social/me` names it.

### iPhone

1. `Product.purchase(options: [.appAccountToken(appleAccountToken)])`.
2. Send the signed transaction: `POST /v1/plan/apple {"transaction": "<jwsRepresentation>"}`. The answer is the same as `GET /v1/plan`.
3. Finish the transaction only after the server answered 200.
4. Send every item of `Transaction.updates`, and `Transaction.currentEntitlements` at launch, the same way.
5. Restore: after `AppStore.sync()`, send the current entitlements with `"restore": true`. Only an explicit restore moves a subscription from another Contrail account to this one (three times in 30 days at most, counted on the subscription; then `429`); without it the server answers `409 on_another_account`. At launch, treat that answer as "nothing to do". A purchase newly made by this account under the same Apple subscription moves by itself; a renewal never does.

The server checks Apple's signature and certificate chain itself, so no App Store key is needed for this step. A device with no account can send a transaction straight away; the server makes the account.

A live server also accepts Apple's sandbox, marked `test: true`: App Review and TestFlight buy there, and refusing them would fail the review. Only testers the App Store account lets in can make such a purchase, and Google's licence testers work the same way. Xcode's local purchases work only on a test server that has `APPLE_TEST_CERT_SHA256` set to the SHA-256 of the certificate Xcode exports (Editor > Save Public Certificate, with the `.storekit` file open).

### Android

1. Launch the billing flow with `setObfuscatedAccountId(googleAccountId)`.
2. Send the token: `POST /v1/plan/google {"purchaseToken": "…"}`. The answer is the same as `GET /v1/plan`. `202` with `{"pending": true}` means the payment is still pending (cash or slow UPI): keep the purchase and send it again when Play reports a change.
3. **Don't acknowledge on the device.** The server acknowledges once it has recorded the purchase. (Play refunds a purchase nobody acknowledges within 3 days.)
4. Send `queryPurchasesAsync` results at launch, and on "Restore" with `"restore": true`, as on iPhone.

Google's rules (read December 2026):

- Unlocking features in an app sold through Play must use Google Play's billing system, and the app "may not lead users to a payment method other than Google Play's billing system", which includes linking to a web page that ends in another payment. ([Understanding Google Play's Payments policy](https://support.google.com/googleplay/android-developer/answer/10281818))
- An app may let someone sign in and use a plan "paid for somewhere else". That is what linked accounts do here.
- For users in India, an app may offer another payment method **beside** Play's, never instead of it. It needs enrolment, a PCI DSS certification, reporting every payment to Google within 24 hours, and Google's fee drops by only 4 points. ([Billing in India](https://support.google.com/googleplay/android-developer/answer/13306652))

So the Android app ships with Google Play Billing alone. Razorpay inside the Android app isn't worth the paperwork for 4 points.

### Web

1. `GET /v1/plan/offers` lists what can be bought, with prices read from the payment provider, so the page never shows a price that differs from the charge:
   `{"offers": [{"provider": "razorpay", "period": "yearly", "amount": 99900, "currency": "INR"}]}` (`amount` in the smallest unit).
2. `POST /v1/plan/checkout {"provider": "razorpay", "period": "yearly"}` answers `{"url": "https://…"}`. Send the browser there. The payment page belongs to the provider; card details never touch Contrail.
3. Stripe sends the browser back to `PLAN_RETURN_URL` with `?plan=done` or `?plan=cancelled`. Razorpay's hosted page has no return address, so open it in a new tab and keep the Contrail tab waiting. Either way the redirect proves nothing: ask `GET /v1/plan` every 2 seconds for up to a minute, until `plan` is `premium`.
   With nothing for sale (no provider set up, or `PLAN_SALES = "off"`) the list is empty.
4. `409 already_premium` means the account has a plan that renews (maybe from a phone): show where it is managed instead of charging twice. `409 payment_waiting` means a phone store may still collect a failed payment for an older plan: it has to be cancelled there first.
5. Opening another payment page closes the earlier one. Someone whose cancelled plan still has paid time left pays for the new one when that time ends: the server passes that date to the provider's page. Until that payment the new plan unlocks nothing itself, so don't give the prices a free trial in Stripe.

The API still refuses browser requests from other origins (`checkCors` in `backend/src/http.ts`); the web app's own change opens it for the web app's address. Webhooks send no `Origin` and are unaffected.

## Managing and cancelling

`POST /v1/plan/manage` answers `{"url": "…", "canCancel": false}`: the App Store or Play subscriptions page, or a Stripe customer page. Razorpay has no such page, so `url` is null and `canCancel` is true.

`POST /v1/plan/cancel` stops a Stripe or Razorpay plan from renewing; it stays unlocked until `expiresAt`. One whose payment failed, or that hasn't started yet, ends at once. `502` means the provider didn't confirm it: say it is not cancelled yet and offer to try again. A plan from a phone store is cancelled in that store (`409 managed_by_store`).

Deleting the feed account (`DELETE /v1/social/me`) stops a web subscription from renewing. A store subscription keeps running until cancelled in the store, so the app must say so before deleting. Restoring purchases attaches it to a new account.

## Errors

| Status | `error` | Meaning |
|---|---|---|
| 501 | `plans_off` | Plans are off, or `PLAN_MODE` is missing |
| 501 | `provider_off` | That payment provider isn't set up |
| 400 | `bad_transaction`, `bad_token`, `bad_period`, `bad_provider` | Malformed or not genuine |
| 409 | `on_another_account` | Restore needed (see above) |
| 409 | `already_premium`, `payment_waiting`, `managed_by_store`, `no_plan` | See above |
| 429 | `rate_limited` | Wait for `Retry-After` |
| 502 | `provider_unavailable` | The payment provider didn't answer; try again |

## Setting it up

Apply the database migration (`0012_plans.sql`) before the Worker that uses it.

Vars (`wrangler.toml` or the dashboard): `PLAN_MODE` (`off`, `test`, `live`), `PLAN_SALES` (`off` stops new web and app sales), `PLAN_RETURN_URL`, `APPLE_BUNDLE_ID`, `APPLE_PRODUCT_MONTHLY`, `APPLE_PRODUCT_YEARLY`, `GOOGLE_PACKAGE`, `GOOGLE_PRODUCT_MONTHLY`, `GOOGLE_PRODUCT_YEARLY`, `STRIPE_PRICE_MONTHLY`, `STRIPE_PRICE_YEARLY`, `RAZORPAY_PLAN_MONTHLY`, `RAZORPAY_PLAN_YEARLY`.

The store product ids default to `contrail.premium.monthly` and `contrail.premium.yearly` on both stores. `STRIPE_SECRET_KEY` and `RAZORPAY_KEY_ID` must be test keys on a test server and live keys on a live one; otherwise that provider stays off.

**Going live.** Once anyone has paid, never set `PLAN_MODE` back to `off`: it stops the webhooks, and renewals would go unseen. Use `PLAN_SALES = "off"` to stop selling. Keep a provider's keys in place for as long as anyone has a plan there: without them the server can't see, change or stop that plan. A live server ignores test-card and Xcode purchases left in the database, but a separate database for testing is cleaner.

The iPhone app asks a server for the plan only when it has an address: the store build needs `CONTRAIL_PLAN_SERVER` set in `Config/Base.xcconfig`.

Secrets (typed by the owner, never in the repo): `STRIPE_SECRET_KEY`, `STRIPE_WEBHOOK_SECRET`, `RAZORPAY_KEY_ID`, `RAZORPAY_KEY_SECRET`, `RAZORPAY_WEBHOOK_SECRET`, `GOOGLE_SERVICE_ACCOUNT` (the JSON key), `GOOGLE_HOOK_TOKEN`.

Webhook addresses to give each provider:

| Provider | Address | How it is checked |
|---|---|---|
| Apple | `/v1/pay/apple` (App Store Server Notifications V2) | Apple's signature and certificate chain |
| Google | `/v1/pay/google?token=<GOOGLE_HOOK_TOKEN>` (Pub/Sub push) | The token, then the purchase is read again from Google |
| Stripe | `/v1/pay/stripe` | `Stripe-Signature`, 5 minute window, then the subscription is read again from Stripe |
| Razorpay | `/v1/pay/razorpay` | `X-Razorpay-Signature`, then the subscription is read again from Razorpay |

A Stripe, Razorpay or Google webhook is only a nudge: the server reads the subscription's current state from the provider, so late, repeated or out-of-order events can't set a wrong plan.

Stripe events to switch on: `checkout.session.completed`, `customer.subscription.*`, `invoice.paid`, `invoice.payment_failed`. Razorpay: every `subscription.*` event. Stripe's customer portal has to be saved once in its dashboard before `manage` can open it. Also switch on "cancel the subscription when a payment is disputed" there.

If a webhook never arrives, the cron reads the subscription again shortly after its end, up to 3 per run (a free-plan run may make 50 database queries), which is about 430 a day. Apple's can't be read that way: they rely on Apple's notices and on the app sending its transactions at launch.

## Known limits

- There is no sign-in, so someone who paid on the web and loses every linked device can't get the plan back alone. Link a second device, or add Sign in with Apple and Google before launch. Store purchases don't have this problem: Restore works.
- Two payment pages paid in the same moment, or a web plan bought beside a store one, both charge once. The server stops the extra web plan from renewing and marks its row `duplicate = 1` in `subscriptions`; the owner refunds it in the provider's dashboard. (`SELECT provider, external_id FROM subscriptions WHERE duplicate = 1`.) Two store plans can only be stopped by their owner.
- Stripe takes a postponed first payment only two days or more ahead, Razorpay about an hour. Someone who buys again closer to the end than that pays straight away.
- Refunding in the Stripe or Razorpay dashboard doesn't end the plan. Cancel the subscription there as well.
- Linking devices (its own change) moves a phone from one account to another. The server should find accounts with `planAccountFor` so that an account made by a purchase counts, and the app should call `PlanStore.shared.refresh()` after a link or a fresh start.
- None of this has met the real App Store, Google Play, Stripe or Razorpay: the tests use signed fakes. Try each provider's own test mode before going live. Three things to look at there: a Stripe card that asks for a bank code (3-D Secure) goes through; an unpaid Razorpay page can be closed (`cancel` on a `created` subscription), otherwise it stays payable for an hour; and what Razorpay answers when a plan is cancelled twice.
