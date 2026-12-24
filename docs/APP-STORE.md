# Releasing Contrail on the App Store

A checklist for the first public release, written for building without owning a Mac. Work top to bottom. Items marked **(code)** need a change in the app before you submit; everything else is setup or typing into App Store Connect.

Apple's rules change; links to the source pages are at the end. Re-check anything marked "check" on the day you submit.

## 1. Fix before you submit

These would most likely get the app rejected, or are needed for the public feed to work.

- [x] **(code) Privacy policy inside the app.** Guideline 5.1.1(i) wants the link in App Store Connect *and* "within the app in an easily accessible manner". Settings › About › Privacy policy, the feed's account menu and the feed rules open a native Privacy policy screen (`Contrail/Views/PrivacyPolicyView.swift`, the same policy in plain language), which links to the online copy.
- [x] **(code) Contact details for the feed.** Guideline 1.2 requires "published contact information so users can easily reach you" in apps with user posts. Settings › About has Contact the developer and Support website; the feed's account menu has Contact or report a problem (a new mail).
- [x] **(code) Feed rules people agree to.** Before a first post, comment or display name, the feed shows its rules (section 9) with an I agree button. The agreed version is kept per device (`FeedAgreement.rulesVersion`; bump it when the rules change and everyone is asked again). The rules can be read again from the feed's account menu.
- [ ] **Fill in `Contrail/App/AppLinks.swift`.** The privacy policy URL, support URL and contact address the app shows. Publish PRIVACY.md (placeholders filled in) and a support page at those addresses, and use the same URLs in App Store Connect.
- [ ] **A public feed server.** The app has no built-in server: the feed, sync and live pages work only after someone types a server address in Settings › Sync and email import. For a public release, deploy one Worker for everyone ([backend/README.md](../backend/README.md)), set `FEED_SECRET` and `MOD_TOKEN`, and either **(code)** fill its address in by default or tell people the address in the description and support page. A free D1 database holds roughly 1,500 feed photos; bind an R2 bucket before launch if you expect more.
- [ ] **Answer reports quickly.** Guideline 1.2 asks for "timely responses". Check `GET /v1/mod/queue` at least daily (Apple reviewers commonly expect action within 24 hours) and suspend accounts that post abuse.
- [ ] **Permission to use the data feeds (guideline 5.2.2).** adsb.fi open data and OpenSky allow personal, non-commercial use; adsb.lol's terms for apps aren't confirmed (it is off by default). While plans are off Contrail is free, with no ads or purchases: keep the credits and links, and ideally get a short written OK from adsb.fi and OpenSky that a free App Store app is fine. **Selling Premium ends the non-commercial case**: get written permission for a paid app, or move to licensed data, before `PLAN_MODE` goes live ([PREMIUM.md](PREMIUM.md)). AeroDataBox and the FAA NOTAM API use each person's own key, so their terms apply to that person.
- [ ] **App name.** Names are unique on the App Store. Check "Contrail" is free when you create the app record; have a fallback ready, such as "Contrail Flight Tracker".
- [ ] **Watch app.** The default project doesn't embed the watch app. To ship it, generate with `--with-watch` (section 3) and provide Apple Watch screenshots. Otherwise leave it out for 1.0.

Already in place (verified in the code): in-app account deletion for the feed (Flight feed › account menu › Delete my feed account, guideline 5.1.1(v)); report and block from every post (its ••• menu) and every comment (touch and hold, or swipe to report); a word filter on the server plus automatic hiding after 3 reports; airlines shown as two-letter code tiles, never logos; no ads, analytics or tracking SDKs; in-app purchases only through Apple, off until the server sells Premium, with Restore and a manage link in the app; privacy manifests for every target; usage descriptions for every permission the app asks for.

## 2. Apple Developer Program

- Enrol as an individual at developer.apple.com/programs/enroll: **99 USD a year** (or the local price). You need an Apple ID with two-factor authentication and must be of legal age where you live. Your legal name shows on the App Store as the seller.
- **Fee waivers** are only for nonprofits, accredited educational institutions and government bodies, not individuals or students enrolling for themselves. Check the current fee-waiver page; if your university enrols as an organisation, it could publish under its name instead.
- Enrolment can be done from Windows in a browser or the Apple Developer app on your iPhone.

