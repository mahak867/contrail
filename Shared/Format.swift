import Foundation

enum Fmt {
    static func time(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.timeZone = tz
        f.locale = .current
        f.setLocalizedDateFormatFromTemplate("jmm")
        return f.string(from: d)
    }

    static func tzAbbrev(_ d: Date, tz: TimeZone) -> String {
        tz.abbreviation(for: d) ?? tz.identifier
    }

    static func day(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.timeZone = tz
        f.setLocalizedDateFormatFromTemplate("EEE d MMM")
        return f.string(from: d)
    }

    static func dayYear(_ d: Date, tz: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.timeZone = tz
        f.setLocalizedDateFormatFromTemplate("d MMM yyyy")
        return f.string(from: d)
    }

    /// "2h 05m"
    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int((abs(seconds) / 60).rounded())
        if m < 60 { return "\(m)m" }
        return "\(m / 60)h \(String(format: "%02d", m % 60))m"
    }

    /// "in 2h 05m" / "2h 05m ago"
    static func relative(_ d: Date, now: Date = .now) -> String {
        let s = d.timeIntervalSince(now)
        if abs(s) < 60 { return "now" }
        return s > 0 ? "in \(duration(s))" : "\(duration(s)) ago"
    }

    /// "just now" / "4 min ago" / "2h 05m ago", for "as of" labels.
    static func ago(_ d: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return "just now" }
        return "\(duration(s)) ago"
    }

    static func delay(_ minutes: Int) -> String {
        if minutes >= 5 { return "\(duration(Double(minutes) * 60)) late" }
        if minutes <= -5 { return "\(duration(Double(-minutes) * 60)) early" }
        return "On time"
    }

    static func distance(_ km: Double, miles: Bool) -> String {
        let v = miles ? km * 0.621371 : km
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.maximumFractionDigits = 0
        return "\(n.string(from: NSNumber(value: v)) ?? "\(Int(v))") \(miles ? "mi" : "km")"
    }

    static func number(_ v: Double, digits: Int = 0) -> String {
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.maximumFractionDigits = digits
        n.minimumFractionDigits = digits
        return n.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    /// Day-offset marker like "+1" when arrival lands on a later local date than departure.
    static func dayOffset(from a: Date, aTZ: TimeZone, to b: Date, bTZ: TimeZone) -> String? {
        var ca = Calendar(identifier: .gregorian); ca.timeZone = aTZ
        var cb = Calendar(identifier: .gregorian); cb.timeZone = bTZ
        let da = ca.dateComponents([.year, .month, .day], from: a)
        let db = cb.dateComponents([.year, .month, .day], from: b)
        guard let x = Calendar(identifier: .gregorian).date(from: da), let y = Calendar(identifier: .gregorian).date(from: db) else { return nil }
        let diff = Calendar(identifier: .gregorian).dateComponents([.day], from: x, to: y).day ?? 0
        return diff == 0 ? nil : (diff > 0 ? "+\(diff)" : "\(diff)")
    }
}

extension Flight {
    /// One-line status, used in lists, widgets, notifications and share text.
    func statusLine(now: Date = .now) -> String {
        let ph = FlightClock.phase(self, at: now)
        switch ph {
        case .cancelled: return "Cancelled"
        case .diverted: return "Diverted\(divertedTo.map { " to \($0.code)" } ?? "")"
        case .arrived: return "Arrived \(Fmt.relative(arrival.best, now: now))"
        case .landed: return "Landed · at gate \(Fmt.relative(arrival.best, now: now))"
        case .enRoute: return "Lands \(Fmt.relative(FlightClock.landing(self), now: now))"
        case .taxiOut: return "Taxiing · takeoff \(Fmt.relative(FlightClock.takeoff(self), now: now))"
        case .gateClosed: return "Doors closing · departs \(Fmt.relative(departure.best, now: now))"
        case .boarding: return "Boarding · departs \(Fmt.relative(departure.best, now: now))"
        default:
            let d = departure.delayMinutes
            return "\(d >= 5 ? Fmt.delay(d) + " · " : "")Departs \(Fmt.relative(departure.best, now: now))"
        }
    }

    /// Text a friend can read. Leaves out seat and booking code on purpose.
    func shareText(now: Date = .now) -> String {
        let dTZ = departure.airport.timeZone, aTZ = arrival.airport.timeZone
        var s = "\(number) \(departure.airport.code) → \(arrival.airport.code)\n"
        s += "\(statusLine(now: now))\n"
        s += "Departs \(Fmt.time(departure.best, tz: dTZ)) \(Fmt.tzAbbrev(departure.best, tz: dTZ)) \(Fmt.day(departure.best, tz: dTZ))"
        if let g = departure.gate { s += " · Gate \(g)" }
        s += "\nArrives \(Fmt.time(arrival.best, tz: aTZ)) \(Fmt.tzAbbrev(arrival.best, tz: aTZ))"
        if let t = arrival.terminal { s += " · Terminal \(t)" }
        if let b = arrival.baggageBelt { s += " · Bags belt \(b)" }
        return s
    }
}
