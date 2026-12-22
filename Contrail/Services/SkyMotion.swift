import Foundation

// The live side of "What's that plane?": planes moved on between adsb.fi answers by dead reckoning, the short trail
// each leaves, its height band and climb, and the plane about to pass over you. All pure, so all unit-tested.

/// How high a plane is, in three bands. The chart colours each band and gives it its own shape, so the band reads
/// without colour too.
enum SkyAltitudeBand: Int, CaseIterable, Hashable {
    /// Below 10,000 ft: climbing out, coming in, or light aircraft.
    case low
    /// 10,000 to 25,000 ft.
    case mid
    /// 25,000 ft and up: cruising.
    case high

    static let midFloorFt = 10_000.0
    static let highFloorFt = 25_000.0

    /// The band for an altitude; nil when the altitude is unknown.
    static func of(_ altitudeFt: Double?) -> SkyAltitudeBand? {
        guard let a = altitudeFt else { return nil }
        if a < midFloorFt { return .low }
        if a < highFloorFt { return .mid }
        return .high
    }
}

/// Which way a plane is going vertically, from the feed's vertical rate.
extension SkyTrend {
    /// Less than this many feet a minute either way counts as level.
    static let thresholdFpm = 300.0

    /// Climbing or descending for the chart's arrows; nil for level flight or when the feed sends no rate.
    static func of(_ verticalRateFpm: Double?) -> SkyTrend? {
        guard let v = verticalRateFpm, v.isFinite else { return nil }
        if v >= thresholdFpm { return .climbing }
        if v <= -thresholdFpm { return .descending }
        return nil
    }
}

/// A plane that will pass close over you soon.
struct SkyPass: Hashable, Identifiable {
    var planeID: String
    /// Seconds from now to the closest point.
    var inSeconds: Double
    /// Distance along the ground at the closest point, km.
    var groundKm: Double
    /// Height above your horizon at the closest point, degrees.
    var elevationDeg: Double

    var id: String { planeID }
}

enum SkyMotion {
    /// A plane is moved on for at most this long past its last position; after that it waits for a fresh one.
    static let maxExtrapolation: TimeInterval = 30

    /// Where the plane will be at `time`, moved on from its last report along its track at its ground speed, and up
    /// or down at its vertical rate. A plane with no speed or track, or on the ground, stays where it was reported.
    /// The report time is kept, so the age check still sees how old the real position is.
    static func project(_ p: SkyPlane, to time: Date, limit: TimeInterval = SkyMotion.maxExtrapolation) -> SkyPlane {
        let dt = min(max(0, limit), time.timeIntervalSince(p.reportedAt))
        guard dt > 0, !p.onGround else { return p }
        var out = p
        if let gs = p.groundSpeedKt, let track = p.trackDeg, gs.isFinite, track.isFinite, gs > 0 {
            let km = gs * SkyGeometry.kmPerNm * dt / 3_600
            out.coordinate = GeoMath.destination(from: p.coordinate, bearingDeg: track, distanceKm: km)
        }
        if let alt = p.altitudeFt, let v = p.verticalRateFpm, v.isFinite {
            out.altitudeFt = max(0, alt + v * dt / 60)
        }
        return out
    }

    /// Every plane moved on to `time`.
    static func project(_ planes: [SkyPlane], to time: Date) -> [SkyPlane] {
        planes.map { project($0, to: time) }
    }

    /// The closest the plane comes to you in the next `horizon` seconds, when that is within `maxGroundKm` along the
    /// ground and at least `minElevationDeg` above your horizon. Checked second by second from where the plane is now.
    static func pass(of p: SkyPlane, observer: Coord, observerAltitudeM: Double = 0, now: Date,
                     horizon: TimeInterval = 60, maxGroundKm: Double = 2, minElevationDeg: Double = 20) -> SkyPass? {
        guard !p.onGround, let alt = p.altitudeFt, alt > 0 else { return nil }
        let age = now.timeIntervalSince(p.reportedAt)
        guard age <= SkyGeometry.maxAge else { return nil }
        var best: (t: Double, km: Double, plane: SkyPlane)?
        var t = 0.0
        while t <= horizon {
            // Look ahead from the last report, without the usual cap, so a minute ahead really is a minute ahead.
            let q = project(p, to: now.addingTimeInterval(t), limit: max(0, age) + horizon)
            let km = GeoMath.distanceKm(observer, q.coordinate)
            if best == nil || km < best!.km - 1e-9 { best = (t, km, q) }
            t += 1
        }
        guard let b = best, b.km <= maxGroundKm else { return nil }
        let altM = (b.plane.altitudeFt ?? 0) * 0.3048
        let e = SkyGeometry.elevationDeg(groundKm: b.km, altitudeM: altM, observerAltitudeM: observerAltitudeM)
        guard e >= minElevationDeg else { return nil }
        return SkyPass(planeID: p.id, inSeconds: b.t, groundKm: b.km, elevationDeg: e)
    }

