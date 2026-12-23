import WidgetKit
import SwiftUI

// Trip overview for the Mac desktop and the iPad home screen (large and extra large). The leg in the air, or the next
// one, sits up front with its countdown, gate and delay; every leg of the trip is listed below it.
// Self-contained on purpose: the Mac widget extension compiles this file and Shared/ only, so nothing here may use
// the iPhone widgets' other types.

struct DesktopWidget: Widget {
    let kind = "ContrailDesktopTrip"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: DesktopTripTimeline()) { entry in
            DesktopTripView(entry: entry)
                .containerBackground(for: .widget) { DesktopPalette.background }
                .widgetURL(entry.trip.map { URL(string: "contrail://open?id=\($0.current.id.uuidString)")! })
        }
        .configurationDisplayName("Trip overview")
        .description("Every leg of your trip, with the next one up front.")
        .supportedFamilies([.systemLarge, .systemExtraLarge])
    }
}

struct DesktopTripEntry: TimelineEntry {
    let date: Date
    let trip: TripOverview.Summary?
}

struct DesktopTripTimeline: TimelineProvider {
    func placeholder(in context: Context) -> DesktopTripEntry {
        let now = Date()
        return DesktopTripEntry(date: now, trip: TripOverview.trip(WidgetSample.today(now: now), now: now))
    }

    func getSnapshot(in context: Context, completion: @escaping (DesktopTripEntry) -> Void) {
        let now = Date()
        let trip = TripOverview.trip(SharedStore.loadFlights(), now: now)
        if context.isPreview && trip == nil { completion(placeholder(in: context)); return }
        completion(DesktopTripEntry(date: now, trip: trip))
    }

    /// Same cadence as the Next Flight widget: 5-minute entries around a flight, hourly otherwise.
    func getTimeline(in context: Context, completion: @escaping (Timeline<DesktopTripEntry>) -> Void) {
        let flights = SharedStore.loadFlights()
        let plan = WidgetSchedule.plan(flights, now: Date())
        let entries = plan.dates.map { DesktopTripEntry(date: $0, trip: TripOverview.trip(flights, now: $0)) }
        completion(Timeline(entries: entries, policy: .after(plan.reloadAfter)))
    }
}

enum DesktopPalette {
    static let background = Color(red: 0.03, green: 0.04, blue: 0.07)
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)
    static let ok = Color(red: 0.24, green: 0.81, blue: 0.56)
    static let warn = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let bad = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let secondary = Color.white.opacity(0.65)

    static func color(_ ph: FlightPhase, delay: Int) -> Color {
        switch ph {
        case .cancelled, .diverted: return bad
        case .enRoute, .taxiOut, .landed: return sky
        case .boarding, .gateClosed: return route
        case .arrived: return secondary
        default: return delay >= 15 ? warn : ok
        }
    }
}

struct DesktopTripView: View {
    let entry: DesktopTripEntry
    @Environment(\.widgetFamily) private var family

    private var rowLimit: Int { family == .systemExtraLarge ? 8 : 3 }

    var body: some View {
        if let trip = entry.trip {
            VStack(alignment: .leading, spacing: 10) {
                header(trip)
                DesktopCurrentLeg(flight: trip.current, now: entry.date)
                if trip.legs.count > 1 {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(height: 1)
                    legList(trip)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "airplane.departure").font(.largeTitle).foregroundStyle(DesktopPalette.sky)
                Text("No upcoming flights").font(.headline)
                Text("Flights you add in Contrail show up here with every leg of the trip.")
                    .font(.caption).foregroundStyle(DesktopPalette.secondary).multilineTextAlignment(.center)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func header(_ trip: TripOverview.Summary) -> some View {
        let first = trip.legs[0], last = trip.legs[trip.legs.count - 1]
        let startDay = Fmt.day(trip.start, tz: first.departure.airport.timeZone)
        let endDay = Fmt.day(trip.end, tz: last.arrival.airport.timeZone)
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: trip.route).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
                Text(verbatim: startDay == endDay ? startDay : "\(startDay) – \(endDay)")
                    .font(.caption).foregroundStyle(DesktopPalette.secondary)
            }
            Spacer(minLength: 6)
            if trip.legs.count > 1 {
                Text("Leg \(trip.currentIndex + 1) of \(trip.legs.count)")
                    .font(.caption.weight(.semibold)).foregroundStyle(DesktopPalette.sky)
            }
        }
    }

