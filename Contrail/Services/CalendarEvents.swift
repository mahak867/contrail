import Foundation

/// What goes into the calendar events Contrail adds: one event per flight, and an optional all-day event for a
/// multi-leg trip. Pure, so every field can be unit tested; `CalendarSync` copies a `Spec` onto an `EKEvent`.
enum CalendarEvents {
    struct Spec: Equatable {
        var title: String
        var start: Date
        var end: Date
        /// The time zone the times are shown in; nil for an all-day (floating) event.
        var timeZone: TimeZone?
        var isAllDay = false
        /// Shown as the event's place, e.g. "Heathrow Airport, Terminal 5".
        var location: String
        /// Lets Calendar show the place on a map and offer its own travel-time alert. Nil when the coordinate is unknown.
        var coordinate: Coord?
        /// Opens the flight in Contrail.
        var url: URL?
        var notes: String
        /// Seconds from the start when the alert goes off (negative is before it); nil for no alert.
        var alarmOffset: TimeInterval?
    }

    /// A connection or a short stopover stays one trip, next month's holiday doesn't (as on the desktop widget).
    static let tripMaxGap: TimeInterval = 48 * 3600

    static func link(_ f: Flight) -> URL? { URL(string: "contrail://open?id=\(f.id.uuidString)") }

    /// "Heathrow Airport, Terminal 5", or just the airport's name when the terminal isn't known.
    static func place(_ a: AirportRef, terminal: String?) -> String {
        let name = a.name.isEmpty ? a.code : a.name
        guard let t = terminalLabel(terminal) else { return name }
        return "\(name), \(t)"
    }

    /// "Terminal 5" for "5", "T5" or "Terminal 5"; the text as given for anything else ("International"). Nil when empty.
    static func terminalLabel(_ terminal: String?) -> String? {
        let t = (terminal ?? "").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let bare = TerminalName.bare(t)
        return String(localized: "Terminal \(bare)")
    }

    // MARK: One flight

    /// The event for one flight. The alert rings at your leave-by time ("When to leave" when worked out, else departure
    /// minus your airport buffer and a typical drive). A friend's flight alerts when it leaves instead.
    static func flight(_ f: Flight, leaveBy: Date?, bufferMinutes: Int, now: Date = .now) -> Spec {
        let start = f.departure.best
        let end = max(f.arrival.best, start)
        let a = f.departure.airport
        var alarm: TimeInterval?
        if f.isFriend {
            alarm = 0
        } else {
            let leave = WakeAlarmPlan.leaveTime(f, leaveBy: leaveBy, bufferMinutes: bufferMinutes)
            alarm = min(0, (leave.timeIntervalSince(start) / 60).rounded() * 60)
        }
        return Spec(title: "✈︎ \(f.number) \(a.code) → \(f.arrival.airport.code)",
                    start: start, end: end, timeZone: a.timeZone,
                    location: place(a, terminal: f.departure.terminal),
                    coordinate: hasCoordinate(a) ? a.coordinate : nil,
                    url: link(f), notes: f.shareText(now: now), alarmOffset: alarm)
    }

    /// True when the event's times or alert are out of step with the flight (more than a minute either way).
    static func needsUpdate(start: Date, end: Date, alarmOffset: TimeInterval?, spec: Spec) -> Bool {
        if abs(start.timeIntervalSince(spec.start)) > 60 || abs(end.timeIntervalSince(spec.end)) > 60 { return true }
        switch (alarmOffset, spec.alarmOffset) {
        case (nil, nil): return false
        case let (a?, b?): return abs(a - b) > 60
        default: return true
        }
    }

    // MARK: Whole trip

