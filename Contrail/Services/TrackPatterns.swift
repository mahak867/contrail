import Foundation

// Why a flight is running late, read from its recorded ADS-B track: holding (circling near the arrival), a go-around
// (a climb away from a low approach) and long stretches well below cruise speed near the arrival. Pure geometry over
// `TrackPoint`s, so every rule can be tested with recorded sample tracks.
//
// Only the part of the track after the top of climb and before the first fix on the ground is read, so circling or
// climbing near the departure airport is never counted. Fixes come every 30 seconds or more; when they are too far
// apart to tell which way the plane turned, holding is recognised instead by flying a long way without getting
// anywhere.

/// One thing the track showed.
struct TrackPattern: Hashable {
    enum Kind: String, Hashable { case holding, goAround, slowdown }
    var kind: Kind
    var start: Date
    var end: Date
    /// Where it happened: the middle of a hold, the low point of a go-around, the start of a slow stretch.
    var coord: Coord
    /// Minutes it added to the flight (a go-around uses a typical figure).
    var addedMinutes: Int
    /// Holding: the most turning seen inside one window, degrees.
    var turnDegrees: Double = 0
}

/// Everything the track showed near the arrival, oldest first.
struct TrackPatternSummary: Hashable {
    var patterns: [TrackPattern] = []
    /// The newest fix is still part of a hold or a slow stretch.
    var ongoing = false

    static let empty = TrackPatternSummary()
    var isEmpty: Bool { patterns.isEmpty }
    var addedMinutes: Int { patterns.reduce(0) { $0 + $1.addedMinutes } }
    func count(_ k: TrackPattern.Kind) -> Int { patterns.filter { $0.kind == k }.count }
}

enum TrackPatterns {
    /// Only this close to the arrival airport counts as "near the arrival".
    static let nearArrivalKm = 250.0
    /// Holding: at least a full circle of turning…
    static let holdTurnDegrees = 360.0
    /// …within this long…
    static let holdWindow: TimeInterval = 15 * 60
    /// …while staying inside this span.
    static let holdSpanKm = 40.0
    /// Turns are only added up between fixes this close in time; further apart, the direction can't be told.
    static let denseGap: TimeInterval = 90
    /// Sparse fixes: at least this long, flying at least three times as far as the area covered.
    static let loiterMinSpan: TimeInterval = 8 * 60
    static let loiterRatio = 3.0
    static let loiterMinSpeedKt = 120.0
    /// A hold shorter than this isn't reported.
    static let minHoldMinutes = 4
    /// Go-around: a low point within this distance of the airport…
    static let goAroundRadiusKm = 10.0
    /// …followed by a climb of this much…
    static let goAroundClimbFt = 1_000.0
    /// …within this long.
    static let goAroundWindow: TimeInterval = 10 * 60
    /// A second approach usually takes 10 to 20 minutes; this is the figure used for the estimate.
    static let goAroundAddedMinutes = 15
    /// After a go-around, circling for this long is the circuit back to the runway, not holding.
    static let goAroundCircuit: TimeInterval = 15 * 60
    /// Slow stretch: below this share of cruise speed…
    static let slowFraction = 0.6
    /// …above this altitude (below 10,000 ft a speed limit applies anyway)…
    static let slowMinAltFt = 10_000.0
    /// …for at least this long.
    static let slowMinDuration: TimeInterval = 8 * 60
    /// A gap this long between fixes ends a run.
    static let runGap: TimeInterval = 5 * 60

    // MARK: Geometry

