# Keepsky design and motion

Keepsky's look comes from an airliner's navigation display: the active route in FMS magenta, live data in cyan, cautions in amber and red, quiet everything else. The goal of the motion system is that nothing jumps: every change of state (a phase, a gate, a delay, a screen) moves in a way that explains what changed.

Original work. Don't copy names, wording, icons, colours, artwork or animations from other flight apps; borrow only general platform patterns (a map with a draggable sheet over it, as in Apple Maps and Find My, is one of them).

## App shell (iPhone)

- **Map first.** A full-screen map sits behind everything and draws whatever the current section is about: upcoming routes on My Flights, friends' flights on Friends, every route flown on Passport.
- **Sheet over the map.** Each section lives in a draggable sheet with two stops: peek (map on top half) and full. Only the grabber and header drag it; the content scrolls normally. VoiceOver gets "Expand" and "Show map" actions.
- **Floating tab bar.** A glass capsule with My Flights, Friends and Passport, and a separate round search button that opens Add Flight. Settings opens from the profile button in each sheet header; airports are browsed from search.
- **Airport labels on the map.** Airports whose codes would print over each other at the current zoom share one label: the busiest one's code and a count ("LHR +2"), the others keep their dot. Zooming in splits the group (`MapLabelGroups`, pure and tested). Map labels stop growing at xxLarge text.
- **Settings.** The first page leads with two rows that show their state, Alerts ("All on", "9 of 14 on") and Flight data (Demo or Live), each opening a page with its switches and keys; trip planning, calendar, devices and the rest follow. The words on those rows come from `SettingsSummary` (pure and unit-tested).
- **iPad** keeps the sidebar split view.

## App shell (iPad, Split View, Stage Manager, Mac)

The choices live in `AdaptiveLayout` (pure and unit-tested); the views only measure their width and size class.

- **Which shell.** Compact width (iPhone, Slide Over, the narrow side of Split View) gets the map-first shell above. Regular width gets a sidebar of sections; a regular window narrower than 600 points (a small Mac window) still gets the shell.
- **List beside the flight.** My Flights is three columns: sections, the flights list, and the open flight with its map. Tapping a row opens the flight beside the list instead of pushing it; the open row carries a soft magenta tint. With nothing chosen, the featured flight (the one the Next up card shows) opens. Flights opened from alerts, links or Spotlight open there too, not in a sheet.
- **Sidebar.** On My Flights the sections sidebar steps aside (its button brings it back) unless the window has room for all three columns with the flight's details down the side; other sections leave it to the system.
- **Flight details.** Down the leading side (380 points) when the flight's own column is at least 700 points wide and regular; otherwise the iPhone's bottom panel, so a narrow portrait column still works.
- **Reading width.** Passport, Friends, Settings and the airport and friend screens stop at 720 points and centre on wide windows.
- **Keyboard and pointer.** Command-N adds a flight, Command-F finds in your flights (opens search in the iPhone shell), Command-R refreshes everything; they show in the Command-hold overlay and the Mac menu bar. Rows highlight under the pointer, and every flight row (past ones too) has the long-press menu: share, copy number, open either airport in Maps, add to Calendar, delete. The split view's list also has a refresh button, since pull to refresh is awkward with a pointer.

## The window (web first, December 2026)

The app's accent is the blue of the mark. Magenta and cyan stay on the map and the sky chart. Colour comes from content, controls stay quiet, and one thing on a screen may be rich.

- **The window.** An open flight is seen through a cabin window with the mark's own shape. Its sky is worked out from the sun at the plane's place and time (`web/src/flights/window/light.ts`). The surround, skies and sunlight are small pictures rendered from our own 3D models.
- **Opening.** The mark comes in from the row, grows into the window and its face lifts like a shade, in about a second. Any press ends it. Going back on a phone reverses it. Reduced motion changes the page plainly.
- **Letters.** Names, codes and figures use Hanken Grotesk, the letters of the Keepsky name.

## Night Sector palette

Hero surfaces turn the navigation-display accents into deep gradients (`Theme.Hero`), each readable with white text at 4.5:1 or better:

| Style | Use | Base | Glow |
|---|---|---|---|
| `logbook` | lifetime stats | instrument teal-night | cyan |
| `delays` | time lost to delays | ember | amber |
| `aircraft` | aircraft | magenta dusk | magenta |
| `sky` | light card (aircraft profile) | pale dawn | magenta |
| `routes` | routes and countries | night blue | soft blue |
| `airports` | airports | runway green | green |

