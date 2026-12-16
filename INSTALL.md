# Installing Contrail on your iPhone without a paid developer account

There are three ways in. None of them needs the $99/year Apple Developer Program.

| Route | You need | Re-install | Notes |
|---|---|---|---|
| Windows laptop + xtool | Windows 10/11, WSL, USB cable, free Apple ID | every 7 days | No Watch or Mac app; Siri and Controls probably missing. Untested end to end. |
| A friend's Mac + Xcode | Any Mac that runs Xcode 26, USB cable, free Apple ID | every 7 days | Closest to the real thing. |
| Web app (coming) | Any browser | never | Alerts and sync, no widgets or Live Activities. |

A free Apple ID is the one you already use for the App Store. Use **your own** Apple ID, not your friend's, so the app is signed to you and your friend's account is not involved.

## 1. Windows laptop with xtool

Follow [WINDOWS.md](WINDOWS.md). In short: install WSL and Ubuntu, run `xtool-build/setup-wsl.sh`, pass the iPhone through to WSL with `usbipd`, then run `./dev.sh` in `xtool-build/`. The first run asks for your Apple ID inside xtool.

## 2. A friend's Mac with a free Apple ID

This needs about an hour the first time, most of it downloading Xcode.

### On the Mac (once)

1. Install **Xcode 26 or later** from the Mac App Store (free, large download).
2. Open Xcode › **Settings › Accounts**, press **+**, choose **Apple ID**, and sign in with **your** Apple ID. Xcode creates a free "Personal Team" for you.
3. Get the code: `git clone https://github.com/mahak867/contrail.git` (or download the zip from GitHub), then `cd contrail`.
4. Open `Config/Base.xcconfig` and change `BUNDLE_PREFIX = com.example` to something unique, for example `com.roshini123`. Bundle IDs are global, so `com.example` will be refused.
5. Regenerate the project for a free account:

   ```sh
   python3 tools/gen_xcodeproj.py --free-apple-id
   ```

   This signs the app with `Config/Contrail.free.entitlements`, which leaves out Time Sensitive notifications (a free account can't sign that).
6. Open `Contrail.xcodeproj`. For the **Contrail** and **ContrailWidgets** targets, open **Signing & Capabilities**, tick **Automatically manage signing** and pick your Personal Team.

### On the iPhone (once)

1. Plug the iPhone into the Mac with a cable and tap **Trust** on the phone.
2. Turn on **Settings › Privacy & Security › Developer Mode** and restart when asked. (The option appears after the phone has been connected to Xcode once.)

### Build and install

1. In Xcode, pick your iPhone as the run destination and press **Run** (⌘R).
2. The first launch is blocked until you trust yourself: **Settings › General › VPN & Device Management**, tap your Apple ID, then **Trust**.

### If signing fails on App Groups

Some free accounts are refused the App Groups capability. If Xcode shows an App Groups error, regenerate without it:

```sh
python3 tools/gen_xcodeproj.py --free-apple-id --no-app-group
```

The app then works, but the home-screen widgets show no flight data, because widgets read it through the App Group.

### Every 7 days

Apps signed by a free account stop opening after 7 days. Your data stays on the phone. To refresh, plug the phone into a Mac (your friend's again) and press Run. Nothing needs to be set up a second time.

### Apple Watch

Optional. Install the watchOS platform in Xcode › Settings › Components, then run `python3 tools/gen_xcodeproj.py --free-apple-id --with-watch`. The Watch app and its complications are extra app IDs, which count toward the free account limits below.

## What a free Apple ID can and can't do in Contrail

| Feature | Free Apple ID with Xcode | Free Apple ID with xtool (Windows) |
|---|---|---|
| Flight tracking, map, all detail cards, badges, Prints | Works | Works |
| Live Activities, Dynamic Island, travel-day Live Activity | Works (updated on the phone, no Apple push server needed) | Works |
| Wake-up alarm before early flights (iOS 26.1) | Works | Works with an Xcode 26.1+ SDK |
| Background refresh | Works (iOS decides how often) | Works |
| Local alerts (boarding, gate change, delay) | Works, as ordinary notifications | Same |
| Time Sensitive alerts that break through Focus | No, paid account only | No, paid account only |
| Home-screen, lock-screen and StandBy widgets | Works if App Groups are accepted, otherwise they show no data | Works |
| Siri, Shortcuts, Control Center controls, Focus filter | Should work; not tested on a free account | Probably not (needs an Xcode-only step) |
| Apple Watch app and Watch taps | Works, uses extra app IDs | Not built |
| Mac app and desktop widget | Works on the Mac you build on (see [docs/MAC.md](docs/MAC.md)) | Not built |
| iCloud and Apple push | Not used by Contrail, so nothing is lost | Same |

Free account limits set by Apple: at most **3 sideloaded apps** on the phone at once, at most **10 app IDs per 7 days** (Contrail uses 2, or 4 with the Watch), and a **7-day** signature.

## 3. Web app (coming)

A small web app backed by a free Cloudflare account will cover alerts and sync between devices from any browser, with no signing and no 7-day limit. It is being built in this repo; this section will link to it when it is ready.
