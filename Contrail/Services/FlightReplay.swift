import Foundation

// Flight replay: the recorded ADS-B track played back on a timeline. Everything here is pure (no views, no clock), so the
// interpolation, the altitude and speed profile, the milestone markers and the playback steps are unit-tested.

/// The plane at one moment of a replay, worked out between the two recorded fixes around that moment.
struct ReplayFrame: Equatable {
    var time: Date
    /// Seconds since the first fix.
    var elapsed: TimeInterval
    /// 0 at the first fix, 1 at the last.
    var fraction: Double
    var coord: Coord
    /// Feet; 0 on the ground.
    var altitudeFt: Double
    /// Knots; nil when neither fix around this moment reported one.
    var groundSpeedKt: Double?
    /// Degrees clockwise from north.
    var headingDeg: Double
    var onGround: Bool
}

/// One point of the altitude and ground-speed chart.
struct ReplaySample: Identifiable, Equatable {
    var id: Int
    /// Seconds since the first fix.
    var elapsed: TimeInterval
    var altitudeFt: Double
    var groundSpeedKt: Double?

    var minutes: Double { elapsed / 60 }
}

/// A moment marked on the chart.
struct ReplayMarker: Identifiable, Equatable {
    enum Kind: String, CaseIterable {
        case takeoff, topOfClimb, topOfDescent, landing
    }

    var kind: Kind
    var elapsed: TimeInterval

    var id: String { kind.rawValue }
    var minutes: Double { elapsed / 60 }
}

/// The numbers under the chart.
struct ReplaySummary: Equatable {
    var duration: TimeInterval
    var maxAltitudeFt: Double
    var maxGroundSpeedKt: Double?
    /// Length of the recorded path.
    var distanceKm: Double
}

/// What the plane is doing at a moment of the replay, from the milestones around it.
enum ReplayPhase: Equatable {
    case beforeTakeoff, climbing, cruising, descending, landed

    /// Worked out from the markers alone, so it never flickers with a noisy altitude. Without a takeoff marker the
    /// recording started in the air, so the plane counts as cruising until a top of descent or a landing says otherwise.
    static func at(_ elapsed: TimeInterval, markers: [ReplayMarker]) -> ReplayPhase {
        func t(_ k: ReplayMarker.Kind) -> TimeInterval? { markers.first { $0.kind == k }?.elapsed }
        if let land = t(.landing), elapsed >= land { return .landed }
        if let tod = t(.topOfDescent), elapsed >= tod { return .descending }
        if let off = t(.takeoff), elapsed < off { return .beforeTakeoff }
        if let toc = t(.topOfClimb) { return elapsed < toc ? .climbing : .cruising }
        return t(.takeoff) != nil ? .climbing : .cruising
    }
}

enum FlightReplay {
    /// A replay needs at least this much recorded time.
    static let minSpan: TimeInterval = 120
    /// Points drawn on the map and the chart, at most.
    static let drawLimit = 500
    static let chartLimit = 240
    /// A whole flight plays in about this long.
    static let playbackSeconds: TimeInterval = 30
    /// Within this many feet of the highest altitude counts as cruise, for the top of climb and top of descent, so a step
    /// climb of a few thousand feet later in the flight doesn't move the top of climb.
    static let cruiseBandFt = 4_000.0

    // MARK: What can be replayed

    static func isReplayable(_ track: FlightTrack?) -> Bool {
        guard let pts = track?.points, pts.count >= 2, let a = pts.first, let b = pts.last else { return false }
        return b.t.timeIntervalSince(a.t) >= minSpan
    }

    static func span(_ pts: [TrackPoint]) -> TimeInterval {
        guard let a = pts.first, let b = pts.last else { return 0 }
        return max(0, b.t.timeIntervalSince(a.t))
    }

    // MARK: Interpolation

