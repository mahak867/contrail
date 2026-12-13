import WidgetKit
import SwiftUI

@main
struct ContrailWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        NextFlightComplication()
    }
}

private enum CTheme {
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)
}

/// Smart Stack window: relevant from this long before departure until landing.
private let relevanceLead: TimeInterval = WatchRelevance.lead

/// Same rule as the watch app's WatchGate (the iOS-only FlightActivityAttributes is not compiled for watchOS):
/// a departure gate that moved from one gate to another within the last 30 minutes.
private func gateRecentlyChanged(_ f: Flight, now: Date) -> Bool {
    guard let d = f.lastDepartureGateMove else { return false }
    return now.timeIntervalSince(d) < 30 * 60
}

// MARK: - Timeline

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let flight: Flight?
    /// Watch Smart Stack ranking (watchOS 9+ TimelineEntryRelevance; works on watchOS 10 and 11).
    let relevance: TimelineEntryRelevance?
}

/// Reads the same flights.json the watch app caches, from the shared App Group container.
struct ComplicationTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { ComplicationEntry(date: .now, flight: nil, relevance: nil) }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        completion(Self.entry(SharedStore.loadFlights(), info: SharedStore.loadWatchInfo(), at: Date()))
    }

    /// Every 5 minutes for 3 hours, then every 30 minutes to 12 hours, plus the milestones and the moment the
    /// Smart Stack window opens, so the widget rises on time. The app reloads timelines whenever the phone sends data.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let info = SharedStore.loadWatchInfo()
        let now = Date()
        var dates = (0..<36).map { now.addingTimeInterval(Double($0) * 300) }
        dates += (1...18).map { now.addingTimeInterval(3 * 3600 + Double($0) * 1800) }
        let horizon = now.addingTimeInterval(12 * 3600)
        for f in flights where !f.isFriend {
            let marks = [f.departure.best.addingTimeInterval(-relevanceLead), FlightClock.boardingStart(f), FlightClock.doorsClose(f),
                         f.departure.best, FlightClock.takeoff(f), FlightClock.landing(f), f.arrival.best]
            dates += marks.filter { $0 > now && $0 < horizon }
        }
        let entries = Array(Set(dates)).sorted().map { Self.entry(flights, info: info, at: $0) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600))))
    }

    static func entry(_ flights: [Flight], info: [String: WatchFlightInfo], at d: Date) -> ComplicationEntry {
        let f = SharedStore.featuredFlight(in: flights, now: d)
        return ComplicationEntry(date: d, flight: f, relevance: f.map { relevance(for: $0, info: info[$0.id.uuidString], at: d) })
    }

    /// Smart Stack: high from 3 h before departure until landing, highest when a gate moved, the connection is
    /// tight or the delay gives you passenger rights (WatchRelevance in Shared, unit tested), nothing otherwise.
    static func relevance(for f: Flight, info: WatchFlightInfo?, at d: Date) -> TimelineEntryRelevance {
        let r = WatchRelevance.score(f, info: info, at: d)
        return r.score > 0 ? TimelineEntryRelevance(score: r.score, duration: r.duration) : TimelineEntryRelevance(score: 0)
    }
}

// MARK: - Widget

