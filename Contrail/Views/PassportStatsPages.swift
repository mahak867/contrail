import SwiftUI

// MARK: - New computed stats

extension PassportStats {
    /// A flight counts as long haul above this great-circle distance.
    static let longHaulKm: Double = 4_800
    /// A departure (or arrival) this many minutes late or more counts as a delay. Matches `Fmt.delay`, which calls less than 5 "On time".
    static let delayThresholdMinutes = 5

    var longHaulCount: Int { flights.filter { $0.distanceKm > Self.longHaulKm }.count }

    /// Minutes lost to delay on one completed flight: the departure delay, or the arrival delay when the
    /// departure has no revised or actual time. Early and on-time flights lose nothing.
    static func lostMinutes(_ f: Flight) -> Int {
        let hasDeparture = f.departure.actual != nil || f.departure.revised != nil
        let raw = hasDeparture ? f.departure.delayMinutes : f.arrival.delayMinutes
        return max(0, raw)
    }

    struct DelayGroup: Identifiable, Hashable {
        var name: String
        var detail: String
        var minutes: Int
        var flights: Int
        var id: String { name }
    }

    struct DelaySummary {
        /// Completed flights that were `delayThresholdMinutes` late or more.
        var delayed: [Flight]
        var totalLostMinutes: Int
        var averageLateMinutes: Int
        var worst: Flight?
        var worstMinutes: Int
        var byAirline: [DelayGroup]
        var byDepartureAirport: [DelayGroup]
    }

    var delaySummary: DelaySummary {
        let late = flights.map { ($0, Self.lostMinutes($0)) }.filter { $0.1 >= Self.delayThresholdMinutes }
        let total = late.reduce(0) { $0 + $1.1 }
        let worst = late.max { $0.1 < $1.1 }

        func group(_ key: (Flight) -> (String, String)) -> [DelayGroup] {
            var m: [String: DelayGroup] = [:]
            for (f, mins) in late {
                let (k, d) = key(f)
                guard !k.isEmpty else { continue }
                var g = m[k] ?? DelayGroup(name: k, detail: d, minutes: 0, flights: 0)
                g.minutes += mins
                g.flights += 1
                m[k] = g
            }
            return m.values.sorted { $0.minutes > $1.minutes || ($0.minutes == $1.minutes && $0.name < $1.name) }
        }
        return DelaySummary(
            delayed: late.map(\.0),
            totalLostMinutes: total,
            averageLateMinutes: late.isEmpty ? 0 : Int((Double(total) / Double(late.count)).rounded()),
            worst: worst?.0,
            worstMinutes: worst?.1 ?? 0,
            byAirline: group { ($0.airlineName.isEmpty ? $0.airlineIATA : $0.airlineName, $0.airlineIATA) },
            byDepartureAirport: group { ($0.departure.airport.code, $0.departure.airport.city) })
    }

    struct TailCount: Identifiable, Hashable {
        var registration: String
        var count: Int
        var model: String
        var id: String { registration }
    }

    /// Registrations flown with how often, most flown first.
    var tailCounts: [TailCount] {
        var counts: [String: (Int, String)] = [:]
        for f in flights {
            guard let r = f.aircraft?.registration?.trimmingCharacters(in: .whitespaces).uppercased(), !r.isEmpty else { continue }
            var e = counts[r] ?? (0, "")
            e.0 += 1
            if e.1.isEmpty { e.1 = f.aircraft?.model ?? "" }
            counts[r] = e
        }
        return counts.map { TailCount(registration: $0.key, count: $0.value.0, model: $0.value.1) }
            .sorted { $0.count > $1.count || ($0.count == $1.count && $0.registration < $1.registration) }
    }

    /// The airport record for a code, from any flight in these stats.
    func airport(code: String) -> AirportRef? {
        for f in flights {
            if f.departure.airport.code == code { return f.departure.airport }
            if f.arrival.airport.code == code { return f.arrival.airport }
        }
        return nil
    }
}

// MARK: - Scaffold for pushed stats pages

/// Pushed stats pages: a normal navigation title, or in the map shell (no navigation bar) a round back button and a title.
struct PassportDetailScaffold<Content: View>: View {
    var title: String
    @ViewBuilder var content: Content
    @Environment(\.shell) private var shell

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                content
            }
            .padding(16)
        }
        .background(shell.isShell ? Theme.sheet : Theme.ground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
    }
}

// MARK: - All flight stats

