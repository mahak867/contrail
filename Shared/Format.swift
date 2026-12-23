import Foundation

enum Fmt {
    static func time(_ d: Date, tz: TimeZone) -> String {
        FormatterCache.shared.date(template: "jmm", tz: tz).string(from: d)
    }

    /// A short, readable name for the zone a clock time is in: the system's abbreviation when it is a real one
    /// ("EST", "BST", "GMT"), "GMT" for any zone on UTC+0, otherwise the place ("Tokyo time") instead of a raw offset
    /// such as "GMT+9" or "GMT+5:30". Pass an airport's city as `place` to name it ("Delhi time") rather than the
    /// zone's own city ("Kolkata time").
    static func tzAbbrev(_ d: Date, tz: TimeZone, place: String? = nil) -> String {
        zoneLabel(abbreviation: tz.abbreviation(for: d), identifier: tz.identifier,
                  offsetSeconds: tz.secondsFromGMT(for: d), place: place)
    }

    /// The pure part of `tzAbbrev`, so it can be tested without depending on the device's zone names.
    static func zoneLabel(abbreviation: String?, identifier: String, offsetSeconds: Int, place: String? = nil) -> String {
        let abbr = abbreviation ?? ""
        if !abbr.isEmpty && !isOffsetAbbreviation(abbr) { return abbr }
        if offsetSeconds == 0 { return "GMT" }
        let named = place?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let city: String? = named.isEmpty ? zoneCity(identifier) : named
        if let city {
            return String(localized: "\(city) time", comment: "Time zone named by its place, after a clock time, e.g. Tokyo time")
        }
        return abbr.isEmpty ? identifier : abbr
    }

    /// True for abbreviations that are only an offset: "GMT+9", "GMT-3", "UTC+05:30", "+0530".
    static func isOffsetAbbreviation(_ a: String) -> Bool {
        let up = a.uppercased()
        if up.hasPrefix("+") || up.hasPrefix("-") || up.hasPrefix("\u{2212}") { return true }
        guard up.hasPrefix("GMT") || up.hasPrefix("UTC"), up.count > 3 else { return false }
        let sign = up[up.index(up.startIndex, offsetBy: 3)]
        return sign == "+" || sign == "-" || sign == "\u{2212}"
    }

    /// The city a zone identifier names: "Asia/Tokyo" gives "Tokyo", "America/Argentina/Buenos_Aires" gives
    /// "Buenos Aires". Nil for identifiers that name no place ("GMT", "Etc/GMT-9").
    static func zoneCity(_ identifier: String) -> String? {
        let parts = identifier.split(separator: "/")
        guard parts.count >= 2, let first = parts.first, first != "Etc", first != "SystemV", let last = parts.last else { return nil }
        let raw = String(last)
        // Older identifiers still in use for a few cities that have since changed their English names.
        let renamed: [String: String] = ["Calcutta": "Kolkata", "Saigon": "Ho Chi Minh", "Katmandu": "Kathmandu",
                                         "Rangoon": "Yangon", "Kiev": "Kyiv"]
        let city = (renamed[raw] ?? raw).replacingOccurrences(of: "_", with: " ")
        return city.isEmpty ? nil : city
    }

    /// A clock time in `tz` that names its zone only when that zone's clock differs from the phone's: "3:52 AM" at
    /// home, "3:52 AM Amsterdam time" when the airport is somewhere else.
    static func timeNamingZoneIfAway(_ d: Date, tz: TimeZone, place: String? = nil, device: TimeZone = .current) -> String {
        let t = time(d, tz: tz)
        if tz.secondsFromGMT(for: d) == device.secondsFromGMT(for: d) { return t }
        return "\(t) \(tzAbbrev(d, tz: tz, place: place))"
    }

    static func day(_ d: Date, tz: TimeZone) -> String {
        FormatterCache.shared.date(template: "EEE d MMM", tz: tz).string(from: d)
    }

    static func dayYear(_ d: Date, tz: TimeZone = .current) -> String {
        FormatterCache.shared.date(template: "d MMM yyyy", tz: tz).string(from: d)
    }

    /// "2h 05m"
    static func duration(_ seconds: TimeInterval) -> String {
        let m = Int((abs(seconds) / 60).rounded())
        if m < 60 { return String(localized: "\(m)m", comment: "Short duration in minutes, e.g. 45m") }
        return String(localized: "\(m / 60)h \(String(format: "%02d", m % 60))m", comment: "Short duration, hours and zero-padded minutes, e.g. 2h 05m")
    }

