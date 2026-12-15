import WidgetKit
import SwiftUI
import ActivityKit

/// WidgetBundleBuilder has no `if #available ... else`, so each OS gets its own bundle and `main` picks one.
/// iOS 18 adds supplemental activity families (Apple Watch Smart Stack, CarPlay on iOS 26).
@main
struct ContrailWidgetsMain {
    static func main() {
        if #available(iOS 18.0, *) {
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
    }
}

@available(iOS 18.0, *)
struct ContrailWidgetBundle18: WidgetBundle {
    var body: some Widget {
        NextFlightWidget()
        FlightLiveActivitySmartStack()
        NextFlightControl()
        DesktopWidget()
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
}

struct FlightTimeline: TimelineProvider {
    func placeholder(in context: Context) -> FlightEntry { FlightEntry(date: .now, flight: nil) }

    func getSnapshot(in context: Context, completion: @escaping (FlightEntry) -> Void) {
        let now = Date()
        completion(FlightEntry(date: now, flight: SharedStore.featuredFlight(in: SharedStore.loadFlights(), now: now)))
    }

    /// Around a flight, one entry every 5 minutes for the next 2 hours, so progress and countdowns move without the
    /// app running. With nothing close, hourly entries and a later rebuild (see `WidgetSchedule`).
    func getTimeline(in context: Context, completion: @escaping (Timeline<FlightEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let plan = WidgetSchedule.plan(flights, now: now)
        let entries = plan.dates.indices.map { i -> FlightEntry in
            let d = plan.dates[i]
            let f = SharedStore.featuredFlight(in: flights, now: d)
            let until = i + 1 < plan.dates.count ? plan.dates[i + 1] : plan.reloadAfter
            let score = WidgetSchedule.relevance(f, at: d)
            return FlightEntry(date: d, flight: f,
                               relevance: TimelineEntryRelevance(score: score, duration: max(60, until.timeIntervalSince(d))))
        }
        completion(Timeline(entries: entries, policy: .after(plan.reloadAfter)))
    }
}

/// systemSmall and systemMedium also appear in StandBy (iPhone on its side, charging). StandBy removes the
/// container background in Night mode and scales the widget up, so the layout keeps the default content margins,
/// uses `.containerBackground(for: .widget)` for the fill and `.widgetAccentable()` on the key text.
struct NextFlightWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextFlight", provider: FlightTimeline()) { entry in
            NextFlightView(entry: entry)
                .containerBackground(for: .widget) { WTheme.bg }
                .widgetURL(entry.flight.map { URL(string: "contrail://open?id=\($0.id.uuidString)")! })
        }
        .configurationDisplayName("Next flight")
        .description("Your current or next flight: gate, times, delay and progress.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct NextFlightView: View {
    @Environment(\.widgetFamily) var family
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
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "airplane").foregroundStyle(WTheme.route)
                Text("No upcoming flights").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Contrail. No upcoming flights.")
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
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(f.number).font(.caption.weight(.bold))
                Spacer()
                Image(systemName: "airplane").foregroundStyle(WTheme.route)
            }
            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.title3.weight(.bold)).minimumScaleFactor(0.7)
                .widgetAccentable()
            Text(s).font(.caption.weight(.semibold)).foregroundStyle(c)
            Spacer(minLength: 0)
            Text(k.label).font(.caption2).foregroundStyle(.secondary)
            if k.date > now {
                Text(k.date, style: .relative).font(.headline.monospacedDigit()).foregroundStyle(.white)
            } else {
                Text(Fmt.time(k.date, tz: f.arrival.airport.timeZone)).font(.headline.monospacedDigit())
            }
            if let g = f.departure.gate, !FlightClock.phase(f, at: now).hasDeparted {
                Text("Gate \(g)").font(.caption2.weight(.semibold)).foregroundStyle(WTheme.sky)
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
            }
            HStack(alignment: .firstTextBaseline) {
                end(f.departure, label: f.departure.gate.map { String(localized: "Gate \($0)") } ?? f.departure.terminal.map { String(localized: "Terminal \($0)") } ?? "")
                Spacer()
                end(f.arrival, label: f.arrival.baggageBelt.map { String(localized: "Belt \($0)") } ?? f.arrival.gate.map { String(localized: "Gate \($0)") } ?? "", trailing: true)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18)).frame(height: 3)
                    Capsule().fill(WTheme.route).frame(width: g.size.width * p, height: 3)
                    Image(systemName: "airplane").font(.caption2).foregroundStyle(WTheme.route)
                        .offset(x: min(max(0, g.size.width * p - 6), g.size.width - 12))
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
enum FlightActivityUI {
    static func time(_ d: Date, _ tz: String) -> String { Fmt.time(d, tz: TimeZone(identifier: tz) ?? .current) }

