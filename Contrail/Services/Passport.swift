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

        if q.contains("this year") { pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == thisYear }; notes.append("in \(thisYear)"); q = q.replacingOccurrences(of: "this year", with: "") }
        if q.contains("last year") { pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == thisYear - 1 }; notes.append("in \(thisYear - 1)"); q = q.replacingOccurrences(of: "last year", with: "") }
        if let r = q.range(of: "\\b(19|20)[0-9]{2}\\b", options: .regularExpression), let y = Int(q[r]) {
            pool = pool.filter { cal.component(.year, from: $0.departure.scheduled) == y }; notes.append("in \(y)"); q.removeSubrange(r)
        }
        if q.contains("upcoming") || q.contains("next") { pool = pool.filter { $0.departure.best > now }; notes.append("upcoming") }
        if q.contains("past") || q.contains("previous") { pool = pool.filter { $0.arrival.best <= now }; notes.append("past") }
        if q.contains("delayed") || q.contains("late") { pool = pool.filter { $0.arrival.delayMinutes >= 15 }; notes.append("delayed 15+ min") }
        if q.contains("cancel") { pool = pool.filter { $0.phase == .cancelled }; notes.append("cancelled") }
        if q.contains("night") || q.contains("red-eye") || q.contains("redeye") {
            pool = pool.filter { !SunMath.isDaylight(at: $0.departure.airport.coordinate, date: FlightClock.takeoff($0)) }; notes.append("departing in darkness")
        }
        if q.contains("international") { pool = pool.filter(FlightClock.isInternational); notes.append("international") }
        if q.contains("domestic") { pool = pool.filter { !FlightClock.isInternational($0) }; notes.append("domestic") }

        func place(after word: String) -> String? {
            guard let r = q.range(of: "\(word) ([a-z ]+?)(?: in | on | with |$)", options: .regularExpression) else { return nil }
            return String(q[r]).replacingOccurrences(of: word + " ", with: "").replacingOccurrences(of: " in ", with: "")
                .replacingOccurrences(of: " on ", with: "").replacingOccurrences(of: " with ", with: "").trimmingCharacters(in: .whitespaces)
        }
        func matchesPlace(_ a: AirportRef, _ p: String) -> Bool {
            a.code.lowercased() == p || a.city.lowercased().contains(p) || a.country.lowercased().contains(p) || a.name.lowercased().contains(p)
        }
        if let p = place(after: "to"), !p.isEmpty { pool = pool.filter { matchesPlace($0.arrival.airport, p) }; notes.append("to \(p)") }
        if let p = place(after: "from"), !p.isEmpty { pool = pool.filter { matchesPlace($0.departure.airport, p) }; notes.append("from \(p)") }

        var results = pool
        let leftover = q.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !["flight", "flights", "my", "the", "longest", "shortest", "most", "all", "show", "to", "from", "in", "on", "delayed", "late", "upcoming", "past", "night", "international", "domestic", "next", "with", "cancelled", "canceled", "what", "was", "is", "which"].contains($0) }
        for w in leftover {
            results = results.filter {
                [$0.number, $0.airlineName, $0.airlineIATA, $0.aircraft?.model ?? "", $0.aircraft?.registration ?? "",
                 $0.departure.airport.city, $0.arrival.airport.city, $0.departure.airport.code, $0.arrival.airport.code, $0.notes ?? "", $0.seat ?? ""]
                    .contains { $0.lowercased().contains(w) }
            }
            notes.append("matching “\(w)”")
        }

        if q.contains("longest") { results = Array(results.sorted { $0.distanceKm > $1.distanceKm }.prefix(q.contains("flights") ? 10 : 1)); notes.insert("longest", at: 0) }
        else if q.contains("shortest") { results = Array(results.sorted { $0.distanceKm < $1.distanceKm }.prefix(q.contains("flights") ? 10 : 1)); notes.insert("shortest", at: 0) }
        else { results.sort { $0.departure.scheduled > $1.departure.scheduled } }

        let expl = notes.isEmpty ? "All flights" : "Showing flights " + notes.joined(separator: ", ")
        return (results, expl)
    }
}
