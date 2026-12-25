import Foundation

/// On-time figures for a set of flights: the same flight number on earlier days, or your own past trips on a route.
struct OnTimeSummary: Equatable {
    /// Flights that operated (not cancelled).
    var flown: Int
    /// Operated and reached the gate less than 15 minutes late.
    var onTime: Int
    /// Operated and arrived 5 minutes or more early.
    var early: Int
    var cancelled: Int
    /// Mean minutes late on arrival across operated flights, early ones counting as 0.
    var averageDelay: Int
    var worstDelay: Int

    var total: Int { flown + cancelled }
    /// Share of all flights (cancelled included) that were on time; nil with no flights.
    var onTimeShare: Double? { total > 0 ? Double(onTime) / Double(total) : nil }

    init(_ flights: [Flight]) {
        let operated = flights.filter { $0.phase != .cancelled }
        flown = operated.count
        cancelled = flights.count - operated.count
        onTime = operated.filter { $0.arrival.delayMinutes < 15 }.count
        early = operated.filter { $0.arrival.delayMinutes <= -5 }.count
        let late = operated.map { max(0, $0.arrival.delayMinutes) }
        averageDelay = late.isEmpty ? 0 : Int((Double(late.reduce(0, +)) / Double(late.count)).rounded())
        worstDelay = late.max() ?? 0
    }

    /// Your own finished flights on the same route (either direction counts as a different route), excluding `flight`
    /// itself, friends' flights and ones added by hand or imported (they have no real times). Nil when there are none.
    static func yours(_ all: [Flight], like flight: Flight, now: Date = .now) -> OnTimeSummary? {
        let mine = all.filter {
            $0.id != flight.id && !$0.isFriend && $0.routeKey == flight.routeKey
                && $0.source != .manual && $0.source != .imported
                && ($0.phase == .cancelled || $0.arrival.best <= now)
        }
        return mine.isEmpty ? nil : OnTimeSummary(mine)
    }
}
