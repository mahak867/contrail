import Foundation

// The plane details map and its numbers: the route split into the part flown and the part to go, how far along it the
// plane is, the time left and when it lands, the map area to show, the short heading arrow for a plane on an unknown
// route, the track cut into height bands, the sparklines of height and speed, the units the altitude and speed tiles
// switch between and the times at each end. Everything here is pure, so it is unit-tested.

/// A position with the time it was seen, for joining a recorded track and the positions seen in the sky view.
struct SkyTimedCoord: Hashable {
    var at: Date
    var coord: Coord
    /// Height there, feet, when known; it colours the track on the details map.
    var altitudeFt: Double? = nil
}

/// A position with its height, for colouring a track by height band.
struct SkyHeightPoint: Hashable {
    var coord: Coord
    var altitudeFt: Double?
}

/// A stretch of track in one height band, for the details map. Neighbouring runs share their end point, so the line
/// has no gaps. `band` is nil where the height isn't known.
struct SkyHeightRun: Hashable, Identifiable {
    var id: Int
    var band: SkyAltitudeBand?
    var coords: [Coord]
}

/// Units for the altitude tile, which a tap switches between.
enum SkyAltitudeUnit: Hashable, CaseIterable {
    case feet, meters

    var next: SkyAltitudeUnit { self == .feet ? .meters : .feet }

    /// A height in feet in this unit, rounded as the tile shows it: feet to the nearest 100, metres to the nearest 10.
    func rounded(feet: Double) -> Double {
        switch self {
        case .feet:
            return (feet / 100).rounded() * 100
        case .meters:
            let m: Double = feet * 0.3048
            return (m / 10).rounded() * 10
        }
    }
}

/// Units for the ground speed tile: knots first, then the unit you read distances in, then the other one.
enum SkySpeedUnit: Hashable, CaseIterable {
    case knots, kmh, mph

    static let mphPerKnot = 1.150779

    static func order(miles: Bool) -> [SkySpeedUnit] {
        miles ? [.knots, .mph, .kmh] : [.knots, .kmh, .mph]
    }

    /// The unit a tap moves to.
    func next(miles: Bool) -> SkySpeedUnit {
        let order = SkySpeedUnit.order(miles: miles)
        guard let i = order.firstIndex(of: self) else { return .knots }
        return order[(i + 1) % order.count]
    }

    /// The unit the tile's second line shows: your distance unit while the tile shows knots, knots otherwise.
    func companion(miles: Bool) -> SkySpeedUnit {
        if self != .knots { return .knots }
        return miles ? .mph : .kmh
    }

    /// A speed in knots in this unit, not rounded.
    func value(knots: Double) -> Double {
        switch self {
        case .knots: return knots
        case .kmh: return knots * SkyGeometry.kmPerNm
        case .mph: return knots * SkySpeedUnit.mphPerKnot
        }
    }
}

/// Where a plane sits in your sky, in words for its height above the horizon.
enum SkyLookUp: Hashable {
    case belowHorizon, low, partWay, high, overhead

    /// Below 0° under the horizon, under 15° low, under 45° part way up, under 75° high, above that nearly overhead.
    static func of(elevationDeg e: Double) -> SkyLookUp {
        if e < 0 { return .belowHorizon }
        if e < 15 { return .low }
        if e < 45 { return .partWay }
        if e < 75 { return .high }
        return .overhead
    }
}

/// The times under an airport on the plane details' route card.
struct SkyEndpointTimes: Equatable {
    /// The time to show: the actual time once it has happened, else the latest estimate, else the schedule.
    var shown: Date
    var scheduled: Date
    /// Minutes late against the schedule (negative is early).
    var delayMinutes: Int
    /// True once the time shown has passed.
    var happened: Bool

    /// The schedule shows too when the time shown is five minutes or more off it.
    var showsSchedule: Bool { abs(delayMinutes) >= 5 }
    /// Five minutes or more late.
    var isLate: Bool { delayMinutes >= 5 }

    init(_ e: FlightEndpoint, now: Date) {
        shown = e.best
        scheduled = e.scheduled
        delayMinutes = e.delayMinutes
        happened = now >= e.best
    }
}