    static func range(_ a: Date, _ b: Date) -> ClosedRange<Date> { a <= b ? a...b : b...b }

    static func percent(_ s: FlightState) -> Int { Int((min(max(s.progress, 0), 1) * 100).rounded()) }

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

    /// The phase and, when a time moved, the delay in words with the old time: "Boarding, 25 minutes late, was 9:10 AM".
    /// The screen shows "25m late" and a struck-through time, which read badly or not at all.
    static func spokenStatus(_ a: FlightActivityAttributes, _ s: FlightState) -> String {
        let shift = s.phase.hasDeparted
            ? Fmt.spokenShift(scheduled: s.arrivalScheduled, best: s.arrival, tz: TimeZone(identifier: a.toTZ) ?? .current)
            : Fmt.spokenShift(scheduled: s.departureScheduled, best: s.departure, tz: TimeZone(identifier: a.fromTZ) ?? .current)
        guard let shift, s.phase != .cancelled else { return s.phase.label }
        return "\(s.phase.label), \(shift)"
    }

    /// "BA 117 from London to New York. Boarding. Gate B32. Gate changed. Departs in 42 minutes." Countdowns stay live
    /// for VoiceOver, in words (a relative date) rather than a clock ("0:42:10"). The progress percent is as of the last update.
    static func spoken(_ a: FlightActivityAttributes, _ s: FlightState) -> Text {
        let from = a.fromCity.isEmpty ? a.fromCode : a.fromCity, to = a.toCity.isEmpty ? a.toCode : a.toCity
        var t = Text("\(a.number) from \(from) to \(to). \(spokenStatus(a, s)). ")
        if !s.phase.hasDeparted {
            t = t + Text(s.gate.map { String(localized: "Gate \($0). ") } ?? String(localized: "Gate not yet assigned. "))
            if s.gateRecentlyChanged { t = t + Text("Gate changed. ") }
            if s.departure > Date() {
                t = t + Text("Departs in ") + Text(s.departure, style: .relative)
            } else {
                t = t + Text("Departure time \(time(s.departure, a.fromTZ)) local")
            }
        } else if !s.phase.isFinished {
            t = t + Text("\(percent(s)) percent of the way. ")
            t = t + Text("Lands at \(time(s.landing, a.toTZ)) local")
            if s.landing > Date() { t = t + Text(", in ") + Text(s.landing, style: .relative) }
        } else {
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

    static func island(_ ctx: ActivityViewContext<FlightActivityAttributes>) -> DynamicIsland {
        let a = ctx.attributes, s = ctx.state
        let gateColor = s.gateRecentlyChanged ? WTheme.warn : Color.white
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
                    Text(s.headline).font(.caption2).foregroundStyle(WTheme.color(s.phase, delay: 0)).lineLimit(1)
                        .contentTransition(.numericText())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "\(a.number). \(FlightActivityUI.spokenStatus(a, s))"))
            }
            DynamicIslandExpandedRegion(.bottom) {
                VStack(spacing: 6) {
                    FlightPathStrip(state: s)
                    HStack {
                        if !s.phase.hasDeparted {
                            WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, style: .compact)
                            Spacer()
                            (Text("Departs ") + Text(s.departure, style: .relative))
                                .contentTransition(.numericText(countsDown: true))
                        } else if !s.phase.isFinished {
                            if let g = s.arrivalGate {
                                WGateTile(gate: g, changed: false, style: .compact)
                            } else {
                                Label("In flight", systemImage: "airplane")
                            }
                            Spacer()
                            (Text("Lands in ") + Text(timerInterval: Date()...max(Date(), s.landing), countsDown: true))
                                .contentTransition(.numericText(countsDown: true))
                        } else {
                            Label(s.baggageBelt.map { String(localized: "Bags: belt \($0)") } ?? String(localized: "Arrived"), systemImage: "suitcase.rolling")
                            Spacer()
                        }
                    }
                    .font(.caption.monospacedDigit())
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(FlightActivityUI.spoken(a, s))
            }
        } compactLeading: {
            // Ring (self-advancing) around the plane, then the gate (before departure) or destination code.
            HStack(spacing: 3) {
                FlightRing(state: s, size: 20)
                Text(s.phase.hasDeparted ? a.toCode : (s.gate ?? a.fromCode))
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(s.phase.hasDeparted ? Color.white : gateColor)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(s.phase.hasDeparted
                ? Text(FlightActivityUI.ringLabel(a, s))
                : Text(s.gate.map { String(localized: "Flight \(a.number), gate \($0)") } ?? String(localized: "Flight \(a.number), from \(a.fromCode)")) + Text(s.gateRecentlyChanged ? String(localized: ", gate changed") : ""))
        } compactTrailing: {
            if !s.phase.hasDeparted, s.departure > Date() {
                Text(timerInterval: Date()...s.departure, countsDown: true).monospacedDigit().frame(maxWidth: 52)
                    .contentTransition(.numericText(countsDown: true))
            } else if !s.phase.isFinished, s.landing > Date() {
                Text(timerInterval: Date()...s.landing, countsDown: true).monospacedDigit().frame(maxWidth: 52).foregroundStyle(WTheme.sky)
                    .contentTransition(.numericText(countsDown: true))
            } else {
                Text(s.baggageBelt.map { "B\($0)" } ?? "✓")
                    .accessibilityLabel(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? String(localized: "Arrived"))
            }
        } minimal: {
            FlightRing(state: s, size: 22)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(FlightActivityUI.ringLabel(a, s))
        }
        .widgetURL(URL(string: "contrail://open?id=\(a.flightID.uuidString)"))
        .keylineTint(WTheme.route)
    }
}

