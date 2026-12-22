import Foundation

// The height and speed charts in the plane details: the readings seen this session with the plane's current reading
// last, so each chart ends on the number its headline shows; the value range and the ticks on both axes; the stretches
// where the plane climbed, held its height or descended, shaded behind the line; and the reading nearest a finger
// dragged across a chart. Everything here is pure, so it is unit-tested.

/// One reading on a session chart.
struct SkySeriesPoint: Hashable, Identifiable {
    /// Its place in the series, oldest first.
    var id: Int
    var at: Date
    /// Minutes before the newest reading: 0 for the newest, negative before it.
    var minutes: Double
    var value: Double
}

/// A stretch of the session where the plane climbed, held its height or descended, in chart minutes.
struct SkyPhaseBand: Hashable, Identifiable {
    var id: Int
    var trend: SkyTrend
    var startMinutes: Double
    var endMinutes: Double
}

/// A chart's value axis: the range it draws and the values it labels.
struct SkyChartAxis: Equatable {
    var lower: Double
    var upper: Double
    var ticks: [Double]

    var domain: ClosedRange<Double> { lower...upper }
}

/// What a chart's caption says: the first and last readings and the time between them.
struct SkySeriesCaption: Equatable {
    var from: Double
    var to: Double
    var over: TimeInterval
}

enum SkySessionSeries {
    /// The climb, level and descent stretches read the height change over about this long, so the 25 ft steps
    /// adsb.fi reports in don't flicker between level and climbing.
    static let phaseWindow: TimeInterval = 60
    /// Steps between ticks on the time axis, in whole minutes; the smallest that keeps to `maxTimeTicks` is used.
    static let timeSteps: [Double] = [1, 2, 3, 5, 10, 15, 20, 30, 60, 120]
    static let maxTimeTicks = 4
    /// About this many labelled values on the value axis.
    static let valueTicks = 4

    // MARK: Readings

    static func altitudes(_ log: [SkyLogPoint]) -> [(at: Date, value: Double)] {
        log.compactMap { p in p.altitudeFt.map { (at: p.at, value: $0) } }
    }

    static func speeds(_ log: [SkyLogPoint]) -> [(at: Date, value: Double)] {
        log.compactMap { p in p.speedKt.map { (at: p.at, value: $0) } }
    }

    /// The readings oldest first, ending with the plane's current reading when there is one. Readings taken at or
    /// after the current one are left out, so the last point is always the number the headline shows (the log can
    /// hold a newer position than the one the sheet was opened with).
    static func series(_ readings: [(at: Date, value: Double)], current: Double?, at: Date) -> [SkySeriesPoint] {
        var kept: [(at: Date, value: Double)] = readings.filter { $0.value.isFinite }
        kept.sort { $0.at < $1.at }
        if let current, current.isFinite {
            kept = kept.filter { $0.at < at }
            kept.append((at: at, value: current))
        }
        guard let end = kept.last?.at else { return [] }
        var out: [SkySeriesPoint] = []
        out.reserveCapacity(kept.count)
        for i in kept.indices {
            let minutes: Double = kept[i].at.timeIntervalSince(end) / 60
            out.append(SkySeriesPoint(id: i, at: kept[i].at, minutes: minutes, value: kept[i].value))
        }
        return out
    }

    // MARK: Range and caption

    /// The lowest and highest reading; nil without readings.
    static func valueRange(_ s: [SkySeriesPoint]) -> ClosedRange<Double>? {
        guard let lo = s.map(\.value).min(), let hi = s.map(\.value).max() else { return nil }
        return lo...hi
    }

    /// The first and last readings and the time between them; nil with fewer than two readings or no time between.
    static func caption(_ s: [SkySeriesPoint]) -> SkySeriesCaption? {
        guard s.count >= 2, let first = s.first, let last = s.last else { return nil }
        let over: TimeInterval = last.at.timeIntervalSince(first.at)
        guard over > 0 else { return nil }
        return SkySeriesCaption(from: first.value, to: last.value, over: over)
    }

    // MARK: Axes

    /// 1, 2, 2.5 or 5 times a power of ten, the smallest at least `rough`.
    static func niceStep(_ rough: Double) -> Double {
        guard rough.isFinite, rough > 0 else { return 1 }
        let power: Double = pow(10, floor(log10(rough)))
        let f: Double = rough / power
        let nice: Double
        if f <= 1 { nice = 1 } else if f <= 2 { nice = 2 } else if f <= 2.5 { nice = 2.5 } else if f <= 5 { nice = 5 } else { nice = 10 }
        return nice * power
    }

    /// The value axis: every reading inside it, at least `minSpan` tall (a plane holding its height draws a flat line
    /// through the middle, not noise blown up), never below `floor`, with ends and ticks on round values.
    static func axis(_ s: [SkySeriesPoint], minSpan: Double, floor: Double? = 0) -> SkyChartAxis? {
        guard let r = valueRange(s) else { return nil }
        var lo: Double = r.lowerBound
        var hi: Double = r.upperBound
        if hi - lo < minSpan {
            let mid: Double = (lo + hi) / 2
            lo = mid - minSpan / 2
            hi = mid + minSpan / 2
        }
        if let floor, lo < floor {
            hi += floor - lo
            lo = floor
        }
        let step: Double = niceStep((hi - lo) / Double(valueTicks - 1))
        let lower: Double = (lo / step).rounded(.down) * step
        var upper: Double = (hi / step).rounded(.up) * step
        if upper <= lower { upper = lower + step }
        var ticks: [Double] = []
        var v: Double = lower
        while v <= upper + step / 1_000 {
            ticks.append(v)
            v += step
        }
        return SkyChartAxis(lower: lower, upper: upper, ticks: ticks)
    }

