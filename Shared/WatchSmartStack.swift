import Foundation

/// One Smart Stack card the watch offers for a flight of your own (watchOS 26 relevance widget): relevant from
/// `start` (3 hours before departure) until `end` (landing), and near the departure airport when its position is known.
struct SmartStackCard: Equatable {
    let flightID: UUID
    let start: Date
    let end: Date
    /// The departure airport's position, nil when the airport has no coordinates.
    let latitude: Double?
    let longitude: Double?

    var hasAirportPosition: Bool { latitude != nil && longitude != nil }
}

/// Which flights get a Smart Stack card and when each one matters. Pure, so the watch widget only turns these into
/// relevance clues.
enum WatchSmartStack {
    /// Same window as the timeline complication's Smart Stack ranking.
    static let lead: TimeInterval = WatchRelevance.lead
    /// Only flights whose window opens within this long get a card, so stale clues don't pile up.
    static let horizon: TimeInterval = 48 * 3600
    /// At most this many cards at once (the Smart Stack has little room).
    static let maxCards = 4
    /// How close to the departure airport counts as "at the airport", in metres.
    static let airportRadius: Double = 5000

    /// One card per upcoming or airborne flight of yours, earliest window first. Friends' flights, cancelled flights,
    /// flights that have landed and flights more than `horizon` away get none.
    static func cards(for flights: [Flight], now: Date) -> [SmartStackCard] {
        flights
            .filter { !$0.isFriend && FlightClock.phase($0, at: now) != .cancelled }
            .compactMap { f -> SmartStackCard? in
                let start = f.departure.best.addingTimeInterval(-lead)
                let end = FlightClock.landing(f)
                guard end > now, end > start, start < now.addingTimeInterval(horizon) else { return nil }
                let a = f.departure.airport
                let known = !(a.lat == 0 && a.lon == 0) && abs(a.lat) <= 90 && abs(a.lon) <= 180
                return SmartStackCard(flightID: f.id, start: start, end: end,
                                      latitude: known ? a.lat : nil, longitude: known ? a.lon : nil)
            }
            .sorted { $0.start == $1.start ? $0.flightID.uuidString < $1.flightID.uuidString : $0.start < $1.start }
            .prefix(maxCards)
            .map { $0 }
    }
}
