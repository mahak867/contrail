import SwiftUI
import WidgetKit

// Today's trip (large), the trip countdown (small and medium) and the latest Contrail Print (small and medium).
// The faces and their pure models are in Shared/ (WidgetFaces.swift, TodayTrip, TripCountdown, PrintSketch), so the
// app can preview the same views.

private func flightLink(_ id: UUID?) -> URL? {
    id.flatMap { URL(string: "contrail://open?id=\($0.uuidString)") }
}

// MARK: - Today's trip

struct TodayTripEntry: TimelineEntry {
    let date: Date
    let day: TodayTrip.Day?
    var relevance: TimelineEntryRelevance? = nil
}

struct TodayTripTimeline: TimelineProvider {
    func placeholder(in context: Context) -> TodayTripEntry { TodayTripEntry(date: .now, day: nil) }

    func getSnapshot(in context: Context, completion: @escaping (TodayTripEntry) -> Void) {
        let now = Date()
        completion(TodayTripEntry(date: now, day: TodayTrip.day(SharedStore.loadFlights(), now: now, buffers: TodayTrip.storedBuffers())))
    }

    /// Same cadence as the Next flight widget: 5-minute entries around a flight, hourly otherwise.
    func getTimeline(in context: Context, completion: @escaping (Timeline<TodayTripEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let buffers = TodayTrip.storedBuffers()
        let plan = WidgetSchedule.plan(flights, now: Date())
        let entries = plan.dates.indices.map { i -> TodayTripEntry in
            let d = plan.dates[i]
            let day = TodayTrip.day(flights, now: d, buffers: buffers)
            let until = i + 1 < plan.dates.count ? plan.dates[i + 1] : plan.reloadAfter
            let current = day.map { $0.legs[$0.currentIndex] }
            return TodayTripEntry(date: d, day: day,
                                  relevance: TimelineEntryRelevance(score: WidgetSchedule.relevance(current, at: d),
                                                                    duration: max(60, until.timeIntervalSince(d))))
        }
        completion(Timeline(entries: entries, policy: .after(plan.reloadAfter)))
    }
}

struct TodaysTripWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TodaysTrip", provider: TodayTripTimeline()) { entry in
            TodayTripFace(day: entry.day, now: entry.date)
                .containerBackground(for: .widget) { WTheme.bg }
                .widgetURL(flightLink(entry.day.map { $0.legs[$0.currentIndex].id }))
        }
        .configurationDisplayName("Today's trip")
        .description("Every leg of today's journey, each connection checked, and when to leave for the airport.")
        .supportedFamilies([.systemLarge])
    }
}

// MARK: - Trip countdown

struct TripCountdownEntry: TimelineEntry {
    let date: Date
    let state: TripCountdown.State?
    var relevance: TimelineEntryRelevance? = nil
}

struct TripCountdownTimeline: TimelineProvider {
    func placeholder(in context: Context) -> TripCountdownEntry { TripCountdownEntry(date: .now, state: nil) }

    func getSnapshot(in context: Context, completion: @escaping (TripCountdownEntry) -> Void) {
        let now = Date()
        completion(TripCountdownEntry(date: now, state: TripCountdown.state(SharedStore.loadFlights(), now: now)))
    }

    /// Counting down, one entry at each midnight at the departure airport; on travel day, the live widget's cadence.
    func getTimeline(in context: Context, completion: @escaping (Timeline<TripCountdownEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let first = TripCountdown.state(flights, now: now)
        let plan: (dates: [Date], reloadAfter: Date)
        if let first, case .countdown = first.mode {
            plan = TripCountdown.timeline(for: first, now: now)
        } else {
            plan = WidgetSchedule.plan(flights, now: now)
        }
        let entries = plan.dates.indices.map { i -> TripCountdownEntry in
            let d = plan.dates[i]
            let s = TripCountdown.state(flights, now: d)
            let until = i + 1 < plan.dates.count ? plan.dates[i + 1] : plan.reloadAfter
            let score: Float = s?.mode == .live ? WidgetSchedule.relevance(s?.flight, at: d) : 0
            return TripCountdownEntry(date: d, state: s,
                                      relevance: TimelineEntryRelevance(score: score, duration: max(60, until.timeIntervalSince(d))))
        }
        completion(Timeline(entries: entries, policy: .after(plan.reloadAfter)))
    }
}

struct TripCountdownWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "TripCountdown", provider: TripCountdownTimeline()) { entry in
            TripCountdownView(entry: entry)
                .containerBackground(for: .widget) { WTheme.bg }
                .widgetURL(flightLink(entry.state?.flight.id))
        }
        .configurationDisplayName("Trip countdown")
        .description("Days to go until your next trip, then the flight itself on the day.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The big number until travel day, then the Next flight widget's own layout for the flight.
struct TripCountdownView: View {
    var entry: TripCountdownEntry

    var body: some View {
        if let s = entry.state {
            switch s.mode {
            case .countdown(let days):
                TripCountdownFamilyFace(state: s, days: days)
            case .live:
                NextFlightView(entry: FlightEntry(date: entry.date, flight: s.flight))
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Image(systemName: "calendar").foregroundStyle(WTheme.route).widgetAccentable()
                Text("No trip coming up").font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct TripCountdownFamilyFace: View {
    var state: TripCountdown.State
    var days: Int
    @Environment(\.widgetFamily) private var family

    var body: some View {
        CountdownFace(state: state, days: days, wide: family == .systemMedium)
    }
}

// MARK: - Latest print

struct LatestPrintEntry: TimelineEntry {
    let date: Date
    let sketch: PrintSketch?
}

struct LatestPrintTimeline: TimelineProvider {
    func placeholder(in context: Context) -> LatestPrintEntry { LatestPrintEntry(date: .now, sketch: nil) }

    func getSnapshot(in context: Context, completion: @escaping (LatestPrintEntry) -> Void) {
        let now = Date()
        completion(LatestPrintEntry(date: now, sketch: PrintSketch.newest(SharedStore.loadFlights(), now: now)))
    }

    /// The print only changes when another flight finishes, so one entry and a rebuild at that moment.
    func getTimeline(in context: Context, completion: @escaping (Timeline<LatestPrintEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let now = Date()
        let entry = LatestPrintEntry(date: now, sketch: PrintSketch.newest(flights, now: now))
        completion(Timeline(entries: [entry], policy: .after(PrintSketch.nextChange(flights, now: now))))
    }
}

struct LatestPrintWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "LatestPrint", provider: LatestPrintTimeline()) { entry in
            LatestPrintView(sketch: entry.sketch)
                .containerBackground(for: .widget) {
                    if entry.sketch == nil { WTheme.bg } else { PrintSketchFace.background(entry.sketch) }
                }
                .widgetURL(flightLink(entry.sketch?.flightID))
        }
        .configurationDisplayName("Latest print")
        .description("The Contrail Print of your most recent flight.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

/// The print face, with the medium layout's wider trail.
struct LatestPrintView: View {
    var sketch: PrintSketch?
    @Environment(\.widgetFamily) private var family

    var body: some View {
        PrintSketchFace(sketch: sketch, wide: family == .systemMedium)
    }
}
