import Foundation

/// How long it takes to get from the arrival gate to the departure gate, from the two gates' map positions.
///
/// Gate positions come from OpenStreetMap through `GateLocator`. We only know the straight line between the
/// two gates, so the walk is stretched by `routeFactor` for corridors, stairs and security. Long distances are
/// assumed to use a terminal train or moving walkways, which is how most large airports move people between
/// far-apart concourses. The result replaces the fixed "walk to gate" guess in a `ConnectionPlan`.
enum GateWalk {
    /// Corridors are never straight: a walk is about 40% longer than the straight line.
    static let routeFactor = 1.4
    /// A brisk walk with a carry-on, about 4.5 km/h.
    static let metersPerMinute = 75.0
    /// Beyond this walking distance, expect a train or walkway between concourses.
    static let trainMeters = 1_500.0
    /// Average for a terminal train: waiting for it plus riding at about 15 km/h.
    static let trainWaitMinutes = 6.0
    static let trainMetersPerMinute = 250.0
    /// Extra time to find the way and change level when the terminals differ.
    static let terminalChangeMinutes = 5.0

    struct Estimate: Equatable {
        /// Straight-line distance between the two gates.
        var straightMeters: Int
        /// Estimated distance on foot along corridors.
        var walkMeters: Int
        var minutes: Int
        var terminalChange: Bool
        /// The distance is long enough that the airport most likely has a train or walkway for it.
        var likelyTrain: Bool
    }

    static func estimate(from a: Coord, to b: Coord, terminalChange: Bool) -> Estimate {
        let straight = GeoMath.distanceKm(a, b) * 1000
        let walk = straight * routeFactor
        let train = walk > trainMeters
        var minutes = train ? trainWaitMinutes + walk / trainMetersPerMinute : walk / metersPerMinute
        if terminalChange { minutes += terminalChangeMinutes }
        return Estimate(straightMeters: Int(straight.rounded()), walkMeters: Int(walk.rounded()),
                        minutes: max(2, Int(minutes.rounded(.up))), terminalChange: terminalChange, likelyTrain: train)
    }

    /// True when both flights use the same airport and both gates are known, so a gate-to-gate estimate is possible.
    static func applies(to plan: ConnectionPlan) -> Bool {
        !plan.differentAirport && plan.first.arrival.gate != nil && plan.next.departure.gate != nil
    }

    static func terminalChange(_ plan: ConnectionPlan) -> Bool {
        guard let t1 = plan.first.arrival.terminal, let t2 = plan.next.departure.terminal else { return false }
        return terminalKey(t1) != terminalKey(t2)
    }

    /// "Terminal 1", "T1" and "1" all mean the same terminal.
    static func terminalKey(_ t: String) -> String {
        let n = GateNormalizer.normalizeTerminal(t)
        if n.count > 1, n.first == "T", n.dropFirst().first?.isNumber == true { return String(n.dropFirst()) }
        return n
    }
}

extension ConnectionPlan {
    /// The same plan with its walking step timed from the real gate positions, and the margin and rating redone.
    func withGateWalk(_ e: GateWalk.Estimate) -> ConnectionPlan {
        guard let i = steps.firstIndex(where: \.isGateWalk) else { return self }
        var out = self
        let to = next.departure.gate ?? ""
        let title: String
        if e.likelyTrain {
            title = String(localized: "Train or walkway to gate \(to)")
        } else if e.terminalChange, let t = next.departure.terminal {
            title = String(localized: "Walk to Terminal \(t), gate \(to)")
        } else {
            title = String(localized: "Walk to gate \(to)")
        }
        out.steps[i] = Step(title: title, minutes: e.minutes, icon: e.likelyTrain ? "tram" : "figure.walk", isGateWalk: true)
        out.neededMinutes = out.steps.reduce(0) { $0 + $1.minutes }
        out.marginMinutes = layoverMinutes - out.neededMinutes
        out.rating = ConnectionAnalyzer.rate(layover: layoverMinutes, minimum: minimumConnection, margin: out.marginMinutes)
        out.gateWalk = e
        return out
    }
}
