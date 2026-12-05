# Next session

Work left after the map-first redesign (commits e08c4fe to 4868bf0). Top to bottom is the suggested order.

## 1. Build and fix on a Mac
- None of the redesign has been compiled. Open in Xcode 16+, build, fix errors.
- Run on an iPhone: shell sheet drag, tab bar, safe areas (notch, home indicator), Dynamic Type at accessibility sizes, VoiceOver, Reduce Motion, light and dark.
- Check the airliner drawing in `PassportHeroes.swift` (`AirlinerIllustration`) by eye; coordinates were guessed.
- Check separator inset (`FlightRow.separatorInset` = 76) and hero share images.

## 2. 3D globe and real-world maps (iOS 17+, MapKit only)
Goal: premium 3D maps at the quality level of the best paid trackers, in Contrail's own style.
- Backdrop and flight detail: `.mapStyle(.imagery(elevation: .realistic))` / `.hybrid(elevation: .realistic)` so zooming out shows the 3D globe and zooming in shows terrain and 3D buildings.
- Globe framing: camera with distance, pitch and heading (`MapCamera`) instead of flat `.automatic`; fit routes then tilt 30–45°.
- Night side: day/night terminator shading on the globe (existing terminator code in `FlightMapView`), city lights where MapKit imagery provides them in dark mode.
- Route arcs: great-circle polylines with glow (wide translucent stroke under a thin bright one); flown part solid, rest dashed; arcs lift with a soft shadow.
- Plane: heading-true marker with drop shadow scaled by altitude; smooth 15 Hz motion (reuse `MapMotion`); optional follow-plane 3D chase camera with pitch.
- Camera moves: fly from departure airport to whole route on open; "landing" pull-in to the arrival airport; all under Reduce Motion skip.
- Map style switcher: glass menu with Satellite 3D, Standard, Muted (dark), plus traffic and weather toggles.
- Airports: tap a dot for a card; zoom to terminal with realistic elevation.
- Performance: cap polylines, fewer segments when zoomed out, pause timelines off-screen.
- Original look: our magenta/cyan palette and arcs; do not copy another app's map styling or icons.

## 3. Web demo
- Finish the v5 layer (`v5/patch5.py`) in the scratch build: map-first shell, new rows, Passport heroes and stats pages, one-field search, 3D-ish globe if feasible. Keep old test suites green, add `flows5.js`, republish to the same demo URL.

## 4. Remaining parity and polish
- Friends tab full premium restyle (header and map hookup are done; rows are not).
- Flight detail panel restyle to the Night Sector palette (hero header, airline tile, city titles).
- Airline names table for search (today only airlines from your own history are found).
- Merge the two FAA parsers.
- Time Sensitive entitlement for paid signing only (xtool).
- Native-speaker review of new translations, Hindi "to" between cities especially.
