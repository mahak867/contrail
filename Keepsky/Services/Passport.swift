import Foundation

struct PassportStats {
    struct Count: Identifiable { var id: String { name }; var name: String; var detail: String; var count: Int }

    var flights: [Flight]
    var totalKm: Double
    var airborneHours: Double
    var airports: [Count]
    var airlines: [Count]
    var aircraft: [Count]
    var routes: [Count]
    var countries: [String]
    var longest: Flight?
    var shortest: Flight?
    var onTimeRate: Double?
    var averageDelay: Double?
    var timeZonesCrossed: Int
    var co2Kg: Double
    var nightFlights: Int

    var earthLaps: Double { totalKm / GeoMath.earthCircumferenceKm }
    var moonShare: Double { totalKm / GeoMath.moonDistanceKm }

    init(_ all: [Flight], now: Date = .now) {
        let done = all.filter { !$0.isFriend && $0.phase != .cancelled && $0.arrival.best <= now }
        flights = done
        totalKm = done.reduce(0) { $0 + $1.distanceKm }
        airborneHours = done.reduce(0) { $0 + FlightClock.landing($1).timeIntervalSince(FlightClock.takeoff($1)) } / 3600

        func tally(_ keys: [(String, String)]) -> [Count] {
            var c: [String: (String, Int)] = [:]
            for (k, d) in keys where !k.isEmpty { c[k, default: (d, 0)].1 += 1 }
            return c.map { Count(name: $0.key, detail: $0.value.0, count: $0.value.1) }.sorted { $0.count > $1.count || ($0.count == $1.count && $0.name < $1.name) }
        }
        airports = tally(done.flatMap { [($0.departure.airport.code, $0.departure.airport.city), ($0.arrival.airport.code, $0.arrival.airport.city)] })
        airlines = tally(done.map { ($0.airlineName.isEmpty ? $0.airlineIATA : $0.airlineName, $0.airlineIATA) })
        aircraft = tally(done.map { ($0.aircraft?.model ?? "", $0.aircraft?.registration ?? "") })
        routes = tally(done.map { f in
            let pair = [f.departure.airport.code, f.arrival.airport.code].sorted()
            return ("\(pair[0])–\(pair[1])", "\(Int(f.distanceKm)) km")
        })
        countries = Array(Set(done.flatMap { [$0.departure.airport.country, $0.arrival.airport.country] }.filter { !$0.isEmpty })).sorted()
        longest = done.max { $0.distanceKm < $1.distanceKm }
        shortest = done.min { $0.distanceKm < $1.distanceKm }
        let withData = done.filter { $0.source != .imported && $0.source != .manual }
        if !withData.isEmpty {
            onTimeRate = Double(withData.filter { $0.arrival.delayMinutes < 15 }.count) / Double(withData.count)
            averageDelay = withData.reduce(0) { $0 + Double(max(0, $1.arrival.delayMinutes)) } / Double(withData.count)
        }
        timeZonesCrossed = done.reduce(0) {
            $0 + abs($1.arrival.airport.timeZone.secondsFromGMT(for: $1.arrival.best) - $1.departure.airport.timeZone.secondsFromGMT(for: $1.departure.best)) / 3600
        }
        co2Kg = done.reduce(0) { $0 + Emissions.kgCO2(distanceKm: $1.distanceKm, cabin: $1.cabin) }
        nightFlights = done.filter { !SunMath.isDaylight(at: $0.departure.airport.coordinate, date: FlightClock.takeoff($0)) }.count
    }

    static func years(in flights: [Flight]) -> [Int] {
        Array(Set(flights.filter { !$0.isFriend }.map { Calendar.current.component(.year, from: $0.departure.scheduled) })).sorted(by: >)
    }
}