/// A known route as the details map draws it.
struct SkyRouteSplit: Equatable {
    /// From the departure airport to the plane: the recorded or seen path where there is one, else the great circle.
    var flown: [Coord]
    /// From the plane to the arrival airport along the great circle.
    var remaining: [Coord]
    /// How far along the route the plane is, 0 at departure and 1 at arrival.
    var progress: Double
    /// The great-circle length of the whole route, km.
    var totalKm: Double
    /// Great-circle distance from the plane to the arrival airport, km.
    var remainingKm: Double

    var flownKm: Double { max(0, totalKm - remainingKm) }
}

/// The map area to show, in Web Mercator units where the whole world is 1 wide and 1 tall (x grows east from 180° W,
/// y grows south from the top of the map). x may run past 1 when the area crosses the 180° meridian.
struct SkyMapRect: Equatable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }
}

/// One point of a sparkline in a unit square: x from 0 (oldest) to 1 (newest), y from 0 (lowest) to 1 (highest).
struct SkySparkPoint: Hashable {
    var x: Double
    var y: Double
}

/// What a squawk code says, for the three codes every pilot and controller knows.
enum SkySquawk: Hashable {
    case hijack, radioFailure, emergency
}

enum SkyRouteMath {
    /// A recorded path that starts further than this from the departure airport is joined to it by the great circle.
    static let joinKm = 25.0
    /// The arrow on a plane with an unknown route shows this many minutes ahead.
    static let arrowMinutes = 2.0
    /// Air above the map area on each side, as a share of the area.
    static let framePadding = 0.18
    /// The smallest map area, so a plane right over you isn't shown at street level (about 8 km at the equator).
    static let minFrameSide = 0.0002

    // MARK: Route

    /// Polyline segments for a great circle this long: 8 for a hop, up to 96 for the longest routes.
    static func segments(forKm km: Double) -> Int {
        guard km.isFinite else { return 8 }
        return min(96, max(8, Int(km / 70)))
    }

    /// How far along the great circle from `a` to `b` the point `p` is, 0...1, measured by its along-track distance
    /// (so a plane off to one side of the route still reads where it is along it). Before `a` is 0, past `b` is 1.
    static func progress(from a: Coord, to b: Coord, at p: Coord) -> Double {
        let total = GeoMath.distanceKm(a, b)
        guard total > 0.5 else { return 1 }
        let r = GeoMath.earthRadiusKm
        let d13 = GeoMath.distanceKm(a, p) / r
        guard d13 > 1e-12 else { return 0 }
        let delta = GeoMath.rad(GeoMath.bearing(a, p) - GeoMath.bearing(a, b))
        let dxt = asin(max(-1, min(1, sin(d13) * sin(delta))))
        let c = cos(dxt)
        guard abs(c) > 1e-12 else { return 0 }
        var along = acos(max(-1, min(1, cos(d13) / c))) * r
        if cos(delta) < 0 { along = -along }
        return max(0, min(1, along / total))
    }

    /// The flown part: `recorded` (oldest first) ending at the plane, joined to the departure airport by the great
    /// circle when it starts more than `joinKm` away. Without a recorded path it is the great circle from the airport.
    static func flownPath(from a: Coord, recorded: [Coord], plane p: Coord) -> [Coord] {
        let pts = recorded.filter { $0.lat.isFinite && $0.lon.isFinite }
        guard let first = pts.first else {
            let km = GeoMath.distanceKm(a, p)
            return km < 0.05 ? [a, p] : GeoMath.greatCircle(a, p, segments: segments(forKm: km))
        }
        var out: [Coord] = []
        let gap = GeoMath.distanceKm(a, first)
        if gap > joinKm {
            out = Array(GeoMath.greatCircle(a, first, segments: segments(forKm: gap)).dropLast())
        } else {
            out = [a]
        }
        out.append(contentsOf: pts)
        if let last = out.last, GeoMath.distanceKm(last, p) > 0.05 { out.append(p) }
        return out
    }

