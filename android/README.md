# Contrail for Android

The Android version of Contrail: your flights on a globe, alerts, a passport of where you have been, and the flight feed.
It is written in Kotlin with Jetpack Compose and runs on Android 8.0 (API 26) and newer. The iPhone app in `../Contrail`
is the reference for what it does, and `../backend` is the server for the feed and Premium.

## What is where

- `core/`: everything that isn't Android. Flights, alerts, delay forecast, feed, plans, dates and map maths, with unit
  tests that run on any computer.
- `app/src/main/kotlin/app/contrail/ui/`: the screens. They know nothing of Android itself: what they need from the
  phone goes through `ui/kit/Device.kt`. `ui/AppShell.kt` holds the tabs and the way between screens.
- `app/src/main/kotlin/app/contrail/platform/`: what only a phone can do.
  - `Graph.kt` builds the stores and connects them.
  - `Stores.kt`: files, secrets (encrypted with a key in the phone's key store) and the connection.
  - `Alerts.kt`: notifications, and reminders set with the alarm clock.
  - `RefreshWorker.kt`: checks flights and sends waiting posts while the app is closed.
  - `PlayBilling.kt`: subscriptions through Google Play.
  - `AndroidDevice.kt`, `PhotoPrep.kt`, `FeedPhotos.kt`: sharing, picking, preparing and showing photos.
- `app/src/androidTest/`: a walk through the real app on an emulator.
- `RELEASE.md`: putting it on Google Play. `THIRD_PARTY_NOTICES.md`: whose work is in it.

## Build it on Windows

### With Android Studio

1. Install [Android Studio](https://developer.android.com/studio) (Narwhal 3 Feature Drop or newer). It is free and
   brings Java and the Android tools with it.
2. **File > Open** and pick this `android` folder, not the folder above it. The first sync downloads the libraries and
   takes some minutes. If it asks to install an SDK platform, let it.
3. **Tools > Device Manager > Add a new device**, pick a Pixel and a recent Android version.
4. Choose that device at the top and press **Run**.

If the emulator says it can't start, turn on virtualization in the computer's BIOS, and **Windows Hypervisor Platform**
under "Turn Windows features on or off".

To use a real Android phone instead: Settings > About phone, tap **Build number** seven times, then turn on
**USB debugging** under Developer options and plug it in.

### From the command line

In PowerShell, in this folder:

```powershell
$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
.\gradlew.bat :core:test            # unit tests, no phone needed
.\gradlew.bat :app:assembleDebug    # app\build\outputs\apk\debug\app-debug.apk
.\gradlew.bat :app:installDebug     # onto the running emulator or phone
.\gradlew.bat :app:lintDebug
```

The debug app is called `xyz.mahakf.contrail.debug`, so it installs beside the one from Google Play.

## See it working without any key

Open Contrail and pick the sample trip on the first pages, or turn on sample trips in Settings. Without a server address
the feed then shows invented posts too. Everything made up is marked as a sample.

- **Real flights** need a flight-data key: Settings > Flight data. It is kept encrypted on the phone.
- **The real feed and Premium** need a Contrail server. Put its address in `gradle.properties` as `contrail.serverUrl`,
  pass it for one build with `-Pcontrail.serverUrl=https://...`, or type it in Settings.

Debug builds also ask adsb.fi where a plane is. Its data is for personal, non-commercial use, so release builds don't.

## Tests on an emulator

The emulator test opens the app with sample data, walks through it and takes pictures. `connectedDebugAndroidTest`
removes the app afterwards, and the pictures with it, so to keep them run it by hand:

```powershell
.\gradlew.bat :app:installDebug :app:installDebugAndroidTest
adb shell am instrument -w xyz.mahakf.contrail.debug.test/androidx.test.runner.AndroidJUnitRunner
adb pull /sdcard/Android/data/xyz.mahakf.contrail.debug/files/shots
```

`adb` is in `%LOCALAPPDATA%\Android\Sdk\platform-tools`. The run worked when it ends with `OK`; the command itself
doesn't report a failure any other way.

GitHub runs the unit tests, lint and builds for every change: `../.github/workflows/android-tests.yml`. The finished test
app is under **Artifacts** on each run.

## Permissions

The app itself asks for the internet, the state of the connection, notifications, and being told about a restart (alarms
are gone after one). Photos come through Android's own picker, which needs no permission. The libraries add a few that
Android grants without asking: background work adds keeping the phone awake while it checks and running a foreground
service, and Play Billing adds billing.
