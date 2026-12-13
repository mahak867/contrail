import Foundation

/// Which side of the plane the sun is on during a flight, worked out along the great-circle route.
/// Seat letter A is the left-hand window on every airliner.
enum SunSide {
    enum Side: String { case left, right }

    struct Event: Equatable {
        enum Kind: Equatable { case sunrise, sunset }
        var kind: Kind
        var at: Date
        /// Where the sun sits as it rises or sets; nil when it is ahead of or behind the plane.
        var side: Side?
    }

    struct Plan: Equatable {
        var leftMinutes: Int
        var rightMinutes: Int
        /// Sun ahead, behind or nearly overhead, so neither window gets much of it.
        var otherMinutes: Int
        var darkMinutes: Int
        var events: [Event]

        var sunnyMinutes: Int { leftMinutes + rightMinutes + otherMinutes }

        /// The side with at least 60% of the side-on sun, when there are 20 minutes or more of it.
        var mainSide: Side? {
            let sideOn = leftMinutes + rightMinutes
            guard sideOn >= 20 else { return nil }
            if Double(leftMinutes) >= 0.6 * Double(sideOn) { return .left }
            if Double(rightMinutes) >= 0.6 * Double(sideOn) { return .right }
            return nil
        }
    }

    /// The sun's direction from the nose, in degrees from -180 to 180: negative to the left, positive to the right.
    static func relativeBearing(sunAzimuth: Double, heading: Double) -> Double {
        var r = (sunAzimuth - heading).truncatingRemainder(dividingBy: 360)
        if r > 180 { r -= 360 }
        if r <= -180 { r += 360 }
        return r
    }

    /// Left or right when the sun is at least 20° off the nose and the tail.
    static func side(relative r: Double) -> Side? {
        if r >= 20 && r <= 160 { return .right }
        if r <= -20 && r >= -160 { return .left }
        return nil
    }

    static func plan(from a: Coord, to b: Coord, takeoff: Date, landing: Date, step: TimeInterval = 300) -> Plan {
        let total = landing.timeIntervalSince(takeoff)
        var left = 0.0, right = 0.0, other = 0.0, dark = 0.0
        var events: [Event] = []
        guard total > 0, step > 0, GeoMath.distanceKm(a, b) > 1 else {
            return Plan(leftMinutes: 0, rightMinutes: 0, otherMinutes: 0, darkMinutes: 0, events: [])
        }
        var t = 0.0
        var wasUp: Bool?
        while t < total {
            let dt = min(step, total - t)
            let mid = t + dt / 2
            let frac = mid / total
            let pos = GeoMath.interpolate(a, b, frac)
            let heading = frac < 0.99 ? GeoMath.bearing(pos, GeoMath.interpolate(a, b, min(1, frac + 0.01)))
                                      : GeoMath.bearing(GeoMath.interpolate(a, b, 0.98), b)
            let date = takeoff.addingTimeInterval(mid)
            let elevation = SunMath.elevation(at: pos, date: date)
            let up = elevation > -0.833
            let r = relativeBearing(sunAzimuth: GeoMath.bearing(pos, SunMath.subsolarPoint(date)), heading: heading)
            let s = elevation > 75 ? nil : side(relative: r)
            if up {
                switch s {
                case .some(.left): left += dt
                case .some(.right): right += dt
                case .none: other += dt
                }
            } else {
                dark += dt
            }
            if let was = wasUp, was != up {
                events.append(Event(kind: up ? .sunrise : .sunset, at: date, side: side(relative: r)))
            }
            wasUp = up
            t += dt
        }
        func minutes(_ s: Double) -> Int { Int((s / 60).rounded()) }
        return Plan(leftMinutes: minutes(left), rightMinutes: minutes(right), otherMinutes: minutes(other), darkMinutes: minutes(dark), events: events)
    }

    static func plan(for f: Flight) -> Plan {
        plan(from: f.departure.airport.coordinate, to: f.arrival.airport.coordinate, takeoff: FlightClock.takeoff(f), landing: FlightClock.landing(f))
    }

    /// The seat's letter, e.g. "A" for "14A".
    static func letter(_ seat: String?) -> Character? {
        guard let last = seat?.trimmingCharacters(in: .whitespaces).uppercased().last, last.isLetter else { return nil }
        return last
    }

    /// Which half of the cabin a seat is in. On a wide-body, D to G are the middle block and have no side.
    static func seatSide(_ seat: String?, widebody: Bool) -> Side? {
        guard let l = letter(seat) else { return nil }
        if "ABC".contains(l) { return .left }
        if widebody { return "HJKL".contains(l) ? .right : nil }
        return "DEFGHJKL".contains(l) ? .right : nil
    }

    /// Window seats by the usual lettering: A, F on a narrow-body (also K or L where airlines skip letters), K or L on a wide-body.
    static func isWindow(_ seat: String?, widebody: Bool) -> Bool {
        guard let l = letter(seat) else { return false }
        if l == "A" { return true }
        return widebody ? "KL".contains(l) : "FKL".contains(l)
    }

    /// Wide-body when the aircraft says so, or, with no aircraft yet, on routes long enough to need one.
    static func isWidebody(_ f: Flight) -> Bool {
        if let a = f.aircraft, a.model != nil { return a.isWidebody }
        return f.distanceKm > 4500
    }
}
