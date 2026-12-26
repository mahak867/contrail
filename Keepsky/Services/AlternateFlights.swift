import Foundation

/// Other nonstop flights on the same route, for when yours is cancelled or very late. Pure, so it is easy to test.
enum AlternateFlights {
    /// Departure delay, in minutes, from which other flights are worth showing.
    static let minimumDelay = 120
    /// How far ahead the departures board is searched.
    static let searchHours = 12
    /// Time needed to get to another flight; anything leaving sooner is left out.
    static let minimumLead: TimeInterval = 30 * 60

    struct Option: Hashable, Identifiable {
        var row: BoardRow
        /// Same airline as your ticket, usually the easiest move.
        var sameAirline: Bool
        /// How much earlier than your delayed flight this one leaves; nil when yours is cancelled.
        var minutesEarlier: Int?
        var id: UUID { row.id }
    }

    /// True when the card is worth showing for this flight right now.
    static func applies(to f: Flight, phase: FlightPhase) -> Bool {
        guard !f.isFriend else { return false }
        if phase == .cancelled { return true }
        return !phase.hasDeparted && !phase.isFinished && f.departure.delayMinutes >= minimumDelay
    }

    /// Departures from your airport to the same destination, soonest first. Codeshare listings of one plane are
    /// collapsed, and for a delayed flight only those leaving before yours now does are kept.
    static func options(for f: Flight, cancelled: Bool, departures: [BoardRow], now: Date, limit: Int = 5) -> [Option] {
        let mine = Set(f.allNumbers.map(normalized))
        let myAirline = airline(of: f.number)
        let yours: Date? = cancelled ? nil : f.departure.best
        var seenTimes = Set<Date>()
        var out: [Option] = []
        for row in departures.sorted(by: { $0.best < $1.best }) {
            guard row.other.code == f.arrival.airport.code,
                  !mine.contains(normalized(row.number)),
                  !isGone(row.status),
                  row.best >= now.addingTimeInterval(minimumLead) else { continue }
            if let yours, row.best >= yours { continue }
            // Codeshares share one departure time; keep the first listing.
            guard seenTimes.insert(row.scheduled).inserted else { continue }
            let earlier = yours.map { Int(($0.timeIntervalSince(row.best) / 60).rounded()) }
            out.append(Option(row: row, sameAirline: airline(of: row.number) == myAirline, minutesEarlier: earlier))
            if out.count == limit { break }
        }
        return out
    }

    /// "CB 515", "cb515" and "CB  515" are the same flight.
    static func normalized(_ number: String) -> String {
        number.uppercased().filter { !$0.isWhitespace }
    }

    /// The airline code at the start of a flight number: "CB" from "CB 515", "6E" from "6E2134".
    static func airline(of number: String) -> String {
        let n = normalized(number)
        return String(n.prefix(2))
    }

    /// Statuses that mean the flight can no longer be boarded.
    static func isGone(_ status: String) -> Bool {
        ["departed", "enroute", "approaching", "arrived", "diverted", "gateclosed",
         "canceled", "cancelled", "canceleduncertain"].contains(status.lowercased())
    }
}
