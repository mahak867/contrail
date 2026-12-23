import WidgetKit
import SwiftUI
import ActivityKit

/// WidgetBundleBuilder has no `if #available ... else`, so each OS gets its own bundle and `main` picks one.
/// iOS 18 adds supplemental activity families (Apple Watch Smart Stack, CarPlay on iOS 26) and controls; iOS 26 adds
/// the wake-up alarm's Lock Screen presentation (AlarmKit).
@main
struct ContrailWidgetsMain {
    static func main() {
        if #available(iOS 26.0, *) {
            ContrailWidgetBundle26.main()
        } else if #available(iOS 18.0, *) {
            ContrailWidgetBundle18.main()
        } else {
            ContrailWidgetBundle.main()
        }
    }
}

struct ContrailWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextFlightWidget()
        FlightLiveActivity()
        DesktopWidget()
        ContrailTripWidgets().body
    }
}

/// Today's trip, the trip countdown and the latest print, in every OS's bundle. A bundle takes at most ten widgets,
/// so they come in as a group of their own.
struct ContrailTripWidgets: WidgetBundle {
    var body: some Widget {
        TodaysTripWidget()
        TripCountdownWidget()
        LatestPrintWidget()
    }
}

@available(iOS 18.0, *)
struct ContrailWidgetBundle18: WidgetBundle {
    var body: some Widget {
        NextFlightWidget()
        FlightLiveActivitySmartStack()
        NextFlightControl()
        ShowGateControl()
        RefreshFlightsControl()
        LiveActivityControl()
        DesktopWidget()
        ContrailTripWidgets().body
    }
}

@available(iOS 26.0, *)
struct ContrailWidgetBundle26: WidgetBundle {
    var body: some Widget {
        NextFlightWidget()
        FlightLiveActivitySmartStack()
        NextFlightControl()
        ShowGateControl()
        RefreshFlightsControl()
        LiveActivityControl()
        WakeAlarmLiveActivity()
        DesktopWidget()
        ContrailTripWidgets().body
    }
}

// MARK: - Palette (widgets can't see the app target's Theme)

enum WTheme {
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)
    static let ok = Color(red: 0.24, green: 0.81, blue: 0.56)
    static let warn = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let bad = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let bg = Color(red: 0.03, green: 0.04, blue: 0.07)

    static func color(_ ph: FlightPhase, delay: Int) -> Color {
        switch ph {
        case .cancelled, .diverted: return bad
        case .enRoute, .taxiOut, .landed: return sky
        case .boarding, .gateClosed: return route
        default: return delay >= 15 ? warn : ok
        }
    }
}

// MARK: - Next flight widget

struct FlightEntry: TimelineEntry {
    let date: Date
    let flight: Flight?
    /// Smart Stack ranking, so the widget rotates to the top around boarding and while in the air.
    var relevance: TimelineEntryRelevance? = nil
    /// What the widget says when there is no flight to show (depends on what it was set to follow).
    var emptyText: String? = nil
    /// A second line under it on the Home Screen: what to do next, when there is something to do.
    var emptyHint: String? = nil
}

/// Nothing to show: on the Home Screen a calm card in the widget's own colours with what to do next; on the Lock Screen
/// one short line. The text is white on the widget's dark fill in light and dark appearance alike.
struct NextFlightEmptyView: View {
    var text: String
    var hint: String?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            switch family {
            case .accessoryInline:
                Label(text, systemImage: "airplane")
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: "airplane").font(.title3).widgetAccentable()
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 2) {
                    Image(systemName: "airplane").font(.headline).widgetAccentable()
                    Text(text).font(.caption).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                home
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Contrail. \(text)"))
    }

    private var home: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "airplane.departure")
                .font(.title3.weight(.semibold))
                .foregroundStyle(WTheme.route)
                .widgetAccentable()
            Spacer(minLength: 0)
            Text(text)
                .font(.headline)
                .lineLimit(3).minimumScaleFactor(0.8)
            if let hint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .foregroundStyle(.white)
    }
}

