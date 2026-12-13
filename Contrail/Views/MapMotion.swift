import Foundation
import SwiftUI

/// Pure helpers for moving the plane marker smoothly.
enum MapMotion {
    /// Signed shortest turn from one compass heading to another, in -180...180 (350 -> 10 is +20, not -340).
    static func shortestDelta(from a: Double, to b: Double) -> Double {
        var d = (b - a).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 } else if d < -180 { d += 360 }
        return d
    }

    /// Moves `a` towards `b` along the shortest arc; the result is a heading in 0..<360.
    static func blendHeading(_ a: Double, toward b: Double, fraction: Double) -> Double {
        var h = (a + shortestDelta(from: a, to: b) * min(max(fraction, 0), 1)).truncatingRemainder(dividingBy: 360)
        if h < 0 { h += 360 }
        return h
    }

    /// Ease-out (cubic): fast at first, settling gently.
    static func easeOut(_ k: Double) -> Double { 1 - pow(1 - min(max(k, 0), 1), 3) }
}

/// Turns the raw position stream into what is drawn.
///
/// A real fix (or the dead-reckoning that follows it) can land somewhere other than where the marker was heading.
/// Instead of teleporting, the on-screen error is carried forward and fades out over `blendSeconds` (ease-out).
/// Heading chases the target along the shortest angle. Pure value logic over time, so it is safe to call from a view body:
/// repeated calls with the same `t` return the same answer.
final class PlaneSmoother {
    static let blendSeconds: TimeInterval = 2.5
    /// Heading catches up with a time constant of about 0.6 s.
    private static let headingTau: TimeInterval = 0.6

    private var lastT: Date?
    private var lastRaw: Coord?
    private var shownCoord: Coord?
    private var shownHeading = 0.0
    private var off = (lat: 0.0, lon: 0.0)
    private var offStart = Date.distantPast
    private var cached: (coord: Coord, heading: Double)?

    func reset() { lastT = nil; lastRaw = nil; shownCoord = nil; off = (0, 0); cached = nil }

    func shown(raw: Coord, heading: Double, at t: Date) -> (coord: Coord, heading: Double) {
        if let lt = lastT, t == lt, let c = cached { return c }
        guard let lt = lastT, let lr = lastRaw, let sc = shownCoord, t > lt else {
            lastT = t; lastRaw = raw; shownCoord = raw; shownHeading = heading; off = (0, 0)
            cached = (raw, heading)
            return (raw, heading)
        }
        let dt = t.timeIntervalSince(lt)
        // No airliner covers more than 0.4 km/s, so anything beyond this slack is a correction, not motion.
        if GeoMath.distanceKm(lr, raw) > 1.0 + 0.4 * dt {
            var dLon = sc.lon - raw.lon
            if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
            off = (sc.lat - raw.lat, dLon)
            offStart = t
            // A jump of thousands of km (e.g. first real fix after a schedule estimate) is not worth gliding across.
            if abs(off.lat) > 20 || abs(off.lon) > 20 { off = (0, 0) }
        }
        let k = t.timeIntervalSince(offStart) / Self.blendSeconds
        let remain = k >= 1 ? 0 : 1 - MapMotion.easeOut(k)
        var lon = raw.lon + off.lon * remain
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        let coord = Coord(lat: raw.lat + off.lat * remain, lon: lon)
        shownHeading = MapMotion.blendHeading(shownHeading, toward: heading, fraction: 1 - exp(-dt / Self.headingTau))
        lastT = t; lastRaw = raw; shownCoord = coord
        cached = (coord, shownHeading)
        return (coord, shownHeading)
    }
}

/// SwiftUI has no type-erased TimelineSchedule, so this one switches between a 15 Hz animation cadence
/// (smooth plane motion) and a plain periodic tick.
struct PlaneTimelineSchedule: TimelineSchedule {
    var smooth: Bool
    var period: TimeInterval

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        if smooth {
            var it = AnimationTimelineSchedule(minimumInterval: 1.0 / 15.0).entries(from: startDate, mode: mode).makeIterator()
            return AnyIterator { it.next() }
        }
        var next = startDate
        let step = max(period, 0.1)
        return AnyIterator {
            defer { next = next.addingTimeInterval(step) }
            return next
        }
    }
}

/// Cadence for the "Next up" countdown. It only shows seconds when the milestone is under 24 hours away ("2d 05h"
/// otherwise), so beyond that it redraws once a minute instead of every second, switching to seconds exactly when
/// the 24-hour mark passes. In the low-frequency mode (Always-On display, dimmed Lock Screen) it is once a minute.
struct CountdownSchedule: TimelineSchedule {
    var target: Date?

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnyIterator<Date> {
        var next = startDate
        let low = mode == .lowFrequency
        let target = target
        return AnyIterator {
            defer { next = next.addingTimeInterval(Self.interval(at: next, target: target, lowFrequency: low)) }
            return next
        }
    }

    /// Seconds until the next redraw after `date`.
    static func interval(at date: Date, target: Date?, lowFrequency: Bool) -> TimeInterval {
        if lowFrequency { return 60 }
        // No milestone (arrived, cancelled): only the status line moves, by the minute.
        guard let target else { return 30 }
        let left = target.timeIntervalSince(date)
        let day: TimeInterval = 24 * 3600
        // Past the milestone, the card moves on to the next one, which is minutes away: keep the second hand.
        guard left > day else { return 1 }
        return min(60, max(1, left - day))
    }
}
