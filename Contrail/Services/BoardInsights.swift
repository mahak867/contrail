import Foundation

/// What an airport's departures or arrivals board says at a glance: hour by hour how busy and how late,
/// the busiest airlines and the most delayed places. Worked out from a board already loaded, so it costs nothing.
enum BoardInsights {
    struct Hour: Identifiable, Equatable {
        var id: Date { start }
        var start: Date
        var flights: Int
        /// Running 15 minutes or more late, or cancelled.
        var late: Int
        var medianDelay: Int
    }

    struct Tally: Identifiable, Equatable {
        var id: String { name }
        var name: String
        var flights: Int
        /// Mean minutes late across those flights, cancelled ones left out.
        var averageDelay: Int
    }

    struct Summary: Equatable {
        var flights: Int
        var late: Int
        var cancelled: Int
    }

    static func delay(_ r: BoardRow) -> Int { max(0, Int((r.best.timeIntervalSince(r.scheduled) / 60).rounded())) }

    static func isCancelled(_ r: BoardRow) -> Bool {
        ["canceled", "cancelled", "canceleduncertain"].contains(r.status.lowercased())
    }

    static func summary(_ rows: [BoardRow]) -> Summary {
        let cancelled = rows.filter(isCancelled).count
        let late = rows.filter { !isCancelled($0) && delay($0) >= 15 }.count
        return Summary(flights: rows.count, late: late, cancelled: cancelled)
    }

    /// One entry per local clock hour that has flights, in time order.
    static func hours(_ rows: [BoardRow], tz: TimeZone) -> [Hour] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        var groups: [Date: [BoardRow]] = [:]
        for r in rows {
            guard let start = cal.dateInterval(of: .hour, for: r.scheduled)?.start else { continue }
            groups[start, default: []].append(r)
        }
        return groups.keys.sorted().map { start in
            let rs = groups[start] ?? []
            let delays = rs.filter { !isCancelled($0) }.map(delay).sorted()
            let median = delays.isEmpty ? 0 : delays[delays.count / 2]
            return Hour(start: start, flights: rs.count, late: rs.filter { isCancelled($0) || delay($0) >= 15 }.count, medianDelay: median)
        }
    }

    /// Airlines with the most flights on the board.
    static func busiestAirlines(_ rows: [BoardRow], limit: Int = 3) -> [Tally] {
        tally(rows, key: { r in r.airline.isEmpty ? (AlternateFlights.airline(of: r.number)) : r.airline }, limit: limit)
            .sorted { $0.flights > $1.flights || ($0.flights == $1.flights && $0.name < $1.name) }
            .prefix(limit).map { $0 }
    }

    /// Places with the highest average delay, among those running 10 minutes or more late on average.
    static func mostDelayed(_ rows: [BoardRow], limit: Int = 3) -> [Tally] {
        tally(rows, key: { r in r.other.city.isEmpty ? r.other.code : "\(r.other.city) (\(r.other.code))" }, limit: limit)
            .filter { $0.averageDelay >= 10 }
            .sorted { $0.averageDelay > $1.averageDelay || ($0.averageDelay == $1.averageDelay && $0.name < $1.name) }
            .prefix(limit).map { $0 }
    }

    private static func tally(_ rows: [BoardRow], key: (BoardRow) -> String, limit: Int) -> [Tally] {
        var groups: [String: [BoardRow]] = [:]
        for r in rows { groups[key(r), default: []].append(r) }
        return groups.map { name, rs in
            let operated = rs.filter { !isCancelled($0) }.map(delay)
            let avg = operated.isEmpty ? 0 : Int((Double(operated.reduce(0, +)) / Double(operated.count)).rounded())
            return Tally(name: name, flights: rs.count, averageDelay: avg)
        }
    }
}