/// systemSmall and systemMedium also appear in StandBy (iPhone on its side, charging). StandBy removes the
/// container background in Night mode and scales the widget up, so the layout keeps the default content margins,
/// uses `.containerBackground(for: .widget)` for the fill and `.widgetAccentable()` on the key text.
/// Touch and hold › Edit Widget picks what it follows: your next flight (the default), one flight, or a friend's next
/// flight (`FlightWidgetIntent`). The kind is unchanged, so widgets already on a Home Screen keep working as "next".
struct NextFlightWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "NextFlight", intent: FlightWidgetIntent.self, provider: ConfigurableFlightTimeline()) { entry in
            NextFlightView(entry: entry)
                .containerBackground(for: .widget) { WTheme.bg }
                .widgetURL(entry.flight.map { URL(string: "contrail://open?id=\($0.id.uuidString)")! })
        }
        .configurationDisplayName("Next flight")
        .description("Your next flight, one you pick or a friend's: gate, times, delay and progress.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NextFlightView: View {
    @Environment(\.widgetFamily) var family
    /// False in StandBy (and wherever the system removes the background): the layout then drops the small print and
    /// lets the countdown and gate fill the space, since StandBy is read from across a room.
    @Environment(\.showsWidgetContainerBackground) var showsBackground
    /// Accented on a tinted or clear Home Screen (and in StandBy's red Night mode): colours are replaced by the tint, so
    /// status words stay in the accent group and the progress track gets stronger.
    @Environment(\.widgetRenderingMode) var renderingMode
    var entry: FlightEntry

    var body: some View {
        if let f = entry.flight {
            Group {
                switch family {
                case .accessoryInline: inline(f)
                case .accessoryCircular: circular(f)
                case .accessoryRectangular: rectangular(f)
                case .systemMedium: medium(f)
                default: small(f)
                }
            }
            // One spoken sentence per widget, with a live countdown, instead of the pieces one by one.
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(f))
            // The refresh button sits outside that sentence so VoiceOver can still reach it.
            .overlay(alignment: .bottomTrailing) {
                if family == .systemMedium { WidgetRefreshButton() }
            }
        } else {
            NextFlightEmptyView(text: entry.emptyText ?? String(localized: "No upcoming flights"), hint: entry.emptyHint)
        }
    }

    /// "BA 117 to New York. 25 minutes late, was 9:10 AM. Departs in 42 minutes from gate B32." The countdown stays live.
    func spoken(_ f: Flight) -> Text {
        let s = spokenStatus(f)
        let k = keyTime(f)
        let ph = FlightClock.phase(f, at: now)
        var t = Text("\(f.number) to \(f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city). \(s). ")
        if k.date > now {
            t = t + (k.lands ? Text("Lands in ") : Text("Departs in ")) + Text(k.date, style: .relative)
        } else {
            t = t + Text("\(k.label) at \(Fmt.time(k.date, tz: f.arrival.airport.timeZone)) local")
        }
        if !ph.hasDeparted, let g = f.departure.gate { t = t + Text(" from gate \(g)") }
        else if ph.isFinished, let b = f.arrival.baggageBelt { t = t + Text(". Bags on belt \(b)") }
        return t + Text(".")
    }

    var now: Date { entry.date }

    /// `status` for VoiceOver: the delay in words ("25 minutes late", not "25m late") and, when the time moved, the
    /// old time the widget no longer shows.
    func spokenStatus(_ f: Flight) -> String {
        let ph = FlightClock.phase(f, at: now)
        let e = ph.hasDeparted ? f.arrival : f.departure
        let d = e.delayMinutes
        let shift = Fmt.spokenShift(scheduled: e.scheduled, best: e.best, tz: e.airport.timeZone)
        switch ph {
        case .scheduled, .checkIn: return d >= 5 ? (shift ?? Fmt.spokenDelay(d)) : String(localized: "On time")
        case .arrived: return d >= 5 ? String(localized: "Arrived \(Fmt.spokenDelay(d))") : String(localized: "Arrived")
        case .cancelled, .diverted: return ph.label
        default: return shift.map { "\(ph.label), \($0)" } ?? ph.label
        }
    }

    func status(_ f: Flight) -> (String, Color) {
        let ph = FlightClock.phase(f, at: now)
        let d = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        let t: String
        switch ph {
        case .scheduled, .checkIn: t = d >= 5 ? Fmt.delay(d) : String(localized: "On time")
        case .arrived: t = d >= 5 ? String(localized: "Arrived \(Fmt.delay(d))") : String(localized: "Arrived")
        default: t = ph.label
        }
        return (t, WTheme.color(ph, delay: d))
    }

    func keyTime(_ f: Flight) -> (label: String, date: Date, lands: Bool) {
        let ph = FlightClock.phase(f, at: now)
        if !ph.hasDeparted { return (String(localized: "Departs"), f.departure.best, false) }
        if !ph.isFinished { return (String(localized: "Lands"), FlightClock.landing(f), true) }
        return (String(localized: "Arrived"), f.arrival.best, false)
    }

    func small(_ f: Flight) -> some View {
        let (s, c) = status(f)
        let k = keyTime(f)
        let ph = FlightClock.phase(f, at: now)
        let standBy = !showsBackground
        return VStack(alignment: .leading, spacing: standBy ? 4 : 6) {
            HStack {
                Text(f.number).font(.caption.weight(.bold))
                Spacer()
                Image(systemName: ph.hasDeparted ? "airplane" : "airplane.departure").foregroundStyle(WTheme.route)
            }
            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.title3.weight(.bold)).minimumScaleFactor(0.7)
                .widgetAccentable()
            if !standBy {
                Text(s).font(.caption.weight(.semibold)).foregroundStyle(c)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 0)
            Text(k.label).font(.caption2).foregroundStyle(standBy ? c : .secondary)
            if k.date > now {
                Text(k.date, style: .relative).font((standBy ? Font.title2 : .headline).monospacedDigit().weight(standBy ? .bold : .semibold))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.6).lineLimit(1)
                    .widgetAccentable()
            } else {
                Text(Fmt.time(k.date, tz: f.arrival.airport.timeZone)).font(.headline.monospacedDigit())
            }
            if let g = f.departure.gate, !ph.hasDeparted {
                Text("Gate \(g)").font((standBy ? Font.headline : .caption2).weight(.semibold)).foregroundStyle(WTheme.sky)
                    .contentTransition(.numericText())
            }
        }
        .foregroundStyle(.white)
    }

    func medium(_ f: Flight) -> some View {
        let (s, c) = status(f)
        let p = FlightClock.gateProgress(f, at: now)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(f.number) · \(f.airlineName)").font(.caption.weight(.semibold)).lineLimit(1)
                Spacer()
                Text(s).font(.caption.weight(.semibold)).foregroundStyle(c)
                    .widgetAccentable()
            }
            HStack(alignment: .firstTextBaseline) {
                end(f.departure, label: f.departure.gate.map { String(localized: "Gate \($0)") } ?? f.departure.terminal.map { String(localized: "Terminal \($0)") } ?? "")
                Spacer()
                end(f.arrival, label: f.arrival.baggageBelt.map { String(localized: "Belt \($0)") } ?? f.arrival.gate.map { String(localized: "Gate \($0)") } ?? "", trailing: true)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(renderingMode == .fullColor ? 0.18 : 0.35)).frame(height: 3)
                    Group {
                        Capsule().fill(WTheme.route).frame(width: g.size.width * p, height: 3)
                        Image(systemName: "airplane").font(.caption2).foregroundStyle(WTheme.route)
                            .offset(x: min(max(0, g.size.width * p - 6), g.size.width - 12))
                    }
                    .widgetAccentable()
                }.frame(maxHeight: .infinity)
            }.frame(height: 12)
            let k = keyTime(f)
            HStack {
                Text(k.label).foregroundStyle(.secondary)
                if k.date > now { Text(k.date, style: .relative).monospacedDigit() }
                Spacer()
                Text(Fmt.duration(f.bestDuration)).foregroundStyle(.secondary)
                // Room for the refresh button drawn over this corner.
                Color.clear.frame(width: 24, height: 1)
            }.font(.caption)
        }
        .foregroundStyle(.white)
    }

    func end(_ e: FlightEndpoint, label: String, trailing: Bool = false) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 1) {
            Text(e.airport.code).font(.title2.weight(.bold))
                .widgetAccentable()
            Text(Fmt.time(e.best, tz: e.airport.timeZone)).font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(e.delayMinutes >= 15 ? WTheme.warn : .white)
            Text(label).font(.caption2).foregroundStyle(WTheme.sky)
        }
    }

    func rectangular(_ f: Flight) -> some View {
        let (s, _) = status(f)
        let k = keyTime(f)
        return VStack(alignment: .leading, spacing: 1) {
            Text("\(f.number) \(f.departure.airport.code)→\(f.arrival.airport.code)").font(.headline).widgetAccentable()
            Text(s).font(.caption)
            HStack(spacing: 4) {
                Text(k.label)
                if k.date > now { Text(k.date, style: .relative) } else { Text(Fmt.time(k.date, tz: f.arrival.airport.timeZone)) }
            }.font(.caption)
        }
    }

    func circular(_ f: Flight) -> some View {
        Gauge(value: FlightClock.gateProgress(f, at: now)) {
            Image(systemName: "airplane").accessibilityLabel("Flight progress")
        } currentValueLabel: {
            Text(f.arrival.airport.code).font(.caption2.weight(.bold))
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityValue("\(Int((FlightClock.gateProgress(f, at: now) * 100).rounded())) percent of the way to \(f.arrival.airport.code)")
    }

    func inline(_ f: Flight) -> some View {
        let (s, _) = status(f)
        return Text("✈︎ \(f.number) \(s)")
    }
}

