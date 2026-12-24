import Foundation

/// The newest Contrail Print, drawn small for the "Latest print" widget. The widget extension can't see the app's
/// print code, so this is the same print reduced to what a widget can draw: the route's shape on the same projection,
/// the skies along the flight (by the sun's elevation, in the same bands and colours), the holding loops for a
/// delay and the logbook number. The full print, with weather and traits, opens in the app.
struct PrintSketch: Equatable, Identifiable {
    /// The sky band at one moment of the flight (the same bands as the app's prints).
    enum Sky: String, CaseIterable, Equatable {
        case night, twilight, golden, day

        static func band(elevation e: Double) -> Sky {
            if e < -12 { return .night }
            if e < -0.8 { return .twilight }
            if e < 6 { return .golden }
            return .day
        }

        /// sRGB hex, the prints' Night Sector colours.
        var hex: UInt32 {
            switch self {
            case .night: return 0x0B1530
            case .twilight: return 0x5A1450
            case .golden: return 0xB4530F
            case .day: return 0xDCE8F5
            }
        }

        /// The trail and text over this band: navy on the pale day sky, white on the rest.
        var inkIsDark: Bool { self == .day }
    }

    struct Point: Equatable {
        var x: Double
        var y: Double
    }

    var id: UUID { flightID }
    var flightID: UUID
    var number: String
    var fromCode: String
    var toCode: String
    var date: Date
    var timeZoneID: String
    /// The route in the unit square, departure on the left, bow up.
    var points: [Point]
    /// Sky bands from takeoff to landing.
    var skies: [Sky]
    /// One loop per 30 minutes late, at most 4.
    var loops: Int
    var sealNumber: Int
    var diverted: Bool

    static let sampleCount = 24
    static let pathSegments = 48
    static let readyAfterLanding: TimeInterval = 15 * 60

    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    /// "No. 0042"
    var sealLabel: String { String(format: "%04d", sealNumber) }
    var landingSky: Sky { skies.last ?? .night }
    var departureSky: Sky { skies.first ?? .night }

    /// The sky band under a point `x` of the way across the widget (0 at the leading edge, 1 at the trailing), as the
    /// widget's background spreads the skies evenly from left to right. Text and trail ink are picked from it.
    func sky(at x: Double) -> Sky {
        guard skies.count > 1 else { return skies.first ?? .night }
        let i = Int((min(max(x, 0), 1) * Double(skies.count - 1)).rounded())
        return skies[i]
    }

    // MARK: Which flight

    /// The same rule as the app's prints: your own flights, once they're done (at the gate, landed 15 minutes ago,
    /// or diverted and down).
    static func isEligible(_ f: Flight, now: Date) -> Bool {
        guard !f.isFriend, f.phase != .cancelled else { return false }
        let landedLongEnough = now >= FlightClock.landing(f).addingTimeInterval(readyAfterLanding)
        if f.phase == .diverted { return f.divertedTo != nil && landedLongEnough }
        switch FlightClock.phase(f, at: now) {
        case .arrived: return true
        case .landed: return landedLongEnough
        default: return false
        }
    }

    /// The print of your most recent finished flight, if any.
    static func newest(_ flights: [Flight], now: Date) -> PrintSketch? {
        let mine = flights.filter { !$0.isFriend }
        guard let f = mine.filter({ isEligible($0, now: now) }).max(by: { $0.departure.scheduled < $1.departure.scheduled }) else { return nil }
        return make(for: f, among: mine)
    }

    /// When the newest print can next change: the moment another of your flights becomes ready, at most 6 hours ahead
    /// (and never sooner than 5 minutes).
    static func nextChange(_ flights: [Flight], now: Date) -> Date {
        let later = now.addingTimeInterval(6 * 3600)
        let ready = flights.filter { !$0.isFriend && $0.phase != .cancelled && !isEligible($0, now: now) }
            .map { min(FlightClock.landing($0).addingTimeInterval(readyAfterLanding), $0.arrival.best) }
            .filter { $0 > now }
            .min()
        return max(now.addingTimeInterval(5 * 60), min(later, ready ?? later))
    }

