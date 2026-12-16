# Contrail for Mac

A native macOS companion (macOS 14 Sonoma or newer):

- **Menu bar.** The next flight beside a plane icon: number, gate, delay and a countdown ("UA 841 · Gate G12 · 1h 05m"), or "Lands in 3h 10m" while it's in the air. Click it for a panel with the next flight's route, times, gate, terminal, delay and progress, the flights coming up after it, the sync status, and buttons to refresh, open the window, open Settings and quit.
- **Window.** Every flight in a sidebar (upcoming and earlier), with the open flight's times, gates, terminals, belt, aircraft and when it was last updated. **Look up a flight** (magnifying glass) finds a flight by number and date and adds it to this Mac.
- **Notifications.** Notification Center alerts for a departure gate change or first gate, a departure delay that grows by 15 minutes or more, and boarding starting. Each one is sent once. Your own flights only, until they leave the gate.
- **Desktop widget.** *Trip overview* in large and extra large: the leg in the air or next to leave up front, with countdown, gate and delay, and every leg of the trip below it. The same widget is on iPad.

## Where the flights come from

1. **Your own sync server** (the free Cloudflare Worker in [backend/README.md](../backend/README.md)). Open **Contrail › Settings…**, paste the server address and the sync key from your iPhone (**Settings › Sync and email import**, copy the key that starts with `CS1-`) and click **Connect**. The Mac decrypts the list on the Mac with the same key and the same AES-GCM encryption as the iPhone; the server still only sees ciphertext. It checks every 5 minutes, and also applies the statuses the server's own flight checks fetched.
   The Mac only **reads** the synced list. It never writes it back, so it can't undo or overwrite a change made on a phone. Add, edit and delete flights on the iPhone or iPad.
2. **A lookup on this Mac** with your own free AeroDataBox key (RapidAPI), the same source and parser the iPhone uses. Flights added this way stay on this Mac. To spare the free monthly quota, the Mac looks them up again only within 12 hours of departure and while in the air: every 15 minutes, every 5 in the last hour and in the air.

The sync key and the AeroDataBox key are kept in the Mac's Keychain.

## Build and run it on a borrowed Mac with a free Apple ID

You need a Mac with macOS 14 or newer and Xcode 16 or newer (free from the Mac App Store). A free Apple ID is enough to run it on that Mac; nothing is published.

1. Get the code and add the Mac targets to the project (they aren't in the committed project, so the iPhone build stays the same):
   ```sh
   git clone https://github.com/mahak867/contrail.git
   cd contrail
   python3 tools/gen_xcodeproj.py --with-mac
   open Contrail.xcodeproj
   ```
2. In `Config/Base.xcconfig`, change `BUNDLE_PREFIX = com.example` to something of your own, like `com.yourname`.
3. In Xcode: **Settings › Accounts**, add your Apple ID. Then select the **ContrailMac** target, **Signing & Capabilities**, tick **Automatically manage signing** and pick your **Personal Team**. Do the same for **ContrailMacWidgets**.
4. Pick the **ContrailMac** scheme and **My Mac** at the top, then **Product › Run** (⌘R). The plane appears in the menu bar and the window opens.
5. Allow notifications when macOS asks (or later in **System Settings › Notifications › Contrail**).
6. Desktop widget: right-click the desktop, **Edit Widgets…**, search for Contrail and drag **Trip overview** onto the desktop.
7. To keep using it on that Mac, **Product › Show Build Folder in Finder** and copy `Products/Debug/ContrailMac.app` to Applications. A free account's signature may stop being accepted after a while (on iPhone it is 7 days; on the Mac it's unverified); if it stops opening, build and run again.

To run the Mac unit tests on that Mac: **Product › Test** (⌘U) with the ContrailMac scheme, or
```sh
xcodebuild test -project Contrail.xcodeproj -scheme ContrailMac -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

## What GitHub Actions checks

The `mac` job in `.github/workflows/ios-tests.yml` runs on every pull request that is ready for review: it generates the project with `--with-mac`, then builds the Mac app and its widget extension and runs `ContrailMacTests` on GitHub's macOS runner, unsigned. The tests cover the parts that decide things: the sync key and decryption (the same fixed vectors as the iPhone and the server, so the three can't drift), reading the synced document, the server requests, the menu bar text, which changes notify, merging fresh data with your own details, picking the server's status for a flight, when to ask AeroDataBox, and the lists. `ContrailTests` covers the trip overview logic in `Shared/TripOverview.swift`.

## Not verified yet (needs a real Mac)

CI compiles and unit-tests everything, but it can't sign the app or look at it. These need a run on a Mac:

- How the menu bar text and the panel look and fit, in light and dark menu bars, and on a crowded menu bar.
- Notifications showing up (macOS asks for permission on first launch; an unsigned or ad-hoc build may not be allowed to post).
- **Desktop widget data.** The widget extension is sandboxed and reads the flights through an App Group. On macOS the group is `<Team ID>.<BUNDLE_PREFIX>.contrail` (set in the generator), which a Personal Team should be able to use without a provisioning profile, but that is untested. If the widget stays empty, the app works anyway; check **Signing & Capabilities › App Groups** on both Mac targets.
- Keychain prompts with a free-account signature.
- Opening a flight from the widget (`contrail://open?id=…`) when the window is closed.
- A sync server with real data: the decryption matches the iPhone's test vectors, but a full round trip with a phone hasn't been tried.

## Free alternatives that need no build

- On an Apple silicon Mac, the iPad app runs as is (Designed for iPad), if installed from the same account.
- macOS 26 Tahoe shows the iPhone's Live Activities in the menu bar and iPhone widgets on the desktop, through iPhone Mirroring.
