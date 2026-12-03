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

    /// Live position when fresh, otherwise our estimate along the great circle.
    static func position(_ f: Flight, at now: Date = .now) -> (coord: Coord, isLive: Bool) {
        if let p = f.position, now.timeIntervalSince(p.reportedAt) < 10 * 60 { return (p.coordinate, true) }
        let ph = phase(f, at: now)
        if !ph.hasDeparted || ph == .taxiOut { return (f.departure.airport.coordinate, false) }
        if ph == .arrived || ph == .landed { return ((f.divertedTo ?? f.arrival.airport).coordinate, false) }
        return (GeoMath.interpolate(f.departure.airport.coordinate, f.arrival.airport.coordinate, airProgress(f, at: now)), false)
    }

    /// Estimated altitude (feet) and ground speed (knots) when no live data.
    static func estimatedTelemetry(_ f: Flight, at now: Date = .now) -> (altitudeFt: Double, speedKt: Double) {
        if let p = f.position, now.timeIntervalSince(p.reportedAt) < 10 * 60 {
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
        let shift = Double(toTZ.secondsFromGMT(for: f.arrival.best) - fromTZ.secondsFromGMT(for: f.departure.best)) / 3600
        let east = shift > 0
        let mag = abs(shift)
        var tips: [String] = []
        let landHour = Calendar.current.dateComponents(in: toTZ, from: f.arrival.best).hour ?? 12
        if mag < 3 {
            tips.append("Under 3 hours of change. Most people feel normal within a day.")
            return JetLagPlan(shiftHours: shift, direction: mag < 0.5 ? "No change" : (east ? "East" : "West"), recoveryDays: mag < 0.5 ? 0 : 1, tips: tips)
        }
        if east {
            tips.append("For 3 days before, go to bed and wake up 1 hour earlier each day.")
            tips.append("After landing, get bright light in the morning and avoid it after about 6 pm local time.")
        } else {
            tips.append("For 3 days before, go to bed and wake up 1 hour later each day.")
            tips.append("After landing, get light in the late afternoon and stay up until local bedtime.")
        }
        if (5...11).contains(landHour) {
            tips.append("You land in the morning. Sleep in the second half of the flight and avoid a long nap on arrival.")
        } else if landHour >= 20 || landHour < 2 {
            tips.append("You land in the evening. Stay awake for most of the flight so you can sleep on arrival.")
        }
        tips.append("Keep caffeine to the local morning and drink water through the flight.")
        let days = Int((east ? mag : mag / 1.5).rounded())
        return JetLagPlan(shiftHours: shift, direction: east ? "East" : "West", recoveryDays: max(1, days), tips: tips)
    }
}