    /// The route split at the plane. `recorded` is the path flown so far, oldest first; it may be empty.
    static func split(from a: Coord, to b: Coord, plane p: Coord, recorded: [Coord]) -> SkyRouteSplit {
        let total = GeoMath.distanceKm(a, b)
        let left = GeoMath.distanceKm(p, b)
        let remaining = left < 0.05 ? [p, b] : GeoMath.greatCircle(p, b, segments: segments(forKm: left))
        return SkyRouteSplit(flown: flownPath(from: a, recorded: recorded, plane: p), remaining: remaining,
                             progress: progress(from: a, to: b, at: p), totalKm: total, remainingKm: left)
    }

    /// A recorded track and the positions seen in the sky view as one path, oldest first, with repeats of the same
    /// moment dropped. Only positions after `since` (about takeoff) count, so an earlier flight's fixes stay out.
    static func merged(_ lists: [[SkyTimedCoord]], since: Date? = nil) -> [Coord] {
        mergedTimed(lists, since: since).map(\.coord)
    }

    /// As `merged`, keeping each position's time and height.
    static func mergedTimed(_ lists: [[SkyTimedCoord]], since: Date? = nil) -> [SkyTimedCoord] {
        var all = lists.flatMap { $0 }
        if let since { all = all.filter { $0.at >= since } }
        all.sort { $0.at < $1.at }
        var out: [SkyTimedCoord] = []
        for p in all where out.last?.at != p.at {
            out.append(p)
        }
        return out
    }

    /// Time left to the arrival airport: until the expected landing when the flight is known, else the remaining
    /// distance at the plane's ground speed. Nil without either, or with no sensible speed.
    static func timeRemaining(remainingKm: Double, groundSpeedKt: Double?, expectedLanding: Date?, now: Date) -> TimeInterval? {
        if let t = expectedLanding {
            return max(0, t.timeIntervalSince(now))
        }
        guard let kt = groundSpeedKt, kt.isFinite, kt > 40, remainingKm.isFinite else { return nil }
        return max(0, remainingKm / (kt * SkyGeometry.kmPerNm) * 3_600)
    }

    /// When the plane is expected to land: `now` plus `timeRemaining`. Nil when the time left isn't known.
    static func landingTime(remainingKm: Double, groundSpeedKt: Double?, expectedLanding: Date?, now: Date) -> Date? {
        guard let left = timeRemaining(remainingKm: remainingKm, groundSpeedKt: groundSpeedKt,
                                       expectedLanding: expectedLanding, now: now) else { return nil }
        return now.addingTimeInterval(left)
    }

    // MARK: Height colours

    /// The height band for a height; nil when it isn't known or isn't a number.
    static func band(_ altitudeFt: Double?) -> SkyAltitudeBand? {
        guard let a = altitudeFt, a.isFinite else { return nil }
        return SkyAltitudeBand.of(a)
    }

    /// The track cut into runs of one height band each, oldest first. Each stretch between two positions takes the
    /// band of the newer one, and a run ends where the band changes, sharing that position with the next run. Empty
    /// with fewer than two positions.
    static func heightRuns(_ points: [SkyHeightPoint]) -> [SkyHeightRun] {
        let pts = points.filter { $0.coord.lat.isFinite && $0.coord.lon.isFinite }
        guard pts.count >= 2 else { return [] }
        var runs: [SkyHeightRun] = []
        var coords: [Coord] = [pts[0].coord]
        var current: SkyAltitudeBand? = band(pts[1].altitudeFt)
        for i in 1..<pts.count {
            let b = band(pts[i].altitudeFt)
            if b != current {
                runs.append(SkyHeightRun(id: runs.count, band: current, coords: coords))
                coords = [pts[i - 1].coord]
                current = b
            }
            coords.append(pts[i].coord)
        }
        runs.append(SkyHeightRun(id: runs.count, band: current, coords: coords))
        return runs
    }

