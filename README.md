# Contrail

Contrail is a free, original flight tracker for iPhone, iPad and Apple Watch. There is no account, no sign-up and no server of ours: it works on any device you own. It is inspired by the category of premium flight trackers, but has its own name and design.

## Features

**Tracking**
- Add flights by number and date, by route, by pasting a confirmation email, by scanning a boarding pass (camera or screenshot), from your calendar, or by hand.
- Every milestone: check-in, boarding, gate closed, gate departure, takeoff, landing, gate arrival, bags on belt, with scheduled vs. actual times in each airport's local time.
- Live map: geodesic route, flown part in magenta, live ADS-B position, day/night terminator, satellite view. Once a flight has a recorded track, the flown part is the path the plane actually took, not the great circle.
- Live positions from several free ADS-B networks with fallback: [adsb.fi](https://adsb.fi) open data first, then adsb.lol (off unless you switch it on), then OpenSky. The freshest fix wins, and the caption names the network ("as of 9:42 · adsb.fi").
- A thinned track (about one point every 30 to 60 seconds) for your flights and friends' shared flights, kept on the device in its own file: 30 days, or for good for flights in your Passport.
- ADS-B observed takeoff and landing: the first fix in the air after a takeoff roll of 60 kt or more, and the first fix on the ground within 5 km of the airport. They fill in when the schedule feed is late or silent, are labelled "ADS-B observed", and never replace a time the airline confirmed: both are shown.
- Flight replay: any flight with a recorded track (open it from the flight's actions menu, or from Flight replays in Passport) plays back on a scrubbable timeline. The plane moves along the path it flew, with an altitude and ground-speed profile (Swift Charts, with an Audio Graph for VoiceOver) marking takeoff, top of climb, top of descent and landing, and the replay can be shared as an image. Under Reduce Motion the plane jumps to each point instead of gliding.
- Hazard layer on the flight map: SIGMET and G-AIRMET areas near the route and recent pilot reports beside it, from the same Aviation Weather Center data as the turbulence card, from 30 hours before takeoff until landing. Severity shows as words, a three-bar mark and the outline's dash pattern and width, not colour alone; a legend explains each shape, and its own opacity slider keeps the route readable.
- An independent landing estimate from the plane's own distance and ground speed, shown under the arrival forecast. When it and the schedule feed are more than 10 minutes apart, Contrail says "Sources disagree" and which one is newer.
- Holding, go-arounds and slow stretches near the arrival, read from the recorded track: a full circle of turning near the destination (or, with sparse fixes, a long way flown without getting closer), a climb of 1,000 ft or more after a low approach, and long stretches well below cruise speed above 10,000 ft. The arrival forecast explains them in plain words, moves the landing estimate when the airline hasn't caught up, and an optional alert says so once.
- Schedule watch: flights 3 to 120 days out are checked every 12 to 24 hours (with your own data key) against the schedule first saved. A retime of 15 minutes or more, a new number, a new airport or a cancellation gets one alert and a "Your flight changed" card with before and after, plus what the US DOT refund rule and EU261 or UK261 may offer, worded as "may".
- Altitude, speed and time remaining; aircraft type, registration, age and seats.
- On-time history for the same flight over the past week, plus your own record on the route (flights, on time, average and worst delay).
- Window side: which side of the cabin gets the sun, when you'll see sunrise or sunset, and whether your seat is on the sunny side.
- Works offline from the last saved data.
- Optional, self-hosted: end-to-end encrypted sync between your iPhone and iPad, scheduled server flight checks, a forwarding address for booking emails and live web pages that let anyone follow one of your flights in a browser (encrypted end to end, the key stays in the link), all on your own free Cloudflare Workers account ([backend/README.md](backend/README.md)).
- Live page for family: any browser shows a map with the plane's live position and the path it has flown, the status, gates and baggage belt, delays, a countdown and a landing estimate worked out from the plane's speed and distance. It updates by itself; between the app's updates the plane moves on at its last speed and is marked "Estimated". The map is drawn from a public-domain coastline your own server sends, never from map tiles, so no other site learns who is following which flight. In the app, the sheet shows what the page shows right now, when it was last sent, a "Send update now" button and a QR code for someone next to you.

**Predictions & alerts**
- Where's my plane: tracks the inbound aircraft up to 25 hours ahead and warns when it is running late. Your plane's day lists its earlier flights and says whether it is losing or making up time.
- Weather outlook: the airport's official forecast (TAF) read into plain language and a timeline for the next 30 hours, around your departure and landing. Fog, thunderstorms, snow, low cloud and strong wind feed the delay forecast.
- Delay forecast with a probability breakdown (on time / 15–29 / 30–59 / 60+ / cancelled) and plain-language reasons: late inbound, FAA programs, weather, airport-wide delays, route history.
- Likely gate before it's announced, from recent history.
- Alerts for delays, gate and terminal changes, check-in, boarding, departure, takeoff, landing, arrival, baggage belt, aircraft swaps, connection risk, when to leave and friends' flights, each switchable. Each flight can be set to all alerts, urgent only or muted. Crew mode for pilots and cabin crew.
- When to leave: live drive or transit time plus your own airport buffer, with a heads-up 20 minutes before it's time to go.
- Every change is kept in the flight's alert history.
- Gate changes, delays and boarding are Time Sensitive, so they get through Focus; routine updates stay quiet. Repeats are merged instead of stacked.
- Alerts have actions: "Show gate" opens the flight with the map zoomed to the new gate, and "Mute" silences one flight without touching the rest.

**Your rights**
- When a flight is cancelled or 2 hours or more late, a "Your rights" card shows what the airline may owe you under each set of rules that covers the trip: India's DGCA rules for domestic flights, EU261, UK261 and the US DOT refund rule. Amounts are "up to", notice periods and flight length are taken into account, and the card can share a claim summary without your seat or booking code.

**Connections**
- Connection assistant: minimum connection time, passport control, customs and bag recheck (US/Canada), transfer security, terminal and airport changes, with a relaxed / normal / tight / risky rating.
- Airport guide: for the departure, connection and arrival airports of a flight, your terminal and gate, the walk to it (from security, or from the gate you land at on a connection, using the gates' positions), and the nearest lounges, food, pharmacies, phone charging and prayer or quiet rooms, on a card and a full page with a small map. Places come from OpenStreetMap, looked up in the week before the flight, at most once per airport per day and kept for a week; the guide says plainly when OpenStreetMap has nothing mapped at an airport.

**Airports**
- 5,400+ airports (every large and medium airport with an IATA code, plus smaller ones with scheduled flights): local time, day or night, FAA ground stops and delay programs, METAR/TAF weather with plain-language concerns, median delays and a disruption index, live departures and arrivals board with an at-a-glance summary (late flights by hour, busiest airlines, most delayed routes), a 30-hour weather outlook, favorites.

**Passport & social**
- Lifetime and per-year stats: flights, distance, hours, airports, countries, airlines, aircraft, routes, records, on-time rate, CO₂, night flights.
- Route heat map, natural-language search ("delayed flights to Tokyo in 2024"), Year in Review cards with image sharing.
- Friends: share a flight link (no seat or booking code). Whoever opens it gets the flight with alerts and a pickup plan. No accounts needed.
- Jet-lag tips for long time-zone changes.
- Passport story: a full-screen, tap-through recap of your year (distance, hours, top routes, longest flight, most delayed flight, new airports and countries, on-time rate) with a pause button, and a share card for each slide. The last card is the whole year on one shareable image: flights, distance, hours, airports, countries, on-time rate, longest and most delayed flights, top three routes and what was new (airports, countries, airlines).

**Import / export**
- CSV import from other flight logs (myFlightradar24, OpenFlights and similar), CSV export, add flights to your calendar.
- On-device reading (iOS 26 with Apple Intelligence): when a pasted email or a shared PDF trips up the built-in rules, Apple's on-device model suggests the missing flights, airports or dates. Every suggestion is checked against the airport list and marked as suggested, and nothing is added until you tap Add. Other phones keep the rule-based import.

**Platforms**
- Live Activities and Dynamic Island (countdown to departure or landing, gate, belt).
- Home Screen, Lock Screen and StandBy widgets, with a refresh button on the medium widget and Smart Stack ranking around boarding and in the air. Edit the "Next flight" widget to follow your next flight, one flight you pick, or a friend's next flight.
- Trip widgets: Today's trip (every leg of the day with gates and the time to the next step), a trip countdown, and your latest Contrail Print. Both trip widgets also come in Lock Screen sizes (circular, rectangular and inline).
- A "Next flight" control for Control Center, the Lock Screen and the Action button (iOS 18) that shows the gate or time and opens the flight.
- A Focus filter that hides friends' flights or silences their alerts while a Focus is on. A Travel Focus can show only today's flights, start the next flight's Live Activity and keep alerts to urgent ones; a Sleep Focus can hold the morning-of brief until you wake up.
- Arrival phrasebook (iOS 18): six phrases for the first hour in another country (baggage claim, a taxi to your hotel, the train into town, a connection, a missing bag, thank you), translated on the iPhone into the arrival country's main language and shown full screen to hand to someone. Long-press your flight notes to translate a pasted airline message.
- Apple Watch app with a gate tile, countdown and double-tap to open the next flight (watchOS 11), plus your connection's risk, time to spare and gate-to-gate walk, and what the airline may owe you when a flight is cancelled or badly delayed. The complication rises in the Smart Stack from 3 hours before departure, and to the top when a gate moves, a connection is tight or you have passenger rights.
- Siri and Shortcuts ("What's my next flight", "When does my flight land", "What's my gate", "Is my flight on time", "Track flight", "When should I leave", "Refresh my flights"), with spoken answers in plain words and a card under each answer showing the flight, its status and the gate or landing time you asked about, plus Spotlight search and Siri suggestions for the flight you're about to take. "Track flight" asks for the number, looks it up and adds it.
- Handoff: the flight open on your iPhone shows up on your iPad or Mac, and the other way round. AirDrop a flight to a friend and it opens as "Follow this flight".
- Calendar events for each flight (and an all-day event for a multi-leg trip) with the terminal as the place, directions to the right terminal in Apple Maps, and the weather forecast for when you land (Open-Meteo, no key needed).

**Accuracy you can check**
- Every gate, time, terminal, belt and position shows where it came from and when it was last confirmed ("as of 9:42 · AeroDataBox"). Tap it to see every field's source.
- Gates are normalised ("A36" and "36" are the same gate), a gate that flips and flips back doesn't alert twice, and several changes arrive as one notification.
- Codeshares: your flight number stays yours, the operating flight is tracked, and a cancellation counts only when the operating flight confirms it.
- Impossible updates (arrival before departure, a schedule jumping to another day) are rejected and noted.
- Over the ocean, the plane is dead-reckoned from its last ADS-B fix and clearly marked "Estimated".
- Diversions are detected and shown on the map.
- A forecast track record shows how close Contrail's delay forecasts were on your own flights.
- "Gate not published yet" instead of blanks; predicted values are always labelled.

**Light on battery and data**
- Repeated requests are answered from a small in-memory cache, identical requests in flight share one round trip, public feeds are revalidated with ETag / Last-Modified, and a source that answers "too many requests" or a server error is left alone for a while (30 s, doubling to 15 minutes).
- A refresh saves once, writes off the main thread, and only reloads widgets, Spotlight and the watch when what they show changed. Background refresh asks to wake every 10 minutes on travel day and up to every 6 hours when nothing is coming up.

**More**
- Tail-number alerts that note planes you've flown before; per-flight travel reason (Crew mode mutes passenger-only alerts); morning-of summary; favorite-airport disruption alerts.
- When to leave with your own airport routine (parking, bag drop, security, lounge, walk) and public-holiday warnings.
- Arrival forecast with taxi times; nearby traffic on the map; airport status map.
- Passport: monthly charts, long layovers, travel reasons, aircraft report, shareable stickers, 2D/3D map.
- Friends: alert level per person, reordering, shared air time, runway regulars podium, friends' connections.
- Import from myFlightradar24, OpenFlights, App in the Air, FlightMemory, Logmyflight and JetLovers CSVs, and from TripIt or airline calendar feeds. A Shortcut can send an email's text to Contrail.
- Apple Watch complications and Smart Stack, CarPlay Live Activity (iOS 26), iPad layout, Mac and Vision Pro (Designed for iPad), alternate icons.
- A short first-run tour and in-context tips (gate badge, panel drag) that show once and then stay out of the way.
- VoiceOver summaries everywhere, Dynamic Type layouts, status never shown by colour alone.
- English, Spanish, French, German, Japanese, Hindi and Simplified Chinese.

## Design and motion

- **Map-first app.** On iPhone a full-screen map sits behind everything and draws what the current section is about. Each section lives in a draggable sheet (peek or full) under a floating glass tab bar for My Flights, Friends and Passport, with a separate search button for adding flights. Settings opens from the profile button. On iPad and Mac a sidebar holds the sections and My Flights shows the list and the open flight side by side, in any orientation, Split View or Stage Manager size, with Command-N, Command-F and Command-R, pointer highlights and long-press menus on every flight row.
- **Night Sector palette.** Hero cards use deep gradients built from the navigation-display colours: teal-night logbook, ember delays, magenta-dusk aircraft, a light dawn card. Every hero card has a share button that saves it as an image.
- **Flight rows that read at a glance.** A large countdown ("2 DAYS") leads each row, then the airline's code tile, the city pair and both local times. Delay, gate and forecast lines appear only when they matter. A slim connection-check row sits between connecting legs.
- **Passport.** Logbook, minutes lost to delays, most flown aircraft (with an original airliner drawing) and top routes and countries, then past flights sortable by date, origin, destination, airline or aircraft. All flight, delay and aircraft stats each get their own page.
- **One search to add a flight.** Type an airline, an airport or a flight number. Your most used airlines and airports are one tap away; scanning, pasting, calendar import and manual entry sit under More.
- Airlines are shown as their two-letter code on a colour tile, never as a logo; logos belong to the airlines.
- **Map-first flight detail.** The map fills the screen. A draggable panel snaps between summary, half and full, and its cards are ordered by what matters in the current phase. On iPad it becomes a sidebar. VoiceOver can step the panel without dragging.
- **Gate badge.** A solid high-contrast tile (over 17:1) with the terminal, a ring and pulse after a real gate move, and a tap that zooms the map to the gate using OpenStreetMap gate data.
- **Smooth plane.** The plane moves at 15 Hz on screen, blends position corrections over 2.5 s and turns along the shortest angle. Follow-plane and heading-up camera modes; any pan hands control back.
- **Live Activity.** A progress ring and route track that keep advancing between updates, a drawn flight path and a gate tile. It ends shortly after landing instead of lingering.
- **Delay map.** Airports coloured and marked by delay level, each with its source and age. No data is shown as unknown, never as normal.
- **Liquid Glass** on floating controls (iOS 26), with thin-material and opaque fallbacks for older systems and Reduce Transparency. Every animation has a Reduce Motion path.

## Tests

`ContrailTests` covers geodesy, gate normalisation, sanity checks, merge rules, codeshares, diversions, DST, dead-reckoning, boarding-pass parsing, notification policy, gate lookup, panel layout, airport delays, passport story, the forecast ledger and passenger rights. Run with ⌘U in Xcode.

`ContrailUITests` drives the app the way a person would, on demo data from the debug launch arguments in `Contrail/App/ScreenshotScenario.swift` (`-contrail.uitest 1 -contrail.uitest.reset YES` starts from a clean install): the welcome and demo trip, every card on a flight's details, adding a flight by number and from pasted text, Airports, Passport, Friends, each Settings page, the share sheet, the largest text size and, on iPad, the split view. CI runs them after the unit tests, on an iPhone and an iPad simulator.

## Screenshots

GitHub Actions also builds the app for an iPhone simulator, opens the main screens with demo data and saves them as the `contrail-screens` artifact on each run (`tools/screenshots.sh`). The launch arguments it uses (`ScreenshotScenario`) only work in Debug builds.

## Run it

Requirements: Xcode 26+ to build (the app uses iOS 26 APIs behind availability checks), iOS 17+ to run. GitHub Actions builds it and runs `ContrailTests` and `ContrailUITests` on simulators for pull requests that are ready for review.

1. Open `Contrail.xcodeproj`.
2. Edit `Config/Base.xcconfig`: set `BUNDLE_PREFIX` to something unique (e.g. `com.yourname`) and set `DEVELOPMENT_TEAM`, or pick a team in Signing & Capabilities.
3. Choose an iPhone simulator or device and press Run.

Demo mode works with no key. For live data, get a free AeroDataBox key on RapidAPI and paste it in Settings > Flight data.

**Windows:** there is no iPhone simulator for Windows, but you can build in WSL with xtool and install on a real iPhone. See [WINDOWS.md](WINDOWS.md).

**Apple Watch:** install the watchOS platform in Xcode > Settings > Components, run `python3 tools/gen_xcodeproj.py --with-watch`, then reopen the project. (The watch app is not embedded by default so the iOS app builds without the watchOS platform.) `project.yml` is an XcodeGen alternative.

**No paid developer account?** See [INSTALL.md](INSTALL.md) for installing on your iPhone with a free Apple ID, from Windows or from a friend's Mac, and what a free account can't do. In short: run `python3 tools/gen_xcodeproj.py --free-apple-id` before opening the project.

## Data sources & credits

Every external service the app, widgets, watch app and server call, with its terms, rate limits and what a public or paid release needs, is in [docs/DATA-SOURCES.md](docs/DATA-SOURCES.md). In short:

- [AeroDataBox](https://aerodatabox.com) via RapidAPI, with your own key: schedules, status, gates, aircraft, photos and airport delays. Free plans must show a visible credit with a link, so "Data by AeroDataBox" sits under the flight header, the gates and aircraft cards and the airport delay figures. Aircraft photos belong to their photographers, named under each photo.
- [adsb.fi](https://adsb.fi) open data, asked first for live positions (community receivers; personal, non-commercial use only, credited with a link as its terms ask). API: https://github.com/adsbfi/opendata
- [adsb.lol](https://adsb.lol), asked second (same format; off by default because it states no terms for this use).
- [OpenSky Network](https://opensky-network.org), the last fallback for positions and the traffic layer (non-profit research and education terms).
- [adsbdb](https://www.adsbdb.com): the aircraft (maker, model, owner) of planes in What's that plane?, by transponder address (switch off under Settings > Plane details). Routes by callsign aren't looked up: the route data behind adsbdb may not be used in Contrail.
- [Open-Meteo](https://open-meteo.com) forecasts at the arrival airport (CC BY 4.0), credited "Weather data by Open-Meteo.com" with a link beside each forecast.
- [Nager.Date](https://github.com/nager/Nager.Date) public holidays.
- NOAA [Aviation Weather Center](https://aviationweather.gov) (METAR, TAF, hazards), [FAA NAS Status](https://nasstatus.faa.gov) and the FAA NOTAM API (your own free keys): US government.
- OpenStreetMap via the Overpass API (© OpenStreetMap contributors, [ODbL](https://www.openstreetmap.org/copyright)): gate positions (one request per airport, kept for 30 days) and the airport guide's places and terminal buildings (at most once per airport per day, kept for a week), both from overpass.private.coffee. Credited with a link wherever the data shows: the guide, the gate on the flight map and the walk between gates.
- Airports from [OurAirports](https://ourairports.com/data/) (public domain). Time zones and city names kept from the earlier OpenFlights list are under the [Open Database License](https://opendatacommons.org/licenses/odbl/1-0/) (ODbL); time zones for newer airports from the `timezonefinder` Python package (MIT, boundaries from timezone-boundary-builder, ODbL).
- The live page's coastline: [Natural Earth](https://www.naturalearthdata.com) 1:50m land (public domain), simplified.
- Maps by Apple (MapKit).

### Airport data licence

`Contrail/Resources/airports.json` (and `backend/src/airports.ts`, generated from it) holds fields from the OpenFlights airport database, so that file is offered under the [Open Database License (ODbL) 1.0](https://opendatacommons.org/licenses/odbl/1-0/), with its contents under the Database Contents License, whatever [LICENSE](LICENSE) says about the rest of the repository. Contents © OpenFlights contributors and OurAirports (public domain). The rest of Contrail is not affected.

## The web app

[`web/`](web/README.md) is Contrail in the browser: your flights and their map, the sky view, Passport and the flight feed, in Safari, Chrome, Edge and Firefox on phones and computers. It shares the feed account, the synced flights and the plan with the phone app.

## Updating the airport list

`Contrail/Resources/airports.json` is generated. To refresh it from the latest OurAirports data:

```
pip install timezonefinder
python3 tools/update_airports.py
```

The script downloads `airports.csv` and `countries.csv`, keeps airports with an IATA code that are large or medium (or smaller with scheduled service), drops closed ones, and writes the same short-key JSON the app reads, large airports first and then by IATA code, so the same input always gives the same file. It merges with the current file: existing time zones, city names and country names are kept (the app compares country names, for example for EU261), new airports get their time zone from their coordinates, offline. `--airports-csv` and `--countries-csv` take local copies; `python3 tools/update_airports.py --help` lists every rule. Run the unit tests afterwards: `AirportDataTests` checks codes, coordinates and time zones.

## Honest limits

- No server needed: alerts come from background refresh plus local notifications. iOS decides the timing (usually 15-60 minutes), so they are not instant push. The optional self-hosted server in [`backend/`](backend/README.md) checks flights on a schedule so every device reads one fresh copy, but it still isn't instant push (that needs Apple's push service and a paid developer account).
- Delay forecasts are heuristic models built on public signals, not guarantees.
- CarPlay shows Contrail through its Live Activity (iOS 26); there is no separate CarPlay app.
- Mac and Vision Pro run the iPad app (Designed for iPad). Any computer or phone with a browser can use the [web app](web/README.md).
- Translations were machine-assisted; native-speaker review welcome.
- Gate zoom only works where OpenStreetMap has the airport's gates mapped with gate numbers.
- Schedule watch looks the flight up by number and date: a flight renumbered under a different number, or moved to another day, shows up as not found rather than as a change. Notice is measured from when Contrail saw the change; the airline may have told you sooner.
- Holding and go-around detection needs fixes every minute or so near the arrival, which mostly means the app is open; background refresh is too infrequent to see a hold.
- The airport guide is only as good as OpenStreetMap at that airport: many terminals have few places mapped, few say whether a place is before or after security, and checkpoints are rarely mapped, so the walk from security starts at the middle of the terminal.

## Privacy

Everything stays on your device. Shared links strip seat and PNR. If you deploy the optional sync server to your own Cloudflare account, flights and settings are encrypted on the device first; the server stores only ciphertext and sees flight numbers and dates only for the flights you ask it to check. A live page is encrypted the same way, with the key in the link's #fragment, which never reaches the server.

## Licence

Contrail is source-available, not open source. You may copy it, change it, build it and share it for non-commercial
purposes under the [PolyForm Noncommercial License 1.0.0](LICENSE): personal use, study, hobby projects, and use by
charities, schools, public research bodies and government. Any commercial use, such as selling it, putting it behind a
paid plan or using it in a business, needs written permission from the copyright holder. To build your own copy, see
[docs/BUILD-YOUR-OWN.md](docs/BUILD-YOUR-OWN.md).

Some files keep their own licence: the airport data (ODbL, below) and the parts that follow OSIRIS (MIT, see
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)). [LICENSE](LICENSE) lists them by name. The licence covers the code
only, not the data of the services it connects to ([docs/DATA-SOURCES.md](docs/DATA-SOURCES.md)).

## Name and icon

The licence doesn't cover the name **Contrail** or its icons. If you share or publish your own copy, give it your own
name and icon, so that nobody mistakes it for this app.
