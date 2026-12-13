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
        if m < 60 { return String(localized: "\(m)m", comment: "Short duration in minutes, e.g. 45m") }
        return String(localized: "\(m / 60)h \(String(format: "%02d", m % 60))m", comment: "Short duration, hours and zero-padded minutes, e.g. 2h 05m")
    }

    /// "in 2h 05m" / "2h 05m ago"
    static func relative(_ d: Date, now: Date = .now) -> String {
        let s = d.timeIntervalSince(now)
        if abs(s) < 60 { return String(localized: "now", comment: "Relative time: right now") }
        return s > 0 ? String(localized: "in \(duration(s))", comment: "Relative time in the future, e.g. in 2h 05m")
                     : String(localized: "\(duration(s)) ago", comment: "Relative time in the past, e.g. 2h 05m ago")
    }

    /// "just now" / "4 min ago" / "2h 05m ago", for "as of" labels.
    static func ago(_ d: Date, now: Date = .now) -> String {
        let s = now.timeIntervalSince(d)
        if s < 60 { return String(localized: "just now", comment: "Relative time: under a minute ago") }
        return String(localized: "\(duration(s)) ago", comment: "Relative time in the past, e.g. 2h 05m ago")
    }

    static func delay(_ minutes: Int) -> String {
        if minutes >= 5 { return String(localized: "\(duration(Double(minutes) * 60)) late", comment: "Delay, e.g. 25m late") }
        if minutes <= -5 { return String(localized: "\(duration(Double(-minutes) * 60)) early", comment: "Early arrival or departure, e.g. 10m early") }
        return String(localized: "On time", comment: "Flight status: not delayed")
    }

    static func distance(_ km: Double, miles: Bool) -> String {
        // MeasurementFormatter picks the right unit symbol and number format for the user's locale.
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.maximumFractionDigits = 0
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .short
        f.numberFormatter = n
        let m = Measurement(value: km, unit: UnitLength.kilometers)
        return f.string(from: miles ? m.converted(to: .miles) : m)
    }

    /// A walking distance: "450 m" or "1.2 km", "1,480 ft" or "0.8 mi".
    static func walkDistance(meters: Double, miles: Bool) -> String {
        let (value, unit, digits) = walkDistanceParts(meters: meters, miles: miles)
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.maximumFractionDigits = digits
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .short
        f.numberFormatter = n
        return f.string(from: Measurement(value: value, unit: unit))
    }

    /// The number, unit and decimals `walkDistance` shows: metres or feet to the nearest 10 for short walks,
    /// otherwise kilometres or miles with one decimal.
    static func walkDistanceParts(meters: Double, miles: Bool) -> (value: Double, unit: UnitLength, fractionDigits: Int) {
        if miles {
            let feet = meters / 0.3048
            if feet < 2_000 { return ((feet / 10).rounded() * 10, .feet, 0) }
            return (meters / 1_609.344, .miles, 1)
        }
        if meters < 1_000 { return ((meters / 10).rounded() * 10, .meters, 0) }
        return (meters / 1_000, .kilometers, 1)
    }

    /// "3 flights", with the right plural form for the language.
    static func flights(_ n: Int) -> String {
        String(localized: "\(n) flights", comment: "Count of flights; plural")
    }

    /// "12.5 h": hours with the locale's abbreviation.
    static func hours(_ v: Double, digits: Int = 0) -> String {
        String(localized: "\(number(v, digits: digits)) h", comment: "Hours, abbreviated, e.g. 12.5 h")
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
        case .cancelled: return String(localized: "Cancelled")
        case .diverted:
            if let to = divertedTo { return String(localized: "Diverted to \(to.code)", comment: "Status line; argument is an airport code") }
            return String(localized: "Diverted")
        case .arrived: return String(localized: "Arrived \(Fmt.relative(arrival.best, now: now))", comment: "Status line; argument is a relative time like 5m ago")
        case .landed: return String(localized: "Landed · at gate \(Fmt.relative(arrival.best, now: now))", comment: "Status line; argument is a relative time")
        case .enRoute: return String(localized: "Lands \(Fmt.relative(FlightClock.landing(self), now: now))", comment: "Status line; argument is a relative time like in 2h 05m")
        case .taxiOut: return String(localized: "Taxiing · takeoff \(Fmt.relative(FlightClock.takeoff(self), now: now))", comment: "Status line; argument is a relative time")
        case .gateClosed: return String(localized: "Doors closing · departs \(Fmt.relative(departure.best, now: now))", comment: "Status line; argument is a relative time")
        case .boarding: return String(localized: "Boarding · departs \(Fmt.relative(departure.best, now: now))", comment: "Status line; argument is a relative time")
        default:
            let d = departure.delayMinutes
            let dep = String(localized: "Departs \(Fmt.relative(departure.best, now: now))", comment: "Status line; argument is a relative time")
            return d >= 5 ? "\(Fmt.delay(d)) · \(dep)" : dep
        }
    }

    /// Text a friend can read. Leaves out seat and booking code on purpose.
    func shareText(now: Date = .now) -> String {
        let dTZ = departure.airport.timeZone, aTZ = arrival.airport.timeZone
        var s = "\(number) \(departure.airport.code) → \(arrival.airport.code)\n"
        s += "\(statusLine(now: now))\n"
        s += String(localized: "Departs \(Fmt.time(departure.best, tz: dTZ)) \(Fmt.tzAbbrev(departure.best, tz: dTZ)) \(Fmt.day(departure.best, tz: dTZ))", comment: "Share text: time, zone abbreviation, date")
        if let g = departure.gate { s += " · " + String(localized: "Gate \(g)") }
        s += "\n" + String(localized: "Arrives \(Fmt.time(arrival.best, tz: aTZ)) \(Fmt.tzAbbrev(arrival.best, tz: aTZ))", comment: "Share text: time and zone abbreviation")
        if let t = arrival.terminal { s += " · " + String(localized: "Terminal \(t)") }
        if let b = arrival.baggageBelt { s += " · " + String(localized: "Bags belt \(b)", comment: "Share text: baggage belt number") }
        return s
    }
}
