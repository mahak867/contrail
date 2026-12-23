import SwiftUI

/// Other nonstop flights to the same airport, loaded on request because it costs one data request.
struct AlternatesCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    var cancelled: Bool
    @State private var options: [AlternateFlights.Option]?
    @State private var loading = false
    @State private var failed = false

    var body: some View {
        let from = flight.departure.airport.code, to = flight.arrival.airport.code
        DetailCard(title: String(localized: "Other nonstop flights"), systemImage: "arrow.triangle.branch") {
            if let options {
                if options.isEmpty {
                    Text(cancelled
                         ? String(localized: "No other nonstop flights from \(from) to \(to) in the next \(AlternateFlights.searchHours) hours.")
                         : String(localized: "No nonstop flight from \(from) to \(to) leaves before yours now does."))
                        .font(.footnote).foregroundStyle(Theme.muted)
                } else {
                    VStack(spacing: 10) {
                        ForEach(options) { o in row(o) }
                    }
                    Text("Show one of these to the airline when you ask to be moved. Seats aren't shown, so check with them.")
                        .font(.caption2).foregroundStyle(Theme.muted)
                }
            } else {
                Text("Check \(from)'s departures for the next \(AlternateFlights.searchHours) hours. Uses 1 of your monthly flight lookups.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                Button { Task { await load() } } label: {
                    if loading { ProgressView() } else { Label("Find other flights", systemImage: "magnifyingglass") }
                }
                .buttonStyle(.bordered)
                .disabled(loading)
            }
            if failed {
                Text("Couldn't load the departures board. Try again in a minute.")
                    .font(.caption).foregroundStyle(Theme.warn)
            }
        }
        .task { if ScreenshotScenario.isActive && options == nil { await load() } }
    }

    private func row(_ o: AlternateFlights.Option) -> some View {
        let tz = flight.departure.airport.timeZone
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(Fmt.time(o.row.best, tz: tz))
                .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                .frame(minWidth: 76, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(o.row.number).font(.subheadline.weight(.semibold))
                    if o.sameAirline {
                        Text("Same airline")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.route.opacity(0.15), in: Capsule())
                            .foregroundStyle(Theme.route)
                    }
                }
                Text(detail(o)).font(.caption).foregroundStyle(Theme.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ o: AlternateFlights.Option) -> String {
        var parts: [String] = []
        if !o.row.airline.isEmpty { parts.append(o.row.airline) }
        if let g = o.row.gate, !g.isEmpty { parts.append(String(localized: "Gate \(g)")) }
        if o.row.revised != nil, o.row.revised != o.row.scheduled { parts.append(o.row.statusLabel) }
        if let m = o.minutesEarlier, m > 0 { parts.append(String(localized: "\(Fmt.duration(Double(m) * 60)) before yours")) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        failed = false
        defer { loading = false }
        do {
            let board = try await model.provider.board(flight.departure.airport, from: .now, hours: AlternateFlights.searchHours)
            options = AlternateFlights.options(for: flight, cancelled: cancelled, departures: board.departures, now: .now)
        } catch {
            failed = true
        }
    }
}
