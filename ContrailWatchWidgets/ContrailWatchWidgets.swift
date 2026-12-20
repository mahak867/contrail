import AppIntents
import WidgetKit
import SwiftUI

/// WidgetBundleBuilder has no `if #available ... else`, so each watchOS gets its own bundle and `main` picks one.
/// watchOS 26 adds controls (the "Refresh flights" button in Control Center and on the Action button) and the
/// "At the airport" Smart Stack card.
@main
struct ContrailWatchWidgetsMain {
    static func main() {
        if #available(watchOS 26.0, *) {
            ContrailWatchWidgetBundle26.main()
        } else {
            ContrailWatchWidgetBundle.main()
        }
    }
}

struct ContrailWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextFlightComplication()
        GateComplication()
    }
}

@available(watchOS 26.0, *)
struct ContrailWatchWidgetBundle26: WidgetBundle {
    var body: some Widget {
        NextFlightComplication()
        GateComplication()
        FlightSmartStackWidget()
        WatchRefreshControl()
    }
}

private enum CTheme {
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)

    static func color(_ t: WatchFace.Tone) -> Color {
        switch t {
        case .calm: return route
        case .attention: return .orange
        case .alert: return .red
        case .done: return .green
        }
    }
}

/// Smart Stack window: relevant from this long before departure until landing.
private let relevanceLead: TimeInterval = WatchRelevance.lead

// MARK: - Timeline

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let flight: Flight?
    let face: WatchFace?
    /// Watch Smart Stack ranking (watchOS 9+ TimelineEntryRelevance; works on watchOS 10 and later).
    let relevance: TimelineEntryRelevance?
}

/// Reads the same flights.json the watch app caches, from the shared App Group container.
struct ComplicationTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { ComplicationEntry(date: .now, flight: nil, face: nil, relevance: nil) }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(Self.entry(SharedStore.loadFlights(), info: SharedStore.loadWatchInfo(), at: Date()))
    }

    /// Every 5 minutes for 3 hours, then every 30 minutes to 12 hours, plus the milestones, the moment the Smart
    /// Stack window opens and the moment a gate-change flag runs out, so the face changes on time. The app reloads
    /// timelines whenever the iPhone sends data (including a complication wake-up).
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let info = SharedStore.loadWatchInfo()
        let now = Date()
        let entries = Self.dates(around: flights.filter { !$0.isFriend }, now: now).map { Self.entry(flights, info: info, at: $0) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600))))
    }

    /// The entry dates for a timeline that can show any of `flights`, sorted and each once.
    static func dates(around flights: [Flight], now: Date) -> [Date] {
        var dates = (0..<36).map { now.addingTimeInterval(Double($0) * 300) }
        dates += (1...18).map { now.addingTimeInterval(3 * 3600 + Double($0) * 1800) }
        let horizon = now.addingTimeInterval(12 * 3600)
        for f in flights {
            var marks = [f.departure.best.addingTimeInterval(-relevanceLead), FlightClock.boardingStart(f), FlightClock.doorsClose(f),
                         f.departure.best.addingTimeInterval(-3600), f.departure.best, FlightClock.takeoff(f), FlightClock.landing(f), f.arrival.best]
            if let moved = f.lastDepartureGateMove { marks.append(moved.addingTimeInterval(WatchFace.gateWindow)) }
            dates += marks.filter { $0 > now && $0 < horizon }
        }
        return Array(Set(dates)).sorted()
    }

    static func entry(_ flights: [Flight], info: [String: WatchFlightInfo], at d: Date) -> ComplicationEntry {
        entry(for: SharedStore.featuredFlight(in: flights, now: d), info: info, at: d)
    }

    /// The entry for one flight (or none) at `d`.
    static func entry(for f: Flight?, info: [String: WatchFlightInfo], at d: Date) -> ComplicationEntry {
        let i = f.flatMap { info[$0.id.uuidString] }
        return ComplicationEntry(date: d, flight: f, face: f.map { WatchFace.make($0, info: i, at: d) },
                                 relevance: f.map { relevance(for: $0, info: i, at: d) })
    }

    /// Smart Stack: high from 3 h before departure until landing, highest when a gate moved, the connection is
    /// tight or the delay gives you passenger rights (WatchRelevance in Shared, unit tested), nothing otherwise.
    static func relevance(for f: Flight, info: WatchFlightInfo?, at d: Date) -> TimelineEntryRelevance {
        let r = WatchRelevance.score(f, info: info, at: d)
        return r.score > 0 ? TimelineEntryRelevance(score: r.score, duration: r.duration) : TimelineEntryRelevance(score: 0)
    }
}

