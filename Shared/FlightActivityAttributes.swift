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
            headline: f.statusLine(now: now)
        )
    }
}
#endif