/// Plain-English search over past flights: "longest flight this year", "flights to Tokyo", "delayed in 2025", "A350", "BA".
enum FlightSearch {
    static func run(_ query: String, in flights: [Flight], now: Date = .now) -> (results: [Flight], explanation: String) {
        var q = query.lowercased().trimmingCharacters(in: .whitespaces)
        var pool = flights.filter { !$0.isFriend }
        var notes: [String] = []
        let cal = Calendar.current
        let thisYear = cal.component(.year, from: now)

        if q.contains("this year") { pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == thisYear }; notes.append(String(localized: "in \(String(thisYear))")); q = q.replacingOccurrences(of: "this year", with: "") }
        if q.contains("last year") { pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == thisYear - 1 }; notes.append(String(localized: "in \(String(thisYear - 1))")); q = q.replacingOccurrences(of: "last year", with: "") }
        if let r = q.range(of: "\\b(19|20)[0-9]{2}\\b", options: .regularExpression), let y = Int(q[r]) {
            pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == y }; notes.append(String(localized: "in \(String(y))")); q.removeSubrange(r)
        }
        if q.contains("upcoming") || q.contains("next") { pool = pool.filter { $0.departure.best > now }; notes.append(String(localized: "upcoming")) }
        if q.contains("past") || q.contains("previous") { pool = pool.filter { $0.arrival.best <= now }; notes.append(String(localized: "past")) }
        if q.contains("delayed") || q.contains("late") { pool = pool.filter { $0.arrival.delayMinutes >= 15 }; notes.append(String(localized: "delayed 15+ min")) }
        if q.contains("cancel") { pool = pool.filter { $0.phase == .cancelled }; notes.append(String(localized: "cancelled")) }
        if q.contains("night") || q.contains("red-eye") || q.contains("redeye") {
            pool = pool.filter { !SunMath.isDaylight(at: $0.departure.airport.coordinate, date: FlightClock.takeoff($0)) }; notes.append(String(localized: "departing in darkness"))
        }
        if q.contains("international") { pool = pool.filter(FlightClock.isInternational); notes.append(String(localized: "international")) }
        if q.contains("domestic") { pool = pool.filter { !FlightClock.isInternational($0) }; notes.append(String(localized: "domestic")) }

        func place(after word: String) -> String? {
            guard let r = q.range(of: "\(word) ([a-z ]+?)(?: in | on | with |$)", options: .regularExpression) else { return nil }
            return String(q[r]).replacingOccurrences(of: word + " ", with: "").replacingOccurrences(of: " in ", with: "")
                .replacingOccurrences(of: " on ", with: "").replacingOccurrences(of: " with ", with: "").trimmingCharacters(in: .whitespaces)
        }
        func matchesPlace(_ a: AirportRef, _ p: String) -> Bool {
            let fold = AirportDatabase.fold
            return a.code.lowercased() == p || fold(a.city).contains(p) || fold(a.country).contains(p) || fold(a.name).contains(p)
        }
        if let p = place(after: "to"), !p.isEmpty { pool = pool.filter { matchesPlace($0.arrival.airport, p) }; notes.append(String(localized: "to \(p)")) }
        if let p = place(after: "from"), !p.isEmpty { pool = pool.filter { matchesPlace($0.departure.airport, p) }; notes.append(String(localized: "from \(p)")) }

        var results = pool
        let leftover = q.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !["flight", "flights", "my", "the", "longest", "shortest", "most", "all", "show", "to", "from", "in", "on", "delayed", "late", "upcoming", "past", "night", "international", "domestic", "next", "with", "cancelled", "canceled", "what", "was", "is", "which"].contains($0) }
        func fields(_ f: Flight) -> [String] {
            let parts: [String?] = [f.number, f.airlineName, f.airlineIATA, f.aircraft?.model, f.aircraft?.registration,
                                    f.departure.airport.city, f.arrival.airport.city, f.departure.airport.code, f.arrival.airport.code, f.notes, f.seat]
            return parts.compactMap { $0 }
        }
        for w in leftover {
            results = results.filter { f in fields(f).contains { $0.lowercased().contains(w) } }
            notes.append(String(localized: "matching “\(w)”"))
        }

        if q.contains("longest") { results = Array(results.sorted { $0.distanceKm > $1.distanceKm }.prefix(q.contains("flights") ? 10 : 1)); notes.insert(String(localized: "longest"), at: 0) }
        else if q.contains("shortest") { results = Array(results.sorted { $0.distanceKm < $1.distanceKm }.prefix(q.contains("flights") ? 10 : 1)); notes.insert(String(localized: "shortest"), at: 0) }
        else { results.sort { $0.departure.scheduled > $1.departure.scheduled } }

        let expl = notes.isEmpty ? String(localized: "All flights") : String(localized: "Showing flights \(notes.joined(separator: ", "))")
        return (results, expl)
    }
}