    /// The positions seen in the last `minutes` with their heights, oldest first, ending at the plane's own position
    /// when it is newer than the last one seen.
    static func trailHeights(_ points: [SkyLogPoint], plane: SkyPlane,
                             minutes: Double = SkyRouteMath.recentTrailMinutes) -> [SkyHeightPoint] {
        var out: [SkyHeightPoint] = []
        if let newest = points.map(\.at).max() {
            let cutoff = newest.addingTimeInterval(-minutes * 60)
            let recent = points.filter { $0.at >= cutoff }.sorted { $0.at < $1.at }
            out = recent.map { SkyHeightPoint(coord: $0.coordinate, altitudeFt: $0.altitudeFt) }
        }
        let last = points.map(\.at).max() ?? .distantPast
        if plane.reportedAt > last {
            out.append(SkyHeightPoint(coord: plane.coordinate, altitudeFt: plane.altitudeFt))
        }
        return out
    }

    // MARK: Unknown route

    /// A short arrow from the plane along its track: the shaft and the two barbs of its head, each as a line. Nil
    /// without a track.
    static func headingArrow(_ p: SkyPlane, minutes: Double = SkyRouteMath.arrowMinutes) -> (shaft: [Coord], head: [Coord])? {
        guard let shaft = SkyPlaneInfo.headingLine(p, minutes: minutes), shaft.count == 2, let track = p.trackDeg else { return nil }
        let end = shaft[1]
        let len = max(0.3, GeoMath.distanceKm(shaft[0], end) * 0.28)
        let left = GeoMath.destination(from: end, bearingDeg: track + 180 - 28, distanceKm: len)
        let right = GeoMath.destination(from: end, bearingDeg: track + 180 + 28, distanceKm: len)
        return (shaft, [left, end, right])
    }

    /// How much of the path seen on an unknown route the map draws and frames.
    static let recentTrailMinutes = 6.0

    /// The positions seen in the last `minutes` before the newest one, oldest first, so a long session doesn't zoom
    /// the map out until the plane and you sit on top of each other.
    static func recentTrail(_ points: [SkyLogPoint], minutes: Double = SkyRouteMath.recentTrailMinutes) -> [Coord] {
        guard let newest = points.map(\.at).max() else { return [] }
        let cutoff = newest.addingTimeInterval(-minutes * 60)
        return points.filter { $0.at >= cutoff }.sorted { $0.at < $1.at }.map(\.coordinate)
    }

    /// A sparkline's values with the plane's current reading added when it is newer than the last one seen.
    static func withCurrent(_ values: [(at: Date, value: Double)], value: Double?, at: Date) -> [(at: Date, value: Double)] {
        guard let value, value.isFinite else { return values }
        if let last = values.last, last.at >= at { return values }
        return values + [(at: at, value: value)]
    }

    // MARK: Map framing

    /// A point in Web Mercator units (see `SkyMapRect`), latitude clamped to the map's ±85°.
    static func mercator(_ c: Coord) -> (x: Double, y: Double) {
        let lat = max(-85.0, min(85.0, c.lat))
        let phi = GeoMath.rad(lat)
        let y = (1 - log(tan(phi) + 1 / cos(phi)) / .pi) / 2
        return ((c.lon + 180) / 360, y)
    }

