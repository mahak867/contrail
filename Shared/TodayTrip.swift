import Foundation

/// The large "Today's trip" widget: every leg of the journey you're on or about to start (legs joined by layovers of up
/// to a day), a quick check of each connection and when to leave for the airport.
///
/// The connection check is a quick version of the flight screen's step-by-step plan, which needs the airport
/// database the widget doesn't carry: getting off, passport control and security where a border is crossed, the
/// walk or the ride between airports, and boarding closing 15 minutes before departure.
enum TodayTrip {
    enum Rating: String, Equatable {
        /// Less time than the steps take, or the next flight is cancelled.
        case risky
        /// Under 15 minutes to spare.
        case tight
        case ok
    }

    struct Connection: Equatable {
        /// Airport you land at.
        var at: String
        /// Airport the next flight leaves from, when it's another one.
        var changeTo: String?
        var layoverMinutes: Int
        var neededMinutes: Int
        var marginMinutes: Int { layoverMinutes - neededMinutes }
        var rating: Rating
    }

    struct Day: Equatable {
        var legs: [Flight]
        /// `connections[i]` joins `legs[i]` and `legs[i + 1]`.
        var connections: [Connection]
        /// Index of the leg in the air, else the next to leave, else the last to land.
        var currentIndex: Int
        /// When to leave for the airport, while the first leg hasn't left: departure minus your airport buffer
        /// (Settings) and a typical 45-minute trip to the airport.
        var leaveBy: Date?
        var route: String
        /// True when the first leg leaves today at its airport (the title says "Today's trip").
        var isToday: Bool

        /// The clock `leaveBy` is read on: the first departure airport's, since you set off from near it (and every
        /// other time on the widget is that airport's too).
        var leaveTimeZone: TimeZone { legs.first?.departure.airport.timeZone ?? .current }
    }

    /// Minutes to the airport when Contrail hasn't worked a leave time out (the same figure the wake-up alarm uses).
    static let assumedTravelMinutes = 45
    static let defaultBuffers = (domestic: 90, international: 150)

    static func day(_ flights: [Flight], now: Date, buffers: (domestic: Int, international: Int) = defaultBuffers) -> Day? {
        guard let trip = TripOverview.trip(flights, now: now, maxGap: 24 * 3600) else { return nil }
        let legs = trip.legs
        let connections = zip(legs, legs.dropFirst()).map { connection($0, $1) }
        let first = legs[0]
        var leave: Date? = nil
        if !FlightClock.phase(first, at: now).hasDeparted, FlightClock.phase(first, at: now) != .cancelled, first.departure.best > now {
            leave = leaveBy(first, buffers: buffers)
        }
        let isToday = TripCountdown.daysUntil(first.departure.best, from: now, in: first.departure.airport.timeZone) <= 0
        return Day(legs: legs, connections: connections, currentIndex: trip.currentIndex, leaveBy: leave,
                   route: TripOverview.routeTitle(legs), isToday: isToday)
    }

    static func leaveBy(_ f: Flight, buffers: (domestic: Int, international: Int)) -> Date {
        let buffer = FlightClock.isInternational(f) ? buffers.international : buffers.domestic
        return f.departure.best.addingTimeInterval(-Double(buffer + assumedTravelMinutes) * 60)
    }

    static func connection(_ a: Flight, _ b: Flight) -> Connection {
        let hub = a.arrival.airport
        let layover = Int((b.departure.best.timeIntervalSince(a.arrival.best) / 60).rounded(.down))
        let changes = a.arrival.airport.code != b.departure.airport.code
        let needed = neededMinutes(a, b)
        let margin = layover - needed
        let rating: Rating
        if b.phase == .cancelled || margin < 0 {
            rating = .risky
        } else if margin < 15 {
            rating = .tight
        } else {
            rating = .ok
        }
        return Connection(at: hub.code, changeTo: changes ? b.departure.airport.code : nil, layoverMinutes: layover,
                          neededMinutes: needed, rating: rating)
    }

    /// Minutes the connection takes, step by step (see the type's notes).
    static func neededMinutes(_ a: Flight, _ b: Flight) -> Int {
        let hub = a.arrival.airport
        let arrivingIntl = a.departure.airport.country != hub.country
        let leavingIntl = b.arrival.airport.country != hub.country
        var m = a.aircraft?.isWidebody == true ? 15 : 10          // off the aircraft
        let usStyle = ["United States", "Canada", "US", "CA", "USA"].contains(hub.country)
        if arrivingIntl && (usStyle || !leavingIntl) {
            m += 30                                                 // passport control
            m += usStyle ? 25 : 5                                   // bags and customs (and recheck in the US and Canada)
            m += 15                                                 // transfer security
        } else if arrivingIntl && leavingIntl {
            m += 12                                                 // transfer security
        }
        if a.arrival.airport.code != b.departure.airport.code {
            let km = GeoMath.distanceKm(hub.coordinate, b.departure.airport.coordinate)
            m += Int(km * 2.2) + 60                                 // across town, and check in again
        } else if let t1 = a.arrival.terminal, let t2 = b.departure.terminal, t1 != t2 {
            m += 20                                                 // change terminal
        } else {
            m += 10                                                 // walk to the gate
        }
        return m + 15                                               // boarding closes
    }

    /// The airport buffers from the app's saved settings ("settings.v1" in the shared defaults), or the defaults.
    static func buffers(fromSettings data: Data?) -> (domestic: Int, international: Int) {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return defaultBuffers }
        func minutes(_ key: String, _ fallback: Int) -> Int {
            guard let v = json[key] as? NSNumber, v.intValue >= 0, v.intValue <= 600 else { return fallback }
            return v.intValue
        }
        return (minutes("bufferDomestic", defaultBuffers.domestic), minutes("bufferInternational", defaultBuffers.international))
    }

    /// The buffers the app saved.
    static func storedBuffers() -> (domestic: Int, international: Int) {
        buffers(fromSettings: SharedStore.defaults.data(forKey: "settings.v1"))
    }

    /// "1h 25m to connect, 35m spare" / "Change airport: LGA, 20m short".
    static func summary(_ c: Connection) -> String {
        let layover = Fmt.duration(Double(max(0, c.layoverMinutes)) * 60)
        let spare = c.marginMinutes >= 0
            ? String(localized: "\(Fmt.duration(Double(c.marginMinutes) * 60)) spare", comment: "Connection check: minutes to spare")
            : String(localized: "\(Fmt.duration(Double(-c.marginMinutes) * 60)) short", comment: "Connection check: minutes too few")
        if let to = c.changeTo {
            return String(localized: "Change to \(to): \(layover), \(spare)", comment: "Connection that changes airport: new airport, layover, spare time")
        }
        return String(localized: "\(layover) at \(c.at), \(spare)", comment: "Connection: layover length, airport, spare time")
    }
}