// MARK: - Passport insights (chart buckets, layovers, reasons, aircraft)

/// One bar in the Passport chart: a month of the selected year, or a whole year for all-time.
struct PassportBucket: Identifiable, Hashable {
    var id: Int
    var label: String
    var flights: Int
    var hours: Double
}

struct Layover: Identifiable, Hashable {
    var id: UUID { second.id }
    var airport: AirportRef
    var first: Flight
    var second: Flight
    var minutes: Int
    var date: Date { first.arrival.best }
}

struct ReasonSummary: Identifiable, Hashable {
    var reason: TravelReason
    var flights: Int
    var hours: Double
    var id: String { reason.rawValue }
}

struct AircraftTypeSummary: Identifiable, Hashable {
    var name: String
    var flights: Int
    var hours: Double
    var id: String { name }
}

struct AircraftReport {
    struct Tail: Hashable { var registration: String; var count: Int }
    var types: [AircraftTypeSummary]
    var distinctTails: Int
    var topTail: Tail?
}

extension PassportStats {
    /// Hours between takeoff and landing, the same measure the In-the-air tile uses.
    static func airborneHours(_ f: Flight) -> Double {
        FlightClock.landing(f).timeIntervalSince(FlightClock.takeoff(f)) / 3600
    }

    /// Months of `year` (always twelve, so quiet months show as gaps), or one bucket per year when `year` is nil.
    func buckets(year: Int?) -> [PassportBucket] {
        let cal = Calendar.current
        if let year {
            var out = (0..<12).map { PassportBucket(id: $0 + 1, label: cal.shortMonthSymbols[$0], flights: 0, hours: 0) }
            for f in flights where cal.component(.year, from: f.departure.scheduled) == year {
                let m = cal.component(.month, from: f.departure.scheduled) - 1
                guard out.indices.contains(m) else { continue }
                out[m].flights += 1
                out[m].hours += Self.airborneHours(f)
            }
            return out
        }
        let grouped = Dictionary(grouping: flights) { cal.component(.year, from: $0.departure.scheduled) }
        return grouped.keys.sorted().map { y in
            let fs = grouped[y] ?? []
            return PassportBucket(id: y, label: String(y), flights: fs.count, hours: fs.reduce(0) { $0 + Self.airborneHours($1) })
        }
    }

    /// Connections of 8 to 24 hours between consecutive flights through the same airport.
    var longLayovers: [Layover] {
        let sorted = flights.sorted { $0.departure.best < $1.departure.best }
        var out: [Layover] = []
        for (i, a) in sorted.enumerated() where i + 1 < sorted.count {
            let b = sorted[i + 1]
            guard a.arrival.airport.code == b.departure.airport.code else { continue }
            let minutes = Int(b.departure.best.timeIntervalSince(a.arrival.best) / 60)
            guard minutes >= 8 * 60, minutes <= 24 * 60 else { continue }
            out.append(Layover(airport: a.arrival.airport, first: a, second: b, minutes: minutes))
        }
        return out.sorted { $0.date > $1.date }
    }

    /// Flights and hours by reason; flights without a reason count as Personal.
    var reasonBreakdown: [ReasonSummary] {
        TravelReason.allCases.map { r in
            let fs = flights.filter { ($0.travelReason ?? .personal) == r }
            return ReasonSummary(reason: r, flights: fs.count, hours: fs.reduce(0) { $0 + Self.airborneHours($1) })
        }
    }

    var aircraftReport: AircraftReport {
        var byType: [String: (Int, Double)] = [:]
        var tails: [String: Int] = [:]
        for f in flights {
            if let m = f.aircraft?.model?.trimmingCharacters(in: .whitespaces), !m.isEmpty {
                var e = byType[m] ?? (0, 0)
                e.0 += 1; e.1 += Self.airborneHours(f)
                byType[m] = e
            }
            if let r = f.aircraft?.registration?.trimmingCharacters(in: .whitespaces).uppercased(), !r.isEmpty { tails[r, default: 0] += 1 }
        }
        let types = byType.map { AircraftTypeSummary(name: $0.key, flights: $0.value.0, hours: $0.value.1) }
            .sorted { $0.flights > $1.flights || ($0.flights == $1.flights && $0.name < $1.name) }
        let top = tails.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }
            .map { AircraftReport.Tail(registration: $0.key, count: $0.value) }
        return AircraftReport(types: types, distinctTails: tails.count, topTail: top)
    }
}