// MARK: - Widgets

/// Your next flight by default, or one flight you pick (`WatchFlightIntent`; edit the face on watchOS 26).
struct NextFlightComplication: Widget {
    static let kind = "NextFlightComplication"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: WatchFlightIntent.self, provider: ConfigurableComplicationTimeline()) { entry in
            ComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Next flight")
        .description("Your current or next flight, or one you pick: progress, route, gate and time.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

/// The gate, as big as the face allows, with the time to boarding; the arrival gate or belt once you've flown.
struct GateComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "GateComplication", provider: ComplicationTimeline()) { entry in
            GateComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Gate")
        .description("Your gate in big type, with the time to boarding. Turns orange when it moves.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

// MARK: - Next flight views

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var dimmed
    var entry: ComplicationEntry

    private var now: Date { entry.date }

    var body: some View {
        if let f = entry.flight, let face = entry.face {
            Group {
                switch family {
                case .accessoryCorner: corner(face)
                case .accessoryInline: inline(f, face)
                case .accessoryRectangular: rectangular(f, face)
                default: circular(face)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(f, face))
        } else {
            empty
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Contrail. No upcoming flights.")
        }
    }

    /// "BA 117 to New York. On time. Departs in 42 minutes from gate B32." The countdown stays live.
    private func spoken(_ f: Flight, _ face: WatchFace) -> Text {
        let ph = FlightClock.phase(f, at: now)
        let d = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        let city = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
        var t = Text("\(f.number) to \(city). \(d >= 5 ? Fmt.delay(d) : ph.label). ")
        if !ph.hasDeparted, f.departure.best > now {
            t = t + Text("Departs in ") + Text(f.departure.best, style: .relative)
            if let g = f.departure.gate { t = t + Text(" from gate \(g)") }
            if face.gateChanged { t = t + Text(". Gate changed recently") }
        } else if ph.hasDeparted, !ph.isFinished {
            let land = FlightClock.landing(f)
            if land > now { t = t + Text("Lands in ") + Text(land, style: .relative) }
            else { t = t + Text("Lands at \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)) local") }
        } else {
            t = t + Text("Arrival \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)) local")
        }
        if ph.hasDeparted && !ph.isFinished { t = t + Text(". \(Int((face.progress * 100).rounded())) percent of the way") }
        return t + Text(".")
    }

    @ViewBuilder private var empty: some View {
        switch family {
        case .accessoryInline: Text("No flights")
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Label("Contrail", systemImage: "airplane").font(.headline).widgetAccentable()
                Text("No upcoming flights").font(.caption)
            }
        case .accessoryCorner:
            Image(systemName: "airplane").font(.title3).widgetAccentable()
                .widgetLabel { Text("No flights") }
        default:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "airplane").widgetAccentable()
            }
        }
    }

    // MARK: Pieces

    @ViewBuilder private func centerView(_ face: WatchFace, compact: Bool) -> some View {
        switch face.center {
        case .countdown(let d):
            if dimmed {
                Text(WatchFace.shortCountdown(d.timeIntervalSince(now)))
                    .font(.system(compact ? .caption2 : .body, design: .rounded).weight(.bold)).monospacedDigit()
            } else {
                // Under an hour: a self-advancing mm:ss, no need to wait for the next entry.
                Text(timerInterval: now...max(now, d), countsDown: true, showsHours: false)
                    .font(.system(.caption2, design: .rounded).weight(.bold)).monospacedDigit().minimumScaleFactor(0.6)
                    .multilineTextAlignment(.center)
            }
        case .text(let s):
            Text(s).font(.system(compact ? .caption2 : .body, design: .rounded).weight(.bold)).monospacedDigit()
                .minimumScaleFactor(0.6)
        case .destination(let code):
            VStack(spacing: 0) {
                Image(systemName: face.stage == .diverted ? "arrow.triangle.branch" : "airplane").font(.caption2)
                Text(code).font(.system(.caption2, design: .rounded).weight(.bold)).minimumScaleFactor(0.6)
            }
        case .check:
            Image(systemName: "checkmark").font(.body.weight(.bold))
        case .cross:
            Image(systemName: "xmark").font(.body.weight(.bold))
        }
    }

    /// A progress track with the plane riding on it (static between entries, so Always On is never stale-looking).
    private func track(_ face: WatchFace) -> some View {
        GeometryReader { g in
            let w = g.size.width
            let x = max(0, min(1, face.progress)) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.25)).frame(height: 3)
                Capsule().fill(CTheme.color(face.tone)).frame(width: x, height: 3).widgetAccentable()
                Image(systemName: "airplane")
                    .font(.system(size: 9, weight: .bold))
                    .position(x: min(max(x, 5), max(5, w - 5)), y: g.size.height / 2)
                    .widgetAccentable()
            }
        }
        .frame(height: 10)
    }

    // MARK: Families

    /// The progress ring: the three hours before departure fill it, then the flight. Orange when the gate moved or
    /// the delay is 15 minutes or more, red when cancelled or diverted, green once landed.
    private func circular(_ face: WatchFace) -> some View {
        Gauge(value: face.progress) {
            Text(face.number)
        } currentValueLabel: {
            centerView(face, compact: true)
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(CTheme.color(face.tone))
        .widgetAccentable()
    }

    private func rectangular(_ f: Flight, _ face: WatchFace) -> some View {
        let tz = face.stage >= .departed ? f.arrival.airport.timeZone : f.departure.airport.timeZone
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: face.symbol).font(.caption.weight(.bold)).foregroundStyle(CTheme.color(face.tone))
                Text("\(face.from) → \(face.to)").font(.headline).widgetAccentable()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if let g = face.gate {
                    HStack(spacing: 2) {
                        if face.gateChanged { Image(systemName: "exclamationmark.triangle.fill") }
                        else if face.gateStale { Image(systemName: "clock") }
                        Text(g)
                    }
                    .font(.caption.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 4).padding(.vertical, 1)
                    .background(RoundedRectangle(cornerRadius: 4).fill(face.gateStale ? Color.gray.opacity(0.35) : CTheme.color(face.tone).opacity(0.35)))
                }
            }
            if !dimmed, let r = face.timerRange {
                ProgressView(timerInterval: r, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
                    .tint(CTheme.color(face.tone)).widgetAccentable()
            } else {
                track(face)
            }
            HStack(spacing: 4) {
                Text(f.number).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let l = face.nextLabel, let d = face.nextDate {
                    Text(l).foregroundStyle(.secondary)
                    Text(Fmt.time(d, tz: l == String(localized: "Lands") || l == String(localized: "At gate") ? f.arrival.airport.timeZone : tz)).monospacedDigit()
                } else {
                    Text(f.statusLine(now: now)).lineLimit(1)
                }
            }
            .font(.caption).lineLimit(1)
        }
    }

    private func inline(_ f: Flight, _ face: WatchFace) -> some View {
        let tz = face.stage >= .departed ? f.arrival.airport.timeZone : f.departure.airport.timeZone
        return Text(Image(systemName: face.symbol)) + Text(" " + face.inlineText(now: now, tz: tz))
    }

    private func corner(_ face: WatchFace) -> some View {
        Group {
            if face.stage < .departed, let g = face.gate {
                Text(g).font(.system(.title3, design: .rounded).weight(.heavy)).minimumScaleFactor(0.5)
            } else {
                switch face.center {
                case .text(let s): Text(s).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit().minimumScaleFactor(0.6)
                case .countdown(let d): Text(WatchFace.shortCountdown(d.timeIntervalSince(now))).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                case .check: Image(systemName: "checkmark").font(.title3)
                case .cross: Image(systemName: "xmark").font(.title3)
                case .destination: Image(systemName: "airplane").font(.title3)
                }
            }
        }
        .widgetAccentable()
        .widgetLabel {
            // The curved progress gauge along the corner, from origin to destination.
            if !dimmed, let r = face.timerRange {
                ProgressView(timerInterval: r, countsDown: false) {
                    Text("\(face.from) → \(face.to)")
                } currentValueLabel: { EmptyView() }
                .tint(CTheme.color(face.tone))
            } else {
                Gauge(value: face.progress) {
                    Text(face.number)
                } currentValueLabel: {
                    EmptyView()
                } minimumValueLabel: {
                    Text(face.from)
                } maximumValueLabel: {
                    Text(face.to)
                }
                .tint(CTheme.color(face.tone))
            }
        }
    }
}