Each hero card has a share button that renders the card to an image. iOS 18 uses `MeshGradient`; iOS 17 falls back to a linear gradient. A faint double "contrail" arc crosses every card.

Airlines appear as a two-letter code on a colour tile (`AirlineBadge`), never as a logo: logos are other companies' trademarks. Countries appear as flag emoji coins.

## Tokens

**Colour** (already in `Theme`): `route` magenta, `sky` cyan, `ok`, `warn`, `bad`, `card`, `ground`, `line`, `muted`.
- `routeFill` is the magenta for anything filled that carries white text (prominent buttons, Follow, count badges, the gate pin): a deeper magenta in dark mode, so white reads at 4.8:1 (bright `route` gives only 3.0:1). Bright `route` stays for lines, icons, tints and text.
- The gate tile is near-black in light mode and a raised navy tile with a thin cyan edge in dark mode, never a white block at night.
- Hero cards keep their own colours in both appearances, so what sits on them (pills, badges, gate tiles) uses the palette for that surface: the dark palette on dark heroes, the light one on `sky`.

**Type**
- Airport codes and hero numbers: SF Pro Rounded, heavy (`.system(size:, weight: .bold, design: .rounded)`).
- Times and durations: always `.monospacedDigit()` so they don't wobble while counting.
- Labels: footnote/caption in `muted`.

**Motion** (`Theme.Motion`, all resolved through `Motion.resolve(_:reduceMotion:)`)

| Token | Spring | Use |
|---|---|---|
| `snappy` | response 0.32, damping 0.86 | taps, toggles, pills, small state changes |
| `smooth` | response 0.5, damping 0.9 | cards appearing, progress, camera moves |
| `bouncy` | response 0.45, damping 0.7 | success moments: flight added, landed |
| `sheet` | response 0.42, damping 0.88 | banners, the Next up card and other surfaces sliding in or out |
| `stagger(i)` | `smooth.delay(0.04 * i)`, capped at 8 | lists and bar groups appearing |

The choices between tokens live in `MotionPlan` (pure and unit-tested): which token a phase change gets, when a touchdown is celebrated, the stagger delays and the hero arc's geometry.

With Reduce Motion on, every token becomes `.easeInOut(duration: 0.2)` (opacity-led), and no motion loops (pulses, glows) run at all.

## Signature moments

1. **Row → flight detail.** On iOS 18+, a zoom transition from the tapped row (`matchedTransitionSource` + `.navigationTransition(.zoom)`). On iOS 17, the standard push.
2. **"Next up" hero.** The top of Flights is the featured flight as a large card. It shows a live countdown to the next milestone ("Boarding in 0:42:10", "Lands in 3:12:05") that rolls with `.contentTransition(.numericText(countsDown: true))`, a progress bar that eases with `smooth`, and a phase chip that cross-fades colour and symbol when the phase changes.
3. **Board-style changes.** When a gate, terminal or time changes, the new value rolls in (`numericText` for times; `.transition(.push(from: .bottom))` keyed on the value for gates). For 10 minutes after the change it carries an amber "changed" tint that fades out.
4. **Live map.**
   - **Camera:** on open, start framed on the departure airport, then move to fit the whole route (`smooth`, about 1.2 s).
   - **Plane:** glides on a 1-second timeline, never teleporting. A soft pulse ring (cyan) shows the position is live.
   - **Route:** the flown part is solid magenta and the rest dashed.
5. **Milestone timeline.**
   - **Line:** the connecting line fills up to "now".
   - **Current milestone:** pulses gently.
   - **Passed milestone:** a checkmark bounces once (`.symbolEffect(.bounce)`).
6. **Delay forecast.** The probability bars grow from zero with `stagger`. The headline number rolls.
7. **Status pill.**
   - **Symbol by phase:** `airplane.departure` before takeoff, `airplane` en route, `airplane.arrival` after landing.
   - **While boarding:** `.symbolEffect(.pulse)`.
   - **Colour changes:** animate with `snappy`.
8. **Lists.**
   - **Insert and remove:** rows animate (`.push(from: .bottom)` + opacity).
   - **Scroll edges:** `.scrollTransition` gives a slight scale and fade at the edges.
   - **Swipe actions** on every flight row.
9. **Haptics** (`.sensoryFeedback`):
   - `.success` when a flight is added
   - `.selection` on segmented pickers and year chips
   - `.warning` when a new delay or gate change arrives while the app is open
   - `.impact(weight: .light)` when a sheet opens
