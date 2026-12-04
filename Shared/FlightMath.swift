import Foundation

// MARK: - Geodesy

enum GeoMath {
    static let earthRadiusKm = 6371.0088
    static let earthCircumferenceKm = 40_075.017
    static let moonDistanceKm = 384_400.0

    static func rad(_ d: Double) -> Double { d * .pi / 180 }
    static func deg(_ r: Double) -> Double { r * 180 / .pi }

    static func distanceKm(_ a: Coord, _ b: Coord) -> Double {
        let dLat = rad(b.lat - a.lat), dLon = rad(b.lon - a.lon)
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(rad(a.lat)) * cos(rad(b.lat)) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * earthRadiusKm * asin(min(1, sqrt(h)))
    }

    /// Initial bearing from a to b, degrees clockwise from north.
    static func bearing(_ a: Coord, _ b: Coord) -> Double {
        let φ1 = rad(a.lat), φ2 = rad(b.lat), Δλ = rad(b.lon - a.lon)
        let y = sin(Δλ) * cos(φ2)
        let x = cos(φ1) * sin(φ2) - sin(φ1) * cos(φ2) * cos(Δλ)
        return (deg(atan2(y, x)) + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Point a fraction f of the way along the great circle from a to b.
    static func interpolate(_ a: Coord, _ b: Coord, _ f: Double) -> Coord {
        let φ1 = rad(a.lat), λ1 = rad(a.lon), φ2 = rad(b.lat), λ2 = rad(b.lon)
        let d = distanceKm(a, b) / earthRadiusKm
        if d < 1e-9 { return a }
        let A = sin((1 - f) * d) / sin(d), B = sin(f * d) / sin(d)
        let x = A * cos(φ1) * cos(λ1) + B * cos(φ2) * cos(λ2)
        let y = A * cos(φ1) * sin(λ1) + B * cos(φ2) * sin(λ2)
        let z = A * sin(φ1) + B * sin(φ2)
        return Coord(lat: deg(atan2(z, sqrt(x * x + y * y))), lon: deg(atan2(y, x)))
    }

    /// Point reached by travelling `distanceKm` from `a` along the great circle that starts at `bearingDeg`.
    static func destination(from a: Coord, bearingDeg: Double, distanceKm: Double) -> Coord {
        let δ = distanceKm / earthRadiusKm, θ = rad(bearingDeg)
        let φ1 = rad(a.lat), λ1 = rad(a.lon)
        let φ2 = asin(sin(φ1) * cos(δ) + cos(φ1) * sin(δ) * cos(θ))
        let λ2 = λ1 + atan2(sin(θ) * sin(δ) * cos(φ1), cos(δ) - sin(φ1) * sin(φ2))
        return Coord(lat: deg(φ2), lon: (deg(λ2) + 540).truncatingRemainder(dividingBy: 360) - 180)
    }

    static func greatCircle(_ a: Coord, _ b: Coord, segments: Int = 96) -> [Coord] {
        (0...segments).map { interpolate(a, b, Double($0) / Double(segments)) }
    }

    /// Typical block time for a distance, used for manual entries and demo data.
    static func typicalBlockMinutes(distanceKm: Double) -> Int {
        Int((distanceKm / 820 * 60 + 32).rounded())
    }
}

// MARK: - Timeline derived from the clock

enum FlightClock {
    static let typicalTaxiOut: TimeInterval = 16 * 60
    static let typicalTaxiIn: TimeInterval = 8 * 60

    static func takeoff(_ f: Flight) -> Date { f.departure.runway ?? f.departure.best.addingTimeInterval(typicalTaxiOut) }
    static func landing(_ f: Flight) -> Date { f.arrival.runway ?? f.arrival.best.addingTimeInterval(-typicalTaxiIn) }
    static func boardingStart(_ f: Flight) -> Date { f.departure.best.addingTimeInterval(f.aircraft?.isWidebody == true ? -50 * 60 : -35 * 60) }
    static func checkInOpens(_ f: Flight) -> Date { f.departure.scheduled.addingTimeInterval(-24 * 3600) }
    static func checkInCloses(_ f: Flight, international: Bool) -> Date { f.departure.best.addingTimeInterval(international ? -60 * 60 : -45 * 60) }
    static func doorsClose(_ f: Flight) -> Date { f.departure.best.addingTimeInterval(-10 * 60) }
    static func bagsOnBelt(_ f: Flight) -> Date { f.arrival.best.addingTimeInterval(22 * 60) }

    static func isInternational(_ f: Flight) -> Bool { f.departure.airport.country != f.arrival.airport.country }

    /// Phase from the reported value when we have one, otherwise from the clock.
    static func phase(_ f: Flight, at now: Date = .now) -> FlightPhase {
        if f.phase == .cancelled || f.phase == .diverted { return f.phase }
        if f.phaseIsReported, f.lastUpdated.map({ now.timeIntervalSince($0) < 20 * 60 }) == true {
            // Trust a fresh report, but let the clock move us forward past a stale "scheduled".
            let derived = derivedPhase(f, at: now)
            return order(derived) > order(f.phase) && f.phase != .enRoute ? derived : f.phase
        }
        return derivedPhase(f, at: now)
    }

    static func derivedPhase(_ f: Flight, at now: Date) -> FlightPhase {
        let dep = f.departure.best
        if f.arrival.actual != nil || now >= f.arrival.best { return .arrived }
        if now >= landing(f) { return .landed }
        if now >= takeoff(f) { return .enRoute }
        if now >= dep || f.departure.actual != nil { return .taxiOut }
        if now >= doorsClose(f) { return .gateClosed }
        if now >= boardingStart(f) { return .boarding }
        if now >= checkInOpens(f) { return .checkIn }
        return .scheduled
    }

    private static func order(_ p: FlightPhase) -> Int { FlightPhase.allCases.firstIndex(of: p) ?? 0 }

    /// 0…1 progress of the airborne part of the trip.
    static func airProgress(_ f: Flight, at now: Date = .now) -> Double {
        let ph = phase(f, at: now)
        if ph == .arrived || ph == .landed { return 1 }
        if !ph.hasDeparted { return 0 }
        if let p = f.position, !p.onGround, now.timeIntervalSince(p.reportedAt) < 15 * 60 {
            let flown = GeoMath.distanceKm(f.departure.airport.coordinate, p.coordinate)
            let left = GeoMath.distanceKm(p.coordinate, f.arrival.airport.coordinate)
            if flown + left > 0 { return min(1, max(0, flown / (flown + left))) }
        }
        let t0 = takeoff(f), t1 = landing(f)
        guard t1 > t0 else { return 0 }
        return min(1, max(0, now.timeIntervalSince(t0) / t1.timeIntervalSince(t0)))
    }

    /// 0…1 progress from gate out to gate in (for progress bars).
    static func gateProgress(_ f: Flight, at now: Date = .now) -> Double {
        let t0 = f.departure.best, t1 = f.arrival.best
        guard t1 > t0 else { return 0 }
        if phase(f, at: now) == .enRoute {
            // Map airborne progress into the gate-to-gate window so the bar agrees with the map.
            let a = takeoff(f).timeIntervalSince(t0), b = landing(f).timeIntervalSince(t0), span = t1.timeIntervalSince(t0)
            return (a + airProgress(f, at: now) * (b - a)) / span
        }
        return min(1, max(0, now.timeIntervalSince(t0) / t1.timeIntervalSince(t0)))
    }

    /// An ADS-B fix older than this is stale: the marker greys and we extrapolate instead.
    static let staleFixSeconds: TimeInterval = 5 * 60
    /// Longest we dead-reckon from one fix before falling back to the schedule.
    static let maxDeadReckonSeconds: TimeInterval = 90 * 60

    struct PositionEstimate {
        var coord: Coord
        /// A real fix newer than 5 minutes.
        var isLive: Bool
        /// Extrapolated from the last fix using ground speed and track.
        var isDeadReckoned: Bool
        /// Age of the last real fix, when there is one.
        var positionAge: TimeInterval?
        /// Where the last real fix was (start of the dashed segment when dead-reckoned).
        var lastFix: Coord?
        var isStale: Bool { !isLive && positionAge != nil }
    }

    static func positionEstimate(_ f: Flight, at now: Date = .now) -> PositionEstimate {
        let fix = f.position
        let age = fix.map { max(0, now.timeIntervalSince($0.reportedAt)) }
        if let p = fix, let a = age, a < staleFixSeconds {
            return PositionEstimate(coord: p.coordinate, isLive: true, isDeadReckoned: false, positionAge: a, lastFix: p.coordinate)
        }
        let ph = phase(f, at: now)
        let arrival = (f.divertedTo ?? f.arrival.airport).coordinate
        if let p = fix, let a = age, a <= maxDeadReckonSeconds, !p.onGround, ph == .enRoute,
           let kt = p.groundSpeedKt, kt >= 60 {
            let bearing = p.trackDeg ?? GeoMath.bearing(p.coordinate, arrival)
            let remaining = GeoMath.distanceKm(p.coordinate, arrival)
            let travelled = min(kt * 1.852 * a / 3600, remaining)
            let c = GeoMath.destination(from: p.coordinate, bearingDeg: bearing, distanceKm: travelled)
            return PositionEstimate(coord: c, isLive: false, isDeadReckoned: true, positionAge: a, lastFix: p.coordinate)
        }
        let c: Coord
        if !ph.hasDeparted || ph == .taxiOut { c = f.departure.airport.coordinate }
        else if ph == .arrived || ph == .landed { c = arrival }
        else { c = GeoMath.interpolate(f.departure.airport.coordinate, f.arrival.airport.coordinate, airProgress(f, at: now)) }
        return PositionEstimate(coord: c, isLive: false, isDeadReckoned: false, positionAge: age, lastFix: fix?.coordinate)
    }

    /// Seconds since the last real ADS-B fix, nil when we never had one.
    static func positionAge(_ f: Flight, at now: Date = .now) -> TimeInterval? { positionEstimate(f, at: now).positionAge }
    /// True when the shown position is extrapolated from an old fix.
    static func isDeadReckoned(_ f: Flight, at now: Date = .now) -> Bool { positionEstimate(f, at: now).isDeadReckoned }

    /// Live position when fresh (under 5 min), otherwise our estimate.
    static func position(_ f: Flight, at now: Date = .now) -> (coord: Coord, isLive: Bool) {
        let e = positionEstimate(f, at: now)
        return (e.coord, e.isLive)
    }

    /// Estimated altitude (feet) and ground speed (knots) when no live data.
    static func estimatedTelemetry(_ f: Flight, at now: Date = .now) -> (altitudeFt: Double, speedKt: Double) {
        if let p = f.position, now.timeIntervalSince(p.reportedAt) < staleFixSeconds {
            return (p.altitudeFt ?? 0, p.groundSpeedKt ?? 0)
        }
        guard phase(f, at: now) == .enRoute else { return (0, 0) }
        let airMin = landing(f).timeIntervalSince(takeoff(f)) / 60
        let e = now.timeIntervalSince(takeoff(f)) / 60
        let cruise: Double = f.distanceKm > 1500 ? 37_000 : (f.distanceKm > 600 ? 33_000 : 24_000)
        let climb = min(22, airMin * 0.35), descent = min(28, airMin * 0.45)
        if e < climb { return (cruise * e / climb, 250 + 220 * e / climb) }
        if e > airMin - descent { let r = max(0, (airMin - e) / descent); return (cruise * r, 150 + 320 * r) }
        return (cruise, 470)
    }

    /// True when either endpoint's local calendar day contains a daylight-saving change.
    static func isDSTTransitionDay(_ f: Flight) -> Bool {
        [f.departure, f.arrival].contains { isDSTTransitionDay($0.best, tz: $0.airport.timeZone) }
    }

    static func isDSTTransitionDay(_ date: Date, tz: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let start = cal.startOfDay(for: date)
        guard let end = cal.date(byAdding: .day, value: 1, to: start),
              let next = tz.nextDaylightSavingTimeTransition(after: start.addingTimeInterval(-1)) else { return false }
        return next >= start && next < end
    }

    static func taxiOutMinutes(_ f: Flight) -> Int? {
        guard let out = f.departure.actual, let off = f.departure.runway else { return nil }
        return Int(off.timeIntervalSince(out) / 60)
    }

    static func taxiInMinutes(_ f: Flight) -> Int? {
        guard let on = f.arrival.runway, let inn = f.arrival.actual else { return nil }
        return Int(inn.timeIntervalSince(on) / 60)
    }
}

// MARK: - Sun

enum SunMath {
    /// Subsolar point at a date.
    static func subsolarPoint(_ date: Date) -> Coord {
        let jd = date.timeIntervalSince1970 / 86400 + 2440587.5
        let n = jd - 2451545.0
        let L = (280.46 + 0.9856474 * n).truncatingRemainder(dividingBy: 360)
        let g = GeoMath.rad((357.528 + 0.9856003 * n).truncatingRemainder(dividingBy: 360))
        let lambda = GeoMath.rad(L + 1.915 * sin(g) + 0.020 * sin(2 * g))
        let eps = GeoMath.rad(23.439 - 0.0000004 * n)
        let dec = asin(sin(eps) * sin(lambda))
        let ra = atan2(cos(eps) * sin(lambda), cos(lambda))
        let gmst = (280.46061837 + 360.98564736629 * n).truncatingRemainder(dividingBy: 360)
        var lon = GeoMath.deg(ra) - gmst
        lon = (lon + 540).truncatingRemainder(dividingBy: 360) - 180
        return Coord(lat: GeoMath.deg(dec), lon: lon)
    }

    /// Sun elevation in degrees at a place and time.
    static func elevation(at c: Coord, date: Date) -> Double {
        let s = subsolarPoint(date)
        let angular = GeoMath.distanceKm(c, s) / GeoMath.earthRadiusKm
        return 90 - GeoMath.deg(angular)
    }

    static func isDaylight(at c: Coord, date: Date) -> Bool { elevation(at: c, date: date) > -0.833 }

    /// Next sunrise/sunset after `date` found by stepping (accurate to ~2 min). Nil in polar day/night.
    static func nextTransition(at c: Coord, after date: Date, rising: Bool) -> Date? {
        var t = date
        var prev = elevation(at: c, date: t)
        for _ in 0..<(36 * 30) {
            t = t.addingTimeInterval(120)
            let e = elevation(at: c, date: t)
            if rising && prev < -0.833 && e >= -0.833 { return t }
            if !rising && prev > -0.833 && e <= -0.833 { return t }
            prev = e
        }
        return nil
    }
}

// MARK: - Emissions (estimate, per passenger, economy)

enum Emissions {
    /// kg CO₂ per passenger. Short flights burn more per km because of take-off and climb.
    static func kgCO2(distanceKm d: Double, cabin: String? = nil) -> Double {
        let perKm: Double = d < 1500 ? 0.133 : (d < 4000 ? 0.102 : 0.093)
        let factor: Double
        switch (cabin ?? "").lowercased() {
        case let c where c.contains("first"): factor = 4.0
        case let c where c.contains("business"): factor = 2.9
        case let c where c.contains("premium"): factor = 1.5
        default: factor = 1.0
        }
        return d * perKm * factor
    }
}

// MARK: - Jet lag

struct JetLagPlan {
    var shiftHours: Double
    var direction: String
    var recoveryDays: Int
    var tips: [String]

    static func make(for f: Flight) -> JetLagPlan {
        let fromTZ = f.departure.airport.timeZone, toTZ = f.arrival.airport.timeZone
        var shift = Double(toTZ.secondsFromGMT(for: f.arrival.best) - fromTZ.secondsFromGMT(for: f.departure.best)) / 3600
        // The body takes the shorter way round: +18 h east is 6 h west.
        if shift > 12 { shift -= 24 } else if shift < -12 { shift += 24 }
        let east = shift > 0
        let mag = abs(shift)
        var tips: [String] = []
        let landHour = Calendar.current.dateComponents(in: toTZ, from: f.arrival.best).hour ?? 12
        if mag < 3 {
            tips.append(String(localized: "Under 3 hours of change. Most people feel normal within a day."))
            return JetLagPlan(shiftHours: shift, direction: mag < 0.5 ? String(localized: "No change") : (east ? String(localized: "East") : String(localized: "West")), recoveryDays: mag < 0.5 ? 0 : 1, tips: tips)
        }
        if east {
            tips.append(String(localized: "For 3 days before, go to bed and wake up 1 hour earlier each day."))
            tips.append(String(localized: "After landing, get bright light in the morning and avoid it after about 6 pm local time."))
        } else {
            tips.append(String(localized: "For 3 days before, go to bed and wake up 1 hour later each day."))
            tips.append(String(localized: "After landing, get light in the late afternoon and stay up until local bedtime."))
        }
        if (5...11).contains(landHour) {
            tips.append(String(localized: "You land in the morning. Sleep in the second half of the flight and avoid a long nap on arrival."))
        } else if landHour >= 20 || landHour < 2 {
            tips.append(String(localized: "You land in the evening. Stay awake for most of the flight so you can sleep on arrival."))
        }
        tips.append(String(localized: "Keep caffeine to the local morning and drink water through the flight."))
        let days = Int((east ? mag : mag / 1.5).rounded())
        return JetLagPlan(shiftHours: shift, direction: east ? String(localized: "East") : String(localized: "West"), recoveryDays: max(1, days), tips: tips)
    }
}

// MARK: - Gate strings

enum GateNormalizer {
    /// Canonical gate for comparison: upper case, no "GATE" word or spaces, no leading zeros, and no leading
    /// terminal letter when it equals the terminal ("A36" in terminal "A" becomes "36").
    static func normalize(gate: String?, terminal: String? = nil) -> String {
        var g = (gate ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        g = g.replacingOccurrences(of: "GATE", with: "")
        g = g.filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        let t = normalizeTerminal(terminal)
        if t.count == 1, let tc = t.first, tc.isLetter, g.count > 1, g.first == tc {
            let rest = g.dropFirst()
            if rest.first?.isNumber == true { g = String(rest) }
        }
        // Leading zeros inside the numeric run: "B05" -> "B5", "05" -> "5".
        if let i = g.firstIndex(where: \.isNumber) {
            var digits = Substring(g[i...])
            while digits.count > 1, digits.first == "0", digits.dropFirst().first?.isNumber == true { digits = digits.dropFirst() }
            g = String(g[..<i]) + digits
        }
        return g
    }

    /// "Terminal 5" -> "5".
    static func normalizeTerminal(_ terminal: String?) -> String {
        var t = (terminal ?? "").uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.replacingOccurrences(of: "TERMINAL", with: "").filter { !$0.isWhitespace && $0 != "-" }
        return t
    }

    /// True when two raw gate strings mean the same gate.
    static func same(_ a: String?, _ ta: String?, _ b: String?, _ tb: String?) -> Bool {
        normalize(gate: a, terminal: ta) == normalize(gate: b, terminal: tb)
    }

    /// X -> Y -> X within `window`: the latest sighting of a side returns to the gate before the previous one.
    /// Returns the briefly shown gate when the last three sightings form a flip-back.
    static func flipBack(_ log: [GateSighting]?, side: String, window: TimeInterval = 15 * 60) -> String? {
        let s = (log ?? []).filter { $0.side == side }
        guard s.count >= 3 else { return nil }
        let x0 = s[s.count - 3], y = s[s.count - 2], x1 = s[s.count - 1]
        guard x0.norm == x1.norm, y.norm != x1.norm, x1.at.timeIntervalSince(y.at) <= window else { return nil }
        return y.gate
    }
}

// MARK: - Sanity checks

enum FlightSanity {
    static let minBlock: TimeInterval = 15 * 60
    static let maxBlock: TimeInterval = 22 * 3600
    static let maxScheduleShift: TimeInterval = 36 * 3600

    /// Problems with a flight's own times. Empty means plausible.
    static func check(_ f: Flight) -> [String] {
        var out: [String] = []
        let block = f.arrival.best.timeIntervalSince(f.departure.best)
        if block < 0 { out.append(String(localized: "Arrival is before departure")) }
        else if block < minBlock { out.append(String(localized: "Flight time of \(Int(block / 60)) min is implausibly short")) }
        else if block > maxBlock { out.append(String(localized: "Flight time of \(Int(block / 3600)) h is implausibly long")) }
        return out
    }

    /// Problems with an update relative to what we already hold, including a wrong-day match.
    static func check(old: Flight, new: Flight) -> [String] {
        var out = check(new)
        let dep = abs(new.departure.scheduled.timeIntervalSince(old.departure.scheduled))
        let arr = abs(new.arrival.scheduled.timeIntervalSince(old.arrival.scheduled))
        if dep > maxScheduleShift || arr > maxScheduleShift { out.append(String(localized: "Scheduled time moved by more than 36 h, likely a different day's flight")) }
        return out
    }
}