struct NextFlightComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextFlightComplication", provider: ComplicationTimeline()) { entry in
            ComplicationView(entry: entry)
                .containerBackground(for: .widget) { Color.clear }
        }
        .configurationDisplayName("Next flight")
        .description("Your current or next flight: progress, route, gate and time.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.isLuminanceReduced) private var dimmed
    var entry: ComplicationEntry

    private var now: Date { entry.date }

    var body: some View {
        if let f = entry.flight {
            Group {
                switch family {
                case .accessoryCorner: corner(f)
                case .accessoryInline: inline(f)
                case .accessoryRectangular: rectangular(f)
                default: circular(f)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken(f))
        } else {
            empty
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Contrail. No upcoming flights.")
        }
    }

    /// "BA 117 to New York. On time. Departs in 42 minutes from gate B32." The countdown stays live.
    private func spoken(_ f: Flight) -> Text {
        let ph = FlightClock.phase(f, at: now)
        let d = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        let city = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
        var t = Text("\(f.number) to \(city). \(d >= 5 ? Fmt.delay(d) : ph.label). ")
        if !ph.hasDeparted, f.departure.best > now {
            t = t + Text("Departs in ") + Text(f.departure.best, style: .relative)
            if let g = f.departure.gate { t = t + Text(" from gate \(g)") }
            if gateRecentlyChanged(f, now: now) { t = t + Text(". Gate changed recently") }
        } else if ph.hasDeparted, !ph.isFinished {
            let land = FlightClock.landing(f)
            if land > now { t = t + Text("Lands in ") + Text(land, style: .relative) }
            else { t = t + Text("Lands at \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)) local") }
        } else {
            t = t + Text("Arrival \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)) local")
        }
        if ph.hasDeparted && !ph.isFinished { t = t + Text(". \(Int((progress(f) * 100).rounded())) percent of the way") }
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
        default: Image(systemName: "airplane").widgetAccentable()
        }
    }

    // MARK: Progress

    // Departure countdown before takeoff (the 3 h window), air progress in flight.
    private func progress(_ f: Flight) -> Double {
        let ph = FlightClock.phase(f, at: now)
        if ph.hasDeparted { return FlightClock.gateProgress(f, at: now) }
        let remaining = f.departure.best.timeIntervalSince(now)
        return 1 - min(1, max(0, remaining / relevanceLead))
    }

    /// The span a self-advancing ProgressView(timerInterval:) can cover right now, if any.
    private func timerRange(_ f: Flight) -> ClosedRange<Date>? {
        let ph = FlightClock.phase(f, at: now)
        let r: ClosedRange<Date>
        if ph == .enRoute { r = FlightClock.takeoff(f)...FlightClock.landing(f) }
        else if !ph.hasDeparted { r = f.departure.best.addingTimeInterval(-relevanceLead)...f.departure.best }
        else { return nil }
        return r.lowerBound < r.upperBound && r.contains(now) ? r : nil
    }

    private func minutesToDeparture(_ f: Flight) -> Int {
        max(0, Int(f.departure.best.timeIntervalSince(now) / 60))
    }

    private func shortCountdown(_ f: Flight) -> String {
        let m = minutesToDeparture(f)
        return m >= 60 ? String(localized: "\(m / 60)h") : String(localized: "\(m)m")
    }

    @ViewBuilder private func bar(_ f: Flight) -> some View {
        if !dimmed, let r = timerRange(f) {
            ProgressView(timerInterval: r, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }
        } else {
            ProgressView(value: progress(f))
        }
    }

    // MARK: Families

    private func circular(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        let left = f.departure.best.timeIntervalSince(now)
        return Gauge(value: progress(f)) {
            Text(f.number)
        } currentValueLabel: {
            if ph.hasDeparted {
                VStack(spacing: 0) {
                    Image(systemName: "airplane").font(.caption2)
                    Text(f.arrival.airport.code).font(.system(.caption2, design: .rounded).weight(.bold))
                }
            } else if !dimmed, left > 0, left < 3600 {
                // Under an hour: a self-advancing mm:ss, no need to wait for the next entry.
                Text(timerInterval: now...f.departure.best, countsDown: true, showsHours: false)
                    .font(.system(.caption2, design: .rounded).weight(.bold)).monospacedDigit().minimumScaleFactor(0.6)
            } else {
                Text(shortCountdown(f)).font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit()
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(gateRecentlyChanged(f, now: now) ? Color.orange : CTheme.route)
        .widgetAccentable()
    }

    private func rectangular(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        let tz = ph.hasDeparted ? f.arrival.airport.timeZone : f.departure.airport.timeZone
        let t = ph.hasDeparted ? f.arrival.best : f.departure.best
        let changed = gateRecentlyChanged(f, now: now)
        return VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.headline).widgetAccentable()
                    .lineLimit(1).minimumScaleFactor(0.7)
                Spacer(minLength: 0)
                if let g = f.departure.gate, !ph.hasDeparted {
                    HStack(spacing: 2) {
                        if changed { Image(systemName: "exclamationmark.triangle.fill") }
                        Text("Gate \(g)")
                    }
                    .font(.caption.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            bar(f).tint(CTheme.route).widgetAccentable()
            HStack(spacing: 4) {
                Text(f.number).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(ph.hasDeparted ? String(localized: "Lands") : String(localized: "Departs")).foregroundStyle(.secondary)
                Text(Fmt.time(t, tz: tz)).monospacedDigit()
            }
            .font(.caption).lineLimit(1)
        }
    }

    private func inline(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        if !ph.hasDeparted, f.departure.best > now {
            return Text("\(f.number) \(f.departure.airport.code)→\(f.arrival.airport.code) in \(shortCountdown(f))")
        }
        return Text("\(f.number) \(f.departure.airport.code)→\(f.arrival.airport.code)")
    }

    private func corner(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        return Group {
            if ph.hasDeparted {
                Image(systemName: "airplane").font(.title3)
            } else {
                Text(shortCountdown(f)).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit().minimumScaleFactor(0.6)
            }
        }
        .widgetAccentable()
        .widgetLabel {
            if !dimmed, let r = timerRange(f) {
                ProgressView(timerInterval: r, countsDown: false) {
                    Text("\(f.departure.airport.code) → \(f.arrival.airport.code)")
                } currentValueLabel: { EmptyView() }
                .tint(CTheme.route)
            } else {
                ProgressView(value: progress(f)) {
                    Text("\(f.departure.airport.code) → \(f.arrival.airport.code)")
                }
                .tint(CTheme.route)
            }
        }
    }
}