10. **Passport.** Stat numbers count up from zero on first appear. The year chip change animates the stats. On iOS 18, Year in Review cards use `MeshGradient` backgrounds (iOS 17 falls back to `LinearGradient`) and scale/rotate as you page (`scrollTransition`).
11. **Empty states.** A large SF Symbol with `.symbolEffect(.variableColor.iterative)` (stopped under Reduce Motion) and one sentence.
12. **Live Activity and Dynamic Island.** Countdowns use `Text(timerInterval:)`, the progress bar shows in the expanded island, and state updates use `numericText` transitions.

13. **Hero arc.** The Next up card and the flight header draw the route as a shallow arc between the airports: dashed ahead, solid behind, with a plane that glides along the curve and turns with it (nose up on the climb, level at the top, nose down on the descent). The plane sits where the flown line ends, measured along the curve.
14. **Phase changes.** The status symbol bounces once when the phase changes. The header animates the change with the token `MotionPlan` picks: a touchdown seen live gets `bouncy`, taxi, climb and arrival get `smooth`, cancelled and diverted get `snappy` and never bounce.
15. **Landed.** When a flight on screen touches down, its card glows once in green (the Next up card in its own glow colour) with a `.success` tap. Opening a flight that has already landed shows nothing.
16. **Lists appearing.** My Flights rows rise and fade in with `stagger` during the list's first moment on screen only; rows scrolled into view later just appear. Search suggestions in Add Flight do the same.
17. **Waiting.** Flight lookups show placeholder rows in the shape of the answer with a soft light sweeping across. While flights refresh, a small plane takes off on repeat in the header instead of a spinner. Both loop only while there is something to wait for; under Reduce Motion the placeholders sit still and the plane is the standard spinner.

18. **What's that plane?** Opened from the map's nearby-traffic button. A round sky chart: straight up in the middle (with your own spot), the horizon on the rim, labelled rings at 30° and 60° with faint ones every 15°, spokes every 30°, and a compass bezel with a tick every 10°, numbers every 30° and N, E, S, W in place (N in magenta), turning with the way the phone's top points (a cyan wedge on the rim and a soft 20° "ahead" wedge). The sky is coloured by the sun at your place (day, low sun, twilight, night; stars at night, a warm glow on the sun's side, the sun itself when it's up), staying dark in dark appearance and pale in light. Each plane is a top-down outline sized by its type (light, regional or business, single-aisle, twin-aisle, from its ICAO type code), turned along its track, on a soft disc in its height band's colour (amber under 10,000 ft, cyan to 25,000 ft, violet above); its callsign label carries the band's shape (circle, square, diamond) so the band reads without colour, and labels move round their plane so none overlap. One of your flights stays magenta. A dashed line shows where each plane will be in a minute; trails blend through the height colours. The corners name the light outside and the range (25 nm, in your units). A Sky / Map switch shows the same planes on a muted map around you: the 25 nm limit, rings every 10 km or 5 mi, trails, a two-minute line ahead, and the same non-overlapping labels; planes that would sit on top of each other or on your own spot (the dot and the circle its facing arrow sweeps) are nudged apart to the nearest clear spot, 6 points from the next marker (`SkyMapDeclutter`, pure and tested), with a hairline back to where each really is; the selected plane goes first, moves only to keep your spot clear and draws on top; callsigns keep clear of every marker, your spot and the dots where nudged planes really are; and the nudges spring back to nothing as you zoom in; tap a plane for its details. Above the chart or map, a row of filter chips (All, then Airliners, Business jets, Private, Helicopters and Military, only the kinds about and only when there are two or more, each with its count) narrows the chart, map, card and list to one kind; the pick lasts while the screen is open and falls back to All while no plane of that kind is about. The kind comes from `SkyPlaneGroup` (pure and tested): adsb.fi's military flag, the emitter category the transponder sends (A1 to A7, B, C), the type code and the callsign. Military planes carry a small shield beside the callsign on the chart, map and list, in the label's own text colour so it never reads as a height band, and the key adds it while any are about. Under the chart or map, one compact key card: the height bands with the climb and descent arrows beside the outlines by size, in one column at large text sizes. Each list row has the outline, callsign and type, airline and route, height with its trend, speed, distance and bearing, and a small side view placing the plane by distance and height. A small arrow by the callsign marks climbing or descending (adsb.fi's baro_rate, else geom_rate). Planes glide between answers by dead reckoning from ground speed and track (at most 30 s past the last fix) and leave a fading trail of the last two minutes seen; under Reduce Motion they jump with each answer instead. When a plane will pass within 2 km and above 20° in the next minute, a banner and one light tap say so, once per plane (switch it off in Settings > Flight data > Live positions). The plane you face (within 20°) or tap gets a card with its route when the callsign matches a known flight. The chart turns with the compass; under Reduce Motion it stays north up and only the wedge moves. VoiceOver reads the list below, nearest first. Positions come from adsb.fi's area query (one request per second at most, about every 5 s while open and in front, backing off to a minute after failures, nothing in the background), credited at the foot; location is asked for only when the screen opens. When something is missing, the screen says what and what to do next (`SkyFeed`, pure and tested): live positions off gets a button to turn them on; no location (or Location Services off for the whole phone) gets Open Settings; a first fix that takes over 15 s gets a line on what helps; an empty sky names the range in your units; no answer gets Try again, and adsb.fi asking Keepsky to slow down is called busy and waited out without asking, never shown as an old answer dressed up as new. While planes are still on screen and answers have stopped for 15 s, a small note over the chart says they are where they were last seen, and an approximate location gets a note too. Location and compass rest in the background, and the chart stops gliding while the details or the camera view cover it.

