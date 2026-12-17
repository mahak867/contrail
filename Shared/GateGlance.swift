import Foundation

/// What the "Show my gate" control shows: the gate of your current or next flight as its value, with the flight
/// underneath. Before departure it's the gate you leave from; once you're in the air or just landed, the gate you
/// arrive at. Tapping the control opens that flight (the same one the Next flight widget features).
struct GateGlance: Hashable, Sendable {
    /// The big value: "B32", "–" while no gate is known, empty with no flight.
    var value: String
    /// Under it: "BA 117 · Gate changed", "BA 117 to JFK", "No upcoming flights".
    var caption: String
    var flightID: UUID?
    /// The departure gate moved in the last 30 minutes.
    var changed: Bool
    var symbol: String

    static let changedWindow: TimeInterval = 30 * 60

    static func current(flights: [Flight], now: Date) -> GateGlance {
        guard let f = SharedStore.featuredFlight(in: flights, now: now) else {
            return GateGlance(value: "", caption: String(localized: "No upcoming flights"), flightID: nil, changed: false, symbol: "airplane")
        }
        let ph = FlightClock.phase(f, at: now)
        if ph == .cancelled {
            return GateGlance(value: "–", caption: "\(f.number) · \(ph.label)", flightID: f.id, changed: false, symbol: "xmark.octagon")
        }
        if ph.hasDeparted {
            let gate = f.arrival.gate
            let caption = gate == nil ? String(localized: "\(f.number) · arrival gate not known yet", comment: "Gate control while the gate at the destination is unknown")
                                      : String(localized: "\(f.number) · arriving at \(f.arrival.airport.code)", comment: "Gate control: the gate shown is at the destination")
            return GateGlance(value: gate ?? "–", caption: caption, flightID: f.id, changed: false, symbol: "airplane.arrival")
        }
        let moved = f.lastDepartureGateMove.map { now.timeIntervalSince($0) < changedWindow && now >= $0 } ?? false
        guard let gate = f.departure.gate else {
            return GateGlance(value: "–", caption: String(localized: "\(f.number) · gate not assigned yet", comment: "Gate control before the departure gate is known"),
                              flightID: f.id, changed: false, symbol: "airplane.departure")
        }
        let caption = moved ? String(localized: "\(f.number) · gate changed", comment: "Gate control right after a gate change")
                            : "\(f.number) · \(f.departure.airport.code) → \(f.arrival.airport.code)"
        return GateGlance(value: gate, caption: caption, flightID: f.id, changed: moved, symbol: moved ? "exclamationmark.triangle" : "door.left.hand.open")
    }
}
