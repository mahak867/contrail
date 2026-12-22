import XCTest
@testable import Contrail

final class SkySessionSeriesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)

    private func readings(_ pairs: [(seconds: Double, value: Double)]) -> [(at: Date, value: Double)] {
        pairs.map { (at: now.addingTimeInterval($0.seconds), value: $0.value) }
    }

    /// A series every `every` seconds over `minutes`, ending now, its values from `value(minutesSinceStart)`.
    private func series(minutes: Double, every: Double, _ value: (Double) -> Double) -> [SkySeriesPoint] {
        let count = Int((minutes * 60 / every).rounded())
        let r: [(at: Date, value: Double)] = (0...count).map { k in
            let s = Double(k) * every
            return (at: now.addingTimeInterval(s - minutes * 60), value: value(s / 60))
        }
        return SkySessionSeries.series(r, current: nil, at: now)
    }

    // MARK: The current reading

    func testCurrentReadingEndsTheSeriesAndTheCaption() throws {
        let r = readings([(-60, 11_000), (-30, 11_250)])
        let s = SkySessionSeries.series(r, current: 11_500, at: now)
        XCTAssertEqual(s.map(\.value), [11_000, 11_250, 11_500])
        XCTAssertEqual(s.map(\.id), [0, 1, 2])
        XCTAssertEqual(s.map(\.minutes), [-1, -0.5, 0])
        XCTAssertEqual(s.last?.at, now)
        let caption = try XCTUnwrap(SkySessionSeries.caption(s))
        XCTAssertEqual(caption, SkySeriesCaption(from: 11_000, to: 11_500, over: 60))
        XCTAssertEqual(SkySessionSeries.valueRange(s), 11_000...11_500)
        let axis = try XCTUnwrap(SkySessionSeries.axis(s, minSpan: 600))
        XCTAssertTrue(axis.domain.contains(11_500), "the headline reading is on the chart")
    }

    func testReadingsAtOrAfterTheCurrentOneAreLeftOut() {
        // The log can hold a newer position than the one the sheet shows: the chart still ends on the headline.
        let r = readings([(-30, 11_250), (0, 11_400), (10, 11_450)])
        let s = SkySessionSeries.series(r, current: 11_500, at: now)
        XCTAssertEqual(s.map(\.value), [11_250, 11_500])
        XCTAssertEqual(SkySessionSeries.caption(s)?.to, 11_500)
        XCTAssertEqual(SkySessionSeries.valueRange(s)?.upperBound, 11_500)
    }

    func testReadingsAreSortedAndBadValuesDropped() {
        let r = readings([(-10, 3), (-30, 1), (-20, .nan), (-20, 2)])
        let s = SkySessionSeries.series(r, current: nil, at: now)
        XCTAssertEqual(s.map(\.value), [1, 2, 3])
        XCTAssertEqual(s.last?.minutes, 0, "minutes count back from the newest reading")
        XCTAssertEqual(s.first?.minutes ?? 0, -20.0 / 60, accuracy: 1e-9)
        // A current reading that isn't a number is ignored.
        XCTAssertEqual(SkySessionSeries.series(r, current: .infinity, at: now).map(\.value), [1, 2, 3])
    }

    func testOneReadingAndNone() throws {
        let one = SkySessionSeries.series([], current: 11_500, at: now)
        XCTAssertEqual(one.map(\.value), [11_500])
        XCTAssertNil(SkySessionSeries.caption(one), "one reading draws no line")
        XCTAssertEqual(SkySessionSeries.valueRange(one), 11_500...11_500)
        XCTAssertTrue(SkySessionSeries.phases(one).isEmpty)
        XCTAssertEqual(SkySessionSeries.timeTicks(one), [0])
        XCTAssertEqual(SkySessionSeries.timeDomain(one), -1...0)
        let axis = try XCTUnwrap(SkySessionSeries.axis(one, minSpan: 600))
        XCTAssertEqual(axis.lower, 11_200)
        XCTAssertEqual(axis.upper, 11_800)

        let none = SkySessionSeries.series([], current: nil, at: now)
        XCTAssertTrue(none.isEmpty)
        XCTAssertNil(SkySessionSeries.caption(none))
        XCTAssertNil(SkySessionSeries.valueRange(none))
        XCTAssertNil(SkySessionSeries.axis(none, minSpan: 600))
        XCTAssertNil(SkySessionSeries.nearest(none, toMinutes: 0))
        XCTAssertTrue(SkySessionSeries.phases(none).isEmpty)
        XCTAssertEqual(SkySessionSeries.timeTicks(none), [0])

        // Two readings at the same moment have no time between them.
        let same = SkySessionSeries.series(readings([(0, 5)]), current: nil, at: now) + SkySessionSeries.series(readings([(0, 6)]), current: nil, at: now)
        XCTAssertNil(SkySessionSeries.caption(same))
    }

    // MARK: Axes

    func testNiceSteps() {
        XCTAssertEqual(SkySessionSeries.niceStep(0.7), 1, accuracy: 1e-12)
        XCTAssertEqual(SkySessionSeries.niceStep(1.3), 2, accuracy: 1e-12)
        XCTAssertEqual(SkySessionSeries.niceStep(2.2), 2.5, accuracy: 1e-12)
        XCTAssertEqual(SkySessionSeries.niceStep(3), 5, accuracy: 1e-12)
        XCTAssertEqual(SkySessionSeries.niceStep(7), 10, accuracy: 1e-12)
        XCTAssertEqual(SkySessionSeries.niceStep(3_833), 5_000, accuracy: 1e-9)
        XCTAssertEqual(SkySessionSeries.niceStep(0), 1)
        XCTAssertEqual(SkySessionSeries.niceStep(.nan), 1)
    }

    func testValueAxisCoversEveryReadingOnRoundTicks() throws {
        let climb = SkySessionSeries.series(readings([(-540, 0), (-300, 5_000)]), current: 11_500, at: now)
        let alt = try XCTUnwrap(SkySessionSeries.axis(climb, minSpan: 600))
        XCTAssertEqual(alt.ticks, [0, 5_000, 10_000, 15_000])
        XCTAssertEqual(alt.domain, 0...15_000)

        let speeds = SkySessionSeries.series(readings([(-540, 161), (-300, 277)]), current: 310, at: now)
        let kt = try XCTUnwrap(SkySessionSeries.axis(speeds, minSpan: 30))
        XCTAssertEqual(kt.ticks, [150, 200, 250, 300, 350])
    }

    func testFlatValueAxisIsCentredAndNeverBelowTheFloor() throws {
        let level = SkySessionSeries.series(readings([(-60, 35_000), (-30, 35_000)]), current: 35_000, at: now)
        let axis = try XCTUnwrap(SkySessionSeries.axis(level, minSpan: 600))
        XCTAssertEqual(axis.ticks, [34_600, 34_800, 35_000, 35_200, 35_400])

        let low = SkySessionSeries.series(readings([(-60, 100)]), current: 200, at: now)
        let floored = try XCTUnwrap(SkySessionSeries.axis(low, minSpan: 600))
        XCTAssertEqual(floored.ticks, [0, 200, 400, 600])
        let unfloored = try XCTUnwrap(SkySessionSeries.axis(low, minSpan: 600, floor: nil))
        XCTAssertLessThan(unfloored.lower, 0)
    }

    func testTimeTicksEndNowOnRoundMinutes() {
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 9, every: 10) { $0 }), [-9, -6, -3, 0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 12, every: 10) { $0 }), [-10, -5, 0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 30, every: 10) { $0 }), [-30, -20, -10, 0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 4, every: 10) { $0 }), [-4, -2, 0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 1.5, every: 5) { $0 }), [-1, 0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 0.5, every: 5) { $0 }), [0])
        XCTAssertEqual(SkySessionSeries.timeTicks(series(minutes: 200, every: 60) { $0 }), [-180, -120, -60, 0])
        XCTAssertEqual(SkySessionSeries.timeDomain(series(minutes: 9, every: 10) { $0 }), -9...0)
    }

    func testTimeTicksAreEvenAndThreeOrFourOnceTheSessionIsAFewMinutesLong() {
        for minutes in [3.0, 5, 7, 9, 12, 18, 25, 45, 90] {
            let ticks = SkySessionSeries.timeTicks(series(minutes: minutes, every: 15) { $0 })
            XCTAssertEqual(ticks.last, 0, "ends now (\(minutes)m)")
            XCTAssertTrue((3...4).contains(ticks.count), "\(ticks) over \(minutes)m")
            let steps = zip(ticks.dropFirst(), ticks).map { $0 - $1 }
            XCTAssertEqual(Set(steps).count, 1, "evenly spaced: \(ticks)")
            XCTAssertGreaterThanOrEqual(ticks.first ?? 0, -minutes - 1e-9, "inside the axis")
        }
    }

    func testEndTickLabelsStayInsideThePlot() {
        let domain: ClosedRange<Double> = -9...0
        XCTAssertEqual(SkySessionSeries.tickEdge(0, domain: domain), .trailing)
        XCTAssertEqual(SkySessionSeries.tickEdge(-9, domain: domain), .leading)
        XCTAssertEqual(SkySessionSeries.tickEdge(-6, domain: domain), .center)
        XCTAssertEqual(SkySessionSeries.tickEdge(-3, domain: domain), .center)
        XCTAssertEqual(SkySessionSeries.tickEdge(-10, domain: -12...0), .center)
        XCTAssertEqual(SkySessionSeries.tickEdge(0, domain: 0...0), .trailing)
    }

    func testOnlyWideStretchesCarryTheirName() {
        let bands = [
            SkyPhaseBand(id: 0, trend: .climbing, startMinutes: -9, endMinutes: -6),
            SkyPhaseBand(id: 1, trend: .level, startMinutes: -6, endMinutes: -5),
            SkyPhaseBand(id: 2, trend: .climbing, startMinutes: -5, endMinutes: 0),
        ]
        XCTAssertEqual(SkySessionSeries.labelledBands(bands, domain: -9...0).map(\.id), [0, 2])
        XCTAssertTrue(SkySessionSeries.labelledBands(bands, domain: 0...0).isEmpty)
    }

    // MARK: Phases

    func testClimbLevelAndDescentAreSplitIntoStretches() {
        // 2,000 ft a minute for three minutes, level for three, then down 1,500 ft a minute for four.
        let s = series(minutes: 10, every: 10) { m -> Double in
            if m <= 3 { return 2_000 * m }
            if m <= 6 { return 6_000 }
            return 6_000 - 1_500 * (m - 6)
        }
        let bands = SkySessionSeries.phases(s)
        XCTAssertEqual(bands.map(\.trend), [.climbing, .level, .descending])
        XCTAssertEqual(bands.map(\.id), [0, 1, 2])
        XCTAssertEqual(bands.first?.startMinutes, -10)
        XCTAssertEqual(bands.last?.endMinutes, 0)
        XCTAssertEqual(bands[0].endMinutes, -7, accuracy: 0.5)
        XCTAssertEqual(bands[1].endMinutes, -4, accuracy: 0.5)
        // Each stretch starts where the one before ends.
        XCTAssertEqual(bands[1].startMinutes, bands[0].endMinutes)
        XCTAssertEqual(bands[2].startMinutes, bands[1].endMinutes)
        XCTAssertEqual(SkySessionSeries.trendsSeen(bands), [.climbing, .level, .descending])
    }

    func testAltitudeStepsDontBreakALevelStretch() {
        // adsb.fi reports height in 25 ft steps: flicking between two steps is still level flight.
        var k = 0
        let s = series(minutes: 5, every: 5) { _ -> Double in
            k += 1
            return k % 2 == 0 ? 35_025 : 35_000
        }
        let bands = SkySessionSeries.phases(s)
        XCTAssertEqual(bands.map(\.trend), [.level])
        XCTAssertEqual(bands.first?.startMinutes, -5)
        XCTAssertEqual(bands.first?.endMinutes, 0)
    }

    func testTwoReadingsMakeOneStretch() {
        let up = SkySessionSeries.series(readings([(-60, 0)]), current: 1_000, at: now)
        XCTAssertEqual(SkySessionSeries.phases(up).map(\.trend), [.climbing])
        let flat = SkySessionSeries.series(readings([(-60, 0)]), current: 100, at: now)
        XCTAssertEqual(SkySessionSeries.phases(flat).map(\.trend), [.level])
        let down = SkySessionSeries.series(readings([(-60, 5_000)]), current: 4_000, at: now)
        XCTAssertEqual(SkySessionSeries.phases(down).map(\.trend), [.descending])
    }

    // MARK: Scrubbing

    func testNearestReadingToAFinger() {
        let s = SkySessionSeries.series(readings([(-120, 1), (-60, 2)]), current: 3, at: now)
        XCTAssertEqual(SkySessionSeries.nearest(s, toMinutes: -1.4)?.value, 2)
        XCTAssertEqual(SkySessionSeries.nearest(s, toMinutes: -0.2)?.value, 3)
        XCTAssertEqual(SkySessionSeries.nearest(s, toMinutes: -1.5)?.value, 1, "a tie goes to the older reading")
        XCTAssertEqual(SkySessionSeries.nearest(s, toMinutes: 4)?.value, 3, "past the end is the newest")
        XCTAssertEqual(SkySessionSeries.nearest(s, toMinutes: -100)?.value, 1, "before the start is the oldest")
        XCTAssertNil(SkySessionSeries.nearest(s, toMinutes: .nan))
    }

    // MARK: Screenshot sample

    func testSampleClimbEndsOnTheHeadline() throws {
        let p = try XCTUnwrap(SkySample.planes(now: now).first { $0.callsign == "VLA12" })
        let flight = try XCTUnwrap(SkyDetailSample.flights(now: now).first)
        let log = SkyDetailSample.history(for: p, flight: flight, now: now)
        XCTAssertTrue(log.allSatisfy { $0.at < p.reportedAt }, "the plane's own reading comes last")

        let alt = SkySessionSeries.series(SkySessionSeries.altitudes(log), current: p.altitudeFt, at: p.reportedAt)
        let altCaption = try XCTUnwrap(SkySessionSeries.caption(alt))
        XCTAssertEqual(altCaption.to, 11_500)
        XCTAssertEqual(SkySessionSeries.valueRange(alt)?.upperBound, 11_500)
        XCTAssertEqual(SkySessionSeries.phases(alt).map(\.trend), [.climbing, .level, .climbing])

        let speed = SkySessionSeries.series(SkySessionSeries.speeds(log), current: p.groundSpeedKt, at: p.reportedAt)
        let speedCaption = try XCTUnwrap(SkySessionSeries.caption(speed))
        XCTAssertEqual(speedCaption.to, 310)
        XCTAssertEqual(SkySessionSeries.valueRange(speed)?.upperBound ?? 0, 310, accuracy: 1)
        XCTAssertLessThan(speedCaption.from, speedCaption.to, "faster as it climbs")
    }
}