    static func make(for f: Flight, among history: [Flight]) -> PrintSketch {
        let isDiverted = f.phase == .diverted && f.divertedTo != nil
        let end = isDiverted ? f.divertedTo! : f.arrival.airport
        let path = GeoMath.greatCircle(f.departure.airport.coordinate, end.coordinate, segments: pathSegments)
        let takeoff = FlightClock.takeoff(f)
        var landing = FlightClock.landing(f)
        if landing <= takeoff { landing = takeoff.addingTimeInterval(60) }
        return PrintSketch(
            flightID: f.id, number: f.number, fromCode: f.departure.airport.code, toCode: end.code,
            date: f.departure.scheduled, timeZoneID: f.departure.airport.tz,
            points: project(path), skies: skies(along: path, takeoff: takeoff, landing: landing),
            loops: min(4, max(0, f.departure.delayMinutes) / 30),
            sealNumber: sealNumber(for: f, among: history), diverted: isDiverted)
    }

    /// The flight's place in your logbook: 1 for your first flight. Friends' and cancelled flights don't count.
    static func sealNumber(for f: Flight, among flights: [Flight]) -> Int {
        flights.filter { o in
            !o.isFriend && o.phase != .cancelled && o.id != f.id
                && (o.departure.scheduled < f.departure.scheduled
                    || (o.departure.scheduled == f.departure.scheduled && o.id.uuidString < f.id.uuidString))
        }.count + 1
    }

    // MARK: Skies

    /// The sky band at `count` moments, evenly spread over the distance flown.
    static func skies(along path: [Coord], takeoff: Date, landing: Date, count: Int = sampleCount) -> [Sky] {
        let span = landing.timeIntervalSince(takeoff)
        let fr = fractions(along: path)
        return (0..<count).map { i in
            let f = count > 1 ? Double(i) / Double(count - 1) : 0
            let c = point(along: path, fractions: fr, at: f)
            return Sky.band(elevation: SunMath.elevation(at: c, date: takeoff.addingTimeInterval(span * f)))
        }
    }

    static func fractions(along path: [Coord]) -> [Double] {
        guard path.count > 1 else { return path.map { _ in 0 } }
        var acc = [0.0]
        for (p, q) in zip(path, path.dropFirst()) { acc.append(acc[acc.count - 1] + GeoMath.distanceKm(p, q)) }
        let total = acc[acc.count - 1]
        guard total > 0 else { return acc.indices.map { Double($0) / Double(acc.count - 1) } }
        return acc.map { $0 / total }
    }

    static func point(along path: [Coord], fractions fr: [Double], at f: Double) -> Coord {
        guard let first = path.first else { return Coord(lat: 0, lon: 0) }
        let t = min(max(f, 0), 1)
        for i in 1..<max(path.count, 1) where fr[i] >= t {
            let span = fr[i] - fr[i - 1]
            return GeoMath.interpolate(path[i - 1], path[i], span > 0 ? (t - fr[i - 1]) / span : 0)
        }
        return path.last ?? first
    }

    // MARK: Projection (the prints' own: azimuthal equidistant around the route's middle)

    static func project(_ path: [Coord]) -> [Point] {
        guard let a = path.first, let b = path.last else { return [] }
        let center = GeoMath.interpolate(a, b, 0.5)
        var pts = path.map { c -> Point in
            let d = GeoMath.distanceKm(center, c) / GeoMath.earthRadiusKm
            let th = GeoMath.rad(GeoMath.bearing(center, c))
            return Point(x: d * sin(th), y: -d * cos(th))
        }
        // Departure left, arrival right.
        let dx = pts[pts.count - 1].x - pts[0].x, dy = pts[pts.count - 1].y - pts[0].y
        if hypot(dx, dy) > 1e-12 {
            let ang = -atan2(dy, dx)
            pts = pts.map { Point(x: $0.x * cos(ang) - $0.y * sin(ang), y: $0.x * sin(ang) + $0.y * cos(ang)) }
        }
        // Bow up (screen y grows downwards).
        let base = pts[0].y
        if pts.reduce(0, { $0 + ($1.y - base) }) > 0 { pts = pts.map { Point(x: $0.x, y: 2 * base - $0.y) } }
        return normalize(pts)
    }

    /// Scales points into the unit square, keeping their shape and centring them.
    static func normalize(_ pts: [Point]) -> [Point] {
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return [] }
        let w = maxX - minX, h = maxY - minY
        guard max(w, h) > 1e-12 else {
            let n = max(pts.count - 1, 1)
            return pts.indices.map { Point(x: 0.35 + 0.3 * Double($0) / Double(n), y: 0.5) }
        }
        let s = 1 / max(w, h)
        let ox = (1 - w * s) / 2, oy = (1 - h * s) / 2
        return pts.map { Point(x: ($0.x - minX) * s + ox, y: ($0.y - minY) * s + oy) }
    }
}