// MARK: - Year story (pure stat functions)

extension PassportStats {
    /// Share of flights that landed within `graceMinutes` of schedule.
    struct OnTimeScore: Equatable {
        var onTime: Int
        var total: Int
        var share: Double { total == 0 ? 0 : Double(onTime) / Double(total) }
        var percent: Int { Int((share * 100).rounded()) }
    }

    /// On-time score from the user's own flights that carry real arrival data (imported and hand-typed flights have none).
    /// A flight is on time when it landed 15 minutes late or less; early counts as on time.
    static func onTimeScore(_ flights: [Flight], graceMinutes: Int = 15) -> OnTimeScore? {
        let withData = flights.filter { !$0.isFriend && $0.phase != .cancelled && $0.source != .imported && $0.source != .manual }
        guard !withData.isEmpty else { return nil }
        return OnTimeScore(onTime: withData.filter { $0.arrival.delayMinutes <= graceMinutes }.count, total: withData.count)
    }
}

/// One calendar year of the user's flights, with what was new that year.
struct YearStory {
    var year: Int
    var stats: PassportStats
    /// Airports first visited this year, in the order you reached them.
    var newAirports: [AirportRef]
    var newCountries: [String]
    /// Airlines first flown this year (names, or codes where the name is unknown).
    var newAirlines: [String] = []
    /// False for the first year with data, where everything would count as new.
    var hasEarlierFlights: Bool
    var onTime: PassportStats.OnTimeScore?

    init(year: Int, flights all: [Flight], now: Date = .now, calendar: Calendar = .current) {
        self.year = year
        let completed = all.filter { !$0.isFriend && $0.phase != .cancelled && $0.arrival.best <= now }
        let mine = completed.filter { calendar.component(.year, from: $0.departure.scheduled) == year }
        let earlier = completed.filter { calendar.component(.year, from: $0.departure.scheduled) < year }
        stats = PassportStats(mine, now: now)
        hasEarlierFlights = !earlier.isEmpty
        onTime = PassportStats.onTimeScore(mine)

        let seenAirports = Set(earlier.flatMap { [$0.departure.airport.code, $0.arrival.airport.code] })
        let seenCountries = Set(earlier.flatMap { [$0.departure.airport.country, $0.arrival.airport.country] })
        var airports: [AirportRef] = []
        var countries: Set<String> = []
        for f in mine.sorted(by: { $0.departure.best < $1.departure.best }) {
            for a in [f.departure.airport, f.arrival.airport] {
                if !seenAirports.contains(a.code), !airports.contains(where: { $0.code == a.code }) { airports.append(a) }
                if !a.country.isEmpty, !seenCountries.contains(a.country) { countries.insert(a.country) }
            }
        }
        newAirports = airports
        newCountries = countries.sorted()
        let seenAirlines = Set(earlier.map(Self.airlineName))
        var airlines: [String] = []
        for f in mine.sorted(by: { $0.departure.best < $1.departure.best }) {
            let a = Self.airlineName(f)
            if !a.isEmpty, !seenAirlines.contains(a), !airlines.contains(a) { airlines.append(a) }
        }
        newAirlines = airlines
    }

    private static func airlineName(_ f: Flight) -> String { f.airlineName.isEmpty ? f.airlineIATA : f.airlineName }

    var isEmpty: Bool { stats.flights.isEmpty }

    /// The flight that got in latest against its schedule, 15 minutes or more, among flights with live data (imported
    /// and hand-entered flights have no real arrival time). Nil when every flight was on time.
    var mostDelayed: Flight? {
        stats.flights.filter { $0.source != .imported && $0.source != .manual && $0.arrival.delayMinutes >= 15 }
            .max { a, b in
                a.arrival.delayMinutes != b.arrival.delayMinutes ? a.arrival.delayMinutes < b.arrival.delayMinutes
                    : a.departure.scheduled > b.departure.scheduled
            }
    }