## 3. Bundle ID, App Group and signing

1. In `Config/Base.xcconfig` set `BUNDLE_PREFIX` to a reverse domain you own or a unique one (for example `com.yourname`), and `DEVELOPMENT_TEAM` to your 10-character Team ID (Membership page on developer.apple.com).
2. That gives these IDs. Register them in Certificates, Identifiers & Profiles (works in a browser):

   | Target | Bundle ID |
   | --- | --- |
   | iPhone/iPad app | `<prefix>.contrail` |
   | Widgets | `<prefix>.contrail.widgets` |
   | Watch app (optional) | `<prefix>.contrail.watchkitapp` |
   | Watch complications (optional) | `<prefix>.contrail.watchkitapp.widgets` |

   Turn on **App Groups** for each and create the group `group.<prefix>.contrail`. Turn on **Time Sensitive Notifications** for the app.
3. Generate the project for a paid account (no `--free-apple-id`): `python3 tools/gen_xcodeproj.py`, or `python3 tools/gen_xcodeproj.py --with-watch` to ship the watch app. This uses `Config/Contrail.entitlements` (App Group plus Time Sensitive).
4. Version and build: `MARKETING_VERSION` (1.0) and `CURRENT_PROJECT_VERSION` (1) live in `tools/gen_xcodeproj.py` and `project.yml`. Every upload needs a higher build number; in CI pass `CURRENT_PROJECT_VERSION=<run number>` to `xcodebuild` instead of editing files.
5. **Mac and Vision Pro.** The iPhone app is set to run on Apple silicon Macs and Vision Pro ("Designed for iPad"), so App Store Connect offers it there automatically. Untick those in Pricing and Availability if you haven't tested them. The native Mac app (`--with-mac`) has its own bundle ID, so it would need its own App Store listing; leave it for later.

## 4. Building and uploading without a Mac

**Option A: GitHub Actions macOS runner (recommended).** The repo already builds on `macos-26` runners. Add a release workflow that archives and uploads with an App Store Connect API key, so the runner signs with Apple's cloud-managed certificates:

1. App Store Connect › Users and Access › Integrations › App Store Connect API › create a **Team key** with the **Admin** role (cloud signing for distribution needs Admin). Download the `.p8` once.
2. Add repository secrets: `ASC_KEY_ID`, `ASC_ISSUER_ID`, and `ASC_KEY_P8` (the file's contents, base64-encoded).
3. Workflow steps (sketch, run on `workflow_dispatch`):

   ```yaml
   runs-on: macos-26
   steps:
     - uses: actions/checkout@v4
     - uses: maxim-lobanov/setup-xcode@v1
       with: { xcode-version: latest-stable }
     - run: echo "$ASC_KEY_P8" | base64 --decode > "$RUNNER_TEMP/key.p8"
       env: { ASC_KEY_P8: "${{ secrets.ASC_KEY_P8 }}" }
     - run: python3 tools/gen_xcodeproj.py          # add --with-watch to ship the watch app
     - run: |
         AUTH="-allowProvisioningUpdates -authenticationKeyPath $RUNNER_TEMP/key.p8 \
               -authenticationKeyID ${{ secrets.ASC_KEY_ID }} -authenticationKeyIssuerID ${{ secrets.ASC_ISSUER_ID }}"
         xcodebuild archive -project Contrail.xcodeproj -scheme Contrail -configuration Release \
           -destination 'generic/platform=iOS' -archivePath build/Contrail.xcarchive \
           CURRENT_PROJECT_VERSION=${{ github.run_number }} $AUTH
         cat > build/ExportOptions.plist <<'EOF'
         <?xml version="1.0" encoding="UTF-8"?>
         <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
         <plist version="1.0"><dict>
           <key>method</key><string>app-store-connect</string>
           <key>destination</key><string>upload</string>
           <key>signingStyle</key><string>automatic</string>
         </dict></plist>
         EOF
         xcodebuild -exportArchive -archivePath build/Contrail.xcarchive \
           -exportOptionsPlist build/ExportOptions.plist -exportPath build/export $AUTH
   ```

   The upload appears in App Store Connect › TestFlight after processing (usually 10 to 30 minutes). fastlane (`gym` plus `pilot`) does the same job if you prefer it.

**Option B: a borrowed Mac.** Sign in to Xcode with your paid account, regenerate as in section 3, then Product › Archive › Distribute App › App Store Connect › Upload. Before uploading, use Organizer's **Validate App**, and right-click the archive › **Generate Privacy Report** to check the privacy manifests were picked up.

Either way, create the app record first: App Store Connect › Apps › + › New App (platform iOS, the bundle ID above, a SKU such as `contrail-ios`). This works from a browser.

## 5. TestFlight

- **Internal testing:** add yourself and friends (up to 100 people on your team) and they install through the TestFlight app straight away. No 7-day re-signing, and a build lasts 90 days.
- **External testing:** up to 10,000 people by email or public link. The first build of each version needs a short beta review.
- Test on a real iPhone: the sky camera view, calendar import, saving a Print to Photos, the feed (post, comment, report, block, delete account), sync, a live page, and a clean install with no key (demo mode).

## 6. App Store Connect fields

### App information

| Field | Value |
| --- | --- |
| Name (30) | Contrail |
| Subtitle (30) | Flight tracker, gates & delays |
| Primary category | Travel |
| Secondary category | Navigation |
| Privacy policy URL | [PRIVACY POLICY URL], your hosted copy of PRIVACY.md (for example on your Cloudflare portfolio site) |
| Support URL | [SUPPORT URL], a page with your contact email and the feed server address |
| Marketing URL (optional) | [MARKETING URL] |
| Price | Free |
| Copyright | 2026 [DEVELOPER NAME] |

**Promotional text (170):**

> See your likely gate before it's announced, the plane flying over you, and a live page your family can follow in any browser. No account, no ads.

**Keywords (100, no spaces after commas; name and subtitle words are already indexed):**

```
plane,airport,boarding pass,live activity,ADS-B,arrivals,departures,airline,trip,logbook,EU261
```

**Description (4000):**

> Contrail is a calm, honest flight tracker. Add a flight by number, by scanning your boarding pass, from your calendar or by pasting the confirmation email, and Contrail follows it from check-in to the baggage belt.
>
> EVERY STEP OF THE FLIGHT
> • Check-in, boarding, gate closed, gate departure, takeoff, landing, gate arrival and bags on belt, in each airport's local time
> • A full-screen map with the route, the live position of the plane and the path it actually flew
> • Gate and terminal changes, delays and boarding, with alerts that get through Focus
> • Live Activities and the Dynamic Island, Home Screen and Lock Screen widgets, StandBy and Control Center
>
> KNOW WHAT'S COMING
> • Where's my plane: follows the aircraft that will fly your flight and warns you when it is running late
> • A delay forecast with plain-language reasons: late inbound plane, weather, ground stops, airport delays
> • Your likely gate before it's announced, always marked as a prediction
> • When to leave for the airport, with your own security and parking times
> • Airport weather read into plain words, and turbulence areas near your route
>
> CONNECTIONS AND YOUR RIGHTS
> • A connection check that rates your layover as relaxed, normal, tight or risky, with the walk from gate to gate
> • When a flight is cancelled or badly delayed, what the airline may owe you under EU261, UK261, the US DOT refund rule and India's DGCA rules
>
> WHAT'S THAT PLANE?
> • Point at the sky and see the planes above you, where they're going and how high they are, from community ADS-B receivers
>
> SHARE WITH FAMILY
> • A live web page for one flight that anyone can open in a browser, encrypted end to end, that ends by itself after landing
> • Share a flight with a friend so they get the alerts too
> • A flight feed for photos from your flights, with likes and comments
>
> YOUR FLYING LIFE
> • Passport: distance, hours, airports, countries, aircraft and routes, a year in review and shareable prints
> • Import your history from other flight logs, and export it any time
>
> PRIVATE BY DESIGN
> • No ads, no tracking, no sign-up. Your flights stay on your device
> • Every time and gate shows where it came from and when it was last confirmed
>
> Try everything right away with demo flights. For live schedules, paste your own free AeroDataBox key in Settings. Live positions come from community ADS-B networks (adsb.fi and OpenSky) and work without a key.
>
> Works on iPhone, iPad and Apple Watch. English, Spanish, French, German, Japanese, Hindi and Simplified Chinese.

Remove the watch line if you don't ship the watch app, and the feed line if no public server is running.

**What's New (1.0):** "First release."

### Age rating

Answer the questionnaire like this (Apple works out the rating from the answers; expect 13+ or higher because of the feed):

- Violence, sexual content, profanity, horror, drugs, alcohol, gambling, contests, medical: **None**
- Unrestricted web access: **No** (links open in Safari; there is no in-app browser)
- **User-Generated Content: Yes**, **Messaging and Chat: Yes** (public comments), **Social Media: Yes** (the flight feed)
- Social media disabled for users under 13: **No** (the app doesn't check age; the privacy policy says the feed is not for under-13s)
- Advertising: **No**. Parental controls: **No**. Age assurance: **No**
- Made for Kids: **No**

### App Privacy (the "nutrition label")

This must match `Contrail/PrivacyInfo.xcprivacy`. "Collected" means sent off the device to you (your server) and kept longer than it takes to answer the request. Calls the app makes straight to adsb.fi, OpenSky, Open-Meteo and the other public services are not collection by you under Apple's definition, but they are listed in the privacy policy.

- **If you run a public feed server** (the manifest is written for this case), answer **Yes, we collect data**, then:

  | Data type | Linked to the person | Tracking | Purpose |
  | --- | --- | --- | --- |
  | Identifiers › User ID (feed display name and account ID) | Yes | No | App Functionality |
  | User Content › Photos or Videos (feed photos) | Yes | No | App Functionality |
  | User Content › Other User Content (captions, comments, reports) | Yes | No | App Functionality |
  | Other Data › Other Data Types (flight number, date and airports for server flight checks) | Yes | No | App Functionality |
  | Purchases › Purchase History (which Premium plan the account has, and until when) | Yes | No | App Functionality |

  Not collected: location (never sent to your server), contacts, health, financial, browsing, search history, diagnostics, usage data. Synced flights, email imports and live pages are encrypted on the device with keys the server never has, so the server can't read them.
- **If you don't run a server for the public,** nobody's data reaches you: answer **No, we do not collect data**, and remove the five entries from `NSPrivacyCollectedDataTypes` in `Contrail/PrivacyInfo.xcprivacy` so the two match.

### Export compliance

`Config/Contrail-Info.plist` already sets `ITSAppUsesNonExemptEncryption` to `NO`, so App Store Connect won't ask. That is accurate as long as Contrail uses only encryption built into Apple's operating system: HTTPS through URLSession, and CryptoKit (AES-GCM, X25519, HKDF) for sync, email import and live pages. It bundles no encryption library of its own and no proprietary algorithm. If App Store Connect asks anyway, the matching answer is that the app uses only the encryption in Apple's operating system. Apple's page notes some apps using exempt encryption may still owe the US government a year-end self-classification report; check the linked BIS page once.

### App Review information

- Sign-in required: **No**.
- Contact: your name, phone and email.
- Notes (draft):

> Contrail needs no account. On first launch it runs in demo mode with simulated flights, so every screen can be tried without any key: open a demo flight to see the map, delay forecast, connection check, "Your rights" card and Live Activity.
>
> Live schedules need the person's own free AeroDataBox key (Settings › Flight data); this is optional. Live aircraft positions and "What's that plane?" (the nearby traffic button on a flight's map) come from community ADS-B networks (adsb.fi, and OpenSky for tracked flights) and work without a key. Please allow location to see planes overhead.
>
> Flight feed (user posts): Settings › Sync and email import, enter [SERVER ADDRESS] and tap Connect, then open Friends › Flight feed. The first post, comment or display name shows the feed rules with I agree; then pick a display name to post. Every post (its ••• menu) and every comment (touch and hold) has Report and Block; the account menu has Delete my feed account, which removes everything the account posted. Posts are filtered for slurs on the server, hidden automatically after 3 reports, and reviewed by us within 24 hours. Contact: [CONTACT EMAIL].
>
> Airlines appear as two-letter code tiles; the app includes no airline logos.

## 7. Screenshots

Required sizes (up to 10 per size, PNG or JPEG, no transparency):

| Device | Size to upload | Needed |
| --- | --- | --- |
| iPhone 6.9" | 1320×2868 (or 1290×2796, 1260×2736) | Yes, unless you give 6.5" instead |
| iPhone 6.5" | 1284×2778 or 1242×2688 | Only if there is no 6.9" set |
| iPad 13" | 2064×2752 (or 2048×2732) | Yes, the app runs on iPad |
| Apple Watch | e.g. 416×496 (Series 10/11), 422×514 (Ultra 3) | Only if you ship the watch app |
| Mac | 2880×1800, 2560×1600, 1440×900 or 1280×800 | Only for a native Mac listing |

Apple scales the largest set down for smaller devices, so one 6.9" set and one 13" set are enough.

**From the existing CI job.** `ios-tests` › Run workflow (it only runs on `workflow_dispatch`) has a `screenshots` job that builds a Debug simulator app and runs `tools/screenshots.sh` with demo data, then uploads the `contrail-screens` artifact. Today it picks the newest iPhone whose name ends in "Pro", for example iPhone 17 Pro at 1206×2622, which App Store Connect **does not accept**. To get store sizes:

1. Run the workflow with **store_sizes** ticked. The screenshots job then picks the newest iPhone Pro Max (iPhone 17 Pro Max and 16 Pro Max give 1320×2868, 15 Pro Max 1290×2796) and its log reports the pixel size and whether App Store Connect accepts it. Without it, the job keeps using the iPhone Pro.
2. For iPad, copy the pick and capture steps for a simulator whose name starts with `iPad Pro 13-inch` (2064×2752) and run `tools/screenshots.sh` with that UDID into a separate folder. The script takes any simulator; check the iPad shots by eye, since the iPad shows a sidebar.
3. Use the `shots` input (a regex such as `^(01|02|03|06|sky-01|guide-02)`) to take only the screens you want to upload.
4. Pick 5 to 8 that tell the story: My Flights, a flight in the air, delay forecast or Your rights, connection check, What's that plane?, Passport, live page, feed. Don't show anything that suggests a real airline endorses the app.
5. Apple Watch: there is no CI job. Build the watch app for a Series 11 46 mm simulator, open it, and run `xcrun simctl io <watch UDID> screenshot watch.png`.

## 8. Final checks before Submit for Review

- [ ] `PrivacyInfo.xcprivacy` is inside the built `.app` and each `.appex` (Generate Privacy Report shows them; or unzip the `.ipa` and look).
- [ ] The App Privacy answers match the manifest (section 6).
- [ ] Privacy policy and support pages are live, with the placeholders in PRIVACY.md filled in.
- [ ] The feed server is deployed, `FEED_SECRET` and `MOD_TOKEN` are set, and you can open the moderation queue.
- [ ] Demo mode works on a fresh install with no key and no server.
- [ ] Build number is higher than the last upload.
- [ ] Release option: "Manually release this version" for the first launch, so you can check the store page first.

## 9. Community rules (draft for the in-app agreement and support page)

The in-app wording is in `FeedAgreement.rules` (`Contrail/Services/FeedAgreement.swift`); change `FeedAgreement.rulesVersion` with it so everyone agrees again.

> **Flight feed rules.** Post your own photos from your own flights. No hate, harassment, threats, nudity, violence, spam, or other people's personal details, boarding passes or booking codes. We have zero tolerance for objectionable content and abusive users: we remove posts that break these rules and ban the accounts that post them, usually within 24 hours of a report. Report a post or comment from its ••• menu, and block anyone you don't want to see. Contact: [CONTACT EMAIL].

## Sources

- App Review Guidelines (1.2, 4.2, 5.1.1, 5.2.2): https://developer.apple.com/app-store/review/guidelines/
- App privacy details (what "collect" means, data types): https://developer.apple.com/app-store/app-privacy-details/
- Required reason APIs and privacy manifests: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api and https://developer.apple.com/documentation/technotes/tn3183-adding-required-reason-api-entries-to-your-privacy-manifest
- Screenshot specifications: https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/
- Age ratings: https://developer.apple.com/help/app-store-connect/reference/app-information/age-ratings-values-and-definitions/
- Encryption export rules: https://developer.apple.com/documentation/security/complying-with-encryption-export-regulations
- Fee waivers: https://developer.apple.com/help/account/membership/fee-waivers/
- App Store Connect API keys: https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api
- Cloud signing with an API key needs Admin: https://developer.apple.com/forums/thread/698117