    @ViewBuilder
    private func legList(_ trip: TripOverview.Summary) -> some View {
        let shown = TripOverview.visibleLegs(count: trip.legs.count, current: trip.currentIndex, limit: rowLimit)
        if family == .systemExtraLarge {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], alignment: .leading, spacing: 6) {
                ForEach(shown, id: \.self) { i in DesktopLegRow(flight: trip.legs[i], now: entry.date, isCurrent: i == trip.currentIndex) }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(shown, id: \.self) { i in DesktopLegRow(flight: trip.legs[i], now: entry.date, isCurrent: i == trip.currentIndex) }
            }
        }
        let hidden = trip.legs.count - shown.count
        if hidden > 0 {
            Text("+\(hidden) more").font(.caption2).foregroundStyle(DesktopPalette.secondary)
        }
    }
}

struct DesktopCurrentLeg: View {
    let flight: Flight
    let now: Date

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let delay = flight.departure.delayMinutes
        let tint = DesktopPalette.color(ph, delay: delay)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(verbatim: flight.number).font(.title3.weight(.bold))
                Text(verbatim: flight.airlineName).font(.subheadline).foregroundStyle(DesktopPalette.secondary).lineLimit(1)
                Spacer(minLength: 4)
                Text(verbatim: ph.label).font(.caption.weight(.semibold)).foregroundStyle(tint)
            }
            HStack(alignment: .top) {
                endpoint(flight.departure, alignment: .leading)
                Spacer(minLength: 6)
                Image(systemName: "airplane").font(.body).foregroundStyle(tint).padding(.top, 4)
                Spacer(minLength: 6)
                endpoint(flight.arrival, alignment: .trailing)
            }
            ProgressView(value: ph.hasDeparted ? FlightClock.airProgress(flight, at: now) : 0).tint(tint)
            HStack(spacing: 12) {
                Text(verbatim: flight.statusLine(now: now)).font(.caption.weight(.medium)).lineLimit(1)
                Spacer(minLength: 4)
                if !ph.hasDeparted {
                    if let g = flight.departure.gate, !g.isEmpty {
                        Text("Gate \(g)").font(.caption.weight(.semibold)).foregroundStyle(DesktopPalette.route)
                    } else {
                        Text("Gate TBA").font(.caption).foregroundStyle(DesktopPalette.secondary)
                    }
                    if let t = flight.departure.terminal, !t.isEmpty {
                        Text("Terminal \(t)").font(.caption).foregroundStyle(DesktopPalette.secondary)
                    }
                } else if let b = flight.arrival.baggageBelt, !b.isEmpty {
                    Text("Belt \(b)").font(.caption).foregroundStyle(DesktopPalette.secondary)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func endpoint(_ e: FlightEndpoint, alignment: HorizontalAlignment) -> some View {
        let tz = e.airport.timeZone
        return VStack(alignment: alignment, spacing: 1) {
            Text(verbatim: e.airport.code).font(.title2.weight(.bold)).monospaced()
            Text(verbatim: e.airport.city).font(.caption2).foregroundStyle(DesktopPalette.secondary).lineLimit(1)
            HStack(spacing: 4) {
                if abs(e.delayMinutes) >= 5 {
                    Text(verbatim: Fmt.time(e.scheduled, tz: tz)).font(.caption2).strikethrough().foregroundStyle(DesktopPalette.secondary)
                }
                Text(verbatim: Fmt.time(e.best, tz: tz)).font(.caption.weight(.semibold))
                    .foregroundStyle(e.delayMinutes >= 15 ? DesktopPalette.warn : .white)
            }
        }
    }
}

struct DesktopLegRow: View {
    let flight: Flight
    let now: Date
    let isCurrent: Bool

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let tz = flight.departure.airport.timeZone
        let delay = flight.departure.delayMinutes
        HStack(spacing: 8) {
            Circle().fill(DesktopPalette.color(ph, delay: delay)).frame(width: 7, height: 7)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: "\(flight.departure.airport.code) → \(flight.arrival.airport.code)").font(.subheadline.weight(.semibold))
                Text(verbatim: "\(flight.number) · \(Fmt.day(flight.departure.best, tz: tz)) \(Fmt.time(flight.departure.best, tz: tz))")
                    .font(.caption).foregroundStyle(DesktopPalette.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Text(verbatim: trailing(ph, delay: delay)).font(.caption.weight(.medium))
                .foregroundStyle(DesktopPalette.color(ph, delay: delay)).lineLimit(1)
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
        .background(isCurrent ? Color.white.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func trailing(_ ph: FlightPhase, delay: Int) -> String {
        if ph.hasDeparted || ph.isFinished { return ph.label }
        if delay >= 15 { return Fmt.delay(delay) }
        if let g = flight.departure.gate, !g.isEmpty { return String(localized: "Gate \(g)") }
        return ph.label
    }
}