    /// The pass to announce now: the soonest one for a plane not announced before.
    static func nextHeadsUp(_ planes: [SkyPlane], observer: Coord, observerAltitudeM: Double = 0, now: Date,
                            announced: Set<String>) -> SkyPass? {
        planes.filter { !announced.contains($0.id) }
            .compactMap { pass(of: $0, observer: observer, observerAltitudeM: observerAltitudeM, now: now) }
            .min { a, b in a.inSeconds != b.inSeconds ? a.inSeconds < b.inSeconds : a.planeID < b.planeID }
    }
}

/// One position in a plane's trail.
struct SkyTrailPoint: Hashable {
    var coordinate: Coord
    var altitudeFt: Double?
    var at: Date
}

/// The last couple of minutes of positions seen for each plane while the sky view is open. Kept only in memory.
struct SkyTrails: Equatable {
    /// How much trail each plane keeps.
    static let window: TimeInterval = 120

    private(set) var points: [String: [SkyTrailPoint]] = [:]

    init() {}

    /// Adds each plane's reported position (once per report), then drops anything older than the window.
    mutating func record(_ planes: [SkyPlane], now: Date) {
        for p in planes where !p.onGround {
            var list = points[p.id] ?? []
            if let last = list.last, p.reportedAt <= last.at { continue }
            list.append(SkyTrailPoint(coordinate: p.coordinate, altitudeFt: p.altitudeFt, at: p.reportedAt))
            points[p.id] = list
        }
        prune(now: now)
    }

    /// Drops positions older than the window, and planes left with none.
    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.window)
        for (id, list) in points {
            let kept = list.filter { $0.at >= cutoff }
            points[id] = kept.isEmpty ? nil : kept
        }
    }

    /// A plane's trail, oldest first, within the window.
    func trail(for id: String, now: Date) -> [SkyTrailPoint] {
        let cutoff = now.addingTimeInterval(-Self.window)
        return (points[id] ?? []).filter { $0.at >= cutoff }
    }

    /// Where a trail sits on the sky chart, oldest first, ending at `current` (the plane's drawn position) when given.
    static func chartPath(_ trail: [SkyTrailPoint], current: SkyPoint?, observer: Coord, observerAltitudeM: Double = 0,
                          heading: Double, radius: Double) -> [SkyPoint] {
        var out = trail.map { t -> SkyPoint in
            let ground = GeoMath.distanceKm(observer, t.coordinate)
            let bearing = ground < 0.001 ? 0 : GeoMath.bearing(observer, t.coordinate)
            let e = SkyGeometry.elevationDeg(groundKm: ground, altitudeM: (t.altitudeFt ?? 0) * 0.3048,
                                             observerAltitudeM: observerAltitudeM)
            return SkyGeometry.chartPoint(bearingDeg: bearing, elevationDeg: e, heading: heading, radius: radius)
        }
        if let c = current { out.append(c) }
        return out
    }

    /// How strongly to draw segment `index` of `count`: faint at the old end, firmer near the plane.
    static func opacity(segment index: Int, of count: Int) -> Double {
        guard count > 0 else { return 0 }
        let f = Double(min(max(0, index), count - 1) + 1) / Double(count)
        return 0.08 + 0.52 * f
    }
}

extension SkyTraffic {
    /// Seconds to wait before asking again: the usual refresh after an answer, then doubling after each failure in a
    /// row, up to a minute, so a dead network or a refusal isn't hammered.
    static func nextDelay(failures: Int) -> TimeInterval {
        guard failures > 0 else { return liveRefreshSeconds }
        return min(60, liveRefreshSeconds * pow(2, Double(min(failures, 6))))
    }
}
