# Contrail design and motion

Contrail's look comes from an airliner's navigation display: the active route in FMS magenta, live data in cyan, cautions in amber and red, quiet everything else. The goal of the motion system is that nothing jumps: every change of state (a phase, a gate, a delay, a screen) moves in a way that explains what changed.

Original work. Don't copy names, wording, icons, colours, artwork or animations from other flight apps; borrow only general platform patterns (a map with a draggable sheet over it, as in Apple Maps and Find My, is one of them).

## App shell (iPhone)

- **Map first.** A full-screen map sits behind everything and draws whatever the current section is about: upcoming routes on My Flights, friends' flights on Friends, every route flown on Passport.
- **Sheet over the map.** Each section lives in a draggable sheet with two stops: peek (map on top half) and full. Only the grabber and header drag it; the content scrolls normally. VoiceOver gets "Expand" and "Show map" actions.
- **Floating tab bar.** A glass capsule with My Flights, Friends and Passport, and a separate round search button that opens Add Flight. Settings opens from the profile button in each sheet header; airports are browsed from search.
- **iPad** keeps the sidebar split view.

## App shell (iPad, Split View, Stage Manager, Mac)

The choices live in `AdaptiveLayout` (pure and unit-tested); the views only measure their width and size class.

- **Which shell.** Compact width (iPhone, Slide Over, the narrow side of Split View) gets the map-first shell above. Regular width gets a sidebar of sections; a regular window narrower than 600 points (a small Mac window) still gets the shell.
- **List beside the flight.** My Flights is three columns: sections, the flights list, and the open flight with its map. Tapping a row opens the flight beside the list instead of pushing it; the open row carries a soft magenta tint. With nothing chosen, the featured flight (the one the Next up card shows) opens. Flights opened from alerts, links or Spotlight open there too, not in a sheet.
- **Sidebar.** On My Flights the sections sidebar steps aside (its button brings it back) unless the window has room for all three columns with the flight's details down the side; other sections leave it to the system.
- **Flight details.** Down the leading side (380 points) when the flight's own column is at least 700 points wide and regular; otherwise the iPhone's bottom panel, so a narrow portrait column still works.
- **Reading width.** Passport, Friends, Settings and the airport and friend screens stop at 720 points and centre on wide windows.
- **Keyboard and pointer.** Command-N adds a flight, Command-F finds in your flights (opens search in the iPhone shell), Command-R refreshes everything; they show in the Command-hold overlay and the Mac menu bar. Rows highlight under the pointer, and every flight row (past ones too) has the long-press menu: share, copy number, open either airport in Maps, add to Calendar, delete. The split view's list also has a refresh button, since pull to refresh is awkward with a pointer.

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
| `stagger(i)` | `smooth.delay(0.04 * i)`, capped at 8 | lists and bar groups appearing |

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

## Rules

- iOS 17 is the floor. Anything newer goes behind `if #available(iOS 18.0, *)`, wrapped in a small `ViewModifier` so call sites stay clean.
- Animations come from state changes. No `onAppear` timers that fight the data.
- One looping effect per screen at most.
- Never animate layout while the user is scrolling. Use `transaction` to disable animation for data refreshes that only change text.