    /// Altitude of every point: 0 on the ground; an airborne point without one borrows the nearest known airborne height.
    static func filledAltitudes(_ pts: [TrackPoint]) -> [Double] {
        var out = pts.map { $0.gnd ? 0 : ($0.alt ?? -1) }
        var last: Double?
        for i in out.indices {
            if out[i] >= 0 { if !pts[i].gnd { last = out[i] }; continue }
            if let l = last { out[i] = l }
        }
        var next: Double?
        for i in out.indices.reversed() {
            if out[i] >= 0 { if !pts[i].gnd { next = out[i] }; continue }
            out[i] = next ?? 0
        }
        return out
    }

    /// Index of the last point at or before `t` (0 before the first point). Binary search: tracks hold up to 2,000 points.
    static func index(before t: Date, in pts: [TrackPoint]) -> Int {
        guard let first = pts.first, t > first.t else { return 0 }
        var lo = 0, hi = pts.count - 1
        if t >= pts[hi].t { return hi }
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if pts[mid].t <= t { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    /// The plane at time `t`, clamped to the recorded span. Position follows the great circle between the two fixes;
    /// height and speed are linear; the heading turns the short way between the two reported tracks.
    static func frame(_ pts: [TrackPoint], at t: Date, altitudes: [Double]? = nil) -> ReplayFrame? {
        guard let first = pts.first, let last = pts.last else { return nil }
        let alts = altitudes ?? filledAltitudes(pts)
        let total = span(pts)
        let clamped = min(max(t, first.t), last.t)
        let i = index(before: clamped, in: pts)
        let j = min(i + 1, pts.count - 1)
        let a = pts[i], b = pts[j]
        let gap = b.t.timeIntervalSince(a.t)
        let k = gap > 0 ? min(1, max(0, clamped.timeIntervalSince(a.t) / gap)) : 0
        let coord = GeoMath.interpolate(a.coord, b.coord, k)
        let altitude = alts[i] + (alts[j] - alts[i]) * k
        let speed: Double?
        switch (a.gs, b.gs) {
        case let (x?, y?): speed = x + (y - x) * k
        case let (x?, nil): speed = x
        case let (nil, y?): speed = y
        default: speed = nil
        }
        let heading: Double
        switch (a.trk, b.trk) {
        case let (x?, y?): heading = MapMotion.blendHeading(x, toward: y, fraction: k)
        default:
            if GeoMath.distanceKm(a.coord, b.coord) > 0.05 {
                heading = GeoMath.bearing(a.coord, b.coord)
            } else {
                heading = a.trk ?? b.trk ?? 0
            }
        }
        let elapsed = clamped.timeIntervalSince(first.t)
        return ReplayFrame(time: clamped, elapsed: elapsed, fraction: total > 0 ? elapsed / total : 0, coord: coord,
                           altitudeFt: max(0, altitude), groundSpeedKt: speed, headingDeg: heading,
                           onGround: k < 0.5 ? a.gnd : b.gnd)
    }

    static func frame(_ pts: [TrackPoint], elapsed: TimeInterval, altitudes: [Double]? = nil) -> ReplayFrame? {
        guard let first = pts.first else { return nil }
        return frame(pts, at: first.t.addingTimeInterval(elapsed), altitudes: altitudes)
    }

    // MARK: Profile and markers

    /// Evenly spaced indexes into `count` items, at most `limit`, keeping the first and last.
    static func thinnedIndexes(count: Int, limit: Int) -> [Int] {
        guard count > 0 else { return [] }
        guard count > limit, limit > 1 else { return Array(0..<count) }
        let step = Double(count - 1) / Double(limit - 1)
        var out: [Int] = []
        for n in 0..<limit {
            let i = Int((Double(n) * step).rounded())
            if out.last != i { out.append(i) }
        }
        return out
    }

    /// Points for the chart: altitude (0 on the ground) and ground speed against minutes since the first fix.
    static func profile(_ pts: [TrackPoint], limit: Int = chartLimit) -> [ReplaySample] {
        guard let first = pts.first else { return [] }
        let alts = filledAltitudes(pts)
        return thinnedIndexes(count: pts.count, limit: limit).map { i in
            ReplaySample(id: i, elapsed: pts[i].t.timeIntervalSince(first.t), altitudeFt: alts[i], groundSpeedKt: pts[i].gs)
        }
    }

    /// The points to draw on the map, thinned, with their times.
    static func drawable(_ pts: [TrackPoint], limit: Int = drawLimit) -> [TrackPoint] {
        thinnedIndexes(count: pts.count, limit: limit).map { pts[$0] }
    }

    /// The path already flown at `frame` (ending at the plane) and the part still ahead (starting at it).
    static func split(_ drawn: [TrackPoint], at frame: ReplayFrame) -> (flown: [Coord], ahead: [Coord]) {
        guard !drawn.isEmpty else { return ([], []) }
        let i = index(before: frame.time, in: drawn)
        let atStart = frame.time <= drawn[0].t
        let flown = atStart ? [frame.coord] : drawn[0...i].map(\.coord) + [frame.coord]
        let rest = i + 1 < drawn.count ? drawn[(i + 1)...].map(\.coord) : []
        return (flown, [frame.coord] + rest)
    }

    /// Takeoff and landing as the track saw them (the same rules as the ADS-B milestones), plus the top of climb and the
    /// top of descent: the first and last airborne fixes within 4,000 ft of the highest one.
    static func markers(_ pts: [TrackPoint], flight: Flight?) -> [ReplayMarker] {
        guard let first = pts.first, pts.count >= 2 else { return [] }
        var out: [ReplayMarker] = []
        func add(_ kind: ReplayMarker.Kind, _ t: Date) { out.append(ReplayMarker(kind: kind, elapsed: t.timeIntervalSince(first.t))) }
        let obs: ADSBObservation
        if let f = flight {
            obs = ADSBMilestones.observe(FlightTrack(points: pts), flight: f)
        } else {
            let off = ADSBMilestones.takeoff(in: pts, departure: nil)
            obs = ADSBObservation(takeoff: off, landing: nil)
        }
        if let t = obs.takeoff { add(.takeoff, t.time) }
        let alts = filledAltitudes(pts)
        let airborne = pts.indices.filter { !pts[$0].gnd }
        if let top = airborne.map({ alts[$0] }).max(), top >= 10_000 {
            let cruise = airborne.filter { alts[$0] >= top - cruiseBandFt }
            if let c = cruise.first, let d = cruise.last {
                // Only when the climb and the descent are both in the track, and some cruise lies between them.
                let climbed = airborne.first.map { alts[$0] < top - 5_000 } ?? false
                let descended = airborne.last.map { alts[$0] < top - 5_000 } ?? false
                if climbed { add(.topOfClimb, pts[c].t) }
                if descended, pts[d].t.timeIntervalSince(pts[c].t) >= 5 * 60 { add(.topOfDescent, pts[d].t) }
            }
        }
        if let l = obs.landing { add(.landing, l.time) }
        return out.sorted { $0.elapsed < $1.elapsed }
    }

    static func summary(_ pts: [TrackPoint]) -> ReplaySummary {
        var km = 0.0
        if pts.count >= 2 { for i in 1..<pts.count { km += GeoMath.distanceKm(pts[i - 1].coord, pts[i].coord) } }
        return ReplaySummary(duration: span(pts), maxAltitudeFt: filledAltitudes(pts).max() ?? 0,
                             maxGroundSpeedKt: pts.compactMap(\.gs).max(), distanceKm: km)
    }

    /// Your own flights (not friends') that have left and have a track long enough to replay, newest first.
    static func replayableFlights(_ flights: [Flight], tracks: [UUID: FlightTrack], now: Date) -> [Flight] {
        flights.filter { f in
            !f.isFriend && f.phase != .cancelled && FlightClock.phase(f, at: now).hasDeparted && isReplayable(tracks[f.id])
        }
        .sorted { $0.departure.scheduled > $1.departure.scheduled }
    }

    // MARK: Playback

    /// Seconds between playback steps: ten a second normally, one a second under Reduce Motion (the plane then jumps).
    static func playbackTick(reduceMotion: Bool) -> TimeInterval { reduceMotion ? 1 : 0.1 }

    /// The next playback position: a whole flight takes about `playbackSeconds`. Starting from the very end replays from
    /// the start. Returns the new position and whether playback reached the end.
    static func advance(_ elapsed: TimeInterval, span: TimeInterval, tick: TimeInterval,
                        playback: TimeInterval = playbackSeconds) -> (elapsed: TimeInterval, finished: Bool) {
        guard span > 0, playback > 0 else { return (0, true) }
        let next = elapsed + span * tick / playback
        return next >= span ? (span, true) : (max(0, next), false)
    }

    /// Where Play starts: from the beginning when the scrubber sits at the end.
    static func playStart(_ elapsed: TimeInterval, span: TimeInterval) -> TimeInterval {
        elapsed >= span - 0.5 ? 0 : elapsed
    }

    // MARK: Sample data

    /// A made-up gate-to-gate track for a finished demo flight: taxi, a roll, a climb that swings off the great circle and
    /// rejoins it, cruise with a step climb, the descent, touchdown and the taxi in, one fix a minute. Used only by
    /// screenshot runs and tests.
    static func demoTrack(for f: Flight) -> FlightTrack {
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        let takeoff = FlightClock.takeoff(f), landing = FlightClock.landing(f)
        let air = max(20 * 60, landing.timeIntervalSince(takeoff))
        let bearing = GeoMath.bearing(a, b)
        let cruise = RouteHazards.cruiseFt(distanceKm: GeoMath.distanceKm(a, b))
        var t = FlightTrack()
        func fix(_ dt: TimeInterval, _ c: Coord, alt: Double?, gs: Double, trk: Double, gnd: Bool) {
            t.append(TrackPoint(t: takeoff.addingTimeInterval(dt), lat: c.lat, lon: c.lon, alt: alt, gs: gs, trk: trk, gnd: gnd, src: "Demo"))
        }
        fix(-9 * 60, a, alt: nil, gs: 12, trk: bearing, gnd: true)
        fix(-4 * 60, a, alt: nil, gs: 16, trk: bearing, gnd: true)
        fix(-25, a, alt: nil, gs: 132, trk: bearing, gnd: true)
        let steps = max(4, Int(air / 60))
        let climb = min(0.18, 25 * 60 / air), descent = min(0.2, 30 * 60 / air)
        for i in 1..<steps {
            let fr = Double(i) / Double(steps)
            let base = GeoMath.interpolate(a, b, fr)
            let side = 40 * sin(.pi * min(1, fr * 2.2)) * max(0, 1 - fr * 2)
            let c = GeoMath.destination(from: base, bearingDeg: bearing + 90, distanceKm: side)
            let level = fr > 0.45 ? cruise : cruise - 2_000   // a step climb halfway
            let alt = min(level, cruise * min(fr / climb, (1 - fr) / descent))
            let gs = min(495, 150 + 345 * min(fr / climb, (1 - fr) / descent, 1)) + (fr > 0.45 && fr < 0.8 ? 18 : 0)
            let trk = GeoMath.bearing(c, GeoMath.interpolate(a, b, min(1, fr + 0.02)))
            fix(air * fr, c, alt: max(600, (alt / 100).rounded() * 100), gs: gs.rounded(), trk: trk, gnd: false)
        }
        fix(air + 30, b, alt: nil, gs: 120, trk: bearing, gnd: true)
        fix(air + 3 * 60, b, alt: nil, gs: 18, trk: bearing, gnd: true)
        fix(air + 7 * 60, b, alt: nil, gs: 0, trk: bearing, gnd: true)
        return t
    }
}

extension FlightReplay {
    /// A tidy step for the chart's time axis: whole hours on long flights, half or quarter hours on short ones,
    /// so there are at most about five labels.
    static func axisStepMinutes(span: TimeInterval) -> Double {
        let minutes = span / 60
        for step in [15.0, 30, 60, 120, 180, 240] where minutes / step <= 5 { return step }
        return 360
    }
}
