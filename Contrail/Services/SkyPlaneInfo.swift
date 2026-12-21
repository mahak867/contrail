import Foundation

// The plane detail sheet in the sky view: what a plane is doing (climbing or descending), the line ahead of it on the
// map, the flight it belongs to when it's one Contrail knows, and the map area to show. Pure, for tests.

/// Whether a plane is going up, down or holding its height.
enum SkyTrend: Hashable {
    case climbing, descending, level
}

enum SkyPlaneInfo {
    /// Within this many feet a minute either way, a plane counts as level.
    static let levelBandFpm = 300.0
    /// The heading line on the map shows this many minutes ahead at the plane's speed.
    static let headingMinutes = 5.0
    /// Without a reported speed the heading line is this long.
    static let defaultHeadingKm = 15.0

    /// Climbing, descending or level from the vertical rate; nil when the rate isn't sent.
    static func trend(verticalRateFpm: Double?) -> SkyTrend? {
        guard let v = verticalRateFpm, v.isFinite else { return nil }
        if v > levelBandFpm { return .climbing }
        if v < -levelBandFpm { return .descending }
        return .level
    }

    /// The line from the plane along its track: where it will be in `minutes` at its ground speed. Nil without a track.
    static func headingLine(_ p: SkyPlane, minutes: Double = SkyPlaneInfo.headingMinutes) -> [Coord]? {
        guard let track = p.trackDeg, track.isFinite else { return nil }
        let km: Double
        if let kt = p.groundSpeedKt, kt.isFinite, kt > 1 {
            km = kt * SkyGeometry.kmPerNm * minutes / 60
        } else {
            km = defaultHeadingKm
        }
        let end = GeoMath.destination(from: p.coordinate, bearingDeg: track, distanceKm: max(1, km))
        return [p.coordinate, end]
    }

    /// The flight in Contrail this plane is flying, when there is one: the same choice as `SkyRoutes.route` (a known
    /// flight between an hour before departure and an hour after arrival, yours before a friend's), or, when the
    /// sighting already carries a route, the flight with that number between the same airports.
    static func flight(for s: SkySighting, flights: [Flight], now: Date) -> Flight? {
        if let f = flight(callsign: s.plane.callsign, flights: flights, now: now) { return f }
        guard let r = s.route else { return nil }
        return flights.first {
            $0.number == r.flightNumber && $0.friendName == r.friendName && $0.departure.airport.code == r.from
                && ($0.divertedTo?.code ?? $0.arrival.airport.code) == r.to
        }
    }

    static func flight(callsign: String?, flights: [Flight], now: Date) -> Flight? {
        guard let callsign, !callsign.isEmpty else { return nil }
        let want = SkyRoutes.normalize(callsign)
        return flights
            .filter {
                $0.phase != .cancelled
                    && now >= min($0.departure.scheduled, $0.departure.best).addingTimeInterval(-3_600)
                    && now <= max($0.arrival.scheduled, $0.arrival.best).addingTimeInterval(3_600)
                    && SkyRoutes.callsigns(for: $0).contains(want)
            }
            .sorted { a, b in a.isFriend != b.isFriend ? !a.isFriend : a.departure.best < b.departure.best }
            .first
    }

    /// The map area that fits every point with room around it: centre and spans in degrees. At least `minSpanDeg`
    /// across so a plane right overhead isn't shown at street level.
    static func region(fitting points: [Coord], margin: Double = 1.5, minSpanDeg: Double = 0.06)
        -> (center: Coord, latSpan: Double, lonSpan: Double)? {
        guard let first = points.first else { return nil }
        var minLat = first.lat, maxLat = first.lat, minLon = first.lon, maxLon = first.lon
        for p in points.dropFirst() {
            minLat = min(minLat, p.lat); maxLat = max(maxLat, p.lat)
            minLon = min(minLon, p.lon); maxLon = max(maxLon, p.lon)
        }
        let center = Coord(lat: (minLat + maxLat) / 2, lon: (minLon + maxLon) / 2)
        let latSpan = min(170, max(minSpanDeg, (maxLat - minLat) * margin))
        let lonSpan = min(350, max(minSpanDeg, (maxLon - minLon) * margin))
        return (center, latSpan, lonSpan)
    }

    /// Ground speed in the units you read distances in: km/h, or mph with miles on.
    static func groundSpeed(knots: Double, miles: Bool) -> (value: Double, isMiles: Bool) {
        miles ? (knots * 1.150779, true) : (knots * SkyGeometry.kmPerNm, false)
    }
}