struct FlightLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FlightActivityAttributes.self) { ctx in
            LockScreenActivity(attr: ctx.attributes, state: ctx.state)
                .activityBackgroundTint(WTheme.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "contrail://open?id=\(ctx.attributes.flightID.uuidString)"))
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
            AdaptiveLockScreenActivity(attr: ctx.attributes, state: ctx.state)
                .activityBackgroundTint(WTheme.bg)
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "contrail://open?id=\(ctx.attributes.flightID.uuidString)"))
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

    private var caption: some View {
        HStack(spacing: 2) {
            if changed { Image(systemName: "exclamationmark.triangle.fill").font(.caption2) }
            Text("Gate").font(.caption2.weight(.heavy).smallCaps())
        }
    }

    var body: some View {
        Group {
            switch style {
            case .large:
                VStack(spacing: 0) {
                    caption
                    Text(gate ?? "–").font(.system(.title, design: .rounded, weight: .heavy))
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
                .padding(.horizontal, 12).padding(.vertical, 6)
            case .compact:
                HStack(spacing: 4) {
                    caption
                    Text(gate ?? "–").font(.system(.subheadline, design: .rounded, weight: .heavy))
                        .minimumScaleFactor(0.6).lineLimit(1)
                }
                .padding(.horizontal, 8).padding(.vertical, 3)
            }
        }
        .foregroundStyle(WTheme.bg)
        .background(changed ? WTheme.warn : WTheme.sky, in: RoundedRectangle(cornerRadius: style == .large ? 12 : 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gate.map { changed ? String(localized: "Gate \($0), changed") : String(localized: "Gate \($0)") } ?? String(localized: "Gate not yet assigned"))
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

struct LockScreenActivity: View {
    var attr: FlightActivityAttributes
    var state: FlightState

    func t(_ d: Date, _ tz: String) -> String { Fmt.time(d, tz: TimeZone(identifier: tz) ?? .current) }

    var body: some View {
        let s = state, a = attr
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(a.number).font(.subheadline.weight(.bold))
                if let seat = a.seat { Text("Seat \(seat)").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                Text(s.headline).font(.caption.weight(.semibold)).foregroundStyle(WTheme.color(s.phase, delay: 0)).lineLimit(1)
                    .contentTransition(.numericText())
            }
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.fromCode).font(.title2.weight(.bold))
                    Text(t(s.departure, a.fromTZ)).font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                    if s.departure.timeIntervalSince(s.departureScheduled) >= 300 {
                        Text("was \(t(s.departureScheduled, a.fromTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                    }
                }
                FlightPathStrip(state: s)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(a.toCode).font(.title2.weight(.bold))
                    Text(t(s.arrival, a.toTZ)).font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                    if s.arrival.timeIntervalSince(s.arrivalScheduled) >= 300 {
                        Text("was \(t(s.arrivalScheduled, a.toTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                    }
                }
            }
            HStack(alignment: .center, spacing: 10) {
                if !s.phase.hasDeparted {
                    WGateTile(gate: s.gate, changed: s.gateRecentlyChanged)
                    if let term = s.terminal { Text("Terminal \(term)").font(.caption.weight(.semibold)).foregroundStyle(WTheme.sky) }
                    Spacer()
                    if s.departure > Date() {
                        (Text("Departs ") + Text(s.departure, style: .relative)).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(WTheme.sky)
                    }
                } else if !s.phase.isFinished {
                    if let g = s.arrivalGate { WGateTile(gate: g) }
                    Text("Lands at \(t(s.landing, a.toTZ))").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(WTheme.sky)
                    Spacer()
                    if s.landing > Date() {
                        Text(timerInterval: Date()...s.landing, countsDown: true).font(.title3.monospacedDigit().weight(.semibold))
                            .foregroundStyle(WTheme.sky).frame(maxWidth: 90, alignment: .trailing)
                            .contentTransition(.numericText(countsDown: true))
                    }
                } else {
                    Text(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? (s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived")))
                        .font(.caption.weight(.semibold)).foregroundStyle(WTheme.sky)
                    Spacer()
                }
            }
        }
        .padding(16)
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightActivityUI.spoken(a, s))
    }
}

/// Picks the compact layout when the system asks for the `.small` family (Smart Stack, CarPlay).
@available(iOS 18.0, *)
struct AdaptiveLockScreenActivity: View {
    @Environment(\.activityFamily) private var family
    var attr: FlightActivityAttributes
    var state: FlightState

    var body: some View {
        switch family {
        case .small: SmallActivity(attr: attr, state: state)
        default: LockScreenActivity(attr: attr, state: state)
        }
    }
}

/// Compact layout: ring, route codes, one countdown, gate. No heavy backgrounds: the tile is the only solid fill,
/// so the system can tint or glass the rest. `widgetAccentable()` puts the ring and countdown in the accent group
/// where the surface applies tinting (it is a no-op elsewhere).
struct SmallActivity: View {
    var attr: FlightActivityAttributes
    var state: FlightState

    var body: some View {
        let s = state, a = attr
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                FlightRing(state: s, size: 36).widgetAccentable()
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        Text(a.fromCode).font(.headline.weight(.bold))
                        Image(systemName: "airplane").font(.caption2).foregroundStyle(WTheme.route)
                        Text(a.toCode).font(.headline.weight(.bold))
                    }
                    countdown(s)
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .foregroundStyle(WTheme.sky)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .widgetAccentable()
                }
                Spacer(minLength: 0)
            }
            if !s.phase.hasDeparted {
                WGateTile(gate: s.gate, changed: s.gateRecentlyChanged, style: .compact)
            }
        }
        .padding(.horizontal, 4)
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightActivityUI.spoken(a, s))
    }

    @ViewBuilder
    private func countdown(_ s: FlightState) -> some View {
        if !s.phase.hasDeparted, s.departure > Date() {
            Text(timerInterval: Date()...s.departure, countsDown: true)
                .contentTransition(.numericText(countsDown: true))
        } else if !s.phase.isFinished, s.landing > Date() {
            Text(timerInterval: Date()...s.landing, countsDown: true)
                .contentTransition(.numericText(countsDown: true))
        } else {
            Text(s.baggageBelt.map { String(localized: "Belt \($0)") } ?? String(localized: "Arrived"))
        }
    }
}