// MARK: - Live Activity and Dynamic Island

typealias FlightState = FlightActivityAttributes.ContentState

/// Contrast (WCAG, against WTheme.bg): white 19:1, sky 11.6:1, warn 11.6:1, bad 7.3:1, route 6.4:1.
/// Dark text on the sky and warn gate tile fills is 11.6:1 (>= 7:1).
///
/// The layout follows the trip in five phases (`ActivityPhaseGroup`): before boarding, boarding, in the air, landed,
/// and cancelled or diverted. The phase is picked from dates when the card is drawn, and the app sets each update's
/// stale date to the next phase boundary, so iOS redraws the card into the next phase on time even when Contrail
/// can't run (no push server is needed). Countdowns and rings are system timers that tick by themselves.
enum FlightActivityUI {
    static func time(_ d: Date, _ tz: String) -> String { Fmt.time(d, tz: TimeZone(identifier: tz) ?? .current) }

    static func range(_ a: Date, _ b: Date) -> ClosedRange<Date> { a <= b ? a...b : b...b }

    static func percent(_ s: FlightState) -> Int { Int((min(max(s.progress, 0), 1) * 100).rounded()) }

    static func url(_ a: FlightActivityAttributes) -> URL? { URL(string: "contrail://open?id=\(a.flightID.uuidString)") }

    /// Window a system-driven ring fills over: the last 3 hours before departure, then takeoff to landing.
    /// nil means "no timer": show a static full or empty ring (taxi out, landed, arrived).
    static func ringWindow(_ s: FlightState) -> ClosedRange<Date>? {
        if !s.phase.hasDeparted { return range(s.departure.addingTimeInterval(-3 * 3600), s.departure) }
        if s.phase == .enRoute { return range(s.takeoff, s.landing) }
        return nil
    }

    /// Window for the flight-path track: airborne time only.
    static func trackWindow(_ s: FlightState) -> ClosedRange<Date>? {
        s.phase == .enRoute ? range(s.takeoff, s.landing) : nil
    }

    static func staticValue(_ s: FlightState) -> Double { s.phase == .taxiOut || !s.phase.hasDeparted ? 0 : 1 }

    /// The colour that says which phase the card is in.
    static func tint(_ g: ActivityPhaseGroup, _ s: FlightState) -> Color {
        switch g {
        case .preBoarding: return s.delayMinutes >= 15 ? WTheme.warn : WTheme.ok
        case .boarding: return WTheme.route
        case .airborne: return WTheme.sky
        case .landed: return WTheme.ok
        case .disrupted: return s.phase == .cancelled ? WTheme.bad : WTheme.warn
        }
    }

    static func symbol(_ g: ActivityPhaseGroup, _ s: FlightState) -> String {
        switch g {
        case .preBoarding: return "airplane.departure"
        case .boarding: return "figure.walk"
        case .airborne: return "airplane"
        case .landed: return "airplane.arrival"
        case .disrupted: return s.phase == .cancelled ? "xmark.octagon.fill" : "arrow.triangle.branch"
        }
    }

    static func disruptedTitle(_ s: FlightState) -> String {
        if s.phase == .cancelled { return String(localized: "Cancelled") }
        return s.divertedTo.map { String(localized: "Diverted to \($0)") } ?? String(localized: "Diverted")
    }

    /// The phase and, when a time moved, the delay in words with the old time: "Boarding, 25 minutes late, was 9:10 AM".
    /// The screen shows "25m late" and a struck-through time, which read badly or not at all.
    static func spokenStatus(_ a: FlightActivityAttributes, _ s: FlightState) -> String {
        let shift = s.phase.hasDeparted
            ? Fmt.spokenShift(scheduled: s.arrivalScheduled, best: s.arrival, tz: TimeZone(identifier: a.toTZ) ?? .current)
            : Fmt.spokenShift(scheduled: s.departureScheduled, best: s.departure, tz: TimeZone(identifier: a.fromTZ) ?? .current)
        guard let shift, s.phase != .cancelled else { return s.phase.label }
        return "\(s.phase.label), \(shift)"
    }