    /// Your own flights chained to `f`: each next departure within `maxGap` of the previous arrival. Earliest first.
    static func tripLegs(around f: Flight, in flights: [Flight], maxGap: TimeInterval = tripMaxGap) -> [Flight] {
        guard !f.isFriend else { return [f] }
        var mine = flights.filter { !$0.isFriend && $0.phase != .cancelled && $0.id != f.id }
        if f.phase != .cancelled { mine.append(f) }
        mine.sort { $0.departure.best < $1.departure.best }
        guard let i = mine.firstIndex(where: { $0.id == f.id }) else { return [f] }
        func linked(_ a: Flight, _ b: Flight) -> Bool {
            let gap = b.departure.best.timeIntervalSince(a.arrival.best)
            return gap >= 0 && gap <= maxGap
        }
        var lo = i, hi = i
        while lo > 0, linked(mine[lo - 1], mine[lo]) { lo -= 1 }
        while hi + 1 < mine.count, linked(mine[hi], mine[hi + 1]) { hi += 1 }
        return Array(mine[lo...hi])
    }

    /// Where the trip goes: the last stop, or for a there-and-back within the trip, the stop you stay at longest.
    static func destination(of legs: [Flight]) -> AirportRef? {
        guard let first = legs.first, let last = legs.last else { return nil }
        guard legs.count > 1, last.arrival.airport.code == first.departure.airport.code else { return last.arrival.airport }
        var best = 0
        var longest: TimeInterval = -1
        for i in 0..<(legs.count - 1) {
            let stay = legs[i + 1].departure.best.timeIntervalSince(legs[i].arrival.best)
            if stay > longest { longest = stay; best = i }
        }
        return legs[best].arrival.airport
    }

    /// One all-day event from the first departure day to the last arrival day (each in its airport's own time zone).
    /// Nil for a single flight: its own event already covers it.
    static func trip(_ legs: [Flight], calendar: Calendar = .current, now: Date = .now) -> Spec? {
        guard legs.count > 1, let first = legs.first, let last = legs.last, let to = destination(of: legs) else { return nil }
        let startDay = day(first.departure.best, in: first.departure.airport.timeZone, calendar: calendar)
        let endDay = day(last.arrival.best, in: last.arrival.airport.timeZone, calendar: calendar)
        guard let start = startDay, let endRaw = endDay else { return nil }
        let city = to.city.isEmpty ? to.code : to.city
        let lines = legs.map { leg in
            "\(leg.number) \(leg.departure.airport.code) → \(leg.arrival.airport.code), "
                + Fmt.day(leg.departure.best, tz: leg.departure.airport.timeZone) + " "
                + Fmt.time(leg.departure.best, tz: leg.departure.airport.timeZone)
        }
        return Spec(title: String(localized: "Trip to \(city)"), start: start, end: max(start, endRaw), timeZone: nil, isAllDay: true,
                    location: city, coordinate: hasCoordinate(to) ? to.coordinate : nil, url: link(first),
                    notes: ([TripOverview.routeTitle(legs)] + lines).joined(separator: "\n"), alarmOffset: nil)
    }

    /// Midnight, in `calendar`'s time zone, of the calendar day that `date` falls on in `tz`.
    static func day(_ date: Date, in tz: TimeZone, calendar: Calendar) -> Date? {
        var local = Calendar(identifier: .gregorian)
        local.timeZone = tz
        let c = local.dateComponents([.year, .month, .day], from: date)
        return calendar.date(from: DateComponents(year: c.year, month: c.month, day: c.day))
    }

    static func hasCoordinate(_ a: AirportRef) -> Bool { a.lat != 0 || a.lon != 0 }
}

/// Terminal names as airlines and OpenStreetMap write them: "5", "T5", "Terminal 5" and "terminal5" are the same terminal.
enum TerminalName {
    static func bare(_ raw: String) -> String {
        var t = raw.trimmingCharacters(in: .whitespaces)
        for prefix in ["terminal", "term.", "term"] where t.lowercased().hasPrefix(prefix) {
            t = String(t.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        if t.count >= 2, t.first == "T" || t.first == "t", let next = t.dropFirst().first, next.isNumber {
            t = String(t.dropFirst())
        }
        return t.isEmpty ? raw.trimmingCharacters(in: .whitespaces) : t
    }

    static func same(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b else { return false }
        let x = bare(a).uppercased(), y = bare(b).uppercased()
        return !x.isEmpty && x == y
    }
}
