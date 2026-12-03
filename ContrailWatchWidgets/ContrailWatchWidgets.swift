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

// MARK: - Timeline

struct ComplicationEntry: TimelineEntry {
    let date: Date
    let flight: Flight?
}

/// Reads the same flights.json the watch app caches, from the shared App Group container.
struct ComplicationTimeline: TimelineProvider {
    func placeholder(in context: Context) -> ComplicationEntry { ComplicationEntry(date: .now, flight: nil) }

    func getSnapshot(in context: Context, completion: @escaping (ComplicationEntry) -> Void) {
        let now = Date()
        completion(ComplicationEntry(date: now, flight: SharedStore.featuredFlight(in: SharedStore.loadFlights(), now: now)))
    }

    /// An entry every 5 minutes for 2 hours; the watch app reloads timelines whenever the phone sends new data.
    func getTimeline(in context: Context, completion: @escaping (Timeline<ComplicationEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let entries = (0..<24).map { i -> ComplicationEntry in
            let d = now.addingTimeInterval(Double(i) * 300)
            return ComplicationEntry(date: d, flight: SharedStore.featuredFlight(in: flights, now: d))
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(2 * 3600))))
    }
}

// MARK: - Widget

struct NextFlightComplication: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextFlightComplication", provider: ComplicationTimeline()) { entry in
            ComplicationView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Next flight")
        .description("Your current or next flight: progress, route, gate and time.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular, .accessoryInline, .accessoryCorner])
    }
}

struct ComplicationView: View {
    @Environment(\.widgetFamily) private var family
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

    // Departure countdown before takeoff, landing progress in the air.
    private func progress(_ f: Flight) -> Double {
        let ph = FlightClock.phase(f, at: now)
        if ph.hasDeparted { return FlightClock.gateProgress(f, at: now) }
        let remaining = f.departure.best.timeIntervalSince(now)
        return 1 - min(1, max(0, remaining / (3 * 3600)))
    }

    private func minutesToDeparture(_ f: Flight) -> Int {
        max(0, Int(f.departure.best.timeIntervalSince(now) / 60))
    }

    private func shortCountdown(_ f: Flight) -> String {
        let m = minutesToDeparture(f)
        return m >= 60 ? String(localized: "\(m / 60)h") : String(localized: "\(m)m")
    }

    private func circular(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        return Gauge(value: progress(f)) {
            Text(f.number)
        } currentValueLabel: {
            if ph.hasDeparted {
                VStack(spacing: 0) {
                    Image(systemName: "airplane").font(.caption2)
                    Text(f.arrival.airport.code).font(.system(.caption2, design: .rounded).weight(.bold))
                }
            } else {
                Text(shortCountdown(f)).font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit()
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(CTheme.route)
        .widgetAccentable()
    }

    private func rectangular(_ f: Flight) -> some View {
        let ph = FlightClock.phase(f, at: now)
        let tz = ph.hasDeparted ? f.arrival.airport.timeZone : f.departure.airport.timeZone
        let t = ph.hasDeparted ? f.arrival.best : f.departure.best
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(f.number).font(.headline).widgetAccentable()
                Spacer(minLength: 0)
                if let g = f.departure.gate, !ph.hasDeparted { Text("Gate \(g)").font(.caption.weight(.semibold)) }
            }
            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.body.weight(.semibold))
            HStack(spacing: 4) {
                Text(ph.hasDeparted ? String(localized: "Lands") : String(localized: "Departs")).foregroundStyle(.secondary)
                Text(Fmt.time(t, tz: tz)).monospacedDigit()
            }.font(.caption)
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
        Image(systemName: "airplane")
            .font(.title3)
            .widgetAccentable()
            .widgetLabel {
                ProgressView(value: progress(f)) {
                    Text("\(f.departure.airport.code) → \(f.arrival.airport.code)")
                }
                .tint(CTheme.route)
            }
    }
}