    /// "38 min" under an hour, "2h 30m" from an hour up: a wait or a trip where "150 min" would make people do sums.
    static func minutes(_ m: Int) -> String {
        let m = max(0, m)
        if m < 60 { return String(localized: "\(m) min") }
        return duration(Double(m) * 60)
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
        f.unitStyle = .medium  // "36,081 km", with the space; .short drops it in English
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
        f.unitStyle = .medium  // "36,081 km", with the space; .short drops it in English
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

    /// How far you can see, in the unit people use (`miles` follows Settings): "300 m", "2.5 km", "10 km or more",
    /// "0.2 mi", "10 mi or more". Weather reports give statute miles; "0 mi" for fog says nothing useful.
    static func visibility(statuteMiles: Double, miles: Bool) -> String {
        let p = visibilityParts(statuteMiles: statuteMiles, miles: miles)
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.minimumFractionDigits = 0
        n.maximumFractionDigits = p.fractionDigits
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .medium
        f.numberFormatter = n
        let text = f.string(from: Measurement(value: p.value, unit: p.unit))
        return p.orMore ? String(localized: "\(text) or more", comment: "Visibility at the top of the scale, e.g. 10 km or more") : text
    }

    /// The number, unit and decimals `visibility` shows. Metric: metres to the nearest 100 under 1 km, then km (one
    /// decimal under 5 km), capped at "10 km or more" (reports top out at 9,999 m). Miles: one decimal under 3 mi,
    /// capped at "10 mi or more".
    static func visibilityParts(statuteMiles: Double, miles: Bool) -> (value: Double, unit: UnitLength, fractionDigits: Int, orMore: Bool) {
        let sm = max(0, statuteMiles)
        if miles {
            if sm >= 10 { return (10, .miles, 0, true) }
            if sm < 3 { return (max(0.1, (sm * 10).rounded() / 10), .miles, 1, false) }
            return (sm.rounded(), .miles, 0, false)
        }
        let m = sm * 1_609.344
        if m >= 9_900 { return (10, .kilometers, 0, true) }
        if m < 1_000 { return (max(100, (m / 100).rounded() * 100), .meters, 0, false) }
        if m < 5_000 { return ((m / 100).rounded() / 10, .kilometers, 1, false) }
        return ((m / 1_000).rounded(), .kilometers, 0, false)
    }

    /// Wind for travellers, from a report in knots: "Calm", "15 km/h", "9 mph gusting 25". Pilots' knots and the
    /// compass bearing stay in the raw report.
    static func wind(knots: Double, gustKnots: Double? = nil, miles: Bool) -> String {
        let unit: UnitSpeed = miles ? .milesPerHour : .kilometersPerHour
        let speed = Measurement(value: knots, unit: UnitSpeed.knots).converted(to: unit).value.rounded()
        if speed < 1 { return String(localized: "Calm", comment: "No wind") }
        let n = NumberFormatter()
        n.numberStyle = .decimal
        n.maximumFractionDigits = 0
        let f = MeasurementFormatter()
        f.unitOptions = .providedUnit
        f.unitStyle = .medium
        f.numberFormatter = n
        let text = f.string(from: Measurement(value: speed, unit: unit))
        guard let g = gustKnots else { return text }
        let gust = Int(Measurement(value: g, unit: UnitSpeed.knots).converted(to: unit).value.rounded())
        return gust > Int(speed) ? text + " " + String(localized: "gusting \(gust)") : text
    }

    /// "3 flights", with the right plural form for the language.
    static func flights(_ n: Int) -> String {
        String(localized: "\(n) flights", comment: "Count of flights; plural")
    }

    /// Total time in the air, one way everywhere (logbook, year in review): "5h 12m" under a day, whole hours from a
    /// day up ("46h"), since "1d 21h" next to "46 h" elsewhere read as two different numbers.
    static func flightTime(hours: Double) -> String {
        let totalMinutes = max(0, Int((hours * 60).rounded()))
        if totalMinutes >= 24 * 60 {
            let h = Int((Double(totalMinutes) / 60).rounded())
            return String(localized: "\(h)h", comment: "Flight time in whole hours, e.g. 46h")
        }
        return String(localized: "\(totalMinutes / 60)h \(totalMinutes % 60)m", comment: "Flight time: hours and minutes, e.g. 5h 12m")
    }

    /// "12.5 h": hours with the locale's abbreviation.
    static func hours(_ v: Double, digits: Int = 0) -> String {
        String(localized: "\(number(v, digits: digits)) h", comment: "Hours, abbreviated, e.g. 12.5 h")
    }

    static func number(_ v: Double, digits: Int = 0) -> String {
        FormatterCache.shared.decimal(minFraction: digits, maxFraction: digits).string(from: NSNumber(value: v)) ?? "\(v)"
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