// MARK: - Gate views

struct GateComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var dimmed
    var entry: ComplicationEntry

    private var now: Date { entry.date }

    var body: some View {
        if let face = entry.face {
            Group {
                switch family {
                case .accessoryCorner: corner(face)
                case .accessoryInline: inline(face)
                case .accessoryRectangular: rectangular(face)
                default: circular(face)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(face))
        } else {
            Group {
                switch family {
                case .accessoryInline: Text("No flights")
                case .accessoryRectangular: Label("No upcoming flights", systemImage: "airplane").font(.caption)
                default: Image(systemName: "airplane").widgetAccentable()
                }
            }
            .accessibilityLabel("Contrail. No upcoming flights.")
        }
    }

    private func spoken(_ face: WatchFace) -> String {
        guard let g = face.gate else { return String(localized: "\(face.number), gate not assigned yet") }
        var s = "\(face.number), \(face.gateLabel ?? "") \(g)"
        if face.gateChanged { s += ". " + String(localized: "Gate changed recently") }
        else if face.gateStale { s += ". " + String(localized: "Not confirmed in the last hour") }
        if let l = face.nextLabel, let d = face.nextDate, d > now { s += ". \(l) \(Fmt.relative(d, now: now))" }
        return s
    }

    private var minutesToNext: String? {
        guard let face = entry.face, let d = face.nextDate, d > now else { return nil }
        return WatchFace.shortCountdown(d.timeIntervalSince(now))
    }

    private func circular(_ face: WatchFace) -> some View {
        ZStack {
            AccessoryWidgetBackground()
            VStack(spacing: -2) {
                HStack(spacing: 1) {
                    if face.gateChanged { Image(systemName: "exclamationmark.triangle.fill") }
                    Text(face.gateLabel ?? String(localized: "GATE"))
                }
                .font(.system(size: 9, weight: .bold))
                Text(face.gate ?? "–")
                    .font(.system(size: 24, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.4).lineLimit(1)
                    .widgetAccentable()
                    .opacity(face.gateStale ? 0.55 : 1)
                if let m = minutesToNext {
                    Text(m).font(.system(size: 10, weight: .semibold, design: .rounded)).monospacedDigit()
                }
            }
            .padding(4)
        }
    }

    private func rectangular(_ face: WatchFace) -> some View {
        HStack(spacing: 8) {
            VStack(spacing: 0) {
                Text(face.gateLabel ?? String(localized: "GATE")).font(.system(size: 10, weight: .bold))
                Text(face.gate ?? "–")
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                    .minimumScaleFactor(0.4).lineLimit(1)
                    .widgetAccentable()
            }
            .frame(minWidth: 54)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill((face.gateStale ? Color.gray : CTheme.color(face.tone)).opacity(0.35)))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 3) {
                    if face.gateChanged { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(face.number).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                }
                Text("\(face.from) → \(face.to)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if let l = face.nextLabel, let m = minutesToNext {
                    Text("\(l) in \(m)").font(.caption.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                } else if face.gateStale {
                    Text("Not confirmed in the last hour").font(.caption2).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func inline(_ face: WatchFace) -> some View {
        let g = face.gate ?? "–"
        if let m = minutesToNext {
            return Text(Image(systemName: face.gateChanged ? "exclamationmark.triangle.fill" : "door.left.hand.open"))
                + Text(" " + String(localized: "Gate \(g) · \(m)", comment: "Inline complication: gate and time to the next milestone"))
        }
        return Text(Image(systemName: "door.left.hand.open")) + Text(" " + String(localized: "Gate \(g)"))
    }

    private func corner(_ face: WatchFace) -> some View {
        Text(face.gate ?? "–")
            .font(.system(.title2, design: .rounded).weight(.heavy))
            .minimumScaleFactor(0.4)
            .widgetAccentable()
            .widgetLabel {
                if let l = face.nextLabel, let m = minutesToNext {
                    Text("\(l) \(m)")
                } else {
                    Text(face.gateLabel ?? String(localized: "GATE"))
                }
            }
    }
}

// MARK: - Control (watchOS 26)

/// "Refresh flights" for Control Center, the Smart Stack and the Action button: opens Contrail on the watch, which
/// asks the iPhone to check every flight now.
@available(watchOS 26.0, *)
struct WatchRefreshControl: ControlWidget {
    static let kind = "app.contrail.watch.control.refresh"

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind) {
            ControlWidgetButton(action: WatchRefreshIntent()) {
                Label("Refresh flights", systemImage: "arrow.clockwise")
            }
        }
        .displayName("Refresh flights")
        .description("Asks Contrail on your iPhone to check your flights now.")
    }
}