    /// The most-flown routes, at most `limit`, most flights first (ties by name), as "LHR ⇄ JFK".
    func topRoutes(limit: Int = 3) -> [(route: String, count: Int)] {
        stats.routes.prefix(limit).map { r -> (route: String, count: Int) in
            let codes = r.name.components(separatedBy: "\u{2013}")
            return (codes.count == 2 ? "\(codes[0]) \u{21C4} \(codes[1])" : r.name, r.count)
        }
    }

    /// The year on one card: the totals, the records, the top routes and what was new. Nil for a year with no flights.
    func recap(miles: Bool) -> YearRecap? {
        guard !stats.flights.isEmpty else { return nil }
        typealias Stat = YearRecap.Stat
        // The card's headline already says how many flights, so the grid counts airlines instead.
        var totals = [Stat(label: String(localized: "Distance"), value: Fmt.distance(stats.totalKm, miles: miles)),
                      Stat(label: String(localized: "Hours"), value: Fmt.hours(stats.airborneHours)),
                      Stat(label: String(localized: "Airports"), value: Fmt.number(Double(stats.airports.count))),
                      Stat(label: String(localized: "Countries"), value: Fmt.number(Double(stats.countries.count))),
                      Stat(label: String(localized: "Airlines"), value: Fmt.number(Double(stats.airlines.count)))]
        if let o = onTime { totals.append(Stat(label: String(localized: "On time"), value: "\(o.percent)%")) }
        var records: [Stat] = []
        if let l = stats.longest {
            records.append(Stat(label: String(localized: "Longest flight"),
                                value: "\(l.departure.airport.code) \u{2192} \(l.arrival.airport.code) \u{00B7} \(Fmt.distance(l.distanceKm, miles: miles))"))
        }
        if let d = mostDelayed {
            records.append(Stat(label: String(localized: "Most delayed"),
                                value: "\(d.departure.airport.code) \u{2192} \(d.arrival.airport.code) \u{00B7} \(Fmt.delay(d.arrival.delayMinutes))"))
        }
        let routes = topRoutes().map { "\($0.route) \u{00B7} \(Fmt.flights($0.count))" }
        var fresh: [String] = []
        if hasEarlierFlights {
            if !newAirports.isEmpty { fresh.append(String(localized: "\(newAirports.count) new airports")) }
            if !newCountries.isEmpty { fresh.append(String(localized: "\(newCountries.count) new countries")) }
            if !newAirlines.isEmpty { fresh.append(String(localized: "\(newAirlines.count) new airlines")) }
        }
        let newLine = fresh.isEmpty ? nil : fresh.joined(separator: ", ")
        var spoken = [Fmt.flights(stats.flights.count)] + (totals + records).map { "\($0.label): \($0.value)" }
        if !routes.isEmpty { spoken.append(String(localized: "Top routes") + ": " + routes.joined(separator: "; ")) }
        if let newLine { spoken.append(String(localized: "New this year") + ": " + newLine) }
        return YearRecap(totals: totals, records: records, topRoutes: routes, newThisYear: newLine,
                         speech: String(localized: "\(String(year)) in review.") + " " + spoken.joined(separator: ". ") + ".")
    }
}

/// One card that sums up a year, for the story's last card and its share image. Pure, so it is unit-tested.
struct YearRecap: Equatable {
    struct Stat: Equatable, Identifiable {
        var id: String { label }
        var label: String
        var value: String
    }

    /// Distance, hours, airports, countries, airlines and (with live data) the on-time share. The flight count is the
    /// card's headline.
    var totals: [Stat]
    /// Longest flight and most delayed flight.
    var records: [Stat]
    /// Up to three, "LHR ⇄ JFK · 4 flights".
    var topRoutes: [String]
    /// "3 new airports, 1 new country", only after a year with earlier flights.
    var newThisYear: String?
    /// What VoiceOver reads.
    var speech: String
}

extension YearStory {
    var daysAloft: Double { stats.airborneHours / 24 }
}

/// "March – November 2026" (month and year only) or "14 Mar – 22 Nov 2026".
enum PassportPeriod {
    static func label(first: Date, last: Date, hideExact: Bool, calendar: Calendar = .current, locale: Locale = .current) -> String {
        let f = DateIntervalFormatter()
        f.calendar = calendar
        f.locale = locale
        f.timeZone = calendar.timeZone
        f.dateTemplate = hideExact ? "MMMMy" : "dMMMy"
        return f.string(from: min(first, last), to: max(first, last))
    }
}