    /// The time axis in minutes, from the oldest reading to the newest (0); a minute wide at least.
    static func timeDomain(_ s: [SkySeriesPoint]) -> ClosedRange<Double> {
        let start: Double = min(-1, s.first?.minutes ?? -1)
        return start...0
    }

    /// Ticks on the time axis, in minutes before the newest reading, oldest first and always ending at 0 ("now"):
    /// evenly spaced on whole minutes, as many as fit up to `maxTimeTicks` (three or four once the session is a few
    /// minutes long).
    static func timeTicks(_ s: [SkySeriesPoint]) -> [Double] {
        let span: Double = -(s.first?.minutes ?? 0)
        guard span.isFinite, span >= 1 else { return [0] }
        let most = Double(maxTimeTicks - 1)
        var step: Double = (span / most / 60).rounded(.up) * 60
        if let fits = timeSteps.first(where: { (span / $0).rounded(.down) <= most }) { step = fits }
        var out: [Double] = []
        var m: Double = 0
        while m >= -span - 1e-9 {
            out.append(m)
            m -= step
        }
        return out.reversed()
    }

    /// Which way a time tick's label hangs from its tick, so the ones at either end of the axis stay inside the plot.
    enum TickEdge: Equatable {
        case leading, center, trailing
    }

    /// Labels within `margin` (a share of the axis) of an end are pinned to that end; the rest sit centred.
    static func tickEdge(_ minutes: Double, domain: ClosedRange<Double>, margin: Double = 0.12) -> TickEdge {
        let width: Double = domain.upperBound - domain.lowerBound
        guard width > 0 else { return .trailing }
        if domain.upperBound - minutes <= width * margin { return .trailing }
        if minutes - domain.lowerBound <= width * margin { return .leading }
        return .center
    }

    // MARK: Phases

    /// The stretches of an altitude series where the plane climbed, held its height or descended, oldest first. Each
    /// step between readings is judged by the height change over about `window` around it, against the same
    /// level band as the details headline (`SkyPlaneInfo.levelBandFpm`); neighbouring steps that agree are joined.
    static func phases(_ s: [SkySeriesPoint], window: TimeInterval = SkySessionSeries.phaseWindow) -> [SkyPhaseBand] {
        guard s.count >= 2 else { return [] }
        let half: Double = window / 120
        var bands: [SkyPhaseBand] = []
        for i in 0..<(s.count - 1) {
            let a = s[i], b = s[i + 1]
            guard b.minutes > a.minutes else { continue }
            let mid: Double = (a.minutes + b.minutes) / 2
            var lo = i
            while lo > 0 && s[lo].minutes > mid - half { lo -= 1 }
            var hi = i + 1
            while hi < s.count - 1 && s[hi].minutes < mid + half { hi += 1 }
            let dt: Double = s[hi].minutes - s[lo].minutes
            guard dt > 0 else { continue }
            let fpm: Double = (s[hi].value - s[lo].value) / dt
            let trend: SkyTrend = SkyPlaneInfo.trend(verticalRateFpm: fpm) ?? .level
            if let last = bands.last, last.trend == trend, last.endMinutes >= a.minutes {
                bands[bands.count - 1].endMinutes = b.minutes
            } else {
                bands.append(SkyPhaseBand(id: bands.count, trend: trend, startMinutes: a.minutes, endMinutes: b.minutes))
            }
        }
        return bands
    }

    /// The stretches wide enough to carry their name along the top of the chart: at least `minShare` of the time axis.
    static func labelledBands(_ bands: [SkyPhaseBand], domain: ClosedRange<Double>, minShare: Double = 0.22) -> [SkyPhaseBand] {
        let width: Double = domain.upperBound - domain.lowerBound
        guard width > 0 else { return [] }
        return bands.filter { ($0.endMinutes - $0.startMinutes) / width >= minShare }
    }

    /// Room added over the value axis' top when stretch names are written along the top, as a share of its height.
    static let bandLabelHeadroom = 0.16

    /// Each kind of stretch once, in the order first seen.
    static func trendsSeen(_ bands: [SkyPhaseBand]) -> [SkyTrend] {
        var out: [SkyTrend] = []
        for b in bands where !out.contains(b.trend) { out.append(b.trend) }
        return out
    }

    // MARK: Scrubbing

    /// The reading nearest `minutes` on the time axis; the older one on a tie, nil without readings.
    static func nearest(_ s: [SkySeriesPoint], toMinutes minutes: Double) -> SkySeriesPoint? {
        guard minutes.isFinite else { return nil }
        var best: SkySeriesPoint?
        var bestGap = Double.infinity
        for p in s {
            let gap: Double = abs(p.minutes - minutes)
            if gap < bestGap {
                best = p
                bestGap = gap
            }
        }
        return best
    }
}
