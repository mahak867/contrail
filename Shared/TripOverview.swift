import Foundation

/// The trip around the featured flight, for the desktop widget (Mac and iPad) and the Mac app.
/// A trip is your own flights chained together while each next departure is within `maxGap` of the previous arrival,
/// so a connection or a short stopover stays one trip and next month's holiday doesn't.
enum TripOverview {
    struct Summary: Equatable {
        /// Every leg of the trip, earliest first.
        var legs: [Flight]
        /// Index in `legs` of the flight in the air, else the next to leave, else the last to land.
        var currentIndex: Int

        var current: Flight { legs[currentIndex] }
        var start: Date { legs[0].departure.best }
        var end: Date { legs[legs.count - 1].arrival.best }
        var totalKm: Double { legs.reduce(0) { $0 + $1.distanceKm } }
        /// Legs after the current one that are still to come.
        var remaining: Int { legs.count - currentIndex - 1 }
        var route: String { TripOverview.routeTitle(legs) }
    }

    /// Two days: longer than any connection or overnight stopover, shorter than a stay.
    static let defaultMaxGap: TimeInterval = 48 * 3600

    static func trip(_ flights: [Flight], now: Date, maxGap: TimeInterval = defaultMaxGap) -> Summary? {
        guard let featured = SharedStore.featuredFlight(in: flights, now: now) else { return nil }
        let mine = flights.filter { !$0.isFriend }.sorted { $0.departure.best < $1.departure.best }
        guard let i = mine.firstIndex(where: { $0.id == featured.id }) else { return nil }
        func linked(_ a: Flight, _ b: Flight) -> Bool { b.departure.best.timeIntervalSince(a.arrival.best) <= maxGap }
        var lo = i, hi = i
        while lo > 0, linked(mine[lo - 1], mine[lo]) { lo -= 1 }
        while hi + 1 < mine.count, linked(mine[hi], mine[hi + 1]) { hi += 1 }
        let legs = Array(mine[lo...hi])
        return Summary(legs: legs, currentIndex: i - lo)
    }

    /// "LHR → DXB → BLR". A leg that leaves from somewhere other than where the last one landed adds both codes
    /// ("LHR → JFK · BOS → LHR"). More than `maxCodes` stops keep the first two and the last.
    static func routeTitle(_ legs: [Flight], maxCodes: Int = 5) -> String {
        guard let first = legs.first else { return "" }
        var parts: [[String]] = [[first.departure.airport.code, first.arrival.airport.code]]
        for leg in legs.dropFirst() {
            if leg.departure.airport.code == parts[parts.count - 1].last {
                parts[parts.count - 1].append(leg.arrival.airport.code)
            } else {
                parts.append([leg.departure.airport.code, leg.arrival.airport.code])
            }
        }
        let count = parts.reduce(0) { $0 + $1.count }
        if count > maxCodes {
            let flat = parts.flatMap { $0 }
            return "\(flat[0]) → \(flat[1]) → … → \(flat[flat.count - 1])"
        }
        return parts.map { $0.joined(separator: " → ") }.joined(separator: " · ")
    }

    /// Which legs fit in `limit` rows: a window that keeps the current leg and leans towards the legs still to come.
    static func visibleLegs(count: Int, current: Int, limit: Int) -> [Int] {
        guard limit > 0 else { return [] }
        guard count > limit else { return Array(0..<count) }
        let start = max(0, min(current - 1, count - limit))
        return Array(start..<(start + limit))
    }
}
