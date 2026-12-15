# Contrail across the Apple ecosystem: build plan

This is a plan, not a spec of shipped work. It takes stock of what Contrail already does on iPhone, iPad, Apple Watch and Mac, checks each Apple surface against the current SDKs (iOS/watchOS 26, iOS 27 and the iOS 27.3 Siri AI Developer Preview), and says what to build next, in what order, and in which pull requests. Section 6 covers the work now in progress, and section 7 marks every feature as free or a future premium candidate.

Every item is rated honestly for one constraint that shapes everything here: **Contrail is built on a Windows laptop with no Mac and no paid Apple Developer Program account.** Code is compiled only by GitHub Actions (`macos-26`, `xcode-version: latest-stable`, `CODE_SIGNING_ALLOWED=NO`), and the app is installed with a free Apple ID through xtool (iPhone only, no Watch) or a borrowed Mac (see [INSTALL.md](../INSTALL.md)).

## How to read the ratings

| Tag | Meaning |
|---|---|
| **Value 1-5** | How much a traveller would miss it. 5 = a reason to pick Contrail over others. |
| **Effort S / M / L** | S: under a day, one small PR. M: one full PR with tests. L: several PRs or a new target. |
| **CI** | Compiles and its logic is unit-tested on the free GitHub macOS runner. |
| **SIM** | Can also be eyeballed in the simulator screenshots job. |
| **DEV** | Behaviour can only be confirmed on a real iPhone/Watch (sideloaded with a free Apple ID). |
| **MAC** | Needs the borrowed Mac (anything on Apple Watch: xtool can't install the watch app). |
| **AI** | Needs an Apple Intelligence iPhone (iPhone 15 Pro or later) in a supported region. |
| **PAID** | Needs the $99/year program or an Apple entitlement approval. Not buildable for real now. |

Two cautions apply to every row:

- CI builds with signing turned off, so **an entitlement that a free Personal Team can't sign only fails at install time**, never in CI. Anything new in `Config/*.entitlements` must be tried on the borrowed Mac or with xtool before it is merged.
- Apple's capability table did not render when this plan was researched, so free-account availability below comes from INSTALL.md, Apple's docs and known behaviour. Rows marked "(verify)" must be checked on the first signing attempt.

### What a free Apple ID can sign (best current knowledge)

| Capability | Free Apple ID | Used by |
|---|---|---|
| App Groups | Usually yes (INSTALL.md has a fallback) | widgets, complications |
| App Intents, App Shortcuts, Spotlight, Focus filters, controls | Yes, no entitlement needed | Siri, Shortcuts, Action button |
| Live Activities updated by the app | Yes (`NSSupportsLiveActivities` only) | Dynamic Island, watch Smart Stack, Mac menu bar |
| AlarmKit | Yes, Info.plist key `NSAlarmKitUsageDescription` only | wake-up alarm |
| Foundation Models, Translation, VisionKit, MapKit display, EventKit | Yes | import, phrasebook, scanning, maps, calendar |
| HealthKit | Probably (verify) | airport steps (optional) |
| Time Sensitive notifications | No | breaking through Focus |
| Apple Push (APNs): push-to-start and push-updated Live Activities, widget pushes | No | instant updates |
| Associated Domains (universal links, App Clips) | No | https links that open the app |
| iCloud / CloudKit, WeatherKit, Wallet pass signing | No | sync, weather, passes |
| Group Activities (SharePlay) | Probably not (verify) | watch a landing together |
| CarPlay app entitlement | No (Apple approval, category must fit) | CarPlay app |

## 1. What exists today

Read from the code on `main` (a263804).

| Surface | What is there | Where |
|---|---|---|
| Siri and Shortcuts | 8 `AppIntent`s returning dialog strings: Next flight, Flight status (by number), When to leave, What's my gate, Is my flight delayed, Where's my plane, Import flights from text, Open my flights; `RefreshFlightsIntent` (a `LiveActivityIntent`) and `OpenNextFlightIntent`; an `AppShortcutsProvider` with phrases | `Contrail/Intents/ContrailIntents.swift`, `Shared/AppActionIntents.swift` |
| Focus filter | Hide friends' flights, silence friends' alerts | `Contrail/Intents/FocusFilter.swift` |
| Widgets | One `StaticConfiguration` "Next flight" widget: small, medium (with an interactive refresh button), Lock Screen inline/circular/rectangular, StandBy-ready; Smart Stack relevance via `TimelineEntryRelevance` | `ContrailWidgets/ContrailWidgets.swift`, `Shared/WidgetSchedule.swift` |
| Live Activity | Lock Screen + Dynamic Island with a self-advancing ring and countdown (`ProgressView(timerInterval:)`, `Text(timerInterval:)`); iOS 18 `.supplementalActivityFamilies([.small])` so it shows in the Apple Watch Smart Stack and CarPlay (iOS 26); local updates only (`pushType: nil`); started automatically from 4 hours before departure | `ContrailWidgets/ContrailWidgets.swift`, `Shared/FlightActivityAttributes.swift`, `Contrail/Services/SystemServices.swift` (`LiveActivities`) |
| Controls | "Next flight" `ControlWidgetButton` for Control Center, Lock Screen and Action button; it opens the app | `ContrailWidgets/NextFlightControl.swift` |
| Apple Watch app | Vertical pages per flight, gate tile, countdown, Double Tap (`handGestureShortcut(.primaryAction)`, watchOS 11), connection risk and gate walk, passenger rights; a wrist tap when a gate change arrives *while the app is open*; offline copy in the App Group | `ContrailWatch/*` |
| Watch complications | One `StaticConfiguration` widget: circular, rectangular, inline, corner; Smart Stack relevance from 3 h before departure, boosted for gate moves, tight connections and rights | `ContrailWatchWidgets/ContrailWatchWidgets.swift`, `Shared/WatchInfo.swift` |
| Phone to watch | `WCSession.updateApplicationContext` with flights, connection info and units, sent only when it changed | `WatchBridge` in `Contrail/App/ContrailApp.swift`, `Contrail/Services/WatchPayload.swift` |
| Notifications | Local notifications, categories with "Show gate" and "Mute", Time Sensitive on the paid build, relevance scores, merged repeats | `Notifier` in `SystemServices.swift`, `Contrail/Services/NotificationPolicy.swift` |
| Calendar | Add a flight (write-only access), keep events current, scan the calendar for flights | `CalendarSync` in `SystemServices.swift` |
| Maps | Live drive/transit ETA with `MKDirections` for "when to leave"; "open airport in Maps" in row menus; OSM gate positions | `WhenToLeave` in `SystemServices.swift`, `GateLocator.swift` |
| Spotlight | `CSSearchableItem` per flight, only re-indexed when it changed; opens via `CSSearchableItemActionType` | `Spotlight` in `SystemServices.swift`, `ContrailApp.swift` |
| Sharing | `ShareLink` text plus a `contrail://flight?...` link; Passport and hero cards share as images; PR 21 (merged) adds an encrypted live web page on the user's own Cloudflare Worker | `AppModel.shareURL`, `FlightRowActions.swift`, PR 21 |
| Hand-offs to other apps | Uber/Ola/Rapido links, WhatsApp/Telegram, check-in search, DigiYatra | `Contrail/Services/TripLinks.swift` |
| Boarding passes | Camera scanning with VisionKit `DataScannerViewController` (PDF417, Aztec, QR, Data Matrix) and screenshots; BCBP parsing | `BoardingPassScanner.swift`, `BoardingPass.swift` |
| Weather | Open-Meteo arrival weather, METAR/TAF outlook | `ArrivalWeather.swift`, `WeatherOutlook.swift` |
| iPad and Mac | Sidebar + list beside flight, keyboard commands, pointer; Mac and Vision Pro run the iPad app (Designed for iPad) | `AdaptiveLayout.swift`, `project.yml` `SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD` |

### Gaps found while reading the code

These are concrete and worth fixing before anything new:

1. **Long flights lose their Live Activity mid-air.** Activities are started 4 hours before departure (`LiveActivities.autoManage`), and the system ends any Live Activity after 8 hours active (it can then sit on the Lock Screen up to 4 more hours, frozen). Any flight with more than about 4 hours from start to landing ends while airborne, so the landing countdown and arrival gate never show on a long-haul flight. Fix in WP-C.
2. **No gate-change alert from the Live Activity.** `Activity.update` is called without an `AlertConfiguration`, so a gate change updates silently. A local update may carry an alert (screen lights, sound, watch taps) with no push needed.
3. **No refresh button inside the Live Activity.** The medium widget has one; the Live Activity, which is what people look at on travel day, does not. A `Button(intent: RefreshFlightsIntent())` works there with no push.
4. **The "Next flight" control can't reach Apple Watch.** On watchOS 26, iPhone controls appear on the watch only if their action doesn't bring the iPhone app forward. `OpenNextFlightIntent` opens the app, so it is filtered out.
5. **The watch only buzzes if the watch app is open**, and the complication only refreshes when the phone sends a new application context (which the system may hold). The phone never uses `transferCurrentComplicationUserInfo`, the one channel that wakes the watch app for an active complication (budget 50 a day).
6. **Siri answers are strings, not things.** There is no `AppEntity` for a flight, so Shortcuts can't pass a flight from one action to the next ("get landed flight, then text its arrival time"), Spotlight can't run actions on a flight, and Apple Intelligence has nothing to refer to on screen.
7. **`contrail://` links do nothing without the app** and are not tappable in many chat apps. PR 21's https live page is the right answer; this plan builds on it rather than duplicating it.
8. **Calendar events carry only a place name.** No `structuredLocation` with coordinates (so Calendar can't offer its own travel-time alert) and no link back to the flight.

## 2. Area by area

Each block: what to build, the APIs, value, effort, how it can be tested, and what it depends on.

### 2.1 Apple Watch

The watch is where a flight tracker earns its keep: hands full, bag on shoulder, phone in pocket.

| Item | What to build | APIs | Value | Effort | Test | Depends on |
|---|---|---|---|---|---|---|
| Wake the watch with fresh data | Send the featured flight with `transferCurrentComplicationUserInfo` when its gate, time or phase changes (budget-aware: check `remainingComplicationUserInfoTransfers`, keep 10 for travel day), fall back to the application context otherwise. A pure `WatchPushPolicy.shouldPush(old:new:remaining:now:)` decides | WatchConnectivity | 5 | S | CI (policy), MAC | none |
| Standalone refresh | Watch app schedules `.backgroundTask(.appRefresh)` around milestones (pure schedule like `WidgetSchedule`), asks the phone with `sendMessage` when reachable, and otherwise reads the user's own Contrail server (`BackendClient`) if one is set. No AeroDataBox key on the watch | SwiftUI `backgroundTask`, `WKApplication.scheduleBackgroundRefresh`, URLSession | 4 | M | CI (schedule), MAC | moving `BackendClient`'s pure parts to `Shared/` |
| Haptic alerts that mean something | Distinct, short haptic "words" when the app or its notification is in front: gate change = `.directionUp` then `.directionDown`; boarding = `.start`; delay worse = `.failure`, better = `.success`; landed = `.success` x2. Pure `WatchHaptics.pattern(for: AlertKind)` | `WKInterfaceDevice.play` | 4 | S | CI (mapping), MAC | none |
| Custom notification look | A `WKNotificationScene` per category (gate change, boarding, delay, landed) showing the new gate tile big, old gate struck through, walk time, and a "Mute" action. Notifications mirrored from the phone use this when the watch app is installed | `WKNotificationScene`, `UNNotificationCategory` | 5 | M | SIM (notification payload preview), MAC | category ids already in `Notifier` |
| Complications on every face | Keep the four families, add a configurable version (watchOS 26: `AppIntentConfiguration`, return `[]` from `recommendations()` on 26 so people can pick "next flight", "a friend's flight" or "a specific flight"), and an `.accessoryCorner` gauge of flight progress | WidgetKit `AppIntentConfiguration`, `AccessoryWidgetGroup` | 4 | M | CI, SIM | flight `AppEntity` from WP-A for the parameter (can start with a simple enum) |
| Smart Stack "at the airport" card | A watchOS 26 `RelevanceConfiguration` widget that offers one card per upcoming flight using `RelevantContext.date(...)` for the departure window, and `RelevantContext.location(category: .airport)` if that point-of-interest category is accepted (verify). `.associatedKind` on the timeline complication so the two don't both show | RelevanceKit | 4 | M | CI, SIM (relevance previews) | none |
| Controls on the watch | A "Refresh flights" control (runs `RefreshFlightsIntent` in the background, so watchOS 26 shows the iPhone control on the watch too) and a watch-side "Show gate" control in `ContrailWatchWidgets` | WidgetKit controls (watchOS 26) | 3 | S | CI, MAC | none |
| Wrist-raise countdown | Already mostly there through the Live Activity in the Smart Stack (watchOS 11 brings it up on wrist raise). Add an Always On layout to the watch pages (`isLuminanceReduced`: just gate + minutes, no seconds) | SwiftUI `TimelineView(.everyMinute)` | 3 | S | SIM | none |
| Double Tap | Primary action already set on the page. Add it to the detail view ("refresh") and to the notification ("Show gate") | `handGestureShortcut(.primaryAction)` | 2 | S | MAC (needs Series 9 / Ultra 2) | none |
| Walk to the gate | watchOS 26 MapKit can route walking; show the gate on a small map with a walking line when OSM has the gate, on the connection page | MapKit for watchOS 26 | 3 | M | SIM, MAC | `GateLocator` positions sent in `WatchFlightInfo` |
| Offline cache | Already: flights in the App Group survive without the phone. Add "as of" age on every page and grey out stale gates (the phone's `Provenance` rules) | none new | 3 | S | CI | provenance fields in payload |

Honest limits: watch notifications can't break through Focus without the paid Time Sensitive entitlement; the system's own notification haptic can't be replaced (custom patterns play only while Contrail's UI is in front); everything on the watch needs the borrowed Mac to install.

### 2.2 Live Activities and the Dynamic Island

Without APNs (paid), a Live Activity changes only when Contrail runs: in the foreground, in a background refresh (iOS decides, typically 15-60 minutes), or when someone taps a `LiveActivityIntent` button. Everything time-based must therefore animate by itself, and the design should never show a value that looks live but isn't.

| Item | What to build | APIs | Value | Effort | Test |
|---|---|---|---|---|---|
| Fit the 8-hour limit | Pure `ActivityWindow.plan(for:)`: for flights whose start-to-landing would pass 7.5 h, start at `landing - 7.5 h` instead of 4 h before departure; on iOS 26, also **schedule** the activity ahead with `Activity.request(..., style: .standard, alertConfiguration:, start:)` so it appears at check-in time even if the app never opens. Show the leftover pre-departure part in the widget instead | ActivityKit (iOS 26 scheduled start) | 5 | M | CI (plan), DEV |
| Phase layouts | One layout per phase group, chosen in the view from dates (so it changes without an update): **Pre-boarding** (gate tile, "boards in", leave-by); **Boarding / doors** (gate, seat, doors close countdown, magenta pulse unless Reduce Motion); **Taxi / airborne** (route arc, landing countdown, altitude/speed hidden when unknown); **Landed** (arrival gate, belt, "Welcome to {city}", local time); **Disrupted** (cancelled/diverted, amber/red, "See options" deep link). `staleDate` drives a visible "last checked hh:mm" | ActivityKit, `Text(timerInterval:)`, `ProgressView(timerInterval:)` | 5 | M | CI (phase picker), SIM via widget previews |
| Alerting updates | Pass `AlertConfiguration` (title, body, sound) on local updates for gate change, boarding start, delay of 15 min or more and landed, using the existing `NotificationPolicy` levels so muted flights stay quiet | `Activity.update(_:alertConfiguration:)` | 5 | S | DEV |
| Refresh button | Small refresh `Button(intent: RefreshFlightsIntent())` in the expanded island and Lock Screen view | AppIntents in Live Activities (iOS 17) | 4 | S | CI, DEV |
| Landing moment | When the state flips to landed, the expanded view shows a short celebration (see Contrail Prints, section 4) and the dismissal policy keeps it 15 minutes | ActivityKit | 3 | S | SIM |
| Watch Smart Stack and CarPlay | Already supported through `.small`. Make the `.small` layout phase-aware too | iOS 18 supplemental families | 3 | S | SIM |
| Mac menu bar | macOS Tahoe shows iPhone Live Activities in the Mac menu bar through iPhone Mirroring, with no code. Document it; test once on the borrowed Mac | none | 3 | none | MAC |
| Push updates | `pushType: .token`, push-to-start, frequent updates | APNs | 5 | L | PAID: out for now. The self-hosted server (PR 14) is ready to send pushes if the program is ever joined |

### 2.3 Widgets, StandBy, Lock Screen

| Item | What to build | APIs | Value | Effort | Test |
|---|---|---|---|---|---|
| Configurable widget | Convert "Next flight" to `AppIntentConfiguration` with a flight parameter (next flight / a chosen flight / a friend's flight) | WidgetKit, App Intents | 4 | M | CI, SIM |
| Large and extra-large widgets | systemLarge: today's whole trip (legs, connection check, leave-by). StandBy keeps small/medium | WidgetKit | 3 | M | SIM |
| Countdown widget for the trip | "6 DAYS to Tokyo" big-number widget that switches to the live layout on the day | WidgetKit | 3 | S | SIM |
| Accented and clear modes | Check `widgetRenderingMode` (`.accented`, iOS 26 clear/tinted Home Screen) and mark key text `widgetAccentable` | WidgetKit | 2 | S | SIM |
| Mac desktop and CarPlay | iPhone widgets already appear on a Mac desktop (macOS Sonoma+) and CarPlay shows widgets on iOS 26 (verify which families); no code, just check they read well | none | 2 | none | MAC, DEV |

### 2.4 Control Center, Lock Screen and the Action button

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Refresh control | `ControlWidgetButton(action: RefreshFlightsIntent())`, shows "Checked 9:42". Also reaches the watch (2.1) | 4 | S | CI, DEV |
| "Show my gate" control | A control whose value is the gate (big), tapping opens the flight at the gate (keeps today's behaviour) | 3 | S | CI |
| Live Activity toggle | `ControlWidgetToggle` bound to a `SetValueIntent` that is also a `LiveActivityIntent` (so it runs in the app's process) and starts or ends the Live Activity for the next flight. Action button use: one press on travel day puts the flight on the Lock Screen | 4 | S | CI, DEV |
| Configurable control | `AppIntentControlConfiguration` with a flight parameter, `.promptsForUserConfiguration()` | 2 | S | CI |

### 2.5 App Intents, Siri, Shortcuts and Apple Intelligence

This is the biggest structural upgrade, because every other surface (Spotlight, Shortcuts, configurable widgets and controls, Siri AI, visual intelligence, Handoff) wants the same thing: a `FlightEntity`.

**There is no travel or flight schema domain** in App Intents (the domains are audio, calendar, camera, clock, mail, maps, messages, notes, phone, photos, reminders, search, video, plus visual intelligence and a few Shortcuts-only ones). So Contrail uses plain entities and intents, the `.system.search` schema for in-app search, and the Siri AI Developer Preview for custom tools.

| Item | What to build | APIs | Value | Effort | Test |
|---|---|---|---|---|---|
| `FlightEntity` | Entity with id, number, airline, from/to (codes and cities), scheduled/expected departure and arrival as `Date`, gate, terminal, belt, status, delay minutes, phase, `isFriend`, seat (marked private). `DisplayRepresentation` with "BA 117 · LHR → JFK · Gate B32". `Transferable` (text + `contrail://` URL, and the PR 21 https page when one exists) | `AppEntity`, `Transferable` | 5 | M | CI |
| Queries | `FlightQuery: EntityStringQuery` (by number, city, airport), `EnumerableEntityQuery` for pickers, `suggestedEntities()` = upcoming flights first | `EntityQuery` | 5 | S | CI |
| Spotlight with actions | Make `FlightEntity` an `IndexedEntity` (iOS 18) with `@Property(indexingKey:)` for title and dates, replacing the hand-built `CSSearchableItem` attribute set, so Spotlight (iPhone and Mac) can show actions on a flight. `IndexedEntityQuery` (iOS 27) where available | `IndexedEntity` | 4 | S | CI, DEV |
| Intents that return entities | Existing intents also return `FlightEntity` so Shortcuts can chain them. New: **Get upcoming flights**, **Get recently landed flight** (landed in the last N hours), **Get flight** (by number and date), **Track a flight** (number + date, adds it), **Start Live Activity**, **Mute or unmute alerts**, **Share flight** | `AppIntent`, `ReturnsValue<FlightEntity>` | 5 | M | CI |
| Interactive Siri card | `SnippetIntent` (iOS 26) that shows the flight card (gate tile, countdown, delay line) with a Refresh button, used by Next flight and Flight status | `SnippetIntent`, `ShowsSnippetView` | 4 | M | CI, DEV |
| "When's my flight?" phrasing | Add phrases ("When's my flight", "When do I land", "Has my flight landed", "What terminal") and a `Has my flight landed` intent; keep every answer a full spoken sentence (the `SpokenFormat` helpers) | `AppShortcutsProvider` (limit: 10 App Shortcuts) | 4 | S | CI |
| Shortcuts automations (recipes) | Personal automations can't be triggered by a third-party app event, but **"When Airplane Mode is turned off"** is a built-in trigger and fits landing perfectly. Recipe: Airplane Mode off → Contrail *Get recently landed flight* → If it has a value → Messages *Send* "Landed in {city}, {local time}. Out in about 30 min." Second recipe: "When I arrive at {airport}" (location) → *Get upcoming flights* → *Show gate*. Ship an in-app "Shortcut recipes" page with the steps and a button that opens Shortcuts (`shortcuts://`); it can't create the automation itself | Shortcuts | 5 | S | CI (intents), DEV (automation) |
| Onscreen awareness | Put `appEntityIdentifier` on the flight detail's `NSUserActivity` so Siri/Apple Intelligence can act on "this flight" | `NSUserActivity.appEntityIdentifier` | 3 | S | AI |
| Siri AI tools | On iOS 27.3+, mark the read-only intents `@AppIntent(.tool)` and `FlightEntity` properties with visibility; provide `CardSnippet` for the flight. The Developer Preview is on for **development-signed builds**, which is exactly what a free-Apple-ID sideload is. Needs Xcode 27.3 in CI (check `xcodebuild -version` in the log first) and an AI-capable iPhone on iOS 27.3+ | `ToolIntent`, `CardSnippet`, `SiriEvaluations` | 4 | M | CI (once SDK is there), AI |
| Visual intelligence | Point the camera at a departures screen or a printed itinerary: an `IntentValueQuery` takes the recognised text and returns matching `FlightEntity`s (tracked flights first, then "Add {number}") | `IntentValueQuery`, visual intelligence domain | 3 | M | CI (matching logic), AI |
| On-device import | Use Foundation Models (iOS 26) with a `@Generable` `ParsedFlight` struct to read booking emails, PDFs' text and screenshots' Live Text into flights, falling back to today's `ImportParser` rules when the model isn't available. Validate every result through the existing resolver and sanity checks | FoundationModels | 4 | M | CI (fallback, validation), AI |

### 2.6 Focus filters

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Travel focus filter | New parameters: "Only today's flights" (hides Passport noise and past flights), "Start Live Activity for my next flight", "Quiet routine updates" (only urgent alerts). Pair with a suggested "Travel" Focus in the recipes page | 3 | S | CI (state logic), DEV |
| Sleep focus | Morning-of brief arrives after the Sleep Focus ends instead of at a fixed time (read `FocusFilterState`, schedule after) | 2 | S | DEV |

### 2.7 Wallet (PassKit)

- **Reading boarding passes from Wallet: not possible.** `PKPassLibrary.passes()` returns only passes the app's own pass type IDs give it access to. Airline passes belong to the airlines. Out.
- **Adding a Contrail pass to Wallet: needs a signed `.pkpass`**, which needs a Pass Type ID certificate from the paid program. PAID, out.
- What works for free: scanning the pass with the camera or a screenshot (already there), and an `Add from Wallet screenshot` hint that explains taking a screenshot of the pass in Wallet. Value 2, effort S.

### 2.8 Calendar

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Rich events | `structuredLocation` = `EKStructuredLocation` with the airport's coordinates (Calendar then offers its own "time to leave" alert), `url` = the flight's `contrail://open?id=` link, alarm at Contrail's leave-by time instead of a fixed 3 hours | 3 | S | CI (event builder as a pure function), DEV |
| Trip as one event | Optional all-day "Trip to Tokyo" event spanning multi-leg trips | 2 | S | CI |
| Calendar app schema | The calendar schema domain is for calendar apps; not a fit. Skip | - | - | - |

### 2.9 Maps

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Directions to the airport | `MKMapItem.openInMaps` with driving/transit launch options and the terminal as the destination name; already partly in row menus | 3 | S | CI |
| Look Around at the kerb | `LookAroundPreview` (iOS 17) of the departure terminal's entrance, from `MKLookAroundSceneRequest` at the terminal coordinate (OSM terminal node when known), on the When-to-leave card | 3 | S | SIM, DEV |
| Place cards | iOS 18 `mapItemDetailSheet` for the airport, lounges and the arrival airport's ground transport | 2 | S | SIM |
| Indoor terminal maps | Apple's indoor airport maps aren't exposed to third-party MapKit; Contrail keeps OSM gates. Out | - | - | - |
| Routing-app capability | Not needed (Contrail requests directions, it doesn't provide them) | - | - | - |

### 2.10 Weather

WeatherKit needs the paid program (PAID). Contrail already uses Open-Meteo (free, no key) and aviation METAR/TAF. Next: an hourly arrival-weather strip on the landed Live Activity phase and in the arrival card (Open-Meteo `hourly=temperature_2m,precipitation_probability,weather_code`). Value 2, effort S, CI.

### 2.11 Messages, SharePlay, AirDrop and NameDrop

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Live page link everywhere | Now that PR 21 has landed, `FlightEntity`'s `Transferable` and every share sheet prefer the https live page; plain text + `contrail://` stays the fallback when no server is set | 4 | S | CI |
| AirDrop a flight | `Transferable` with a custom `UTType` (`app.contrail.flight`, exported in Info.plist) so AirDrop to a friend opens Contrail and offers "Follow this flight" (strips seat and PNR like today) | 3 | S | CI, DEV (two iPhones) |
| iMessage app | A Messages extension that inserts a flight card bubble (`MSMessage` with a template layout and a `contrail://` URL); tapping opens it in the recipient's Contrail. New target = one more app ID (free accounts: 10 per week) | 2 | L | MAC |
| SharePlay "watch it land together" | A GroupActivity that syncs the map camera and landing countdown in a FaceTime call. Cute, rarely used, entitlement probably paid | 1 | L | PAID (verify), out |
| NameDrop | No developer API (contacts only). Out | - | - | - |

### 2.12 Handoff, NSUserActivity, Spotlight and Siri suggestions

| Item | What to build | Value | Effort | Test |
|---|---|---|---|---|
| Handoff | `.userActivity("app.contrail.flight")` on the flight detail with the flight id; `onContinueUserActivity` opens it. iPhone to iPad works when both builds share a team and iCloud account (verify for Personal Team); also feeds Siri suggestions with `isEligibleForPrediction` | 3 | S | CI, DEV (two devices) |
| Siri suggestions | Donate `NextFlightIntent` / `NextGateIntent` interactions on travel day so they show up in Spotlight and the Siri suggestions widget | 2 | S | DEV |

### 2.13 Universal links

Need an `apple-app-site-association` file on a domain plus the Associated Domains entitlement: PAID. The free path is PR 21's https page, which can carry an "Open in Contrail" button that uses `contrail://`. If the program is joined later, the same Cloudflare domain can host the association file.

### 2.14 Mac

| Option | What it gives | Limits | Verdict |
|---|---|---|---|
| Designed for iPad (today) | The iPad app on Apple silicon Macs, with keyboard commands and pointer | No menu bar extra, no macOS widgets of its own, needs the iPhone app's App Store listing for others to get it | Keep |
| Mac Catalyst | Native-ish window, Mac menus, better pointer | Still no `MenuBarExtra` (SwiftUI's menu bar API is macOS-only); conditional code for UIKit/AppKit differences | Not worth it yet |
| Native macOS target | Menu bar extra with the next flight and countdown, macOS widgets, Notification Center | New target, new app ID, every view checked on macOS; can be built in CI but only run on the borrowed Mac | Later (L) |
| macOS Tahoe free wins | iPhone Live Activities in the menu bar and iPhone widgets on the desktop, through Continuity | Needs iPhone Mirroring set up | Document now |

### 2.15 CarPlay

The Live Activity already shows on CarPlay (iOS 26), and iOS 26 CarPlay shows widgets. A CarPlay app needs Apple's entitlement approval and a fitting category (navigation, audio, communication, EV charging, parking, quick food ordering, driving task); a flight tracker doesn't fit. Out.

### 2.16 Translate

`TranslationSession` (iOS 18, on device) for an **arrival phrasebook card**: six phrases ("Where is baggage claim?", "Taxi to {hotel}", "Where is the train to the city?", "I have a connecting flight", "My bag didn't arrive", "Thank you") translated into the arrival country's main language, shown big for showing to someone. The language comes from a small country-to-language table (pure, tested); `.translationPresentation` offers to translate any airline notice text. Value 3, effort M, CI (table), DEV (first use downloads the language).

### 2.17 Visual Look Up and Live Text

Already: VisionKit barcode scanning. Add `ImageAnalysisInteraction` on imported screenshots so text (a flight number, a PNR-free itinerary line) can be selected and sent to the import parser; covered more powerfully by visual intelligence (2.5) on AI devices. Value 2, effort S.

### 2.18 Journal

The Journaling Suggestions API lets *journaling apps read* the system's suggestions; it doesn't let other apps add to them, and the journaling schema domain is for journal apps. Contrail can't put flights into Apple Journal's suggestions. Free alternative: Contrail Prints (section 4) share straight into Journal or Photos through the share sheet. Out.

### 2.19 Health

`HKQuantityType(.stepCount)` and `.distanceWalkingRunning` between gate-in and gate-out times can give "You walked 2.4 km in Dubai Terminal 3" in Passport and a connection's real walk vs. the estimate. Read-only, opt-in, only for your own flights. Value 2, effort M, DEV (HealthKit has no simulator data worth testing; capability for free accounts: verify). Later.

### 2.20 Find My

No third-party API for item or device locations. Out.

### 2.21 Clock and alarms (AlarmKit)

The single most "why didn't anyone do this" feature for early flights.

- **Wake-up alarm for early departures.** For a flight that leaves before 09:00 local (or whenever the leave-by time is within 4 hours of a usual wake time), offer "Set a wake-up alarm": the time is `leaveBy - getReadyMinutes` (default 60, set in the airport routine). Scheduled with `AlarmManager.schedule` using a fixed-date schedule, a Contrail-tinted `AlarmAttributes`, title "Flight {number} today", a secondary **Snooze 10** button and an **Open** button that opens the flight. It rings through Silent and Focus (that is what AlarmKit is for) and the system forwards it to the paired watch.
- **It moves with the flight.** On every refresh, if the departure moved by 15 minutes or more, the alarm is rescheduled (cancel + schedule with the same id) and a quiet notification says "Wake-up moved to 4:20 because BA 117 is delayed". A cancelled flight cancels the alarm.
- **Leave-by countdown.** Optional AlarmKit countdown ("Leave in 20:00") that uses the countdown presentation; this needs the widget extension to provide the alarm's Live Activity presentation (AlarmKit expects one when countdowns are used).
- Pure `WakeAlarmPlan.make(flight:routine:now:)` decides whether to offer it, the time, and when to move it; all unit tested.
- APIs: AlarmKit (iOS 26), `NSAlarmKitUsageDescription` in `Config/Contrail-Info.plist`. No entitlement, so it works with a free Apple ID. Value 5, effort M, CI (plan), DEV (ringing).

## 3. Scorecard

Sorted by priority score = value x free-buildability, with effort as a tie-break.

| # | Item | Value | Effort | Free account? | Test path |
|---|---|---|---|---|---|
| 1 | `FlightEntity` + queries + entity-returning intents | 5 | M | Yes | CI |
| 2 | Live Activity fits 8 h, scheduled start, phase layouts, alerting updates, refresh button | 5 | M | Yes | CI + DEV |
| 3 | Watch wake-ups (`transferCurrentComplicationUserInfo`), custom notification look, haptic words | 5 | M | Yes | CI + MAC |
| 4 | AlarmKit wake-up alarm that moves with delays | 5 | M | Yes | CI + DEV |
| 5 | Shortcut recipes ("Airplane Mode off → text Mum") with *Get recently landed flight* | 5 | S | Yes | CI + DEV |
| 6 | Contrail Prints (the playful one) | 4 | M | Yes | CI + SIM |
| 7 | Refresh and Live Activity controls (reach the watch) | 4 | S | Yes | CI + DEV |
| 8 | Spotlight `IndexedEntity` + interactive Siri snippet | 4 | M | Yes | CI + DEV |
| 9 | Watch standalone refresh + RelevanceKit airport card + configurable complications | 4 | M | Yes | CI + MAC |
| 10 | Foundation Models import | 4 | M | Yes (AI device) | CI + AI |
| 11 | Siri AI tools (iOS 27.3 Developer Preview) | 4 | M | Yes, dev-signed builds | CI (Xcode 27.3) + AI |
| 12 | Configurable widget, large widget, trip countdown | 3-4 | M | Yes | CI + SIM |
| 13 | Calendar structured location, Look Around kerb, Maps hand-off | 3 | S | Yes | CI + SIM |
| 14 | Translate arrival phrasebook | 3 | M | Yes | CI + DEV |
| 15 | Travel Focus filter options | 3 | S | Yes | CI + DEV |
| 16 | Handoff + Siri suggestions | 3 | S | Verify | DEV |
| 17 | AirDrop flight type | 3 | S | Yes | DEV |
| 18 | Visual intelligence flight lookup | 3 | M | Yes (AI device) | CI + AI |
| 19 | Native macOS menu bar app | 3 | L | Yes, borrowed Mac to run | CI + MAC |
| 20 | iMessage app | 2 | L | Yes, extra app ID | MAC |
| 21 | Health steps in airports | 2 | M | Verify | DEV |
| - | Push-updated Live Activities, Time Sensitive, universal links, WeatherKit, Wallet passes | 5/4/3/2/2 | - | **PAID** | - |
| - | Reading Wallet passes, Journal suggestions, Find My, NameDrop, CarPlay app, SharePlay | - | - | Not possible / approval / low value | - |

## 4. The playful one: Contrail Prints

**Every flight you take leaves a contrail. Contrail draws it.**

After each of your flights lands, Contrail makes a one-of-a-kind art print from that flight's real data: the great-circle path you flew, the colour of the sky outside at each minute of the journey, the weather you flew into, and the moments that made it unusual. Prints are collected in Passport, revealed at the landing moment, and can be shared, set as a wallpaper or Photos watch face, or dropped into Journal.

### Why this one

- **It is Contrail's own idea.** The app is named after the trail a plane leaves; the hero cards already carry "a faint double contrail arc" (DESIGN.md). Prints turn that motif into the product's signature. No other tracker's branding or art is involved.
- **It is built from real data, not decoration.** The shape is the true geodesic (`GeoMath.greatCircle`), the colours are the sun's real elevation along the path at the real times (`SunMath.elevation`), the texture is the real arrival weather. Two flights on the same route at different times of day look different; a red-eye looks like one.
- **It rewards the thing Passport already celebrates** (your travel history) and gives every flight a keepsake, including the delayed ones (a long delay gets its own "holding pattern" loop, which makes a bad day a little funny).
- **It is free and offline.** Pure Swift + SwiftUI `Canvas`; no network beyond the weather Contrail already fetched; deterministic, so it is unit-testable and the same flight always gives the same print.
- **It works on every surface**: landed Live Activity, a widget, the watch (as a Photos face), Messages and AirDrop as an image, Year in Review.

Alternatives considered: a **seat-window sky simulator** (needs 3D terrain and accurate cloud data to not look fake; heavy, and the window side card already covers the useful part) and a **landing celebration** alone (lovely for ten seconds, then gone). The landing celebration is folded into Prints as the reveal.

### What a print is made of

`ContrailPrint` is a pure value computed from a finished `Flight` (only your own flights, only after `arrived`, or `landed` + 15 minutes):

| Element | Source | How it is drawn |
|---|---|---|
| **Path** | `GeoMath.greatCircle(from, to, segments: 96)`, projected with an azimuthal-equidistant projection centred on the route midpoint, so long routes curve honestly | Two parallel soft strokes (the double contrail), widening and fading toward the departure end like a real trail diffusing |
| **Sky gradient** | For 24 samples along the path, the time the plane was there (interpolated between takeoff and landing) and `SunMath.elevation` at that point and time | Elevation bands map to a fixed palette built from the Night Sector tokens: night (< -12°) instrument navy, twilight (-12° to -0.8°) magenta-dusk, golden (-0.8° to 6°) amber, day (> 6°) pale dawn sky. The background is a horizontal gradient of those samples, so a sunrise in flight shows as a burst of colour partway along |
| **Weather texture** | Arrival METAR/Open-Meteo condition at landing (already fetched) | Clear: none; cloud: soft cloud bands; rain: fine diagonal streaks; snow: dots; fog: a low veil; thunder: one faint flash |
| **Stars** | Night samples | Deterministic star field, seeded by the flight id, only over the night part |
| **Delay loops** | `departure.delayMinutes` | One small "holding pattern" loop on the trail per 30 minutes late (max 4) |
| **Caption** | Number, route codes, date, distance, block time | Set in SF Pro Rounded and monospaced digits, the same type tokens as the hero cards |
| **Seal** | A short hash of id + date | A small round seal with the print number ("No. 0042", your 42nd flight) |

### Traits (the collectible part, all earned from real events)

Each print can carry up to three trait badges, chosen by a pure, tested `PrintTraits.evaluate(flight:samples:)`:

| Trait | Rule |
|---|---|
| Sunrise flight / Sunset flight | Sun elevation crosses -0.833° upward/downward during the airborne part |
| Red-eye | Departure between 21:00 and 03:00 local and more than 4 h airborne |
| Chasing the sun | Westbound flight where local sun elevation stays within 10° for more than 60% of the flight |
| Date line | The path crosses longitude ±180° |
| Equator | The path crosses latitude 0° |
| Polar | Any sample above 66.5° N or below 66.5° S |
| Ahead of schedule | Arrived 10 minutes or more early |
| Holding pattern | Departure delay of 60 minutes or more |
| Diverted | Phase was diverted (the print then ends at the diversion airport, drawn as a kinked trail) |
| New country / New airport | First time in your Passport |
| Long haul / Ultra long haul | Over 6,000 km / over 12,000 km |

No randomness decides a trait, nothing is bought, nothing nags. Rarity comes from real life: a polar sunrise red-eye is genuinely rare.

### Where prints appear

1. **The reveal.** When the Live Activity enters the landed phase, its expanded view shows "Your print is ready" with a thumbnail; opening the flight plays a 1.2 s reveal (the trail draws from origin to destination with `Theme.Motion.bouncy`; Reduce Motion: a fade).
2. **Flight detail.** A "Print" card in the landed/arrived phase order (`DetailLayout`), with Share (`ShareLink` of a 1080 x 1350 PNG and a 1170 x 2532 wallpaper size), Save to Photos, and "Set as watch face" (saves a square crop; the user picks it in the Watch app's Photos face).
3. **Passport gallery.** A grid of all prints, newest first, filterable by trait; Year in Review gets a "Your year in contrails" slide that overlays every path of the year on one canvas.
4. **Widget.** A small/medium "Latest print" widget for the Home Screen and StandBy.
5. **Messages and AirDrop.** The print image is the share preview, so the shared flight looks like something worth opening.

### Privacy and data

Uses only fields already stored on the device. The print never shows seat, PNR, names or notes. Prints for friends' flights are off (friends get their own when they land in their own Contrail). Images are rendered on demand and cached in Caches (cheap to regenerate), not synced.

### Tests

`ContrailPrintTests`: same flight gives the same print; sample times run from takeoff to landing; a known LHR-JFK evening flight gets a sunset trait and a JFK-LHR overnight one gets red-eye + sunrise; SFO-SIN crosses the date line and the equator check is false; ANC-ICN over the pole region flags Polar only when a sample passes 66.5°; delay loops cap at 4; diverted flights end at the diversion airport; palette colours keep 4.5:1 contrast for the caption text. Snapshots come from the screenshot job.

## 5. Prioritised build list and work packages

### Order

**Wave 1 (four PRs in parallel; no two touch the same file):**

1. WP-A: Flight entity, Siri and Shortcuts
2. WP-B: Apple Watch that taps you at the right moment
3. WP-C: Travel day on the Lock Screen: Live Activity, controls and wake-up alarm
4. WP-D: Contrail Prints

**Wave 2 (after wave 1 merges, because they build on `FlightEntity` or touch shared files):** configurable widget and controls with a flight parameter; Spotlight `IndexedEntity` + `SnippetIntent`; watch configurable complications and RelevanceKit card; Foundation Models import; calendar structured location + Look Around kerb; Travel Focus options; Translate phrasebook; Handoff.

**Wave 3:** Siri AI tools (when CI's Xcode is 27.3+), visual intelligence lookup, native macOS menu bar app, Health steps, iMessage app.

**Paid-only (park until the program is joined):** push-updated and push-started Live Activities, Time Sensitive on the free build, universal links, WeatherKit, Wallet passes, SharePlay.

### WP-A: Flight entity, Siri and Shortcuts

- **Scope:** `FlightEntity` (+ `Transferable` as text and `contrail://` URL), `FlightQuery` (string + enumerable + suggested), existing intents also return the entity, new intents *Get upcoming flights*, *Get recently landed flight*, *Has my flight landed*, *Track a flight*, *Mute alerts for a flight*; new App Shortcut phrases (stay within 10 App Shortcuts: merge "Open my flights" into "Next flight" if needed); an in-app "Shortcut recipes" page (Airplane Mode off → text someone; arrive at airport → show gate) reached from the Siri tip; Handoff `.userActivity` on the flight detail is **not** in this package (it touches `FlightDetailView.swift`, which other wave 1 work may also edit; do it in wave 2).
- **Files:** new `Contrail/Intents/FlightEntity.swift`, new `Contrail/Intents/FlightIntents.swift`, `Contrail/Intents/ContrailIntents.swift`, `Contrail/AppShortcuts.xcstrings`, new `Contrail/Views/ShortcutRecipesView.swift`, `Contrail/Views/ContrailTips.swift` (link), `Contrail/Localizable.xcstrings`, new `ContrailTests/FlightEntityTests.swift`.
- **Tests:** entity mapping from `Flight` (friend flags, private seat), query matching ("ba117", "BA 117", city, code), recently-landed window, track-a-flight input validation, dialog strings.
- **Needs a device / paid:** nothing paid. Siri voice and the Shortcuts automation need the iPhone (DEV).

### WP-B: Apple Watch that taps you at the right moment

- **Scope:** move `WatchBridge` out of `ContrailApp.swift` into its own file; pure `WatchPushPolicy` and use of `transferCurrentComplicationUserInfo` for the featured flight's meaningful changes (gate, phase, delay band) with budget reserve; watch receives `didReceiveUserInfo` and reloads complications; pure `WatchHaptics` mapping and playback when a change lands while Contrail is in front; `WKNotificationScene` long-look views for gate change, boarding, delay and landed (gate tile big, old gate struck through, walk minutes); Always On layout on the flight page; a watch "Refresh" control in the watch widget bundle (watchOS 26, behind `#available`).
- **Files:** `Contrail/App/ContrailApp.swift` (remove `WatchBridge`), new `Contrail/Services/WatchBridge.swift`, `Contrail/Services/WatchPayload.swift`, new `Shared/WatchPushPolicy.swift`, new `Shared/WatchHaptics.swift`, `ContrailWatch/ContrailWatchApp.swift`, `ContrailWatch/WatchFlightViews.swift`, new `ContrailWatch/WatchNotificationViews.swift`, `ContrailWatchWidgets/ContrailWatchWidgets.swift`, `ContrailWatch/Localizable.xcstrings`, `ContrailWatchWidgets/Localizable.xcstrings`, new `ContrailTests/WatchPushPolicyTests.swift`. The notification category identifiers are read from `NotificationPolicy`, not changed.
- **Tests:** push policy (what counts as a change, budget reserve, no push for friends or finished flights), haptic mapping, payload size stays under WatchConnectivity limits.
- **Needs a device / paid:** borrowed Mac to install on a watch (xtool can't). Nothing paid. Double Tap needs Series 9 / Ultra 2.

### WP-C: Travel day on the Lock Screen (Live Activity, controls, wake-up alarm)

- **Scope:** pure `ActivityWindow.plan(for:now:)` that fits the 8-hour limit and, on iOS 26, schedules the activity ahead with a start date; phase-group layouts for the Lock Screen, Dynamic Island and `.small` family, chosen from dates in the view; `AlertConfiguration` on gate change, boarding, delay of 15+ min and landed, honouring per-flight alert levels; refresh button in the Live Activity; "last checked" from `staleDate`; Refresh control and a Live Activity toggle control (`ControlWidgetToggle` + a `SetValueIntent` that is also a `LiveActivityIntent`); AlarmKit wake-up alarm with pure `WakeAlarmPlan`, rescheduled on delays, cancelled on cancellation, offered from the leave card, plus its countdown presentation in the widget extension; `NSAlarmKitUsageDescription` and a Settings row.
- **Files:** `Contrail/Services/SystemServices.swift` (`LiveActivities` only), new `Contrail/Services/ActivityWindow.swift`, new `Contrail/Services/WakeAlarm.swift`, `Shared/FlightActivityAttributes.swift`, `Shared/AppActionIntents.swift` (new toggle intent declaration), `Contrail/Intents/AppActionIntents+App.swift`, `ContrailWidgets/AppActionIntents+Widget.swift`, `ContrailWidgets/ContrailWidgets.swift`, `ContrailWidgets/NextFlightControl.swift`, new `ContrailWidgets/WakeAlarmActivity.swift`, `ContrailWidgets/Localizable.xcstrings`, `Config/Contrail-Info.plist`, `Contrail/Views/FriendsView.swift` (`SettingsView` row only), `Contrail/Localizable.xcstrings`, new `ContrailTests/ActivityWindowTests.swift`, new `ContrailTests/WakeAlarmPlanTests.swift`.
- **Tests:** window plan (short haul unchanged, 9 h flight starts at landing - 7.5 h, scheduled start only on iOS 26), phase-group picker at each milestone, alert decision (muted flight never alerts, repeated gate flip alerts once), wake-alarm plan (offered only for early departures, moves by 15+ min changes only, never in the past, cancelled flights cancel).
- **Needs a device / paid:** a real iPhone on iOS 26 to hear the alarm and see scheduled starts (DEV). Nothing paid. Push updates stay out.

### WP-D: Contrail Prints

- **Scope:** pure `ContrailPrint` model (projection, 24 sky samples, palette, weather texture choice, delay loops, seal number) and `PrintTraits`; `ContrailPrintView` drawn with `Canvas` (iOS 17) at card, share and wallpaper sizes with `ImageRenderer`; a "Print" detail card for landed/arrived flights with Share, Save to Photos (add-only permission, `NSPhotoLibraryAddUsageDescription`) and square watch-face crop; Passport gallery with trait filter; Year in Review slide "Your year in contrails"; "Latest print" small/medium widget is wave 2 (the widget file belongs to WP-C in wave 1).
- **Files:** new `Contrail/Services/ContrailPrint.swift`, new `Contrail/Services/PrintTraits.swift`, new `Contrail/Views/ContrailPrintView.swift`, new `Contrail/Views/PrintGalleryView.swift`, `Contrail/Views/DetailLayout.swift` (one new `DetailCardKind` case and its phase order), `Contrail/Views/DetailCards.swift` (the card), `Contrail/Views/PassportView.swift` (gallery entry), `Contrail/Views/PassportStory.swift` (one slide), `tools/gen_xcodeproj.py` and `project.yml` (the Photos add-only key as `INFOPLIST_KEY_NSPhotoLibraryAddUsageDescription`, so `Config/Contrail-Info.plist` stays with WP-C), `Contrail/Localizable.xcstrings`, new `ContrailTests/ContrailPrintTests.swift`, `ContrailTests/DetailLayoutTests.swift` (new card order).
- **Tests:** listed in section 4.
- **Needs a device / paid:** nothing. Screenshots job can show the card with the demo trip.

### Collision check

| File | Package |
|---|---|
| `Contrail/Intents/ContrailIntents.swift`, `AppShortcuts.xcstrings`, `ContrailTips.swift` | A |
| `Contrail/App/ContrailApp.swift`, `WatchPayload.swift`, everything under `ContrailWatch*/` | B |
| `SystemServices.swift`, `Shared/FlightActivityAttributes.swift`, `Shared/AppActionIntents.swift`, everything under `ContrailWidgets/`, `Config/Contrail-Info.plist`, `FriendsView.swift` | C |
| `DetailLayout.swift`, `DetailCards.swift`, `PassportView.swift`, `PassportStory.swift`, `tools/gen_xcodeproj.py`, `project.yml` | D |
| `Contrail/Localizable.xcstrings` | A, C, D (merge with `tools`' union script, as the common rules say) |

`FlightDetailView.swift` and `AppModel.swift` are left alone in wave 1 so that the packages (and the work in section 6) don't collide there.

## 6. Work now in progress

Alongside the four wave 1 packages, these pieces are being built now. Each keeps the rules above: pure, unit-tested logic; no paid services; Contrail's own look from DESIGN.md; every animation with a Reduce Motion path; every new string in all seven languages.

### 6.1 Badges and achievements

Lifetime milestones in Passport, earned only from real flights (your own, landed), never bought, never timed, never a streak that can be lost.

- **What they are.** Distance rings (once around the Earth, to the Moon), firsts (first long haul, first red-eye, first new country), collections (10 airports, 5 aircraft types, every continent) and journeys (crossed the date line, flew over the pole). Nothing rewards luck under pressure, like a tight connection, and nothing pushes people to fly more just for a badge.
- **How.** A pure `BadgeEvaluator.evaluate(flights:)` that returns earned badges with the flight that earned each and the date, so the same logbook always gives the same badges and an imported history earns them retroactively. Shown as a grid in Passport, with locked ones as outlines that say what earns them; a quiet in-app moment when a landed flight earns one (no notification).
- **How it relates to Prints.** Traits on a print describe one flight; badges describe your whole logbook. They share the same rules where they overlap (Red-eye, Date line, Polar), so one tested helper decides both.
- **Free or premium:** free, all of them. Locking achievements behind a payment would make the free app feel unfinished.

### 6.2 Animations pass

A pass over every screen so motion explains what changed, using the spring tokens in DESIGN.md (`smooth`, `bouncy`, `stagger`): numbers that roll instead of jumping, the gate badge ring after a real gate move, cards that settle in phase order on the flight detail, the plane easing along its path, matched transitions from a row to its flight, and the landing moment. Rules: motion never carries information by itself (the text changes too), nothing loops forever on screen, and Reduce Motion swaps every movement for a cross-fade. Free: how the app feels is not a paid extra.

### 6.3 Mac menu bar app and desktop widgets

A native macOS target (see 2.14, "Native macOS target") with a `MenuBarExtra` that shows the next flight's countdown and gate in the menu bar, a small window with today's legs, and macOS desktop and Notification Center widgets. It reads the same data as the iPhone through the optional self-hosted sync, or works on its own with the user's key. Builds in CI; only runs on the borrowed Mac.

Free on the Mac either way: the iPad app (Designed for iPad), iPhone Live Activities in the macOS Tahoe menu bar and iPhone widgets on the desktop through Continuity. The native Mac app itself is a **future premium** candidate (section 7), because it is a whole extra platform to maintain and the free paths already cover the basics.

### 6.4 Deeper Watch, Live Activity, Siri and Prints packages

These go further than the wave 1 packages in section 5, on the same files and with the same tests, after their wave 1 part merges:

| Package | Goes deeper with | Free or premium |
|---|---|---|
| Watch (after WP-B) | Standalone refresh, RelevanceKit airport card, configurable complications ("next flight", "a friend's flight", "a chosen flight"), Always On layout, walk-to-gate map | Free. Extra complication designs are the only premium candidate |
| Live Activity (after WP-C) | Phase layouts for every phase, landing moment with the print reveal, phase-aware `.small` layout for the watch Smart Stack and CarPlay, Live Activity toggle control | Free: this is travel day itself |
| Siri and Shortcuts (after WP-A) | Interactive snippet card, Spotlight `IndexedEntity`, onscreen awareness, Siri AI tools on iOS 27.3+, visual intelligence lookup | Free: asking about your own flight must always work |
| Prints (after WP-D) | "Latest print" widget, "Your year in contrails" slide, trait filters in the gallery, wallpaper and watch-face sizes | The standard print for every flight is free. Extra print styles and large poster exports are premium candidates |

## 7. Free and future premium

Contrail is free today and nothing is locked. Once people like it, a membership could pay for the extras that take the most work to make and maintain. This section decides now which side of the line each feature sits on, so the free app is designed to be complete rather than cut down later.

### Rules for the line

1. **Travel day is always free.** Tracking, alerts, the Live Activity, widgets, the watch, Siri, sharing with family and passenger rights never go behind a payment. Someone who downloads Contrail for one trip gets the whole trip.
2. **Nothing free today gets taken away.** Premium is only ever new depth and delight added later, never an existing feature moved behind a wall.
3. **Safety and accuracy are never premium.** Anything that helps someone make a flight, a connection or a claim stays free, and so does the source of every value.
4. **Premium is depth, delight and things that cost money to run.** More print styles, deeper stats, poster-size exports, a native Mac app, anything Contrail would have to host.
5. **No ads, no selling data, no nagging.** A future paywall shows only when someone taps a premium extra, never as a pop-up during a trip.
6. **One gate.** Every premium check goes through `Entitlements.isUnlocked(_:)` in `Shared/Entitlements.swift`. Today it returns `true` for every `PremiumFeature`, and `EntitlementsTests` asserts that. When a membership exists, this is the one function that changes; no view hides a feature on its own.

Honest limit: selling a membership in the app needs StoreKit, an App Store listing and the paid Apple Developer Program ($99 a year). None of that is planned now, so the gate stays open until the app is on the App Store.

### Features that exist today

| Feature | Tier | Why |
|---|---|---|
| Adding flights (number, route, paste, boarding pass scan, calendar, by hand) | Free | It is the front door; nobody pays to start |
| Milestones, local times, live map, altitude and speed, aircraft details | Free | Core tracking |
| On-time history, route record, window side | Free | Small, already free, part of picking a seat or flight |
| Offline from last saved data | Free | Travel-day safety |
| Self-hosted sync, server checks, email forwarding, live web pages on your own Cloudflare | Free | It runs on the user's own free account and costs Contrail nothing |
| Where's my plane, weather outlook, delay forecast, likely gate | Free | Predictions are why people open a tracker on travel day |
| All alerts, per-flight alert level, crew mode, alert history, alert actions | Free | Alerts are the core promise |
| When to leave with your own routine | Free | Missing a flight is the worst outcome |
| Your rights card and claim summary | Free | Money people are owed should never be behind a payment |
| Connection assistant | Free | Safety on travel day |
| Airports: weather, delays, ground stops, boards, favourites | Free | Core context for every flight |
| Passport stats, charts, heat map, search, stickers, Year in Review, Passport story | Free | Already free; it is what makes people fall in love with the app |
| Friends: share a flight, follow, pickup plan, alert level per person | Free | Sharing brings new people to Contrail |
| CSV import and export, calendar feeds, Shortcut to send an email | Free | People must be able to bring and take their own data |
| Live Activities, Dynamic Island, widgets, StandBy, control, Focus filter | Free | Travel day on the Lock Screen |
| Apple Watch app and complications | Free | Basic watch is part of travel day |
| Siri, Shortcuts, Spotlight | Free | Asking about your own flight must always work |
| Provenance, sanity checks, codeshares, diversions, forecast track record | Free | Accuracy is never a paid extra |
| iPad layout, Mac and Vision Pro (Designed for iPad), alternate icons, accessibility, seven languages | Free | Already free; accessibility and language are never premium |

### Features in this plan

| Feature | Tier | Why |
|---|---|---|
| `FlightEntity`, queries and entity-returning intents | Free | Plumbing that every other surface uses |
| Shortcut recipes (Airplane Mode off → text someone) | Free | The "landed safe" message is a family feature |
| Interactive Siri snippet, Spotlight actions, Siri AI tools, visual intelligence | Free | Asking about your own flight must always work |
| Foundation Models import | Free | Adding flights stays free |
| Live Activity that fits 8 hours, phase layouts, alerting updates, refresh button | Free | Travel day |
| Refresh, Live Activity and gate controls, configurable control | Free | Travel day |
| AlarmKit wake-up alarm that moves with delays | Free | Helps people make the flight |
| Watch wake-ups, haptic alerts, custom notification look, standalone refresh, airport card, Always On, walk to gate | Free | The watch is how alerts reach a traveller with full hands |
| Configurable watch complications | Free | Picking which flight shows is basic |
| Extra watch complication designs | Future premium | Delight on top of a complete free watch |
| Configurable, large and trip countdown widgets, accented modes | Free | Widgets are part of travel day |
| Widget and Live Activity themes | Future premium | Looks, not information |
| Calendar structured location, trip event, Maps hand-off, Look Around kerb, place cards | Free | Getting to the airport |
| Hourly arrival weather | Free | Planning the arrival |
| Live page link everywhere, AirDrop a flight | Free | Sharing brings new people |
| iMessage app | Free | Sharing |
| Handoff and Siri suggestions | Free | Small and expected |
| Travel and Sleep Focus options | Free | Quieter travel days for everyone |
| Translate arrival phrasebook, Live Text on screenshots | Free | Practical help on arrival |
| Health steps in airports | Free | Small and personal; opt-in |
| Contrail Prints: one standard print per flight, reveal, gallery, share, wallpaper and watch-face sizes | Free | The signature feature should be in every pocket and every share |
| Extra print styles | Future premium | Pure delight, and real design work for each style |
| Poster-size print and "Year in contrails" exports | Future premium | High-resolution keepsakes are a natural extra |
| Badges and achievements | Free | Locking achievements makes the free app feel unfinished |
| Animations pass | Free | How the app feels is not a paid extra |
| Advanced stats (multi-year comparisons, deeper airline, aircraft and airport breakdowns beyond today's Passport) | Future premium | Depth for frequent flyers; today's stats stay free |
| PDF logbook export | Future premium | A polished document for enthusiasts and crew; CSV stays free |
| Extra app icon packs | Future premium | Looks only; today's alternate icons stay free |
| Longer early-alert lead time (inbound and delay-forecast heads-ups earlier than today's windows) | Future premium | Extra lead time is depth; today's windows stay free |
| Hosted sync run by Contrail | Future premium | It would cost money to run; self-hosted sync stays free |
| Native Mac menu bar app and Mac desktop widgets | Future premium | A whole extra platform; the Designed-for-iPad app and Continuity stay free |
| Push-updated Live Activities, Time Sensitive on the free build, universal links, WeatherKit, Wallet passes | Free when possible | Parked because they need the paid program, not because they are extras |

### The `PremiumFeature` list

`Shared/Entitlements.swift` lists exactly the future-premium rows above, so a reviewer can check the two against each other:

`extraPrintStyles`, `posterExports`, `advancedStats`, `pdfLogbook`, `extendedAlertLeadTime`, `hostedSync`, `macApp`, `widgetThemes`, `extraComplicationStyles`, `appIconPacks`.

A new premium candidate is added to the enum and to the table in the same pull request. Removing one (making it free for good) is always allowed.

## 8. What Roshini needs to do on a device

None of this is needed to merge wave 1 (CI compiles and tests it), but these are the checks that CI can't do:

1. **iPhone (xtool or borrowed Mac):** start a Live Activity for the demo trip and confirm the refresh button, the alert on a gate change (Settings > Developer: change the demo gate) and the scheduled start on iOS 26; set the wake-up alarm for a demo early flight and let it ring once; run *Get recently landed flight* in Shortcuts and build the Airplane Mode automation from the recipes page.
2. **Borrowed Mac only:** install with `python3 tools/gen_xcodeproj.py --free-apple-id --with-watch`, then on the watch check the complication updates after a gate change on the phone, the custom notification look and the haptics, and the Refresh control in the watch's Control Center (watchOS 26).
3. **If the iPhone supports Apple Intelligence:** later waves (Foundation Models import, Siri AI tools on iOS 27.3+, visual intelligence).
4. **On the Mac once:** confirm the iPhone's Live Activity shows in the macOS Tahoe menu bar with iPhone Mirroring.

## Sources

- App Intents updates (June 2025, June 2026, December 2026): https://developer.apple.com/documentation/updates/appintents
- App schema domains: https://developer.apple.com/documentation/appintents/app-schema-domains
- Siri AI Developer Preview: https://developer.apple.com/documentation/appintents/siri-ai-developer-preview
- WWDC25 "What's new in watchOS 26" (controls, RelevanceKit, configurable widgets, Smart Stack, MapKit on watchOS): https://developer.apple.com/videos/play/wwdc2025/334
- WWDC25 "Explore new advances in App Intents" (interactive snippets, visual intelligence, Spotlight on Mac): https://developer.apple.com/videos/play/wwdc2025/275
- AlarmKit and the scheduling sample: https://developer.apple.com/documentation/alarmkit, https://developer.apple.com/documentation/alarmkit/scheduling-an-alarm-with-alarmkit
- Scheduled Live Activities, `request(attributes:content:pushType:style:alertConfiguration:start:)`: https://developer.apple.com/documentation/activitykit/activity/request(attributes:content:pushtype:style:alertconfiguration:start:)
- `PKPassLibrary.passes()` access rules: https://developer.apple.com/documentation/passkit/pkpasslibrary/passes()
- What's new in iOS 27 and watchOS 27: https://developer.apple.com/ios/whats-new/, https://developer.apple.com/watchos/whats-new
- Apple developer tools announcement, June 2026: https://www.apple.com/newsroom/2026/06/apple-aids-app-development-with-new-intelligence-frameworks-and-advanced-tools/
- Live Activities on the Mac in macOS Tahoe: https://9to5mac.com/2025/06/13/live-activities-are-coming-to-ipad-and-mac-heres-how-theyll-work/
