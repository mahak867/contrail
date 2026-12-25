# Putting Contrail on Google Play

This is for the owner of the app. Everything here that needs a password, a payment or a yes is yours to do.

## Before anything else: the flight data

Don't publish a version that earns money until each data source allows it in writing. `../docs/DATA-SOURCES.md` has the
list. For the Android app:

- **adsb.fi** (live positions) is free for personal, non-commercial use only. It is built into debug versions and left out
  of release versions, where a plane's place is then always shown as an estimate. Turning it on for a release needs their
  written permission or another source.
- **AeroDataBox** (times, gates, delays) is used with each person's own key. Check that their plan allows use inside an app
  you sell. A key of your own must never be put in the app: anyone can take it out again.
- **OpenSky** isn't used by the Android app. Its free access is not for an app that takes payments.

## 1. Your account

1. Make a Google Play Console account at <https://play.google.com/console/signup>. It costs 25 US dollars once. Google
   checks your identity, and for a new personal account also that you have a real Android phone, through the Play Console
   app. A borrowed phone does.
2. To sell subscriptions, also set up a payments profile. **When an app earns money, Google shows your full name and address
   on its store page.** If that is your home address, decide first whether you want that. An organization account shows the
   organization's address, but needs a registered one and a D-U-N-S number.

## 2. The upload key

Google keeps the key the app is really signed with ("Play App Signing", on by default). You sign what you upload with a
second key, the upload key. Make it once, on your own computer:

```powershell
& "C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe" -genkeypair -v -keystore "$HOME\contrail-upload.jks" -alias upload -keyalg RSA -keysize 4096 -validity 10000
```

It asks for a password and a name. Choose a long password and put it in your password manager.

- Keep a copy of the `.jks` file somewhere other than this computer, such as an encrypted drive.
- Never put the file or the password in the repository, in a chat or in an email. `.gitignore` skips `.jks` files.
- If you lose it, or someone else gets it, ask Google for a new one: Play Console > Test and release > App integrity >
  Play App Signing > Request upload key reset. The app isn't lost.

## 3. Build the file for Google

Raise the version in `gradle.properties` first. `contrail.versionCode` has to be higher than every one uploaded before
(1, 2, 3 ...). `contrail.versionName` is what people see. Also set `contrail.serverUrl` to your server's address.

The first upload fixes `contrail.applicationId` (`xyz.mahakf.contrail`) **for good**. Change it before that or never.

```powershell
$env:CONTRAIL_UPLOAD_STORE = "$HOME\contrail-upload.jks"
$env:CONTRAIL_UPLOAD_KEY_ALIAS = "upload"
$env:CONTRAIL_UPLOAD_STORE_PASSWORD = Read-Host "Password"
$env:CONTRAIL_UPLOAD_KEY_PASSWORD = $env:CONTRAIL_UPLOAD_STORE_PASSWORD
.\gradlew.bat :app:bundleRelease
```

The file is `app\build\outputs\bundle\release\app-release.aab`. Close that window afterwards, so the password is gone.
Without those four values the build still works, but the file isn't signed and Google refuses it.

**On GitHub instead.** The checks in `android-tests.yml` build an unsigned file on purpose. If you want GitHub to sign,
add these under Settings > Secrets and variables > Actions, typed by you:

| Secret | What goes in |
| --- | --- |
| `CONTRAIL_UPLOAD_STORE_BASE64` | The `.jks` file as text: `[Convert]::ToBase64String([IO.File]::ReadAllBytes("$HOME\contrail-upload.jks"))` |
| `CONTRAIL_UPLOAD_STORE_PASSWORD` | The password |
| `CONTRAIL_UPLOAD_KEY_ALIAS` | `upload` |
| `CONTRAIL_UPLOAD_KEY_PASSWORD` | The same password, unless you chose another for the key |

A release workflow then has to write the first one to a file and set `CONTRAIL_UPLOAD_STORE` to that file's path. There
is no such workflow yet.

## 4. In the Play Console

1. **Create app**: name Contrail, type App. Choose **Free**: the subscriptions are inside it, and a paid app can't be changed
   back.
