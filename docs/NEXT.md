# Next session

Done since the first redesign pass: 3D globe maps, premium flight detail, Friends rows, airline directory, one FAA parser, opt-in Time Sensitive entitlement for xtool, and web demo v5 (map-first shell, new rows, Passport heroes and stats pages, one-field search).

## Still open
1. **Build and run on a Mac.** Nothing since the redesign began has been compiled. Open in Xcode 16+, build, fix errors, run the tests (including GlobeFramingTests, AirlineDirectoryTests, AirportDelaysTests), then check on an iPhone:
   - shell sheet drag, tab bar, safe areas, Dynamic Type at accessibility sizes, VoiceOver, Reduce Motion, light and dark
   - the airliner drawing (`AirlinerIllustration`) and hero share images
   - map camera distances (GlobeFraming factor 3.2, chase cam 12 to 90 km), whether the Dark map style really switches, and the Menu checkmarks in `MapStyleMenu` on iOS 17
   - list-row modifiers inside `FriendsSectionTitle`, separator inset 76 on flight rows
   Windows path: WSL plus xtool plus Xcode.xip (see WINDOWS.md). A Windows laptop cannot run Xcode itself.
2. **Native-speaker review** of the new translations (Hindi "to" between city names especially).
3. **Web demo leftovers:** mirror the new Friends rows and flight detail panel; optional 3D tilt on the demo map; fix the flaky gate-change timing test in `flows.js` (two gate-badge checks wait only 1.3 s after a clock skip).