    /// The turn from heading `a` to heading `b`, in -180…180 (positive is to the right).
    static func signedTurn(_ a: Double, _ b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    /// The largest distance between any two of the points.
    static func span(_ pts: ArraySlice<TrackPoint>) -> Double {
        var best = 0.0
        for i in pts.indices {
            for j in pts.indices where j > i {
                best = max(best, GeoMath.distanceKm(pts[i].coord, pts[j].coord))
            }
        }
        return best
    }

    /// The track from the top of climb up to (not including) the first fix on the ground after it.
    static func approachSlice(_ pts: [TrackPoint]) -> [TrackPoint] {
        var top: Int?
        var highest = -Double.infinity
        for (i, p) in pts.enumerated() where !p.gnd {
            if let a = p.alt, a > highest { highest = a; top = i }
        }
        guard let start = top ?? pts.firstIndex(where: { !$0.gnd }) else { return [] }
        let end = pts[start...].firstIndex(where: { $0.gnd }) ?? pts.count
        return Array(pts[start..<end])
    }

    // MARK: Holding

    static func holdings(_ seg: [TrackPoint], arrival: Coord) -> [TrackPattern] {
        let near = seg.filter { GeoMath.distanceKm($0.coord, arrival) <= nearArrivalKm }
        guard near.count >= 3 else { return [] }
        // Heading at each fix: the reported track, or the direction from the fix before.
        let heading: [Double?] = near.indices.map { i -> Double? in
            if let t = near[i].trk { return t }
            guard i > 0, GeoMath.distanceKm(near[i - 1].coord, near[i].coord) > 0.05 else { return nil }
            return GeoMath.bearing(near[i - 1].coord, near[i].coord)
        }
        var turn = [Double](repeating: 0, count: near.count)
        for i in 1..<near.count {
            guard let a = heading[i - 1], let b = heading[i], near[i].t.timeIntervalSince(near[i - 1].t) <= denseGap else { continue }
            turn[i] = signedTurn(a, b)
        }

        var windows: [(start: Int, end: Int, turn: Double)] = []
        for s in 0..<(near.count - 1) {
            var total = 0.0, pathKm = 0.0
            var e = s + 1
            while e < near.count {
                let step = near[e].t.timeIntervalSince(near[e - 1].t)
                let elapsed = near[e].t.timeIntervalSince(near[s].t)
                if elapsed > holdWindow || step > runGap { break }
                total += turn[e]
                let gs = ((near[e].gs ?? 0) + (near[e - 1].gs ?? 0)) / 2
                pathKm += gs > 0 ? gs * 1.852 * step / 3600 : GeoMath.distanceKm(near[e - 1].coord, near[e].coord)
                let covered = span(near[s...e])
                // The area only grows as fixes are added, so a window that spread too far is done.
                if covered > holdSpanKm { break }
                let circled = abs(total) >= holdTurnDegrees
                let loitered = elapsed >= loiterMinSpan && covered > 0.5 && pathKm >= loiterRatio * covered
                    && pathKm / (elapsed / 3600) >= loiterMinSpeedKt * 1.852
                if circled || loitered {
                    windows.append((s, e, abs(total)))
                    break
                }
                e += 1
            }
        }

        // Overlapping windows are one hold.
        var out: [TrackPattern] = []
        var current: (start: Int, end: Int, turn: Double)?
        func close() {
            guard let c = current else { return }
            current = nil
            let a = near[c.start], b = near[c.end]
            let minutes = Int((b.t.timeIntervalSince(a.t) / 60).rounded())
            guard minutes >= minHoldMinutes else { return }
            let pts = near[c.start...c.end]
            let mid = Coord(lat: pts.map(\.lat).reduce(0, +) / Double(pts.count), lon: pts.map(\.lon).reduce(0, +) / Double(pts.count))
            out.append(TrackPattern(kind: .holding, start: a.t, end: b.t, coord: mid, addedMinutes: minutes, turnDegrees: c.turn))
        }
        for w in windows {
            if let c = current, w.start <= c.end {
                current = (c.start, max(c.end, w.end), max(c.turn, w.turn))
            } else {
                close()
                current = w
            }
        }
        close()
        return out
    }

    // MARK: Go-around

    /// A low point near the airport, reached on the way down, followed by a climb of 1,000 ft or more within 10 minutes.
    static func goArounds(_ seg: [TrackPoint], arrival: Coord) -> [TrackPattern] {
        var out: [TrackPattern] = []
        var armed = true
        var low: TrackPoint?
        var previousAlt: Double?
        for (i, p) in seg.enumerated() {
            guard let alt = p.alt else { continue }
            defer { previousAlt = alt }
            // After a go-around, the next one needs a descent first.
            if !armed, let pa = previousAlt, alt < pa - 300 { armed = true; low = nil }
            guard armed else { continue }
            if let l = low, p.t.timeIntervalSince(l.t) > goAroundWindow { low = nil }
            let near = GeoMath.distanceKm(p.coord, arrival) <= goAroundRadiusKm
            if near, alt < (low?.alt ?? Double.infinity) {
                let cameDown = seg[..<i].contains { q in
                    (q.alt ?? -Double.infinity) >= alt + goAroundClimbFt && p.t.timeIntervalSince(q.t) <= goAroundWindow
                }
                if cameDown { low = p }
            }
            if let l = low, let la = l.alt, p.t > l.t, alt >= la + goAroundClimbFt {
                out.append(TrackPattern(kind: .goAround, start: l.t, end: p.t, coord: l.coord, addedMinutes: goAroundAddedMinutes))
                armed = false
                low = nil
            }
        }
        return out
    }

    // MARK: Slow stretches

    /// The middle ground speed while at cruise (within 10% of the highest altitude, at 20,000 ft or more).
    static func cruiseSpeed(_ pts: [TrackPoint]) -> Double? {
        let flying = pts.filter { !$0.gnd && $0.alt != nil && $0.gs != nil }
        guard let top = flying.compactMap(\.alt).max(), top >= 20_000 else { return nil }
        let speeds = flying.filter { ($0.alt ?? 0) >= top * 0.9 }.compactMap(\.gs).sorted()
        guard speeds.count >= 3 else { return nil }
        return speeds[speeds.count / 2]
    }

    static func slowdowns(_ seg: [TrackPoint], cruise: Double?, arrival: Coord, excluding: [TrackPattern]) -> [TrackPattern] {
        guard let cruise, cruise > 0 else { return [] }
        var out: [TrackPattern] = []
        var run: [TrackPoint] = []
        func close() {
            defer { run = [] }
            guard let a = run.first, let b = run.last, b.t.timeIntervalSince(a.t) >= slowMinDuration else { return }
            var lost = 0.0
            for i in 1..<run.count {
                let dt = run[i].t.timeIntervalSince(run[i - 1].t)
                let gs = ((run[i].gs ?? cruise) + (run[i - 1].gs ?? cruise)) / 2
                lost += dt * max(0, 1 - gs / cruise)
            }
            let minutes = Int((lost / 60).rounded())
            guard minutes >= 2 else { return }
            out.append(TrackPattern(kind: .slowdown, start: a.t, end: b.t, coord: a.coord, addedMinutes: minutes))
        }
        for p in seg {
            let holding = excluding.contains { p.t >= $0.start && p.t <= $0.end }
            let slow = !holding && (p.alt ?? 0) >= slowMinAltFt && (p.gs ?? Double.infinity) < slowFraction * cruise
                && GeoMath.distanceKm(p.coord, arrival) <= nearArrivalKm
            if slow {
                if let last = run.last, p.t.timeIntervalSince(last.t) > runGap { close() }
                run.append(p)
            } else {
                close()
            }
        }
        close()
        return out
    }

    // MARK: Summary

    /// Everything the track shows near `arrival`, oldest first.
    static func analyze(_ pts: [TrackPoint], arrival: Coord) -> [TrackPattern] {
        let seg = approachSlice(pts)
        guard seg.count >= 3 else { return [] }
        let climbs = goArounds(seg, arrival: arrival)
        // Flying the circuit for a second approach turns a full circle too; that is part of the go-around, not a hold.
        let holds = holdings(seg, arrival: arrival).filter { h in
            !climbs.contains { ga in h.end >= ga.start && h.start <= ga.start.addingTimeInterval(goAroundCircuit) }
        }
        let slow = slowdowns(seg, cruise: cruiseSpeed(pts), arrival: arrival, excluding: holds)
        return (holds + climbs + slow).sorted { $0.start < $1.start }
    }

    static func summary(_ track: FlightTrack?, flight f: Flight, now: Date) -> TrackPatternSummary {
        guard let pts = track?.points, pts.count >= 3, let last = pts.last else { return .empty }
        let dest = f.divertedTo ?? f.arrival.airport
        guard dest.code != "???", !(dest.lat == 0 && dest.lon == 0) else { return .empty }
        let found = analyze(pts, arrival: dest.coordinate)
        let ongoing = !last.gnd && now.timeIntervalSince(last.t) <= 10 * 60
            && found.contains { $0.kind != .goAround && last.t.timeIntervalSince($0.end) <= 2 * 60 }
        return TrackPatternSummary(patterns: found, ongoing: ongoing)
    }

    /// The landing time with what the track showed added, when the airline's time was last confirmed before the first
    /// pattern began (so it can't include it yet). Nil otherwise.
    static func adjustedLanding(scheduleLanding: Date, scheduleObservedAt: Date?, summary s: TrackPatternSummary) -> Date? {
        guard let first = s.patterns.first, s.addedMinutes > 0 else { return nil }
        if let seen = scheduleObservedAt, seen >= first.start { return nil }
        return scheduleLanding.addingTimeInterval(Double(s.addedMinutes) * 60)
    }

    // MARK: Words

    static func symbol(_ k: TrackPattern.Kind) -> String {
        switch k {
        case .holding: return "arrow.triangle.2.circlepath"
        case .goAround: return "arrow.up.right"
        case .slowdown: return "gauge.with.dots.needle.33percent"
        }
    }

    /// Short words that follow the flight number in an alert title: "holding near JFK".
    static func phrase(_ p: TrackPattern, code: String) -> String {
        switch p.kind {
        case .holding: return String(localized: "holding near \(code)")
        case .goAround: return String(localized: "went around at \(code)")
        case .slowdown: return String(localized: "slowed down near \(code)")
        }
    }

    /// One plain sentence for the card and the alert.
    static func sentence(_ p: TrackPattern, code: String, tz: TimeZone, ongoing: Bool) -> String {
        switch p.kind {
        case .holding:
            return ongoing ? String(localized: "Holding near \(code), \(p.addedMinutes) min so far.")
                           : String(localized: "Held near \(code) for about \(p.addedMinutes) min.")
        case .goAround:
            let t = Fmt.time(p.start, tz: tz)
            return String(localized: "Went around at \(code) at \(t): it climbed away from a low approach. A second approach usually adds 10 to 20 min.")
        case .slowdown:
            let minutes = Int((p.end.timeIntervalSince(p.start) / 60).rounded())
            return String(localized: "Flew well below cruise speed near \(code) for \(minutes) min, about \(p.addedMinutes) min lost.")
        }
    }

    /// An event for a pattern that wasn't in `before`: a go-around first, then holding, then a slow stretch.
    static func event(before: TrackPatternSummary, after: TrackPatternSummary, flight f: Flight, now: Date) -> FlightEvent? {
        let fresh = after.patterns.filter { p in !before.patterns.contains { $0.kind == p.kind && $0.start == p.start } }
        let rank: [TrackPattern.Kind: Int] = [.goAround: 0, .holding: 1, .slowdown: 2]
        guard let top = fresh.min(by: { (rank[$0.kind] ?? 3, $1.start) < (rank[$1.kind] ?? 3, $0.start) }) else { return nil }
        let dest = f.divertedTo ?? f.arrival.airport
        var message = sentence(top, code: dest.code, tz: dest.timeZone, ongoing: after.ongoing && top.kind != .goAround)
        if after.addedMinutes > 0 {
            message += " " + String(localized: "About \(after.addedMinutes) min added to the flight so far.")
        }
        return FlightEvent(date: now, kind: .arrivalPattern, message: message, short: phrase(top, code: dest.code))
    }

    // MARK: Screenshot sample

    /// A made-up approach for screenshots and tests: cruise, descent to a hold 30 km out, two laps of the hold, an approach
    /// down to 400 ft and a go-around. Fixes every 30 seconds, ending at `now`.
    static func demoTrack(arrival a: Coord, now: Date) -> FlightTrack {
        var fixes: [(Coord, Double, Double, Double)] = []   // position, altitude, ground speed, track
        let inboundBearing = 70.0   // the plane comes from the east-north-east of the airport
        var pos = GeoMath.destination(from: a, bearingDeg: inboundBearing, distanceKm: 240)
        func stepToward(_ target: Coord, km: Double) -> Double {
            let h = GeoMath.bearing(pos, target)
            pos = GeoMath.destination(from: pos, bearingDeg: h, distanceKm: km)
            return h
        }
        // Cruise, then descent toward a hold fix 30 km out.
        let fix = GeoMath.destination(from: a, bearingDeg: inboundBearing, distanceKm: 30)
        var alt = 37_000.0, gs = 470.0
        while GeoMath.distanceKm(pos, fix) > 4 {
            let h = stepToward(fix, km: gs * 1.852 / 120)
            fixes.append((pos, alt, gs, h))
            if GeoMath.distanceKm(pos, fix) < 150 { alt = max(12_000, alt - 1_000); gs = max(250, gs - 10) }
        }
        // Two laps of a racetrack: one-minute legs, right turns of 90 degrees every 30 seconds.
        var heading = GeoMath.bearing(pos, a)
        for _ in 0..<2 {
            for step in 0..<8 {
                if step == 2 || step == 3 || step == 6 || step == 7 { heading = (heading + 90).truncatingRemainder(dividingBy: 360) }
                pos = GeoMath.destination(from: pos, bearingDeg: heading, distanceKm: 230 * 1.852 / 120)
                fixes.append((pos, 12_000, 230, heading))
            }
        }
        // Approach down to 400 ft close to the runway.
        while GeoMath.distanceKm(pos, a) > 3 {
            let h = stepToward(a, km: 180 * 1.852 / 120)
            alt = max(400, min(alt, GeoMath.distanceKm(pos, a) * 330))
            fixes.append((pos, alt, 180, h))
        }
        // Go-around: climb away over the runway.
        let runway = GeoMath.bearing(pos, a)
        for (i, climbTo) in [1_200.0, 2_100.0, 3_000.0].enumerated() {
            pos = GeoMath.destination(from: pos, bearingDeg: runway, distanceKm: Double(160 + 20 * i) * 1.852 / 120)
            fixes.append((pos, climbTo, Double(160 + 20 * i), runway))
        }
        var t = FlightTrack()
        let first = now.addingTimeInterval(-30 * Double(fixes.count - 1))
        for (i, f) in fixes.enumerated() {
            t.append(TrackPoint(t: first.addingTimeInterval(30 * Double(i)), lat: f.0.lat, lon: f.0.lon, alt: f.1, gs: f.2,
                                trk: f.3, gnd: false, src: "Demo"))
        }
        return t
    }
}
