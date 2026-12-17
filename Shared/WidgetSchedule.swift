import Foundation

/// How often the Next Flight widget's timeline needs entries and when it should be rebuilt. Each rebuild in the
/// background comes out of a daily budget iOS gives every app, so a quiet week should not cost one every 2 hours.
enum WidgetSchedule {
    /// A flight within a day, in the air or landed in the last 6 hours: 5-minute entries for 2 hours, as before.
    /// Otherwise the widget only shows a self-updating countdown, so hourly entries and a rebuild after up to 6 hours
    /// (sooner if a flight comes within a day of leaving before then). `includeFriends` plans around friends' flights
    /// too, for a widget set to follow one.
    static func plan(_ flights: [Flight], now: Date, includeFriends: Bool = false) -> (dates: [Date], reloadAfter: Date) {
        let mine = includeFriends ? flights : flights.filter { !$0.isFriend }
        let busy = mine.contains { f in
            f.departure.best.timeIntervalSince(now) < 24 * 3600 && f.arrival.best.addingTimeInterval(6 * 3600) > now
        }
        if busy {
            return ((0..<24).map { now.addingTimeInterval(Double($0) * 300) }, now.addingTimeInterval(2 * 3600))
        }
        var reload = now.addingTimeInterval(6 * 3600)
        if let next = mine.map(\.departure.best).filter({ $0 > now }).min() {
            reload = min(reload, max(now.addingTimeInterval(15 * 60), next.addingTimeInterval(-24 * 3600)))
        }
        var dates: [Date] = []
        var d = now
        while d < reload {
            dates.append(d)
            d = d.addingTimeInterval(3600)
        }
        return (dates.isEmpty ? [now] : dates, reload)
    }

    /// Smart Stack ranking (0 to 100) for the featured flight at a moment: highest while boarding or in the air,
    /// high in the 3 hours before departure, some on the day, none otherwise.
    static func relevance(_ f: Flight?, at d: Date) -> Float {
        guard let f else { return 0 }
        let ph = FlightClock.phase(f, at: d)
        if ph == .cancelled || ph == .diverted { return 60 }
        if ph.isFinished { return f.arrival.best.timeIntervalSince(d) > -30 * 60 ? 50 : 0 }
        if ph.hasDeparted || ph == .boarding || ph == .gateClosed { return 100 }
        let toGo = f.departure.best.timeIntervalSince(d)
        if toGo < 3 * 3600 { return 80 }
        if toGo < 24 * 3600 { return 30 }
        return 0
    }
}
