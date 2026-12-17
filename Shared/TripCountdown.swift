import Foundation

/// The trip countdown widget ("6 days to Tokyo"). Counts whole calendar days at the airport you leave from, so the
/// number drops at that airport's midnight, and hands over to the live flight layout on the day you travel.
enum TripCountdown {
    enum Mode: Equatable {
        /// Days to go (1 or more) before the first flight of the trip.
        case countdown(days: Int)
        /// Travel day, or the trip is under way: the widget shows the flight itself.
        case live
    }

    struct State: Equatable {
        var mode: Mode
        /// The flight the trip starts with (countdown), or the one in the air or next (live).
        var flight: Flight
        /// Where the trip ends: the last leg's city, or its airport code when the city is unknown.
        var destination: String
        var destinationCode: String
        /// First departure of the trip.
        var departure: Date
        var legs: Int
    }

    /// The trip around your featured flight, as a countdown or live. Nil with no flight to show.
    /// A trip is your own legs chained by layovers of up to a day (a connection, not a stay).
    static func state(_ flights: [Flight], now: Date) -> State? {
        guard let trip = TripOverview.trip(flights, now: now, maxGap: 24 * 3600) else { return nil }
        let first = trip.legs[0], last = trip.legs[trip.legs.count - 1]
        let arrival = last.arrival.airport
        let days = daysUntil(first.departure.best, from: now, in: first.departure.airport.timeZone)
        let started = trip.currentIndex > 0 || FlightClock.phase(first, at: now).hasDeparted || first.departure.best <= now
        let mode: Mode = (started || days <= 0) ? .live : .countdown(days: days)
        return State(mode: mode, flight: mode == .live ? trip.current : first,
                     destination: arrival.city.isEmpty ? arrival.code : arrival.city,
                     destinationCode: arrival.code, departure: first.departure.best, legs: trip.legs.count)
    }

    /// Calendar days from `now` to `departure`, both read in `tz`: 0 on the day itself, 1 the day before.
    static func daysUntil(_ departure: Date, from now: Date, in tz: TimeZone) -> Int {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let a = cal.startOfDay(for: now), b = cal.startOfDay(for: departure)
        return cal.dateComponents([.day], from: a, to: b).day ?? 0
    }

    /// The next midnight in `tz` after `now`, when the number changes.
    static func nextMidnight(after now: Date, in tz: TimeZone) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = cal.startOfDay(for: now)
        return cal.date(byAdding: .day, value: 1, to: start) ?? now.addingTimeInterval(24 * 3600)
    }

    /// Entry dates for a countdown timeline: now and each following midnight at the departure airport, up to travel
    /// day (at most a week ahead), then a rebuild. Nothing else on the widget moves between midnights.
    static func timeline(for s: State, now: Date) -> (dates: [Date], reloadAfter: Date) {
        guard case .countdown(let days) = s.mode else { return ([now], now.addingTimeInterval(15 * 60)) }
        let tz = s.flight.departure.airport.timeZone
        var dates = [now]
        var d = now
        for _ in 0..<min(days, 7) {
            d = nextMidnight(after: d, in: tz)
            dates.append(d)
        }
        return (dates, dates.last ?? now)
    }

    /// The words under the big number: "days to Tokyo", "day to Tokyo".
    static func caption(days: Int, destination: String) -> String {
        days == 1 ? String(localized: "day to \(destination)", comment: "Under a big 1 on the trip countdown widget")
                  : String(localized: "days to \(destination)", comment: "Under a big number of days on the trip countdown widget")
    }

    /// What VoiceOver reads: "6 days to Tokyo. BA 5 leaves Mon 7 Jun." / "1 day to Tokyo. …"
    static func spoken(days: Int, destination: String, flight: Flight) -> String {
        let when = Fmt.day(flight.departure.best, tz: flight.departure.airport.timeZone)
        return "\(days) \(caption(days: days, destination: destination)). "
            + String(localized: "\(flight.number) leaves \(when).", comment: "Trip countdown, spoken: flight number and departure day")
    }
}
