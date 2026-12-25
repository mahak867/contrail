import Foundation

/// Works out the connection and passenger-rights facts the Apple Watch shows. The watch has neither the airport
/// database nor the airline directory these need, so the phone sends the results with the flight list.
enum WatchPayload {
    /// Facts per flight ID (as a string), leaving out flights with nothing to say. `walks` holds gate-to-gate
    /// estimates already timed from the gates' map positions, keyed by the connecting flight's ID (`ConnectionPlan.id`).
    static func info(flights: [Flight], plans: [ConnectionPlan], walks: [UUID: GateWalk.Estimate] = [:]) -> [String: WatchFlightInfo] {
        var out: [String: WatchFlightInfo] = [:]
        for p in plans where !p.first.isFriend {
            out[p.first.id.uuidString, default: WatchFlightInfo()].connection = connection(walks[p.id].map(p.withGateWalk) ?? p)
        }
        for f in flights where !f.isFriend {
            let findings = PassengerRights.assess(f)
            // A money amount says the most on a small screen; otherwise the first rule that applies.
            guard let best = findings.first(where: { $0.amount != nil }) ?? findings.first else { continue }
            out[f.id.uuidString, default: WatchFlightInfo()].rightsHeadline = best.headline
            out[f.id.uuidString, default: WatchFlightInfo()].rightsRegime = best.regime.title
        }
        return out.filter { !$0.value.isEmpty }
    }

    static func connection(_ p: ConnectionPlan) -> WatchConnection {
        let walk = p.steps.first(where: \.isGateWalk)
        return WatchConnection(nextNumber: p.next.number, nextGate: p.next.departure.gate, risk: risk(p.rating),
                               marginMinutes: p.marginMinutes, walkMinutes: walk?.minutes,
                               walkMeasured: p.gateWalk != nil, likelyTrain: p.gateWalk?.likelyTrain ?? false)
    }

    static func risk(_ r: ConnectionPlan.Rating) -> WatchConnection.Risk {
        switch r {
        case .relaxed: return .relaxed
        case .normal: return .normal
        case .tight: return .tight
        case .risky: return .risky
        }
    }

    /// Identifies the two gates a walk estimate was made for, so a gate change asks for a new one.
    static func walkKey(_ p: ConnectionPlan) -> String? {
        guard GateWalk.applies(to: p), let g1 = p.first.arrival.gate, let g2 = p.next.departure.gate else { return nil }
        return [p.first.arrival.airport.code, g1, p.first.arrival.terminal ?? "", g2, p.next.departure.terminal ?? ""].joined(separator: "|")
    }
}