/// The detailed numbers behind the logbook hero: tiles, records, charts and top lists.
struct AllFlightStatsView: View {
    var stats: PassportStats
    var year: Int?
    var miles: Bool
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animates = !reduceMotion
        let tileColumns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())]
        PassportDetailScaffold(title: String(localized: "All flight stats")) {
            LazyVGrid(columns: tileColumns, spacing: 12) {
                StatTile(animates: animates, value: "\(stats.flights.count)", label: String(localized: "Flights"), target: Double(stats.flights.count)) { "\(Int($0.rounded()))" }
                StatTile(animates: animates, value: Fmt.distance(stats.totalKm, miles: miles), label: String(localized: "Distance"), target: stats.totalKm) { Fmt.distance($0, miles: miles) }
                StatTile(animates: animates, value: Fmt.hours(stats.airborneHours), label: String(localized: "In the air"),
                         spoken: Fmt.spokenMeasurement(stats.airborneHours.rounded(), UnitDuration.hours), target: stats.airborneHours) { Fmt.hours($0) }
                StatTile(animates: animates, value: "\(stats.airports.count)", label: String(localized: "Airports"), target: Double(stats.airports.count)) { "\(Int($0.rounded()))" }
                StatTile(animates: animates, value: "\(stats.countries.count)", label: String(localized: "Countries"), target: Double(stats.countries.count)) { "\(Int($0.rounded()))" }
                StatTile(animates: animates, value: "\(stats.airlines.count)", label: String(localized: "Airlines"), target: Double(stats.airlines.count)) { "\(Int($0.rounded()))" }
                StatTile(animates: animates, value: "\(Fmt.number(stats.earthLaps, digits: 2))×", label: String(localized: "Around the Earth"), target: stats.earthLaps) { "\(Fmt.number($0, digits: 2))×" }
                StatTile(animates: animates, value: "\(Fmt.number(stats.moonShare * 100, digits: 1))%", label: String(localized: "Of the way to the Moon"), target: stats.moonShare * 100) { "\(Fmt.number($0, digits: 1))%" }
                StatTile(animates: animates, value: "\(stats.timeZonesCrossed)", label: String(localized: "Time zones crossed"), target: Double(stats.timeZonesCrossed)) { "\(Int($0.rounded()))" }
                StatTile(animates: animates, value: "\(stats.nightFlights)", label: String(localized: "Night departures"), target: Double(stats.nightFlights)) { "\(Int($0.rounded()))" }
                if let r = stats.onTimeRate { StatTile(animates: animates, value: "\(Int((r * 100).rounded()))%", label: String(localized: "Arrived on time"), target: r * 100) { "\(Int($0.rounded()))%" } }
                StatTile(animates: animates, value: "≈ \(Fmt.number(stats.co2Kg / 1000, digits: 1)) t", label: String(localized: "CO₂ (estimate)"), target: stats.co2Kg / 1000) { "≈ \(Fmt.number($0, digits: 1)) t" }
            }

            Card(title: String(localized: "Records"), systemImage: "trophy") {
                if let l = stats.longest { RecordRow(title: String(localized: "Longest"), flight: l, miles: miles) }
                if let s = stats.shortest, s.id != stats.longest?.id { RecordRow(title: String(localized: "Shortest"), flight: s, miles: miles) }
                if let r = stats.routes.first { Text("Most flown route: \(r.name) (\(r.count)×)").font(.subheadline) }
                if stats.flights.isEmpty { Text("Your completed flights build your Passport.").foregroundStyle(Theme.muted) }
            }

            MonthlyChartCard(stats: stats, year: year)
            TopList(title: String(localized: "Airports"), icon: "building.columns", items: stats.airports)
            TopList(title: String(localized: "Airlines"), icon: "airplane.circle", items: stats.airlines)
            ReasonsCard(stats: stats)
            LayoversCard(stats: stats)
            if !stats.countries.isEmpty {
                Card(title: String(localized: "Countries"), systemImage: "flag") {
                    Text(stats.countries.joined(separator: " · ")).font(.subheadline)
                }
            }
        }
    }
}

// MARK: - Aircraft stats

struct AircraftStatsView: View {
    var stats: PassportStats