    /// One sentence per phase, with live countdowns in words (a relative date) rather than a clock ("0:42:10").
    static func spoken(_ a: FlightActivityAttributes, _ s: FlightState) -> Text {
        let now = Date()
        let from = a.fromCity.isEmpty ? a.fromCode : a.fromCity, to = a.toCity.isEmpty ? a.toCode : a.toCity
        var t = Text("\(a.number) from \(from) to \(to). ")
        switch s.group(at: now) {
        case .disrupted:
            return t + Text(disruptedTitle(s)) + Text(". ") + Text("Open Contrail to see your options.")
        case .preBoarding, .boarding:
            t = t + Text("\(spokenStatus(a, s)). ")
            t = t + Text(s.gate.map { String(localized: "Gate \($0). ") } ?? String(localized: "Gate not yet assigned. "))
            if s.gateRecentlyChanged { t = t + Text("Gate changed. ") }
            if s.group(at: now) == .boarding, let doors = s.doorsCloseAt, doors > now {
                t = t + Text("Doors close in ") + Text(doors, style: .relative) + Text(". ")
            } else if let leave = s.leaveBy, leave > now {
                t = t + Text("Leave by \(Fmt.time(leave, tz: .current)). ")
            }
            if s.departure > now {
                t = t + Text("Departs in ") + Text(s.departure, style: .relative)
            } else {
                t = t + Text("Departure time \(time(s.departure, a.fromTZ)) local")
            }
        case .airborne:
            t = t + Text("\(spokenStatus(a, s)). ")
            t = t + Text("\(percent(s)) percent of the way. ")
            t = t + Text("Lands at \(time(s.landing, a.toTZ)) local")
            if s.landing > now { t = t + Text(", in ") + Text(s.landing, style: .relative) }
        case .landed:
            t = t + Text("Welcome to \(to). ")
            t = t + Text(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? (s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived")))
        }
        return t
    }

    /// Short label for the ring: what it measures and how far along it is.
    static func ringLabel(_ a: FlightActivityAttributes, _ s: FlightState) -> String {
        if !s.phase.hasDeparted { return String(localized: "Flight \(a.number) to \(a.toCode), counting down to departure") }
        if s.phase.isFinished { return String(localized: "Flight \(a.number) arrived") }
        return String(localized: "Flight \(a.number) to \(a.toCode), \(percent(s)) percent of the way")
    }

    // MARK: Dynamic Island

    static func island(_ ctx: ActivityViewContext<FlightActivityAttributes>) -> DynamicIsland {
        let a = ctx.attributes, s = ctx.state
        let now = Date()
        let g = s.group(at: now)
        let color = FlightActivityUI.tint(g, s)
        return DynamicIsland {
            DynamicIslandExpandedRegion(.leading) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(a.fromCode).font(.title3.weight(.bold))
                    Text(FlightActivityUI.time(s.departure, a.fromTZ)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Departs from \(a.fromCode) at \(FlightActivityUI.time(s.departure, a.fromTZ)) local")
            }
            DynamicIslandExpandedRegion(.trailing) {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(a.toCode).font(.title3.weight(.bold))
                    Text(FlightActivityUI.time(s.arrival, a.toTZ)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Arrives at \(a.toCode) at \(FlightActivityUI.time(s.arrival, a.toTZ)) local")
            }
            DynamicIslandExpandedRegion(.center) {
                VStack(spacing: 2) {
                    Text(a.number).font(.caption.weight(.semibold))
                    HStack(spacing: 3) {
                        Image(systemName: FlightActivityUI.symbol(g, s)).font(.caption2)
                        Text(g == .disrupted ? FlightActivityUI.disruptedTitle(s) : s.headline).lineLimit(1)
                            .contentTransition(.numericText())
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(color)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(a.number). \(FlightActivityUI.spokenStatus(a, s))"))
            }
            DynamicIslandExpandedRegion(.bottom) {
                VStack(spacing: 6) {
                    IslandPhaseRow(attr: a, state: s, group: g)
                        .id(g)
                        .transition(.push(from: .bottom))
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(FlightActivityUI.spoken(a, s))
                    ActivityFreshnessFooter(state: s, stale: ctx.isStale, compact: true)
                }
                .animation(.spring(response: 0.5, dampingFraction: 0.85), value: g)
            }
        } compactLeading: {
            CompactLeading(attr: a, state: s, group: g)
        } compactTrailing: {
            CompactTrailing(state: s, group: g)
        } minimal: {
            Group {
                if g == .disrupted {
                    Image(systemName: FlightActivityUI.symbol(g, s)).foregroundStyle(color)
                } else {
                    FlightRing(state: s, size: 22)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(g == .disrupted ? FlightActivityUI.disruptedTitle(s) : FlightActivityUI.ringLabel(a, s))
        }
        .widgetURL(url(a))
        .keylineTint(color)
    }
}

/// Left of the camera: the ring around the plane, then what you need at a glance in this phase.
struct CompactLeading: View {
    var attr: FlightActivityAttributes
    var state: FlightState
    var group: ActivityPhaseGroup

    var body: some View {
        let a = attr, s = state
        HStack(spacing: 3) {
            if group == .disrupted {
                Image(systemName: FlightActivityUI.symbol(group, s)).foregroundStyle(FlightActivityUI.tint(group, s))
            } else {
                FlightRing(state: s, size: 20)
            }
            Group {
                switch group {
                case .preBoarding, .boarding:
                    Text(s.gate ?? a.fromCode)
                        .foregroundStyle(group == .boarding ? WTheme.route : (s.gateRecentlyChanged ? WTheme.warn : Color.white))
                case .airborne:
                    Text(a.toCode)
                case .landed:
                    Text(s.arrivalGate ?? a.toCode)
                case .disrupted:
                    Text(a.number)
                }
            }
            .font(.caption2.weight(.bold))
            .contentTransition(.numericText())
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: Text {
        let a = attr, s = state
        switch group {
        case .preBoarding, .boarding:
            return Text(s.gate.map { String(localized: "Flight \(a.number), gate \($0)") } ?? String(localized: "Flight \(a.number), from \(a.fromCode)"))
                + Text(s.gateRecentlyChanged ? String(localized: ", gate changed") : "")
        case .disrupted:
            return Text("\(a.number), \(FlightActivityUI.disruptedTitle(s))")
        default:
            return Text(FlightActivityUI.ringLabel(a, s))
        }
    }
}

/// Right of the camera: one live countdown (or the belt once landed).
struct CompactTrailing: View {
    var state: FlightState
    var group: ActivityPhaseGroup

    var body: some View {
        let s = state, now = Date()
        Group {
            switch group {
            case .preBoarding where s.departure > now:
                Text(timerInterval: now...s.departure, countsDown: true)
            case .boarding where (s.doorsCloseAt ?? s.departure) > now:
                Text(timerInterval: now...(s.doorsCloseAt ?? s.departure), countsDown: true).foregroundStyle(WTheme.route)
            case .airborne where s.landing > now:
                Text(timerInterval: now...s.landing, countsDown: true).foregroundStyle(WTheme.sky)
            case .disrupted:
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(FlightActivityUI.tint(group, s))
                    .accessibilityLabel(FlightActivityUI.disruptedTitle(s))
            default:
                Text(s.baggageBelt.map { "B\($0)" } ?? "✓")
                    .foregroundStyle(WTheme.ok)
                    .accessibilityLabel(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? String(localized: "Arrived"))
            }
        }
        .monospacedDigit()
        .frame(maxWidth: 56)
        .contentTransition(.numericText(countsDown: true))
    }
}

/// The expanded island's main row for each phase.
struct IslandPhaseRow: View {
    var attr: FlightActivityAttributes
    var state: FlightState
    var group: ActivityPhaseGroup

    var body: some View {
        let s = state, a = attr, now = Date()
        VStack(spacing: 6) {
            if group == .airborne { FlightPathStrip(state: s, height: 18) }
            HStack {
                switch group {
                case .preBoarding:
                    WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, style: .compact)
                    Spacer()
                    if let b = s.boardingAt, b > now {
                        (Text("Boards in ") + Text(timerInterval: now...b, countsDown: true)).foregroundStyle(WTheme.sky)
                    } else {
                        (Text("Departs ") + Text(s.departure, style: .relative))
                    }
                case .boarding:
                    WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, style: .compact, ringed: true)
                    if let seat = a.seat { Text("Seat \(seat)").foregroundStyle(.secondary) }
                    Spacer()
                    if let d = s.doorsCloseAt, d > now {
                        (Text("Doors close ") + Text(timerInterval: now...d, countsDown: true)).foregroundStyle(WTheme.route)
                    } else {
                        Text("Doors closing").foregroundStyle(WTheme.route)
                    }
                case .airborne:
                    if let g = s.arrivalGate {
                        WGateTile(gate: g, changed: false, style: .compact)
                    } else {
                        Label("In flight", systemImage: "airplane")
                    }
                    Spacer()
                    if s.landing > now {
                        (Text("Lands in ") + Text(timerInterval: now...s.landing, countsDown: true)).foregroundStyle(WTheme.sky)
                    }
                case .landed:
                    Label(a.toCity.isEmpty ? String(localized: "Welcome") : String(localized: "Welcome to \(a.toCity)"), systemImage: "sparkles")
                        .foregroundStyle(WTheme.ok)
                    Spacer()
                    Text(s.baggageBelt.map { String(localized: "Bags: belt \($0)") } ?? s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived"))
                case .disrupted:
                    Label(FlightActivityUI.disruptedTitle(s), systemImage: FlightActivityUI.symbol(group, s))
                        .foregroundStyle(FlightActivityUI.tint(group, s))
                    Spacer()
                    SeeOptionsLink(attr: a, state: s)
                }
            }
            .font(.caption.monospacedDigit())
            .contentTransition(.numericText(countsDown: true))
        }
    }
}

/// "See options" for a cancelled or diverted flight: opens it in Contrail (alternatives, rights).
struct SeeOptionsLink: View {
    var attr: FlightActivityAttributes
    var state: FlightState

    var body: some View {
        if let url = FlightActivityUI.url(attr) {
            Link(destination: url) {
                Text("See options")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(WTheme.bg)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(FlightActivityUI.tint(.disrupted, state), in: Capsule())
            }
        }
    }
}

/// "Checked 9:42" and the refresh button. It turns amber ("Last checked 9:42") once the check is more than
/// 30 minutes old or iOS marked the card stale, so the card never looks live when it isn't.
struct ActivityFreshnessFooter: View {
    var state: FlightState
    var stale: Bool
    var compact = false

    var body: some View {
        let old = stale || state.checkIsOld(at: Date())
        HStack(spacing: 5) {
            Image(systemName: old ? "exclamationmark.arrow.circlepath" : "checkmark.circle")
            if let c = state.checkedAt {
                Text(old ? String(localized: "Last checked \(Fmt.time(c, tz: .current))") : String(localized: "Checked \(Fmt.time(c, tz: .current))"))
                    .contentTransition(.numericText())
            } else {
                Text("Not checked yet")
            }
            Spacer(minLength: 4)
            WidgetRefreshButton(size: compact ? 22 : 26)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(old ? WTheme.warn : Color.white.opacity(0.65))
        .accessibilityElement(children: .contain)
    }
}

struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivityAttributes.self) { ctx in
            LockScreenActivity(attr: ctx.attributes, state: ctx.state, stale: ctx.isStale)
                .activityBackgroundTint(WTheme.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(FlightActivityUI.url(ctx.attributes))
        } dynamicIsland: { ctx in
            FlightActivityUI.island(ctx)
        }
    }
}

/// Same Live Activity, also offered in the `.small` family: Apple Watch Smart Stack (iOS 18 / watchOS 11) and CarPlay (iOS 26).
@available(iOS 18.0, *)
struct FlightLiveActivitySmartStack: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivityAttributes.self) { ctx in
            AdaptiveLockScreenActivity(attr: ctx.attributes, state: ctx.state, stale: ctx.isStale)
                .activityBackgroundTint(WTheme.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(FlightActivityUI.url(ctx.attributes))
        } dynamicIsland: { ctx in
            FlightActivityUI.island(ctx)
        }
        .supplementalActivityFamilies([.small])
    }
}

// MARK: - Building blocks

/// Progress ring that advances by itself: a system-driven `ProgressView(timerInterval:)`, no pushes needed.
/// The empty label closures matter: without them the circular style draws the running timer text in the middle.
struct FlightRing: View {
    var state: FlightState
    var size: CGFloat

    var body: some View {
        ZStack {
            if let w = FlightActivityUI.ringWindow(state) {
                ProgressView(timerInterval: w, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.circular)
            } else {
                ProgressView(value: FlightActivityUI.staticValue(state)).progressViewStyle(.circular)
            }
            Image(systemName: "airplane")
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(WTheme.route)
        }
        .tint(WTheme.sky)
        .frame(width: size, height: size)
    }
}

/// Solid, high-contrast gate tile (dark text on a solid fill, 11.6:1). The warn fill plus the triangle marks a
/// gate that was just assigned or changed, so colour is not the only cue.
struct WGateTile: View {
    enum Style { case large, compact }
    var gate: String?
    var changed: Bool = false
    var style: Style = .large
    /// Boarding: a magenta ring around the tile marks the gate you should be at now.
    var ringed: Bool = false
    /// Another caption than "Gate", such as "Belt" for the baggage belt.
    var title: String? = nil

    private var caption: some View {
        HStack(spacing: 2) {
            if changed { Image(systemName: "exclamationmark.triangle.fill").font(.caption2) }
            Text(title ?? String(localized: "Gate")).font(.caption2.weight(.heavy).smallCaps())
        }
    }

    private var radius: CGFloat { style == .large ? 12 : 8 }

    var body: some View {
        Group {
            switch style {
            case .large:
                VStack(spacing: 0) {
                    caption
                    Text(gate ?? "–").font(.system(.title, design: .rounded, weight: .heavy))
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            case .compact:
                HStack(spacing: 4) {
                    caption
                    Text(gate ?? "–").font(.system(.subheadline, design: .rounded, weight: .heavy))
                        .minimumScaleFactor(0.6).lineLimit(1)
                        .contentTransition(.numericText())
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
            }
        }
        .foregroundStyle(WTheme.bg)
        .background(changed ? WTheme.warn : WTheme.sky, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .padding(ringed ? 3 : 0)
        .overlay {
            if ringed {
                RoundedRectangle(cornerRadius: radius + 3, style: .continuous).strokeBorder(WTheme.route, lineWidth: 2.5)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenLabel)
    }

    private var spokenLabel: String {
        if let title { return gate.map { "\(title) \($0)" } ?? title }
        return gate.map { changed ? String(localized: "Gate \($0), changed") : String(localized: "Gate \($0)") } ?? String(localized: "Gate not yet assigned")
    }
}

/// An arc from `from` to `to` as a quadratic curve bulging upward. `upTo` draws only the first part (0...1 of the curve parameter).
struct FlightArc: Shape {
    var upTo: Double = 1

    static func point(_ t: Double, in r: CGRect) -> CGPoint {
        let c = CGPoint(x: r.midX, y: r.maxY - 2 * r.height)   // control point: the curve peaks at r.minY
        let u = 1 - t
        return CGPoint(x: u * u * r.minX + 2 * u * t * c.x + t * t * r.maxX,
                       y: u * u * r.maxY + 2 * u * t * c.y + t * t * r.maxY)
    }

    /// Direction of travel at `t` in radians (y points down, as in SwiftUI), for rotating the plane glyph.
    static func angle(_ t: Double, in r: CGRect) -> Double {
        let c = CGPoint(x: r.midX, y: r.maxY - 2 * r.height)
        let u = 1 - t
        let dx = 2 * u * (c.x - r.minX) + 2 * t * (r.maxX - c.x)
        let dy = 2 * u * (c.y - r.maxY) + 2 * t * (r.maxY - c.y)
        return atan2(dy, dx)
    }

    func path(in r: CGRect) -> Path {
        var p = Path()
        let end = min(max(upTo, 0), 1)
        let steps = max(1, Int((40 * end).rounded(.up)))
        p.move(to: FlightArc.point(0, in: r))
        for i in 1...steps { p.addLine(to: FlightArc.point(end * Double(i) / Double(steps), in: r)) }
        return p
    }
}

/// Flight path strip: dashed arc, the part flown so far in solid, plane glyph at the progress fraction, and a thin
/// timer-driven track underneath.
///
/// Honest limits: Live Activities cannot run a ticking timeline or custom animations. The plane glyph and the solid
/// arc use `state.progress` from the last push or app update, so they move only when new state arrives. The track bar
/// is a system-driven `ProgressView(timerInterval:)` over takeoff...landing, so it keeps moving by itself, offline,
/// between pushes. When the two disagree slightly, the track bar is the live one.
struct FlightPathStrip: View {
    var state: FlightState
    var height: CGFloat = 22

    var body: some View {
        let p = min(max(state.progress, 0), 1)
        VStack(spacing: 3) {
            GeometryReader { g in
                let r = CGRect(x: 10, y: 0, width: max(g.size.width - 20, 1), height: max(g.size.height - 4, 1))
                ZStack {
                    FlightArc().stroke(.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 4]))
                    FlightArc(upTo: p).stroke(WTheme.route, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    Image(systemName: "airplane")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(WTheme.route)
                        .rotationEffect(.radians(FlightArc.angle(p, in: r)))
                        .position(FlightArc.point(p, in: r))
                }
            }
            .frame(height: height)
            Group {
                if let w = FlightActivityUI.trackWindow(state) {
                    ProgressView(timerInterval: w, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                        .progressViewStyle(.linear)
                } else {
                    ProgressView(value: FlightActivityUI.staticValue(state)).progressViewStyle(.linear)
                }
            }
            .tint(WTheme.sky)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight path")
        .accessibilityValue("\(FlightActivityUI.percent(state)) percent")
    }
}

/// Lock Screen layout: a header, one block per phase, and the "Checked" line with a refresh button. Moving to a new
/// phase pushes the old block up and the new one in (a cross-fade with Reduce Motion).
struct LockScreenActivity: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var attr: FlightActivityAttributes
    var state: FlightState
    var stale: Bool = false

    func t(_ d: Date, _ tz: String) -> String { Fmt.time(d, tz: TimeZone(identifier: tz) ?? .current) }

    var body: some View {
        let s = state, a = attr
        let g = s.group(at: Date())
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 10) {
                header(g)
                Group {
                    switch g {
                    case .preBoarding: preBoarding
                    case .boarding: boarding
                    case .airborne: airborne
                    case .landed: landed
                    case .disrupted: disrupted
                    }
                }
                .id(g)
                .transition(reduceMotion ? .opacity : .asymmetric(insertion: .push(from: .bottom), removal: .push(from: .top)))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(FlightActivityUI.spoken(a, s))
            ActivityFreshnessFooter(state: s, stale: stale)
        }
        .padding(16)
        .foregroundStyle(.white)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.5, dampingFraction: 0.85), value: g)
    }

    private func header(_ g: ActivityPhaseGroup) -> some View {
        let s = state, a = attr
        return HStack(spacing: 6) {
            Text(a.number).font(.subheadline.weight(.bold))
            if let seat = a.seat {
                Text("Seat \(seat)").font(.caption.weight(.semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.white.opacity(0.12), in: Capsule())
            }
            Spacer()
            Label {
                Text(g == .disrupted ? FlightActivityUI.disruptedTitle(s) : s.headline).lineLimit(1)
                    .contentTransition(.numericText())
            } icon: {
                Image(systemName: FlightActivityUI.symbol(g, s))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(FlightActivityUI.tint(g, s))
        }
    }

    /// From and to with their times (and the old time struck through when it moved), the flight path between.
    private func route(stripHeight: CGFloat = 22) -> some View {
        let s = state, a = attr
        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(a.fromCode).font(.title2.weight(.bold))
                Text(t(s.departure, a.fromTZ)).font(.subheadline.monospacedDigit())
                    .contentTransition(.numericText())
                if s.departure.timeIntervalSince(s.departureScheduled) >= 300 {
                    Text("was \(t(s.departureScheduled, a.fromTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                }
            }
            FlightPathStrip(state: s, height: stripHeight)
            VStack(alignment: .trailing, spacing: 1) {
                Text(a.toCode).font(.title2.weight(.bold))
                Text(t(s.arrival, a.toTZ)).font(.subheadline.monospacedDigit())
                    .contentTransition(.numericText())
                if s.arrival.timeIntervalSince(s.arrivalScheduled) >= 300 {
                    Text("was \(t(s.arrivalScheduled, a.toTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                }
            }
        }
    }

    /// Before boarding: the gate, a "boards in" countdown and when to leave.
    private var preBoarding: some View {
        let s = state, a = attr, now = Date()
        return VStack(alignment: .leading, spacing: 10) {
            route(stripHeight: 18)
            HStack(alignment: .center, spacing: 12) {
                WGateTile(gate: s.gate, changed: s.gateRecentlyChanged)
                VStack(alignment: .leading, spacing: 1) {
                    if let b = s.boardingAt, b > now {
                        Text("Boards in").font(.caption2).foregroundStyle(.secondary)
                        Text(timerInterval: now...b, countsDown: true)
                            .font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(WTheme.sky)
                            .contentTransition(.numericText(countsDown: true))
                    } else if s.departure > now {
                        Text("Departs").font(.caption2).foregroundStyle(.secondary)
                        Text(s.departure, style: .relative).font(.title3.monospacedDigit().weight(.semibold)).foregroundStyle(WTheme.sky)
                    }
                    if let term = s.terminal { Text("Terminal \(term)").font(.caption.weight(.semibold)).foregroundStyle(WTheme.sky) }
                }
                Spacer(minLength: 0)
                if let leave = s.leaveBy, leave > now {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Leave by").font(.caption2).foregroundStyle(.secondary)
                        Text(Fmt.time(leave, tz: .current)).font(.headline.monospacedDigit()).foregroundStyle(WTheme.warn)
                    }
                } else {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("Departs").font(.caption2).foregroundStyle(.secondary)
                        Text(t(s.departure, a.fromTZ)).font(.headline.monospacedDigit())
                    }
                }
            }
        }
    }

    /// Boarding: the gate ringed in magenta, your seat and the doors-close countdown.
    private var boarding: some View {
        let s = state, a = attr, now = Date()
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, ringed: true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.phase == .gateClosed ? String(localized: "Gate closed") : String(localized: "Boarding"))
                        .font(.headline).foregroundStyle(WTheme.route)
                    if let seat = a.seat { Text("Seat \(seat)").font(.subheadline.weight(.semibold)) }
                    if let term = s.terminal { Text("Terminal \(term)").font(.caption).foregroundStyle(WTheme.sky) }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 1) {
                    if let d = s.doorsCloseAt, d > now {
                        Text("Doors close in").font(.caption2).foregroundStyle(.secondary)
                        Text(timerInterval: now...d, countsDown: true)
                            .font(.title2.monospacedDigit().weight(.bold)).foregroundStyle(WTheme.route)
                            .frame(maxWidth: 110, alignment: .trailing)
                            .contentTransition(.numericText(countsDown: true))
                    } else {
                        Text("Doors closing").font(.headline).foregroundStyle(WTheme.route)
                    }
                }
            }
            HStack {
                Text("\(a.fromCode) → \(a.toCode)").font(.caption.weight(.semibold))
                Spacer()
                Text("Departs \(t(s.departure, a.fromTZ))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
    }

    /// In the air: the route arc and the landing countdown.
    private var airborne: some View {
        let s = state, a = attr, now = Date()
        return VStack(alignment: .leading, spacing: 10) {
            route()
            HStack(alignment: .center, spacing: 10) {
                if let g = s.arrivalGate { WGateTile(gate: g, style: .compact) }
                Text("Lands at \(t(s.landing, a.toTZ))").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(WTheme.sky)
                Spacer()
                if s.landing > now {
                    Text(timerInterval: now...s.landing, countsDown: true).font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(WTheme.sky).frame(maxWidth: 90, alignment: .trailing)
                        .contentTransition(.numericText(countsDown: true))
                }
            }
        }
    }

    /// Landed: a welcome with the local time, then where to go (arrival gate) and where the bags come out.
    private var landed: some View {
        let s = state, a = attr
        let city = a.toCity.isEmpty ? a.toCode : a.toCity
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Label {
                    Text("Welcome to \(city)").font(.title3.weight(.bold)).lineLimit(1).minimumScaleFactor(0.7)
                } icon: {
                    Image(systemName: "sparkles").foregroundStyle(WTheme.ok)
                }
                HStack(spacing: 4) {
                    Text(Date(), style: .time)
                        .environment(\.timeZone, TimeZone(identifier: a.toTZ) ?? .current)
                    Text("local time")
                }
                .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                if let g = s.arrivalGate, s.baggageBelt != nil {
                    Text("At gate \(g)").font(.caption.weight(.semibold)).foregroundStyle(WTheme.sky)
                }
            }
            Spacer(minLength: 0)
            if let b = s.baggageBelt {
                WGateTile(gate: b, title: String(localized: "Belt"))
            } else if let g = s.arrivalGate {
                WGateTile(gate: g)
            }
        }
    }

    /// Cancelled or diverted: what happened and a way to the options in Contrail.
    private var disrupted: some View {
        let s = state, a = attr
        let cancelled = s.phase == .cancelled
        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: FlightActivityUI.symbol(.disrupted, s))
                .font(.title)
                .foregroundStyle(FlightActivityUI.tint(.disrupted, s))
            VStack(alignment: .leading, spacing: 2) {
                Text(FlightActivityUI.disruptedTitle(s)).font(.headline)
                Text(cancelled ? String(localized: "Your airline should rebook you or refund you. Contrail shows other flights and your rights.")
                               : String(localized: "\(a.fromCode) → \(a.toCode) won't land as planned. Times and gates will change."))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 0)
            SeeOptionsLink(attr: a, state: s)
        }
    }
}

/// Picks the compact layout when the system asks for the `.small` family (Smart Stack, CarPlay).
@available(iOS 18.0, *)
struct AdaptiveLockScreenActivity: View {
    @Environment(\.activityFamily) private var family
    var attr: FlightActivityAttributes
    var state: FlightState
    var stale: Bool = false

    var body: some View {
        switch family {
        case .small: SmallActivity(attr: attr, state: state, stale: stale)
        default: LockScreenActivity(attr: attr, state: state, stale: stale)
        }
    }
}

/// Compact layout, phase-aware: ring, route codes, the one countdown that matters now, and the gate, belt or
/// options below. No heavy backgrounds: the tile is the only solid fill, so the system can tint or glass the rest.
/// `widgetAccentable()` puts the ring and countdown in the accent group where the surface applies tinting.
struct SmallActivity: View {
    var attr: FlightActivityAttributes
    var state: FlightState
    var stale: Bool = false

    var body: some View {
        let s = state, a = attr
        let g = s.group(at: Date())
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if g == .disrupted {
                    Image(systemName: FlightActivityUI.symbol(g, s)).font(.title2)
                        .foregroundStyle(FlightActivityUI.tint(g, s)).frame(width: 36, height: 36)
                } else {
                    FlightRing(state: s, size: 36).widgetAccentable()
                }
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(a.fromCode).font(.headline.weight(.bold))
                        Image(systemName: "airplane").font(.caption2).foregroundStyle(WTheme.route)
                        Text(a.toCode).font(.headline.weight(.bold))
                    }
                    countdown(s, g)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(FlightActivityUI.tint(g, s))
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .contentTransition(.numericText(countsDown: true))
                        .widgetAccentable()
                }
                Spacer(minLength: 0)
            }
            Group {
                switch g {
                case .preBoarding, .boarding:
                    WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, style: .compact, ringed: g == .boarding)
                case .airborne:
                    Text("Lands \(FlightActivityUI.time(s.landing, a.toTZ))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                case .landed:
                    Text(s.baggageBelt.map { String(localized: "Bags: belt \($0)") } ?? s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived"))
                        .font(.caption.weight(.semibold)).foregroundStyle(WTheme.ok)
                case .disrupted:
                    Text("Open Contrail for options").font(.caption).foregroundStyle(.secondary)
                }
            }
            .transition(.opacity)
        }
        .padding(.horizontal, 4)
        .foregroundStyle(.white)
        .opacity(stale && s.checkIsOld(at: Date()) ? 0.8 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightActivityUI.spoken(a, s))
    }

    @ViewBuilder
    private func countdown(_ s: FlightState, _ g: ActivityPhaseGroup) -> some View {
        let now = Date()
        switch g {
        case .preBoarding where s.departure > now:
            Text(timerInterval: now...s.departure, countsDown: true)
        case .boarding where (s.doorsCloseAt ?? s.departure) > now:
            Text(timerInterval: now...(s.doorsCloseAt ?? s.departure), countsDown: true)
        case .airborne where s.landing > now:
            Text(timerInterval: now...s.landing, countsDown: true)
        case .disrupted:
            Text(FlightActivityUI.disruptedTitle(s))
        case .landed:
            Text(a11yWelcome)
        default:
            Text(s.phase.label)
        }
    }

    private var a11yWelcome: String {
        attr.toCity.isEmpty ? String(localized: "Arrived") : String(localized: "Welcome to \(attr.toCity)")
    }
}
