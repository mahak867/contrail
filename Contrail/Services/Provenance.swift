import Foundation

/// Helpers for the per-field source and freshness stamps on a flight.
enum Provenance {
    /// A comparable, normalised value for a tracked field, so "changed" means a real change.
    static func value(_ f: Flight, _ field: TrackedField) -> String? {
        func clean(_ s: String?) -> String? {
            let t = (s ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            return t.isEmpty ? nil : t
        }
        func gate(_ e: FlightEndpoint) -> String? {
            let g = GateNormalizer.normalize(gate: e.gate, terminal: e.terminal)
            return g.isEmpty ? nil : g
        }
        func terminal(_ e: FlightEndpoint) -> String? {
            let t = GateNormalizer.normalizeTerminal(e.terminal)
            return t.isEmpty ? nil : t
        }
        switch field {
        case .depTime: return "\(Int(f.departure.best.timeIntervalSince1970 / 60))"
        case .arrTime: return "\(Int(f.arrival.best.timeIntervalSince1970 / 60))"
        case .depGate: return gate(f.departure)
        case .arrGate: return gate(f.arrival)
        case .depTerminal: return terminal(f.departure)
        case .arrTerminal: return terminal(f.arrival)
        case .belt: return clean(f.arrival.baggageBelt)
        case .status: return f.phaseIsReported ? f.phase.rawValue : nil
        case .position: return f.position.map { "\(Int($0.reportedAt.timeIntervalSince1970))" }
        case .aircraft: return clean(f.aircraft?.registration) ?? clean(f.aircraft?.model)
        }
    }

    /// Stamps every tracked field this record actually carries. `changed` is true here because a provider
    /// can't know; the merge step resets it to false when the normalised value didn't move.
    static func stampProvided(_ f: inout Flight, source: String, at date: Date = .now, times: Bool = true, status: Bool? = nil) {
        if times {
            f.setStamp(.depTime, source: source, at: date, changed: true)
            f.setStamp(.arrTime, source: source, at: date, changed: true)
        }
        if status ?? f.phaseIsReported { f.setStamp(.status, source: source, at: date, changed: true) }
        for field in [TrackedField.depGate, .arrGate, .depTerminal, .arrTerminal, .belt, .aircraft] where value(f, field) != nil {
            f.setStamp(field, source: source, at: date, changed: true)
        }
        if let p = f.position { f.setStamp(.position, source: p.source, at: p.reportedAt, changed: true) }
    }

    /// Sources that publish the schedule. Once one has set a scheduled time, nothing else overwrites it.
    static let scheduleSources: Set<String> = ["AeroDataBox", "Demo"]

    /// Label for a takeoff or landing time worked out from the ADS-B track rather than reported by the airline.
    static var adsbObserved: String { String(localized: "ADS-B observed") }

    /// True for a position source that is one of the ADS-B networks.
    static func isADSB(_ source: String) -> Bool { ADSBNetwork.isADSB(source) }
}
