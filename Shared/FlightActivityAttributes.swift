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
        /// When the flight's data was last checked. Drives the "Checked 9:42" line. Optional (nil default) like the
        /// fields below, so payloads written by older versions still decode.
        var checkedAt: Date? = nil
        /// Boarding starts and doors close, so the layout can move into the boarding phase from dates alone.
        var boardingAt: Date? = nil
        var doorsCloseAt: Date? = nil
        /// Your own leave-by time from "When to leave", when one was worked out.
        var leaveBy: Date? = nil
        /// Airport code a diverted flight is heading to, when known.
        var divertedTo: String? = nil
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
            gateChangedAt: f.lastDepartureGateMove,
            checkedAt: f.lastUpdated ?? now,
            boardingAt: FlightClock.boardingStart(f),
            doorsCloseAt: FlightClock.doorsClose(f),
            leaveBy: nil,
            divertedTo: f.divertedTo?.code
        )
    }

    /// Which layout the Live Activity shows. Picked from the reported phase and from dates, so a render after the
    /// stale date (or any later render) moves to the next phase even when the app did not send new content.
    func group(at now: Date) -> ActivityPhaseGroup {
        switch phase {
        case .cancelled, .diverted: return .disrupted
        case .landed, .arrived: return .landed
        case .taxiOut, .enRoute: return now >= landing ? .landed : .airborne
        default: break
        }
        if now >= landing { return .landed }
        if now >= departure { return .airborne }
        if phase == .boarding || phase == .gateClosed { return .boarding }
        if now >= (boardingAt ?? departure.addingTimeInterval(-35 * 60)) { return .boarding }
        return .preBoarding
    }

    /// The next moment at which `group(at:)` changes: boarding, departure, landing, then 15 minutes after landing
    /// (when the card is due to leave). nil once all of them have passed.
    func nextBoundary(after now: Date) -> Date? {
        let marks = [boardingAt ?? departure.addingTimeInterval(-35 * 60), departure, landing, landing.addingTimeInterval(15 * 60)]
        return marks.filter { $0 > now }.min()
    }

    /// Departure delay before the plane leaves, arrival delay after, in whole minutes.
    var delayMinutes: Int {
        let minutes = phase.hasDeparted ? arrival.timeIntervalSince(arrivalScheduled) : departure.timeIntervalSince(departureScheduled)
        return Int((minutes / 60).rounded())
    }

    /// True when the last check is old enough that the card should say so (30 minutes, or no check at all).
    func checkIsOld(at now: Date) -> Bool {
        guard let c = checkedAt else { return true }
        return now.timeIntervalSince(c) > 30 * 60
    }

    /// True for 30 minutes after a gate event, so the Live Activity can flag it. Evaluated when the view renders
    /// (pushes and app updates), it cannot tick on its own.
    var gateRecentlyChanged: Bool {
        guard let d = gateChangedAt else { return false }
        return Date().timeIntervalSince(d) < 30 * 60
    }
}
/// The five layouts of the travel-day Live Activity.
enum ActivityPhaseGroup: String, CaseIterable, Codable {
    /// Before boarding: gate, "boards in", leave by.
    case preBoarding
    /// Boarding and doors closing: gate, seat, doors-close countdown.
    case boarding
    /// Pushback to landing: route arc and landing countdown.
    case airborne
    /// On the ground at the destination: arrival gate, belt, local time.
    case landed
    /// Cancelled or diverted.
    case disrupted
}
#endif

#if canImport(AlarmKit) && os(iOS)
import AlarmKit

/// What a Contrail wake-up alarm carries to its Lock Screen presentation (the widget extension draws it).
@available(iOS 26.0, *)
struct WakeAlarmMetadata: AlarmMetadata {
    var flightID: UUID
    var number: String
    var fromCode: String
    var departure: Date
    var fromTZ: String
}
#endif
