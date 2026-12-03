import Foundation

/// Totals for a set of completed flights.
struct AirTotals {
    var flights = 0
    var km = 0.0
    var hours = 0.0
    var countries: Set<String> = []
}

/// An airport on the "Runway regulars" podium.
struct RunwayRegular: Identifiable {
    var airport: AirportRef
    var visits: Int
    var topVisitor: String
    var topVisitorCount: Int
    var id: String { airport.code }
}

/// A friend's flight pair that connects through one airport within 24 hours.
struct FriendConnection: Identifiable {
    var plan: ConnectionPlan
    var id: UUID { plan.id }
}

enum FriendInsights {
    /// Completed, non-cancelled flights only.
    static func totals(_ flights: [Flight], now: Date = .now) -> AirTotals {
        var t = AirTotals()
        for f in flights where f.phase != .cancelled && f.arrival.best <= now {
            t.flights += 1
            t.km += f.distanceKm
            t.hours += PassportStats.airborneHours(f)
            for c in [f.departure.airport.country, f.arrival.airport.country] where !c.isEmpty { t.countries.insert(c) }
        }
        return t
    }

    /// Top airports by visits (a departure or an arrival counts once each) across your flights and friends' received flights.
    static func regulars(mine: [Flight], friends: [Flight], top: Int = 3) -> [RunwayRegular] {
        var visits: [String: Int] = [:]
        var airports: [String: AirportRef] = [:]
        var byPerson: [String: [String: Int]] = [:]
        func visit(_ a: AirportRef, _ who: String) {
            visits[a.code, default: 0] += 1
            airports[a.code] = a
            byPerson[a.code, default: [:]][who, default: 0] += 1
        }
        let you = String(localized: "You")
        for f in mine where f.phase != .cancelled { visit(f.departure.airport, you); visit(f.arrival.airport, you) }
        for f in friends where f.phase != .cancelled {
            let who = f.friendName ?? String(localized: "Friend")
            visit(f.departure.airport, who); visit(f.arrival.airport, who)
        }
        let ranked = visits.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }.prefix(top)
        return ranked.compactMap { entry -> RunwayRegular? in
            let code = entry.key, n = entry.value
            guard let a = airports[code], let best = byPerson[code]?.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }) else { return nil }
            return RunwayRegular(airport: a, visits: n, topVisitor: best.key, topVisitorCount: best.value)
        }
    }

    /// Consecutive flights of one person where the first lands where the next departs, up to 24 hours apart.
    static func connections(in flights: [Flight], citizenship: String) -> [FriendConnection] {
        let sorted = flights.filter { $0.phase != .cancelled }.sorted { $0.departure.best < $1.departure.best }
        var out: [FriendConnection] = []
        for (i, a) in sorted.enumerated() where i + 1 < sorted.count {
            let b = sorted[i + 1]
            let gap = b.departure.best.timeIntervalSince(a.arrival.best)
            guard a.arrival.airport.code == b.departure.airport.code, gap >= 0, gap < 24 * 3600 else { continue }
            out.append(FriendConnection(plan: ConnectionAnalyzer.plan(a, b, citizenship: citizenship)))
        }
        return out
    }
}
