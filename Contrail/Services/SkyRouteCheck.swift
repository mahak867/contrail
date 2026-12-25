import Foundation

// Whether a route that a public database lists for a callsign is the one the plane is flying now. Those databases are
// keyed by callsign, so they can be out of date or name another leg of the aircraft's day; a route is only drawn when
// the plane sits where that route would put it. The reach and corridor tests follow OSIRIS's flight-route check and
// onCorridor (https://github.com/simplifaisoul/osiris, MIT licence, see THIRD_PARTY_NOTICES.md). Pure, for tests.
// No route source is used at the moment (see SkyRouteLookup.swift); this check is kept for a licensed one.

/// What the check makes of a listed route.
enum SkyRouteVerdict: Hashable {
    case plausible
    /// The two airports are under `SkyRouteCheck.minRouteKm` apart: bad data, not a flight.
    case tooShort
    /// The plane is further from both airports than `SkyRouteCheck.reachFactor` times the route's length.
    case outOfReach
    /// Flying from one airport to the other by way of the plane is too far round: it's off the great circle.
    case offCorridor
    /// Away from both airports, the plane is flying away from the arrival airport.
    case headingAway
}

enum SkyRouteCheck {
    /// Shorter routes are bad data.
    static let minRouteKm = 30.0
    /// Further than this many route lengths from both airports, the plane isn't on the route.
    static let reachFactor = 1.5
    /// The way round by the plane may be this much longer than the route...
    static let corridorFactor = 1.15
    /// ...plus this much, as short hops spend more of the trip turning onto and off the route.
    static let corridorSlackKm = 150.0
    /// Within this distance of either airport the heading test is left out: planes turn there.
    static let turnRoomKm = 100.0
    /// A track further than this from the bearing to the arrival airport counts as flying away from it.
    static let awayDeg = 110.0
    /// The heading test needs at least this ground speed, so a slow or holding plane isn't judged by its track.
    static let minTrackSpeedKt = 120.0

    /// The verdict on a route from `a` to `b` for a plane at `p`. The heading test runs only with a track and speed.
    static func verdict(from a: Coord, to b: Coord, plane p: Coord, trackDeg: Double? = nil,
                        groundSpeedKt: Double? = nil) -> SkyRouteVerdict {
        let direct: Double = GeoMath.distanceKm(a, b)
        guard direct.isFinite, direct >= minRouteKm else { return .tooShort }
        let toA: Double = GeoMath.distanceKm(a, p)
        let toB: Double = GeoMath.distanceKm(p, b)
        guard toA.isFinite, toB.isFinite else { return .outOfReach }
        let reach: Double = direct * reachFactor
        if toA > reach && toB > reach { return .outOfReach }
        if toA + toB > direct * corridorFactor + corridorSlackKm { return .offCorridor }
        if headingAway(plane: p, to: b, toA: toA, toB: toB, trackDeg: trackDeg, groundSpeedKt: groundSpeedKt) {
            return .headingAway
        }
        return .plausible
    }

    /// True when a plane well clear of both airports, at speed, is tracking more than `awayDeg` off the bearing to `b`.
    static func headingAway(plane p: Coord, to b: Coord, toA: Double, toB: Double, trackDeg: Double?,
                            groundSpeedKt: Double?) -> Bool {
        guard let track = trackDeg, track.isFinite, let kt = groundSpeedKt, kt.isFinite, kt >= minTrackSpeedKt else {
            return false
        }
        guard toA > turnRoomKm, toB > turnRoomKm else { return false }
        return angleBetween(track, GeoMath.bearing(p, b)) > awayDeg
    }

    /// The smaller angle between two bearings, 0...180.
    static func angleBetween(_ x: Double, _ y: Double) -> Double {
        let d: Double = (x - y).truncatingRemainder(dividingBy: 360)
        let wrapped: Double = d < 0 ? d + 360 : d
        return wrapped > 180 ? 360 - wrapped : wrapped
    }

    /// How much longer the way round by the plane is than the route, as a share of the route (0 on the great circle).
    static func detourShare(from a: Coord, to b: Coord, plane p: Coord) -> Double {
        let direct: Double = GeoMath.distanceKm(a, b)
        guard direct > 0 else { return .infinity }
        return (GeoMath.distanceKm(a, p) + GeoMath.distanceKm(p, b)) / direct - 1
    }

    /// The leg of a listed route (its stops in order) the plane is on: the plausible leg it is closest to the great
    /// circle of. Nil when no leg passes.
    static func legIndex(stops: [Coord], plane p: Coord, trackDeg: Double? = nil, groundSpeedKt: Double? = nil) -> Int? {
        guard stops.count >= 2 else { return nil }
        var best: (index: Int, share: Double)?
        for i in 0..<(stops.count - 1) {
            let a = stops[i], b = stops[i + 1]
            let v = verdict(from: a, to: b, plane: p, trackDeg: trackDeg, groundSpeedKt: groundSpeedKt)
            guard v == .plausible else { continue }
            let share: Double = detourShare(from: a, to: b, plane: p)
            if best == nil || share < (best?.share ?? .infinity) { best = (i, share) }
        }
        return best?.index
    }

    /// The airports of the leg the plane is on, or nil when the listed route doesn't fit where it is.
    static func leg(stops: [AirportRef], plane: SkyPlane) -> (from: AirportRef, to: AirportRef)? {
        let coords: [Coord] = stops.map(\.coordinate)
        guard let i = legIndex(stops: coords, plane: plane.coordinate, trackDeg: plane.trackDeg,
                               groundSpeedKt: plane.groundSpeedKt) else { return nil }
        return (stops[i], stops[i + 1])
    }
}