19. **Plane details.** Tapping a plane in the sky view opens its details. When its route is known (the callsign matches one of your flights or a friend's), the map frames the whole great-circle route with both airports tagged: solid magenta where it has flown (the recorded track and the positions seen this session, joined to the departure airport), dashed ahead. A segmented control moves the camera between the whole route and the plane and you (`smooth`, a fade under Reduce Motion). When the route isn't known, nothing runs off the map: the path seen while you watched, a short arrow for the next two minutes, you, and the distance between. A plane on none of your flights has its aircraft looked up by transponder address in adsbdb when its details open (a free community database, answers kept in memory for 30 minutes, misses for 2; Settings > Flight data > Plane details switches it off; screenshot runs use made-up answers). Its route isn't looked up: the route data behind adsbdb and hexdb.io may not be used in Keepsky, so the note under the map says the route isn't known until a licensed route source is added (`SkyRouteCheck` is kept for that, to draw a listed route only when the plane is on it). While the aircraft is looked up the header says Identifying…; once found, the type line becomes its maker, model and airline ("Boeing 737-8 MAX · Southwest Airlines"). The track seen (recorded and this session) is drawn over the route in its height band's colour (amber, cyan, violet, as on the sky chart), with the bands named under the map; the airports' tags carry a departure or arrival mark. The header carries the airline's colour as a band along its top, its code tile, the callsign, airline and flight number, the aircraft's top-down outline (sized by type, in its height colour) with the type in words, its size and registration, and chips for climbing or descending, the height band and an emergency squawk. Below: the airports' cities with departure and arrival times on their own clocks (the schedule beside them when 5 minutes or more off, late in amber), the time there now, a progress track with the plane riding on it, then tiles for landing time with time left and the forecast at the arrival airport for that hour (Open-Meteo, the same cached forecast as the flight's own screen; nothing while there is none). Charts of height and speed seen this session follow (three or four evenly spaced time ticks ending at "now", the end labels kept inside the plot; short values down the trailing side in rounded monospaced digits; climb, level and descent shaded faintly with a thin line of their colour along the top, level in grey so it never blends into the cyan line, the wider stretches named in the height chart, and the key drawn the same way), then two groups of tiles, each with its symbol in a tinted dot: in the air (altitude, which a tap switches between feet and metres; ground speed, which a tap cycles through knots, your unit and the other; vertical rate with an up or down arrow; heading) and from where you are (distance, direction, height above the horizon in degrees and words, how long ago the position was seen). The aircraft card has the type, size, registration, transponder code (7500, 7600 and 7700 on a red panel with their meaning in words) and aircraft address, and a note says the data comes from adsb.fi's community receivers. The session's positions are kept only in memory.

19. **Airport guide.** A card in the flight details with one block per airport (leaving from, connecting at, arriving at): the terminal and gate, the walk to the gate in cyan with a walking or tram symbol, and the nearest place of up to three kinds. The full page opens as a sheet: the airport code in heavy rounded type, a small map with your gate as a magenta dot and the walk to it dashed in magenta, places as cyan markers (grey when they are in another terminal or before security), filter chips by kind and the list nearest first. The ranking and walk times live in `AirportGuide` (pure and unit-tested). OpenStreetMap is credited on the card and the page, with a link to its copyright page.