2. **Subscriptions** (Monetize with Play > Products > Subscriptions): make `premium_monthly` with one monthly base plan and
   `premium_yearly` with one yearly base plan, both renewing by themselves, and set the prices. The names have to match
   `gradle.properties` and the server's `GOOGLE_PRODUCT_MONTHLY` and `GOOGLE_PRODUCT_YEARLY`. You may have to upload a
   first file before Google lets you add them.
3. **The server** needs `GOOGLE_PACKAGE` set to `xyz.mahakf.contrail` and a Google service account that may read and
   acknowledge purchases, stored as the secret `GOOGLE_SERVICE_ACCOUNT`. The app never acknowledges a purchase itself.
   Google refunds one that the server hasn't acknowledged within three days, so buy one as a tester and look before you
   launch.
4. **App content**: privacy policy, ads (none), content rating, target audience, data safety (below). The feed has posts
   from people, so say so in the content rating, and be ready to act on reports. For apps with a social part Google may
   also ask for published child safety standards and a contact for them.
5. **Reviewer access**: say that no sign-in is needed, and that sample trips on the first pages show every screen.
6. **Store listing**: icon 512 x 512, feature graphic 1024 x 500, at least two phone screenshots. Use sample trips, and
   don't call the app free without saying that Premium costs money.

### Testing with 12 people first

A personal account made after 13 November 2023 can't publish to everyone right away.

1. Upload the file to **Internal testing** and try it yourself. This works at once.
2. Make a **Closed testing** release and invite testers by email. At least **12 people have to join and stay joined for
   14 days in a row**. Invite 15 to 20, since someone always leaves.
3. Ask them to use the app and to tell you what they think. Google asks about that afterwards.
4. Then use **Apply for production** on the dashboard. The answer usually takes about a week.

Add yourself and your testers under Settings > License testing, and their test purchases cost nothing.

## 5. Data safety answers

These match what the app does now. Check them again whenever that changes. The answers are your statement to Google, so
read each one before you send it.

- Does the app collect or share any of the required user data types? **Yes**, for people who use the feed or Premium.
- Is all of it encrypted on the way? **Yes.** The app refuses unencrypted connections.
- Can people ask for their data to be deleted? **Yes**: Settings > Feed account > Delete account. Google also wants a **web page**
  where someone without the app can ask. You have to publish one and give its address.

| Data type | Collected | Optional | Why | Where it goes |
| --- | --- | --- | --- | --- |
| Name (the display name for the feed; needn't be a real one) | Yes | Yes | App functionality | Your server, shown to others |
| User IDs (a random account number) | Yes | Yes | App functionality, fraud prevention and security | Your server |
| Photos (only the ones posted or used as a profile photo) | Yes | Yes | App functionality | Your server, shown to others |
| Other user-generated content (posts with their flight, comments, profile, likes, follows, reports) | Yes | Yes | App functionality | Your server, shown to others |
| Purchase history (the subscription and its Google purchase number) | Yes | Yes | App functionality | Your server |
| Other actions (the flight numbers and dates looked up) | Yes | Yes | App functionality | AeroDataBox, with the person's own key |

Answer **No** to the rest: location, email, phone number, address, contacts, calendar, messages, health, web history, app
activity beyond the last row, advertising or device IDs, crash logs and diagnostics. The app has no ads, no analytics and no
crash reporting.

- **Shared** with other companies: **No** for the first five. The last row goes straight to AeroDataBox, because the person
  asked for that flight with a key of their own, which Google's rules don't count as sharing.
- **Not collected, because it stays on the phone**: flights, seats, booking codes, notes, settings and the flight-data key.
  Backup is off, so they aren't copied to Google either. Deleting the app deletes them.
- The server counts requests by internet address to stop abuse and forgets the counts within two days. Your privacy policy
  has to say so. `../docs/PRIVACY.md` does, but is written for the iPhone app: it needs a part about Android and Google Play
  before you link to it.

## 6. After it is out

- Release to a small share of people first (Production > staged rollout, 10%) and watch **Android vitals** for crashes.
- A bad version can't be taken back from phones. Stop the rollout and upload a fixed one with a higher version code.
- Google raises the required Android version (`targetSdk` in `app/build.gradle.kts`) every year, usually by the end of
  August.