    /// The map area that fits every point with `padding` of air on each side and at least `minSide` across. Points are
    /// taken in order and each longitude is moved by whole turns to sit within 180° of the one before, so a route over
    /// the 180° meridian stays in one piece. Nil without points.
    static func frame(fitting points: [Coord], padding: Double = SkyRouteMath.framePadding,
                      minSide: Double = SkyRouteMath.minFrameSide) -> SkyMapRect? {
        let pts = points.filter { $0.lat.isFinite && $0.lon.isFinite }
        guard let first = pts.first else { return nil }
        var prevLon = first.lon
        var xs: [Double] = [], ys: [Double] = []
        for c in pts {
            var lon = c.lon
            while lon - prevLon > 180 { lon -= 360 }
            while lon - prevLon < -180 { lon += 360 }
            prevLon = lon
            let m = mercator(Coord(lat: c.lat, lon: lon))
            xs.append(m.x); ys.append(m.y)
        }
        guard var minX = xs.min(), var maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return nil }
        // Keep the left edge on the first world, so MapKit gets an area that starts on the map.
        let shift = floor(minX)
        minX -= shift; maxX -= shift
        var w = maxX - minX, h = maxY - minY
        var cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        w = max(minSide, w * (1 + 2 * padding))
        h = max(minSide, h * (1 + 2 * padding))
        w = min(w, 1)
        h = min(h, 1)
        // Keep the area on the map vertically.
        cy = max(h / 2, min(1 - h / 2, cy))
        if cx - w / 2 < 0 { cx += 1 }
        return SkyMapRect(x: cx - w / 2, y: cy - h / 2, width: w, height: h)
    }

    // MARK: Sparklines

    /// Points for a sparkline of `values` over time, oldest first. A range narrower than `minRange` is centred, so a
    /// plane holding its height draws a flat line through the middle instead of noise blown up. Nil with fewer than
    /// two points or no time between them.
    static func sparkline(_ values: [(at: Date, value: Double)], minRange: Double) -> [SkySparkPoint]? {
        let v = values.filter { $0.value.isFinite }.sorted { $0.at < $1.at }
        guard v.count >= 2, let t0 = v.first?.at, let t1 = v.last?.at else { return nil }
        let span = t1.timeIntervalSince(t0)
        guard span > 0 else { return nil }
        guard var lo = v.map(\.value).min(), var hi = v.map(\.value).max() else { return nil }
        if hi - lo < minRange {
            let mid = (hi + lo) / 2
            lo = mid - minRange / 2
            hi = mid + minRange / 2
        }
        let range = hi - lo
        return v.map { SkySparkPoint(x: $0.at.timeIntervalSince(t0) / span, y: range > 0 ? ($0.value - lo) / range : 0.5) }
    }

    // MARK: Squawk

    /// What a squawk code means when it's one of the emergency codes; nil for any other code.
    static func squawk(_ code: String?) -> SkySquawk? {
        switch code?.trimmingCharacters(in: .whitespaces) {
        case "7500": return .hijack
        case "7600": return .radioFailure
        case "7700": return .emergency
        default: return nil
        }
    }

    // MARK: Airline

    /// The airline's code for its tile and its name: from the flight when Contrail knows it, else from the callsign's
    /// three-letter prefix (the IATA code when the directory has one, else the ICAO prefix). Nil for a callsign that
    /// isn't an airline's, such as a registration.
    static func airline(callsign: String?, flight: Flight?) -> (code: String, name: String)? {
        if let f = flight, !f.airlineIATA.isEmpty {
            let name = f.airlineName.isEmpty ? (AirlineDirectory.airline(iata: f.airlineIATA)?.name ?? f.airlineIATA) : f.airlineName
            return (f.airlineIATA.uppercased(), name)
        }
        guard let c = callsign?.uppercased(), c.count >= 4 else { return nil }
        let chars = Array(c)
        guard chars[0...2].allSatisfy({ $0.isASCII && $0.isLetter }), chars[3].isNumber else { return nil }
        let prefix = String(chars[0...2])
        guard let a = AirlineDirectory.all.first(where: { $0.icao == prefix }) else { return nil }
        return (a.iata.isEmpty ? a.icao : a.iata, a.name)
    }
}

extension SkyRouteMath {
    /// On the whole-route map, a stretch shorter than this share of the route is too small to see.
    static let visibleRouteShare = 0.04

    /// Length of the height-coloured track, km.
    static func trackKm(_ runs: [SkyHeightRun]) -> Double {
        var km = 0.0
        for run in runs where run.coords.count >= 2 {
            for i in 1..<run.coords.count { km += GeoMath.distanceKm(run.coords[i - 1], run.coords[i]) }
        }
        return km
    }

    /// Whether the height key belongs under the map: only when the coloured track can be seen. `routeKm` is the route's
    /// length when the map shows the whole route, nil on the close view, where any coloured track shows.
    static func showsHeightKey(runs: [SkyHeightRun], routeKm: Double?) -> Bool {
        guard !runs.isEmpty else { return false }
        guard let routeKm, routeKm > 0 else { return true }
        return trackKm(runs) >= routeKm * visibleRouteShare
    }

    /// Whether the solid "flown" line is long enough to see on the whole-route map, so the legend can name it.
    static func showsFlown(_ split: SkyRouteSplit) -> Bool {
        split.totalKm > 0 && split.flownKm >= split.totalKm * visibleRouteShare
    }
}

