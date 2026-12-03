import Foundation

/// One place for everything the views need from the accuracy work (last check, unconfirmed flights,
/// dead-reckoned positions). Each function has a local fallback so the views compile and behave sensibly
/// before the model-level versions exist.
///
/// TODO(accuracy-agent): when these exist, forward to them and delete the fallbacks:
///   - `AppModel.lastCheck: Date?`            -> `lastCheck(flights:)`
///   - `AppModel.nextCheckAfter: Date?`       -> `nextCheck(after:)`
///   - `Flight.isUnconfirmed(now:) -> Bool`   -> `isUnconfirmed(_:now:)`
///   - position `isDeadReckoned` / `positionAge` -> `isDeadReckoned(_:now:)` / `positionAge(_:now:)`
enum AccuracyBridge {
    /// How long without any source update (inside the flight window) before we call a flight unconfirmed.
    static let unconfirmedAfter: TimeInterval = 35 * 60

    /// Fallback for `AppModel.lastCheck`: the newest update time on any flight.
    static func lastCheck(flights: [Flight]) -> Date? {
        flights.compactMap { lastConfirmation($0) }.max()
    }

    /// Fallback for `AppModel.nextCheckAfter`: background refresh runs about every 15 to 30 minutes.
    static func nextCheck(after last: Date?) -> Date? {
        last.map { $0.addingTimeInterval(30 * 60) }
    }

    /// The newest time any source confirmed anything about this flight.
    static func lastConfirmation(_ f: Flight) -> Date? {
        let stamped = (f.stamps ?? [:]).values.map(\.observedAt)
        return (stamped + [f.lastUpdated].compactMap { $0 }).max()
    }

    /// Minutes since the last update when the flight is inside its live window and has gone quiet, else nil.
    static func unconfirmedMinutes(_ f: Flight, now: Date) -> Int? {
        guard f.source == .live, f.phase != .cancelled else { return nil }
        let ph = FlightClock.phase(f, at: now)
        guard !ph.isFinished, ph != .arrived else { return nil }
        guard now >= f.departure.scheduled.addingTimeInterval(-3 * 3600), now <= f.arrival.best.addingTimeInterval(3600) else { return nil }
        guard let last = lastConfirmation(f) else { return nil }
        let age = now.timeIntervalSince(last)
        return age >= unconfirmedAfter ? Int((age / 60).rounded()) : nil
    }

    static func isUnconfirmed(_ f: Flight, now: Date) -> Bool { unconfirmedMinutes(f, now: now) != nil }

    /// Seconds since the last real position fix, if there ever was one.
    static func positionAge(_ f: Flight, now: Date) -> TimeInterval? {
        f.position.map { max(0, now.timeIntervalSince($0.reportedAt)) }
    }

    /// True when the plane is drawn where we estimate it is, not where a receiver saw it.
    static func isDeadReckoned(_ f: Flight, now: Date) -> Bool {
        FlightClock.phase(f, at: now) == .enRoute && !FlightClock.position(f, at: now).isLive
    }
}
