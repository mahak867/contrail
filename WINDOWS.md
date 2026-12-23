# Run Contrail from Windows (xtool)

There is no iPhone simulator for Windows. What does work is building the app in WSL (Linux inside Windows) with [xtool](https://xtool.sh) and installing it on a **real iPhone** over USB. A free Apple ID is enough.

You need:
- Windows 10 or 11 with WSL 2
- An iPhone on iOS 17 or later, and a USB cable
- An Apple ID (free works; a paid developer account removes the 7-day limit)
- About 40 GB free disk for Xcode.xip and the SDK xtool builds from it

## 1. Install WSL

In PowerShell **as administrator**:

```powershell
wsl --install -d Ubuntu-24.04
```

Restart when asked, open "Ubuntu" from the Start menu and create your Linux user.

## 2. Get the code and the tools (inside Ubuntu)

Clone into your Linux home folder, not `/mnt/c`, so builds are fast and file permissions work:

```bash
cd ~ && git clone https://github.com/mahak867/contrail && cd contrail/xtool-build
```

```bash
./setup-wsl.sh
```

This installs `usbmuxd`, the Swift toolchain (through swift.org's `swiftly` installer) and xtool. If it says to restart your shell, close and reopen Ubuntu.

## 3. Download Xcode.xip and set up xtool

1. In your Windows browser, download the Xcode version named in [xtool's install guide](https://xtool.sh/documentation/xtool/installation-linux) from <https://developer.apple.com/download/all/?q=Xcode>. Sign in with your Apple ID. The file lands in `C:\Users\<you>\Downloads`, which Ubuntu sees as `/mnt/c/Users/<you>/Downloads`.
2. In Ubuntu run:

   ```bash
   xtool setup
   ```

   - Choose **1 (Password)** for a free Apple ID, or **0 (API key)** with a paid developer account. A throwaway Apple ID is a sensible precaution with option 1.
   - Type your Apple ID, password and 2FA code into xtool itself. They go only to Apple.
   - When asked for `Xcode.xip`, give the path, e.g. `/mnt/c/Users/<you>/Downloads/Xcode_27.1.xip`. This takes a while.
   - Check it worked: `swift sdk list` should print `darwin`.

## 4. Connect the iPhone to WSL

1. In PowerShell as administrator, install USB passthrough once:

   ```powershell
   winget install usbipd
   ```

2. Plug in the iPhone, unlock it and tap **Trust**.
3. In PowerShell as administrator, find and attach it (use the BUSID shown next to "Apple Mobile Device"):

   ```powershell
   usbipd list
   ```

   ```powershell
   usbipd bind --busid 2-3
   ```

   ```powershell
   usbipd attach --wsl --busid 2-3
   ```

4. In Ubuntu, start the device service and check the phone is visible:

   ```bash
   sudo usbmuxd -f &
   ```

   ```bash
   xtool devices
   ```

If you see `AFCClient.Error.muxError`, use the workaround in [xtool issue #19](https://github.com/xtool-org/xtool/issues/19#issuecomment-2898986718). It relays the phone through iTunes on Windows instead of USB passthrough.

## 5. Build and run

```bash
./dev.sh
```

The first build takes several minutes. Then on the iPhone:
- Turn on **Settings › Privacy & Security › Developer Mode** (the phone restarts).
- If iOS says the developer isn't trusted: **Settings › General › VPN & Device Management**, tap your Apple ID, **Trust**.

Contrail opens with sample flights marked DEMO. Add your AeroDataBox key in Settings > Flight data for live data.

`./dev.sh build` builds without a phone. Always edit the real sources in `Contrail/`, `Shared/` and `ContrailWidgets/`. `xtool-build/Sources/` is a throwaway copy that `dev.sh` makes on each run.

**Time Sensitive notifications (paid Apple Developer account only).** The default build leaves out the Time Sensitive entitlement because a free Apple ID can't sign it, so boarding and gate-change alerts arrive as ordinary notifications (iOS quietly downgrades them, nothing breaks). If you have a paid developer account, run `./dev.sh --paid` (or `./dev.sh --paid build`) to sign with `xtool-build/Contrail.paid.entitlements`, which adds that entitlement. The script swaps it into `xtool.yml` for that run and restores the file afterwards.

## Differences from the Xcode build

- **Free Apple ID:** the app stops opening after 7 days, so run `./dev.sh` again to refresh it. Apple limits free accounts to 3 sideloaded apps at a time.
- **Xcode version:** use an `Xcode.xip` of 26.1 or later. Older SDKs still build, but leave out the wake-up alarm and the iOS 26 Live Activity scheduling.
- **No Apple Watch app:** xtool builds only the iPhone app and its widget extension, so the Watch app, its complications and the Watch taps before boarding are missing.
- **No Mac app:** the Mac app and its desktop widget need Xcode on a Mac. See [docs/MAC.md](docs/MAC.md).
- **Siri, Shortcuts, Controls and the Focus filter:** these need an App Intents metadata step that only Xcode runs, so Siri phrases, the Shortcuts actions, the Control Center controls and the Focus filter probably won't show up. Everything they do is also in the app itself.
- **Wake-up alarm (iOS 26.1):** included. iOS asks for alarm permission the first time you turn it on in Settings.
- **Live Activities and widgets:** included, including the travel-day Live Activity. They need the App Group, which xtool sets up for you.
- **Opening bookings from Files or Mail:** included. Share a PDF, `.ics` or email to Contrail to import the flight.
- **Time Sensitive alerts:** paid account only, with `./dev.sh --paid` (see above).
- **App icon:** xtool installs the icon as a single PNG, so it may look plain on the Home Screen.
- **Bundle IDs:** xtool adds a prefix like `XTL-ABCD1234.` to the app ID and app group. Contrail detects this itself, so widgets and Live Activities still see your flights.
- **Untested:** this setup was written from xtool's own docs and source but hasn't been run end to end. If a build fails, copy the error and it can be fixed quickly.
