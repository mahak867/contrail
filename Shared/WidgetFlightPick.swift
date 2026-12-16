import Foundation

/// Which flight a configurable "Next flight" widget follows. The widget's App Intent maps its parameters onto this,
/// so the choice itself stays pure and unit tested.
enum WidgetFlightSource: String, CaseIterable, Codable, Hashable {
    /// Your own current or next flight (the default, and what the widget always showed).
    case next
    /// One flight you picked, yours or a friend's.
    case chosen
    /// A friend's current or next flight, which moves on to their next one by itself.
    case friend
}

enum WidgetFlightPick {
    enum Result: Equatable {
        case flight(Flight)
        /// `next`: none of your flights is in the air, upcoming or just landed.
        case nothingUpcoming
        /// `chosen`: no flight picked yet, or the picked one was deleted from Contrail.
        case flightRemoved
        /// `friend`: the friend has no flight in the air, upcoming or just landed.
        case friendQuiet(String)
        /// `friend`: no friend picked yet.
        case noFriendChosen

        var flight: Flight? {
            if case .flight(let f) = self { return f }
            return nil
        }
    }

    /// The flight the widget shows at `now`.
    static func resolve(source: WidgetFlightSource, flightID: UUID?, friend: String?, flights: [Flight], now: Date) -> Result {
        switch source {
        case .next:
            return SharedStore.featuredFlight(in: flights, now: now).map(Result.flight) ?? .nothingUpcoming
        case .chosen:
            guard let id = flightID, let f = flights.first(where: { $0.id == id }) else { return .flightRemoved }
            return .flight(f)
        case .friend:
            guard let name = friend?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return .noFriendChosen }
            return featured(flights, friend: name, now: now).map(Result.flight) ?? .friendQuiet(name)
        }
    }

    /// The flights a widget's timeline should plan around: the ones it can show.
    static func relevant(source: WidgetFlightSource, flightID: UUID?, friend: String?, flights: [Flight]) -> [Flight] {
        switch source {
        case .next: return flights.filter { !$0.isFriend }
        case .chosen: return flights.filter { $0.id == flightID }
        case .friend: return flights.filter { sameName($0.friendName, friend) }
        }
    }

    /// A friend's flight to feature, by the same rule as your own (`SharedStore.featuredFlight`): one in the air, else
    /// the next to leave, else the last to land in the past 6 hours. Names match without regard to case.
    static func featured(_ flights: [Flight], friend: String, now: Date) -> Flight? {
        let theirs = flights.filter { sameName($0.friendName, friend) }
        if let air = theirs.first(where: { let p = FlightClock.phase($0, at: now); return p.hasDeparted && !p.isFinished }) { return air }
        let upcoming = theirs.filter { $0.arrival.best > now && FlightClock.phase($0, at: now) != .cancelled }
            .sorted { $0.departure.best < $1.departure.best }
        if let next = upcoming.first { return next }
        return theirs.filter { $0.arrival.best <= now && now.timeIntervalSince($0.arrival.best) < 6 * 3600 }
            .max { $0.arrival.best < $1.arrival.best }
    }

    /// Friends with at least one flight in Contrail, in alphabetical order, each once.
    static func friends(in flights: [Flight]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for name in flights.compactMap(\.friendName) {
            let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !n.isEmpty, seen.insert(n.lowercased()).inserted else { continue }
            out.append(n)
        }
        return out.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Flights offered in the widget's flight picker: in the air first, then upcoming by departure, then the ones that
    /// landed in the last two days (newest first). Yours before your friends' in each group. Older flights are left out.
    static func pickable(_ flights: [Flight], now: Date) -> [Flight] {
        func rank(_ f: Flight) -> Int? {
            let ph = FlightClock.phase(f, at: now)
            let friend = f.isFriend ? 1 : 0
            if ph.hasDeparted && !ph.isFinished { return 0 + friend }
            if !ph.hasDeparted && ph != .cancelled && f.arrival.best > now { return 2 + friend }
            if f.arrival.best <= now && now.timeIntervalSince(f.arrival.best) < 48 * 3600 { return 4 }
            return nil
        }
        return flights.compactMap { f in rank(f).map { (f, $0) } }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 < b.1 }
                return a.1 == 4 ? a.0.arrival.best > b.0.arrival.best : a.0.departure.best < b.0.departure.best
            }
            .map(\.0)
    }

    /// The picker row under the flight number: "LHR → JFK · Mon 1 Jun", with the friend's name first on theirs.
    static func subtitle(_ f: Flight) -> String {
        var parts = ["\(f.departure.airport.code) → \(f.arrival.airport.code)",
                     Fmt.day(f.departure.best, tz: f.departure.airport.timeZone)]
        if let name = f.friendName { parts.insert(name, at: 0) }
        return parts.joined(separator: " · ")
    }

    private static func sameName(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        return a.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(b.trimmingCharacters(in: .whitespacesAndNewlines)) == .orderedSame
    }
}