19. **Flight feed.** A row at the top of Friends opens it (the feed is social, like Friends, and the tab bar stays at three). Posts are photo-first cards: a header with the author's 40 pt profile photo (or a coloured initial), name and the time in one quiet line; the photo across the card's full width, framed square or 16:10 by its own shape (a tall photo is shown square, so the caption and like row stay on screen), with the flight number (sky cyan) and route on a frosted chip in its lower left corner (solid with Reduce Transparency, and below the photo as a slim row at accessibility text sizes); then the caption (four lines, then Show more), the aircraft and day in a muted line, and a 44 pt like and comment row. A post without a photo keeps a slim flight row. Text sits on 16 pt margins; cards are 14 pt apart and the first starts 12 pt under the scopes or trending chips. Inside the feed list, magenta is kept for the + button, a liked heart and the unread badge; outside the list, the one main action of a screen (a profile's Follow, Post, Done, Try again) keeps the app's magenta tint. A like fills the heart in magenta with one bounce and a selection tap (no bounce under Reduce Motion). Scopes along the top: For You (the default: ranked by likes, comments and age, lifted a little for people you follow and the airports, routes and aircraft you post or like, and never more than two posts in a row or three in ten by one person), Following and Everyone as segments, with Your routes (routes from your own flights, either direction) and Yours in the filter menu beside them. Under For You, a row of trending chips (airports in the quiet ink, aircraft families in cyan, each with its post count from the last day) narrows the feed to one; tapping it again shows everything. New posts come from the + button or from any flight's long-press menu (**Post to flight feed**), with the flight's number, route, aircraft and day filled in. A post made offline, or one whose upload loses the connection, waits at the top of every scope as "Waiting to post" and goes up by itself; your own new posts stay on top of For You for an hour, since For You otherwise leaves your posts out. Report, block and follow live in each post's ⋯ menu, and a small tinted **Follow** capsule (magenta words on a faint magenta fill, so the photo leads) sits beside the author of anyone you don't follow yet; a comment is reported or its author blocked by touching and holding it. Before a first post, comment or display name, the feed's rules take the place of the form with one I agree button pinned at the bottom (in the route's magenta), and the feed's account menu opens them again with the privacy policy and a contact mail. Screenshots and UI tests use made-up posts with six drawn scenes (`SampleFlightArt`: sunrise past a wing, city lights from above, cloud tops, a tail fin at the gate, snow peaks, a coastline), never a server, and count as having agreed.
20. **Profiles.** Tapping an author opens their profile: a night-sky hero (`Theme.Hero.routes`) with their photo in a magenta-to-cyan ring (or the coloured initial), name, home airport chip, bio, then Posts, Followers and Following counts in rounded type and one full-width Follow button (Edit profile on your own). Below it one card with the four travel counts in a row (flights, airports, routes, countries; number over label, two by two at accessibility text sizes) and, right under it, a tight three-column photo grid (four on wide windows) with 3-point gutters; a post without a photo shows its route in the heavy rounded type. A private profile shows a lock note instead of the counts and keeps its lists closed. Following shows a horizontal row of people to follow (your home airport first, then your routes). Follow flips at once with a selection tap; counts move with `.numericText()`.

## Rules

- Filter chips everywhere are one component (`FilterChip`): a capsule on `Theme.card` with a hairline edge; picked, a soft magenta fill (12%), a magenta edge and the count in magenta. A row of chips runs to the screen edge (`chipRowBleed`) while its first chip lines up with the content.
- A status colour on a detail card is a short inset bar on the leading edge, clear of the rounded corners.
- Sheets use `Theme.sheet` as their background (`presentationBackground`), never the system grey, and size to their content when it is short.
- Sky screens share one card surface (`skyCard()`): `Theme.card`, an 18-point continuous corner and a 1-point `Theme.line` edge (magenta for your own flight, cyan for the heads-up banner). Spacing keeps to multiples of 4 and 8; figures use SF Pro Rounded, and numbers that change use `.monospacedDigit()`.
- Flight details follow the trip: the cards come in the order that matters at each stage (days before, the day itself, boarding, in the air, just landed, done), and a card stays hidden until it has something to show, so no card is a column of "not available". The choices live in `DetailLayout` (pure and unit-tested).
- Data credits are footnotes, not features: the links in `DataCredits.swift` (caption2, underlined, `Theme.muted`) sit right beside the data whose terms ask for them (Open-Meteo forecasts, OpenStreetMap gates and places, AeroDataBox flight data). [DATA-SOURCES.md](DATA-SOURCES.md) lists where each one goes.
- iOS 17 is the floor. Anything newer goes behind `if #available(iOS 18.0, *)`, wrapped in a small `ViewModifier` so call sites stay clean.
- Animations come from state changes. No `onAppear` timers that fight the data.
- One looping effect per screen at most.
- Never animate layout while the user is scrolling. Use `transaction` to disable animation for data refreshes that only change text.
