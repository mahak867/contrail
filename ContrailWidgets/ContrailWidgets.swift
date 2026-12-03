import WidgetKit
import SwiftUI
import ActivityKit

@main
struct ContrailWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextFlightWidget()
        // iOS 18 adds supplemental activity families (Apple Watch Smart Stack, CarPlay on iOS 26).
        if #available(iOS 18.0, *) {
            FlightLiveActivitySmartStack()
        } else {
            FlightLiveActivity()
        }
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
}

struct FlightTimeline: TimelineProvider {
    func placeholder(in context: Context) -> FlightEntry { FlightEntry(date: .now, flight: nil) }

    func getSnapshot(in context: Context, completion: @escaping (FlightEntry) -> Void) {
        let now = Date()
        completion(FlightEntry(date: now, flight: SharedStore.featuredFlight(in: SharedStore.loadFlights(), now: now)))
    }

    /// One entry every 5 minutes for the next 2 hours, so progress and countdowns move without the app running.
    func getTimeline(in context: Context, completion: @escaping (Timeline<FlightEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let entries = (0..<24).map { i -> FlightEntry in
            let d = now.addingTimeInterval(Double(i) * 300)
            return FlightEntry(date: d, flight: SharedStore.featuredFlight(in: flights, now: d))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(2 * 3600))))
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
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "airplane").foregroundStyle(WTheme.route)
                Text("No upcoming flights").font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Contrail. No upcoming flights.")
        }
    }

    /// "BA 117 to New York. On time. Departs in 42 minutes from gate B32." The countdown stays live.
    func spoken(_ f: Flight) -> Text {
        let (s, _) = status(f)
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

enum FlightActivityUI {
    static func time(_ d: Date, _ tz: String) -> String { Fmt.time(d, tz: TimeZone(identifier: tz) ?? .current) }

    /// "BA 117 from LHR to JFK. Boarding. Gate B32. Departs in 0:42:10." Countdowns stay live for VoiceOver.
    static func spoken(_ a: FlightActivityAttributes, _ s: FlightActivityAttributes.ContentState) -> Text {
        var t = Text("\(a.number) from \(a.fromCode) to \(a.toCode). \(s.headline). ")
        if !s.phase.hasDeparted {
            t = t + Text(s.gate.map { String(localized: "Gate \($0). ") } ?? String(localized: "Gate not yet assigned. "))
            if s.departure > Date() {
                t = t + Text("Departs in ") + Text(timerInterval: Date()...s.departure, countsDown: true)
            } else {
                t = t + Text("Departure time \(time(s.departure, a.fromTZ)) local")
            }
        } else if !s.phase.isFinished {
            t = t + Text("Lands at \(time(s.landing, a.toTZ)) local")
            if s.landing > Date() { t = t + Text(", in ") + Text(timerInterval: Date()...s.landing, countsDown: true) }
        } else {
            t = t + Text(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? (s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived")))
        }
        return t
    }

    static func island(_ ctx: ActivityViewContext<FlightActivityAttributes>) -> DynamicIsland {
        let a = ctx.attributes, s = ctx.state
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
                .accessibilityElement(children: .combine)
            }
            DynamicIslandExpandedRegion(.bottom) {
                VStack(spacing: 6) {
                    ActivityProgress(progress: s.progress)
                    HStack {
                        if !s.phase.hasDeparted {
                            Label(s.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate TBA"), systemImage: "door.left.hand.open")
                            Spacer()
                            (Text("Departs ") + Text(s.departure, style: .relative))
                                .contentTransition(.numericText(countsDown: true))
                        } else if !s.phase.isFinished {
                            Label(s.arrivalGate.map { String(localized: "Arr. gate \($0)") } ?? String(localized: "In flight"), systemImage: "airplane")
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
            HStack(spacing: 3) {
                Image(systemName: "airplane").foregroundStyle(WTheme.route)
                Text(s.phase.hasDeparted ? a.toCode : (s.gate ?? a.fromCode)).font(.caption.weight(.semibold))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(s.phase.hasDeparted ? String(localized: "Flight \(a.number) to \(a.toCode)") : (s.gate.map { String(localized: "Flight \(a.number), gate \($0)") } ?? String(localized: "Flight \(a.number), from \(a.fromCode)")))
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
            Image(systemName: "airplane").foregroundStyle(WTheme.route)
                .accessibilityLabel("Flight \(a.number) to \(a.toCode)")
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

struct ActivityProgress: View {
    var progress: Double
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2)).frame(height: 4)
                Capsule().fill(WTheme.route).frame(width: g.size.width * progress, height: 4)
                Image(systemName: "airplane").font(.caption).foregroundStyle(WTheme.route)
                    .offset(x: min(max(0, g.size.width * progress - 7), g.size.width - 14))
            }
            .frame(maxHeight: .infinity)
            .animation(.smooth, value: progress)
        }
        .frame(height: 16)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Flight progress")
        .accessibilityValue("\(Int((progress * 100).rounded())) percent")
    }
}

struct LockScreenActivity: View {
    var attr: FlightActivityAttributes
    var state: FlightActivityAttributes.ContentState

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
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(a.fromCode).font(.title2.weight(.bold))
                    Text(t(s.departure, a.fromTZ)).font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                    if s.departure.timeIntervalSince(s.departureScheduled) >= 300 {
                        Text("was \(t(s.departureScheduled, a.fromTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 1) {
                    Text(a.toCode).font(.title2.weight(.bold))
                    Text(t(s.arrival, a.toTZ)).font(.subheadline.monospacedDigit())
                        .contentTransition(.numericText())
                    if s.arrival.timeIntervalSince(s.arrivalScheduled) >= 300 {
                        Text("was \(t(s.arrivalScheduled, a.toTZ))").font(.caption2).strikethrough().foregroundStyle(.secondary)
                    }
                }
            }
            ActivityProgress(progress: s.progress)
            HStack {
                if !s.phase.hasDeparted {
                    Text(s.terminal.map { String(localized: "T\($0) · ") } ?? "") + Text(s.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not yet assigned"))
                    Spacer()
                    if s.departure > Date() { Text(s.departure, style: .relative) }
                } else if !s.phase.isFinished {
                    Text("Lands at \(t(s.landing, a.toTZ))")
                    Spacer()
                    if s.landing > Date() {
                        Text(timerInterval: Date()...s.landing, countsDown: true).frame(maxWidth: 70, alignment: .trailing)
                            .contentTransition(.numericText(countsDown: true))
                    }
                } else {
                    Text(s.baggageBelt.map { String(localized: "Bags on belt \($0)") } ?? (s.arrivalGate.map { String(localized: "At gate \($0)") } ?? String(localized: "Arrived")))
                    Spacer()
                }
            }
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(WTheme.sky)
        }
        .padding(16)
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightActivityUI.spoken(a, s))
        .accessibilityValue("Progress \(Int((s.progress * 100).rounded())) percent")
    }
}

/// Picks the compact layout when the system asks for the `.small` family (Smart Stack, CarPlay).
@available(iOS 18.0, *)
struct AdaptiveLockScreenActivity: View {
    @Environment(\.activityFamily) private var family
    var attr: FlightActivityAttributes
    var state: FlightActivityAttributes.ContentState

    var body: some View {
        switch family {
        case .small: SmallActivity(attr: attr, state: state)
        default: LockScreenActivity(attr: attr, state: state)
        }
    }
}

/// Compact layout: route codes, one countdown, progress bar.
struct SmallActivity: View {
    var attr: FlightActivityAttributes
    var state: FlightActivityAttributes.ContentState

    var body: some View {
        let s = state, a = attr
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Text(a.fromCode).font(.headline.weight(.bold))
                Image(systemName: "airplane").font(.caption2).foregroundStyle(WTheme.route)
                Text(a.toCode).font(.headline.weight(.bold))
                Spacer(minLength: 0)
            }
            countdown(s)
                .font(.title3.monospacedDigit().weight(.semibold))
                .foregroundStyle(WTheme.sky)
                .lineLimit(1).minimumScaleFactor(0.7)
            ActivityProgress(progress: s.progress)
        }
        .padding(.horizontal, 4)
        .foregroundStyle(.white)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(FlightActivityUI.spoken(a, s))
    }

    @ViewBuilder
    private func countdown(_ s: FlightActivityAttributes.ContentState) -> some View {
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
