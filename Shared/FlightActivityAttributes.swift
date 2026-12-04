#if canImport(ActivityKit) && os(iOS)
import ActivityKit
import Foundation

/// Live Activity / Dynamic Island payload. Static parts go in the attributes; changing parts in the state.
struct FlightActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var phase: FlightPhase
        var departure: Date
        var departureScheduled: Date
        var takeoff: Date
        var landing: Date
        var arrival: Date
        var arrivalScheduled: Date
        var gate: String?
        var terminal: String?
        var arrivalGate: String?
        var baggageBelt: String?
        var progress: Double
        var headline: String
        /// When the departure gate was last assigned or changed (from the change log). Optional with a nil default,
        /// so payloads encoded before this field existed still decode.
        var gateChangedAt: Date? = nil
    }

    var flightID: UUID
    var number: String
    var fromCode: String
    var toCode: String
    var fromCity: String
    var toCity: String
    var fromTZ: String
    var toTZ: String
    var seat: String?
}

extension FlightActivityAttributes.ContentState {
    init(flight f: Flight, now: Date = .now) {
        let ph = FlightClock.phase(f, at: now)
        self.init(
            phase: ph,
            departure: f.departure.best,
            departureScheduled: f.departure.scheduled,
            takeoff: FlightClock.takeoff(f),
            landing: FlightClock.landing(f),
            arrival: f.arrival.best,
            arrivalScheduled: f.arrival.scheduled,
            gate: f.departure.gate,
            terminal: f.departure.terminal,
            arrivalGate: f.arrival.gate,
            baggageBelt: f.arrival.baggageBelt,
            progress: FlightClock.gateProgress(f, at: now),
            headline: f.statusLine(now: now),
            gateChangedAt: Self.lastDepartureGateChange(f.gateLog)
        )
    }

    /// When the departure gate last moved from one gate to another. The log only appends on a change, so every
    /// departure entry after the first is a real move; a first assignment is not flagged.
    static func lastDepartureGateChange(_ log: [GateSighting]?) -> Date? {
        let dep = (log ?? []).filter { $0.side == "dep" }.sorted { $0.at < $1.at }
        return dep.count > 1 ? dep.last?.at : nil
    }

    /// True for 30 minutes after a gate event, so the Live Activity can flag it. Evaluated when the view renders
    /// (pushes and app updates), it cannot tick on its own.
    var gateRecentlyChanged: Bool {
        guard let d = gateChangedAt else { return false }
        return Date().timeIntervalSince(d) < 30 * 60
    }
}
#endif