    var body: some View {
        let tails = stats.tailCounts
        PassportDetailScaffold(title: String(localized: "All aircraft stats")) {
            AircraftReportCard(stats: stats)
            TopList(title: String(localized: "Aircraft"), icon: "airplane", items: stats.aircraft)
            Card(title: String(localized: "Tail numbers flown"), systemImage: "number") {
                if tails.isEmpty {
                    Text("Registrations appear as your flights fill them in.").font(.footnote).foregroundStyle(Theme.muted)
                }
                ForEach(tails.prefix(60)) { t in
                    HStack(alignment: .firstTextBaseline) {
                        Text(t.registration).font(.subheadline.weight(.semibold).monospaced())
                        if !t.model.isEmpty { Text(t.model).font(.caption).foregroundStyle(Theme.muted).lineLimit(1) }
                        Spacer(minLength: 8)
                        Text("\(t.count)×").font(.subheadline.monospacedDigit())
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(t.model.isEmpty ? t.registration : "\(t.registration), \(t.model)")
                    .accessibilityValue(Fmt.flights(t.count))
                }
                if tails.count > 60 { Text("and \(tails.count - 60) more").font(.caption).foregroundStyle(Theme.muted) }
            }
        }
    }
}

// MARK: - Delay stats

struct DelayStatsView: View {
    /// Completed flights in scope.
    var stats: PassportStats
    /// Every flight in scope, so cancelled and diverted ones can be counted.
    var scopeFlights: [Flight]
    @State private var ledger: [ForecastLedger.Entry] = []
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let d = stats.delaySummary
        let mine = scopeFlights.filter { !$0.isFriend }
        let cancelled = mine.filter { $0.phase == .cancelled }.count
        let diverted = mine.filter { $0.phase == .diverted }.count
        let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible()), GridItem(.flexible())]
        PassportDetailScaffold(title: String(localized: "All delay stats")) {
            LazyVGrid(columns: columns, spacing: 12) {
                StatTile(value: Fmt.number(Double(d.totalLostMinutes)), label: String(localized: "Minutes lost"))
                StatTile(value: d.delayed.isEmpty ? "0" : Fmt.delay(d.averageLateMinutes), label: String(localized: "Average delay"),
                         spoken: d.delayed.isEmpty ? nil : Fmt.spokenDelay(d.averageLateMinutes))
                StatTile(value: stats.onTimeRate.map { "\(Int(($0 * 100).rounded()))%" } ?? "–", label: String(localized: "On time"))
                StatTile(value: "\(d.delayed.count)", label: String(localized: "Delayed flights"))
                StatTile(value: "\(cancelled)", label: String(localized: "Cancelled"))
                StatTile(value: "\(diverted)", label: String(localized: "Diverted"))
            }

            Card(title: String(localized: "Worst delay"), systemImage: "exclamationmark.triangle") {
                if let w = d.worst {
                    PassportFlightLink(id: w.id) { PassportFlightRow(flight: w, compact: false) }
                    Text("\(Fmt.duration(Double(d.worstMinutes) * 60)) late").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.warn)
                } else {
                    Text("No delayed flights yet.").font(.footnote).foregroundStyle(Theme.muted)
                }
            }

            DelayBarCard(title: String(localized: "Delays by airline"), icon: "airplane.circle", groups: d.byAirline)
            DelayBarCard(title: String(localized: "Delays by departure airport"), icon: "building.columns", groups: d.byDepartureAirport)

            Card(title: String(localized: "Forecast track record"), systemImage: "scope") {
                let s = ForecastLedger.summary(of: ledger)
                if s.count == 0 {
                    Text("Once flights you track have left the gate, this compares our delay forecast with what happened.").font(.footnote).foregroundStyle(Theme.muted)
                } else {
                    Text("Within 15 minutes on \(s.within15) of \(s.count) forecasts.").font(.subheadline.weight(.semibold))
                    Text("Average miss: \(Fmt.number(s.meanAbsError, digits: 1)) minutes. Kept on this device.").font(.caption).foregroundStyle(Theme.muted)
                }
            }
        }
        .task { ledger = ForecastLedger.load() }
    }
}

/// Bars of minutes lost, longest first.
private struct DelayBarCard: View {
    var title: String
    var icon: String
    var groups: [PassportStats.DelayGroup]
    @State private var expanded = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Card(title: title, systemImage: icon) {
            if groups.isEmpty {
                Text("No delayed flights yet.").font(.footnote).foregroundStyle(Theme.muted)
            }
            let maxMinutes = max(1, groups.first?.minutes ?? 1)
            ForEach(groups.prefix(expanded ? 30 : 5)) { g in
                let stacked = typeSize.isAccessibilitySize
                let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Text(g.name).font(.subheadline.weight(.semibold)).lineLimit(stacked ? 3 : 1)
                        .frame(width: stacked ? nil : 120, alignment: .leading)
                    HStack(spacing: 10) {
                        GeometryReader { geo in
                            Capsule().fill(Theme.warn.opacity(0.8)).frame(width: max(4, geo.size.width * CGFloat(g.minutes) / CGFloat(maxMinutes)))
                        }.frame(height: 6)
                        Text(Fmt.duration(Double(g.minutes) * 60)).font(.caption.monospacedDigit()).frame(minWidth: 52, alignment: .trailing)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(g.detail.isEmpty || g.detail == g.name ? g.name : "\(g.name), \(g.detail)")
                .accessibilityValue("\(Fmt.spokenDuration(Double(g.minutes) * 60)), \(Fmt.flights(g.flights))")
            }
            if groups.count > 5 {
                Button(expanded ? String(localized: "Show less") : String(localized: "Show all \(groups.count)")) { expanded.toggle() }
                    .font(.footnote)
                    .frame(minHeight: 44)
            }
        }
    }
}
