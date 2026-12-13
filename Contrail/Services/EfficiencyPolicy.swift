import Foundation

/// Decisions that keep Contrail light on battery: when the system work after a save is worth doing, how soon iOS
/// should wake us again, and when a Live Activity really needs new content. All pure, so they are unit tested.
enum EfficiencyPolicy {

    // MARK: Widgets and controls

    /// A fingerprint of what the widgets and controls can show: my flights that haven't been over for 7 hours, and only
    /// the fields they draw. A refresh that only moved the plane, re-stamped a field or updated the forecast leaves
    /// it unchanged, so it no longer spends a widget reload (iOS gives each app a daily budget in the background).
    static func widgetDigest(_ flights: [Flight], now: Date) -> Int {
        var h = Hasher()
        let cutoff = now.addingTimeInterval(-7 * 3600)
        for f in flights where !f.isFriend && f.arrival.best > cutoff {
            h.combine(f.id)
            h.combine(f.number)
            h.combine(f.airlineName)
            h.combine(f.departure)
            h.combine(f.arrival)
            h.combine(f.phase)
            h.combine(f.phaseIsReported)
            h.combine(f.divertedTo?.code)
            h.combine(f.seat)
            h.combine(f.lastDepartureGateMove)
        }
        return h.finalize()
    }

    // MARK: Spotlight

    /// Status for the Spotlight card that doesn't depend on the minute it was written, so an unchanged flight
    /// doesn't have to be indexed again ("Departs in 2h 05m" was stale the minute after it was indexed anyway).
    static func spotlightStatus(_ f: Flight, now: Date) -> String {
        let ph = FlightClock.phase(f, at: now)
        if ph.isFinished { return ph.label }
        return Fmt.delay(ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes)
    }

    /// The fields a Spotlight item is built from.
    static func spotlightDigest(_ f: Flight, now: Date) -> Int {
        var h = Hasher()
        h.combine(f.number)
        h.combine(f.airlineName)
        h.combine(f.departure.airport.code)
        h.combine(f.arrival.airport.code)
        h.combine(f.departure.airport.city)
        h.combine(f.arrival.airport.city)
        h.combine(f.departure.scheduled)
        h.combine(f.departure.best)
        h.combine(f.arrival.best)
        h.combine(spotlightStatus(f, now: now))
        return h.finalize()
    }

    /// Which flights to (re)index and which identifiers to drop, given what was indexed before.
    static func spotlightChanges(_ flights: [Flight], indexed: [UUID: Int], now: Date)
        -> (index: [Flight], remove: [UUID], digests: [UUID: Int]) {
        var digests: [UUID: Int] = [:]
        var index: [Flight] = []
        for f in flights {
            let d = spotlightDigest(f, now: now)
            digests[f.id] = d
            if indexed[f.id] != d { index.append(f) }
        }
        let remove = indexed.keys.filter { digests[$0] == nil }.sorted { $0.uuidString < $1.uuidString }
        return (index, remove, digests)
    }

    // MARK: Background refresh

    /// The earliest gap before iOS should wake us again. iOS still decides when; this only stops it waking us every
    /// 10 minutes for a trip that is a month away. Close to a flight (or with one in the air) it stays at 10 minutes.
    static func backgroundRefreshDelay(_ flights: [Flight], now: Date, watchesAirports: Bool) -> TimeInterval {
        let ahead = flights.filter { f in
            let ph = FlightClock.phase(f, at: now)
            return !ph.isFinished && f.arrival.best > now.addingTimeInterval(-2 * 3600)
        }
        var delay: TimeInterval
        if let soonest = ahead.map({ $0.departure.best.timeIntervalSince(now) }).min() {
            switch soonest {
            case ..<(6 * 3600): delay = 10 * 60          // in the air, boarding, or leaving today
            case ..<(48 * 3600): delay = 30 * 60
            case ..<(7 * 86400): delay = 2 * 3600
            default: delay = 6 * 3600
            }
        } else {
            delay = 6 * 3600
        }
        // Favourite-airport disruption alerts need a look at least every half hour.
        if watchesAirports { delay = min(delay, 30 * 60) }
        return delay
    }

    // MARK: Live Activities

    /// Higher wins the Dynamic Island when several flights have activities: the one in the air or boarding first,
    /// then the one leaving soonest.
    static func activityRelevance(_ f: Flight, now: Date) -> Double {
        let ph = FlightClock.phase(f, at: now)
        switch ph {
        case .enRoute, .taxiOut, .boarding, .gateClosed, .landed: return 100
        case .arrived, .cancelled, .diverted: return 5
        default:
            let hours = max(0, f.departure.best.timeIntervalSince(now) / 3600)
            return max(10, 90 - hours * 10)
        }
    }
}

#if canImport(ActivityKit) && os(iOS)
extension EfficiencyPolicy {
    /// Whether a Live Activity should get new content. Every refresh used to update every activity, twice per
    /// refresh-all, even when nothing on it changed; each update makes the system redraw the Lock Screen and Island.
    /// The ring and countdowns advance by themselves, so only real changes count: any field other than progress
    /// and the status line, progress moving by 2 points or more, or a status line that has changed and is at least
    /// 5 minutes old (it carries a relative time such as "departs in 2h 05m").
    static func activityNeedsUpdate(old: FlightActivityAttributes.ContentState, new: FlightActivityAttributes.ContentState,
                                    lastUpdate: Date?, now: Date) -> Bool {
        var a = old, b = new
        a.progress = 0; b.progress = 0
        a.headline = ""; b.headline = ""
        if a != b { return true }
        if abs(old.progress - new.progress) >= 0.02 { return true }
        if old.headline != new.headline {
            guard let last = lastUpdate else { return true }
            return now.timeIntervalSince(last) >= 5 * 60
        }
        return false
    }
}
#endif
