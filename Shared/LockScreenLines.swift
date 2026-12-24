import Foundation

/// What the trip widgets say on the Lock Screen (the accessory families): the trip countdown's circular, rectangular
/// and inline faces and Today's trip's. The faces are in Shared/WidgetFaces.swift; every word and choice of line is
/// made here so it can be tested.
enum LockScreenLines {

    // MARK: - Trip countdown

    /// "1 day to Tokyo" / "6 days to Tokyo": the inline widget and the rectangular widget's first line. Pass the
    /// airport code as `destination` for the shorter form ("6 days to HND").
    static func countdown(days: Int, destination: String) -> String {
        days == 1
            ? String(localized: "\(days) day to \(destination)", comment: "Lock Screen trip countdown: 1 day to the trip's last stop")
            : String(localized: "\(days) days to \(destination)", comment: "Lock Screen trip countdown: number of days to the trip's last stop")
    }

    /// "VL 3 · Fri, Dec 18": the first flight and the day it leaves (local to its airport).
    static func countdownDetail(_ s: TripCountdown.State) -> String {
        let f = s.flight
        return "\(f.number) · \(Fmt.day(f.departure.best, tz: f.departure.airport.timeZone))"
    }

    /// "JFK → HND · 6:10 AM", or "LHR → NRT · 2 flights" when the trip has connections.
    static func countdownRoute(_ s: TripCountdown.State) -> String {
        let f = s.flight
        let tail = s.legs > 1 ? Fmt.flights(s.legs) : Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)
        return "\(f.departure.airport.code) → \(s.destinationCode) · \(tail)"
    }

    /// The number in the circular face: the days, or "999+" when it wouldn't fit.
    static func circularNumber(days: Int) -> String {
        days > 999 ? "999+" : "\(max(0, days))"
    }

    /// The word under the number: "day" or "days".
    static func dayUnit(days: Int) -> String {
        days == 1 ? String(localized: "day", comment: "Under the number 1 on the circular Lock Screen trip countdown")
                  : String(localized: "days", comment: "Under a number of days on the circular Lock Screen trip countdown")
    }

    /// How far the ring around the circular countdown is filled: it appears in the last week and fills a seventh a
    /// day (7 days: 1/7, 1 day: full). Nil further out, when the face shows no ring.
    static func weekRing(days: Int) -> Double? {
        guard (1...7).contains(days) else { return nil }
        return Double(8 - days) / 7
    }

    // MARK: - Today's trip

    /// What the third line of the rectangular face says: when to leave (before the first leg), else the next
    /// connection's check (while a leg follows the current one), else nothing.
    enum TripNote: Equatable {
        case leaveBy(Date)
        case connection(TodayTrip.Connection)
    }

    static func note(_ day: TodayTrip.Day, now: Date) -> TripNote? {
        if day.currentIndex == 0, let leave = day.leaveBy, leave > now { return .leaveBy(leave) }
        let i = day.currentIndex
        if i + 1 < day.legs.count, i < day.connections.count { return .connection(day.connections[i]) }
        return nil
    }

    /// "Leave by 8:15 AM", on the departure airport's clock (`TodayTrip.Day.leaveTimeZone`), like the flight times
    /// beside it.
    static func leaveBy(_ d: Date, tz: TimeZone) -> String {
        String(localized: "Leave by \(Fmt.time(d, tz: tz))")
    }

    /// The connection in a few words, for when `TodayTrip.summary` doesn't fit: "ORD: 33m spare",
    /// "To LGA: 20m short".
    static func connectionShort(_ c: TodayTrip.Connection) -> String {
        let place = c.changeTo.map { String(localized: "To \($0)", comment: "Short connection check: the other airport you change to") } ?? c.at
        let spare = c.marginMinutes >= 0
            ? String(localized: "\(Fmt.duration(Double(c.marginMinutes) * 60)) spare", comment: "Connection check: minutes to spare")
            : String(localized: "\(Fmt.duration(Double(-c.marginMinutes) * 60)) short", comment: "Connection check: minutes too few")
        return "\(place): \(spare)"
    }

    /// The current leg: "HY 431 SFO→ORD".
    static func legTitle(_ f: Flight) -> String {
        "\(f.number) \(f.departure.airport.code)→\(f.arrival.airport.code)"
    }

    /// The current leg's second line: "2:30 AM · Gate D14" before it leaves (the terminal when there is no gate yet),
    /// "Lands 5:10 PM" in the air, "Arrived · Belt 7" once in, or the status when cancelled or diverted.
    static func legDetail(_ f: Flight, now: Date) -> String {
        let ph = FlightClock.phase(f, at: now)
        switch ph {
        case .cancelled, .diverted:
            return ph.label
        case .arrived:
            if let b = f.arrival.baggageBelt { return "\(ph.label) · \(String(localized: "Belt \(b)"))" }
            return ph.label
        default:
            break
        }
        if ph.hasDeparted {
            return String(localized: "Lands \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone))")
        }
        let time = Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)
        if let g = f.departure.gate { return "\(time) · \(String(localized: "Gate \(g)"))" }
        if let t = f.departure.terminal { return "\(time) · \(String(localized: "Terminal \(t)"))" }
        return time
    }

    /// The inline line: "HY 431 · Gate D14 · 2:30 AM", "HY 431 · Lands 5:10 PM", "HY 431 · Cancelled". `compact`
    /// drops the gate, for a narrow line.
    static func inline(_ day: TodayTrip.Day, now: Date, compact: Bool = false) -> String {
        let f = day.legs[day.currentIndex]
        let ph = FlightClock.phase(f, at: now)
        var parts = [f.number]
        switch ph {
        case .cancelled, .diverted, .arrived:
            parts.append(ph.label)
        default:
            if ph.hasDeparted {
                parts.append(String(localized: "Lands \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone))"))
            } else {
                if !compact, let g = f.departure.gate { parts.append(String(localized: "Gate \(g)")) }
                parts.append(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone))
            }
        }
        return parts.joined(separator: " · ")
    }

    /// How much of the day's journey is done, for the circular gauge: the legs before the current one, plus how far
    /// the current one is from gate to gate.
    static func tripProgress(_ day: TodayTrip.Day, now: Date) -> Double {
        guard !day.legs.isEmpty else { return 0 }
        let current = FlightClock.gateProgress(day.legs[day.currentIndex], at: now)
        let done = Double(day.currentIndex) + min(max(current, 0), 1)
        return min(max(done / Double(day.legs.count), 0), 1)
    }

    /// The middle of the circular gauge: "1/2" (leg of legs), or the current leg's destination on a one-leg day.
    static func legCounter(_ day: TodayTrip.Day) -> String {
        day.legs.count > 1 ? "\(day.currentIndex + 1)/\(day.legs.count)" : day.legs[day.currentIndex].arrival.airport.code
    }

    /// What VoiceOver reads for the circular gauge: "Leg 1 of 2, SFO to ORD."
    static func legCounterSpoken(_ day: TodayTrip.Day) -> String {
        let f = day.legs[day.currentIndex]
        return String(localized: "Leg \(day.currentIndex + 1) of \(day.legs.count), \(f.departure.airport.code) to \(f.arrival.airport.code).",
                      comment: "Circular Lock Screen widget, spoken: which leg of the day's trip, and its route")
    }
}
