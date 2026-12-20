import Foundation

/// Thin adapters from the views to the accuracy APIs in `Shared/Models.swift` and `FlightClock`,
/// with a fallback for the "last checked" time before the first refresh has recorded one.
enum AccuracyBridge {
    /// Newest time any source confirmed anything about these flights. Used only until `AppModel.lastCheck` is set.
    static func lastCheck(flights: [Flight]) -> Date? {
        flights.compactMap { lastConfirmation($0) }.max()
    }

    /// Background refresh usually runs within about 30 minutes. Used only when no request date is known.
    static func nextCheck(after last: Date?) -> Date? {
        last.map { $0.addingTimeInterval(30 * 60) }
    }

    /// The newest time any source confirmed anything about this flight.
    static func lastConfirmation(_ f: Flight) -> Date? {
        let stamped = (f.stamps ?? [:]).values.map(\.observedAt)
        return (stamped + [f.lastUpdated].compactMap { $0 }).max()
    }

    /// Minutes since the last status or time update when the flight has gone quiet inside its live window, else nil.
    static func unconfirmedMinutes(_ f: Flight, now: Date) -> Int? {
        guard f.phase != .cancelled, f.isUnconfirmed(now: now) else { return nil }
        return f.minutesSinceUpdate(now: now) ?? 0
    }

    static func isUnconfirmed(_ f: Flight, now: Date) -> Bool { unconfirmedMinutes(f, now: now) != nil }

    /// Seconds since the last real ADS-B fix, if there ever was one.
    static func positionAge(_ f: Flight, now: Date) -> TimeInterval? { FlightClock.positionAge(f, at: now) }

    /// True when the plane is drawn where we estimate it is, not where a receiver saw it.
    static func isDeadReckoned(_ f: Flight, now: Date) -> Bool { FlightClock.isDeadReckoned(f, at: now) }

    /// Takeoff and landing as the recorded ADS-B track shows them ("ADS-B observed").
    @MainActor static func adsbObservation(_ f: Flight) -> ADSBObservation {
        ADSBMilestones.observe(TrackStore.shared.track(f.id), flight: f)
    }

    /// The independent landing estimate from the latest ADS-B fix.
    static func adsbArrival(_ f: Flight, now: Date) -> ADSBArrivalEstimate? { ADSBMilestones.arrivalEstimate(f, now: now) }

    /// Set when the ADS-B estimate and the schedule feed's landing time are more than 10 minutes apart.
    static func sourcesDisagree(_ f: Flight, now: Date) -> SourceDisagreement? { ADSBMilestones.disagreement(f, now: now) }
}
