import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: lat, lon: lon, tz: "UTC")
}

private let SIN = airport("SIN", 1.3644, 103.9915)
private let SYD = airport("SYD", -33.9399, 151.1753)
private let t0 = Date(timeIntervalSince1970: 1_790_000_000)

private func flight(dep: Date = t0, hours: Double = 7.5, number: String = "CB 907") -> Flight {
    Flight(number: number, airlineName: "Test", airlineIATA: "CB",
           departure: FlightEndpoint(airport: SIN, scheduled: dep),
           arrival: FlightEndpoint(airport: SYD, scheduled: dep.addingTimeInterval(hours * 3600)))
}

/// Four fixes a minute apart: on the ground, then climbing, with one airborne fix that has no altitude.
private func shortTrack() -> [TrackPoint] {
    [
        TrackPoint(t: t0, lat: 0, lon: 0, alt: nil, gs: 120, trk: 350, gnd: true),
        TrackPoint(t: t0.addingTimeInterval(60), lat: 0, lon: 0.1, alt: 2_000, gs: 180, trk: 10, gnd: false),
        TrackPoint(t: t0.addingTimeInterval(120), lat: 0, lon: 0.2, alt: nil, gs: 220, trk: 10, gnd: false),
        TrackPoint(t: t0.addingTimeInterval(180), lat: 0, lon: 0.3, alt: 8_000, gs: nil, trk: nil, gnd: false),
    ]
}

final class FlightReplayTests: XCTestCase {

    // MARK: Interpolation

    func testFilledAltitudesUseZeroOnTheGroundAndBorrowWhenMissing() {
        XCTAssertEqual(FlightReplay.filledAltitudes(shortTrack()), [0, 2_000, 2_000, 8_000])
        // A first airborne fix with no height borrows the next known one.
        let pts = [TrackPoint(t: t0, lat: 0, lon: 0, alt: nil, gnd: false),
                   TrackPoint(t: t0.addingTimeInterval(60), lat: 0, lon: 0, alt: 5_000, gnd: false)]
        XCTAssertEqual(FlightReplay.filledAltitudes(pts), [5_000, 5_000])
    }

    func testIndexBeforeFindsTheFixAtOrBeforeATime() {
        let pts = shortTrack()
        XCTAssertEqual(FlightReplay.index(before: t0.addingTimeInterval(-10), in: pts), 0)
        XCTAssertEqual(FlightReplay.index(before: t0, in: pts), 0)
        XCTAssertEqual(FlightReplay.index(before: t0.addingTimeInterval(59), in: pts), 0)
        XCTAssertEqual(FlightReplay.index(before: t0.addingTimeInterval(60), in: pts), 1)
        XCTAssertEqual(FlightReplay.index(before: t0.addingTimeInterval(150), in: pts), 2)
        XCTAssertEqual(FlightReplay.index(before: t0.addingTimeInterval(999), in: pts), 3)
    }

    func testFrameInterpolatesBetweenFixes() throws {
        let pts = shortTrack()
        let f = try XCTUnwrap(FlightReplay.frame(pts, at: t0.addingTimeInterval(30)))
        XCTAssertEqual(f.altitudeFt, 1_000, accuracy: 0.1)
        XCTAssertEqual(f.groundSpeedKt ?? 0, 150, accuracy: 0.1)
        XCTAssertEqual(f.coord.lon, 0.05, accuracy: 0.001)
        XCTAssertEqual(f.elapsed, 30, accuracy: 0.001)
        XCTAssertEqual(f.fraction, 30.0 / 180, accuracy: 0.0001)
        // 350 to 10 turns the short way, through north.
        XCTAssertEqual(f.headingDeg, 0, accuracy: 0.001)
        // On the ground until halfway to the first airborne fix.
        XCTAssertTrue(try XCTUnwrap(FlightReplay.frame(pts, at: t0.addingTimeInterval(20))).onGround)
        XCTAssertFalse(f.onGround)
    }

    func testFrameKeepsTheKnownSpeedAndUsesTheBearingWithoutTracks() throws {
        let pts = shortTrack()
        let f = try XCTUnwrap(FlightReplay.frame(pts, at: t0.addingTimeInterval(150)))
        XCTAssertEqual(f.groundSpeedKt ?? 0, 220, accuracy: 0.1)
        XCTAssertEqual(f.altitudeFt, 5_000, accuracy: 0.1)
        // No track on the last fix: the heading is the bearing between the two fixes (due east).
        XCTAssertEqual(f.headingDeg, 90, accuracy: 0.5)
    }

    func testFrameClampsToTheRecording() throws {
        let pts = shortTrack()
        let before = try XCTUnwrap(FlightReplay.frame(pts, at: t0.addingTimeInterval(-600)))
        XCTAssertEqual(before.time, t0)
        XCTAssertEqual(before.fraction, 0)
        let after = try XCTUnwrap(FlightReplay.frame(pts, elapsed: 10_000))
        XCTAssertEqual(after.fraction, 1)
        XCTAssertEqual(after.altitudeFt, 8_000)
        XCTAssertNil(FlightReplay.frame([], elapsed: 0))
    }

    // MARK: Profile and path

    func testProfileIsThinnedAndKeepsBothEnds() {
        let track = FlightReplay.demoTrack(for: flight())
        let pts = track.points
        XCTAssertGreaterThan(pts.count, 300)
        let p = FlightReplay.profile(pts, limit: 100)
        XCTAssertLessThanOrEqual(p.count, 100)
        XCTAssertEqual(p.first?.elapsed, 0)
        XCTAssertEqual(p.last?.elapsed ?? 0, FlightReplay.span(pts), accuracy: 0.001)
        XCTAssertEqual(p.first?.altitudeFt, 0)
        XCTAssertEqual(p.map(\.id), p.map(\.id).sorted())
        XCTAssertEqual(FlightReplay.thinnedIndexes(count: 3, limit: 10), [0, 1, 2])
        XCTAssertEqual(FlightReplay.thinnedIndexes(count: 0, limit: 10), [])
        XCTAssertEqual(FlightReplay.thinnedIndexes(count: 11, limit: 3), [0, 5, 10])
    }

    func testSplitEndsTheFlownLineAtThePlane() throws {
        let pts = shortTrack()
        let mid = try XCTUnwrap(FlightReplay.frame(pts, at: t0.addingTimeInterval(90)))
        let parts = FlightReplay.split(pts, at: mid)
        XCTAssertEqual(parts.flown.count, 3)
        XCTAssertEqual(parts.flown.last, mid.coord)
        XCTAssertEqual(parts.ahead.first, mid.coord)
        XCTAssertEqual(parts.ahead.count, 3)
        let start = try XCTUnwrap(FlightReplay.frame(pts, elapsed: 0))
        XCTAssertEqual(FlightReplay.split(pts, at: start).flown, [start.coord])
        XCTAssertEqual(FlightReplay.split(pts, at: start).ahead.count, 4)
    }

    // MARK: Markers and summary

    func testDemoTrackHasTakeoffClimbCruiseDescentAndLanding() {
        let f = flight()
        let track = FlightReplay.demoTrack(for: f)
        XCTAssertTrue(FlightReplay.isReplayable(track))
        let obs = ADSBMilestones.observe(track, flight: f)
        XCTAssertNotNil(obs.takeoff)
        XCTAssertEqual(obs.landing?.airportCode, "SYD")
        let markers = FlightReplay.markers(track.points, flight: f)
        XCTAssertEqual(markers.map(\.kind), [.takeoff, .topOfClimb, .topOfDescent, .landing])
        XCTAssertEqual(markers.map(\.elapsed), markers.map(\.elapsed).sorted())
        XCTAssertEqual(markers.first?.minutes ?? 0, (markers.first?.elapsed ?? 0) / 60, accuracy: 0.0001)
    }

    func testNoClimbMarkersWithoutACruise() {
        // A short hop under 10,000 ft has takeoff and landing at most, no top of climb or descent.
        XCTAssertTrue(FlightReplay.markers(shortTrack(), flight: nil).allSatisfy { $0.kind != .topOfClimb && $0.kind != .topOfDescent })
        XCTAssertEqual(FlightReplay.markers([], flight: nil), [])
    }

    func testSummary() {
        let pts = shortTrack()
        let s = FlightReplay.summary(pts)
        XCTAssertEqual(s.duration, 180)
        XCTAssertEqual(s.maxAltitudeFt, 8_000)
        XCTAssertEqual(s.maxGroundSpeedKt, 220)
        // 0.3 degrees of longitude on the equator is about 33 km.
        XCTAssertEqual(s.distanceKm, 33.4, accuracy: 0.5)
    }

    func testReplayableNeedsTwoFixesAndTwoMinutes() {
        XCTAssertFalse(FlightReplay.isReplayable(nil))
        XCTAssertFalse(FlightReplay.isReplayable(FlightTrack(points: [shortTrack()[0]])))
        XCTAssertFalse(FlightReplay.isReplayable(FlightTrack(points: Array(shortTrack().prefix(2)))))
        XCTAssertTrue(FlightReplay.isReplayable(FlightTrack(points: shortTrack())))
    }

    func testReplayableFlightsAreOwnDepartedFlightsWithTracksNewestFirst() {
        let old = flight(dep: t0.addingTimeInterval(-40 * 3600), number: "CB 1")
        let recent = flight(dep: t0.addingTimeInterval(-12 * 3600), number: "CB 2")
        var friend = flight(dep: t0.addingTimeInterval(-12 * 3600), number: "CB 3")
        friend.friendName = "Sam"
        let future = flight(dep: t0.addingTimeInterval(5 * 3600), number: "CB 4")
        let untracked = flight(dep: t0.addingTimeInterval(-20 * 3600), number: "CB 5")
        let track = FlightTrack(points: shortTrack())
        let tracks = [old.id: track, recent.id: track, friend.id: track, future.id: track]
        let list = FlightReplay.replayableFlights([old, friend, future, untracked, recent], tracks: tracks, now: t0)
        XCTAssertEqual(list.map(\.number), ["CB 2", "CB 1"])
    }

    // MARK: Playback

    func testPlaybackAdvancesAndStopsAtTheEnd() {
        XCTAssertEqual(FlightReplay.playbackTick(reduceMotion: false), 0.1)
        XCTAssertEqual(FlightReplay.playbackTick(reduceMotion: true), 1)
        let span: TimeInterval = 3_000
        let step = FlightReplay.advance(0, span: span, tick: 1, playback: 30)
        XCTAssertEqual(step.elapsed, 100, accuracy: 0.001)
        XCTAssertFalse(step.finished)
        let end = FlightReplay.advance(2_950, span: span, tick: 1, playback: 30)
        XCTAssertEqual(end.elapsed, span)
        XCTAssertTrue(end.finished)
        XCTAssertTrue(FlightReplay.advance(0, span: 0, tick: 1).finished)
        // Play from the end starts again from the beginning; from the middle it carries on.
        XCTAssertEqual(FlightReplay.playStart(span, span: span), 0)
        XCTAssertEqual(FlightReplay.playStart(1_200, span: span), 1_200)
    }

    // MARK: Words

    func testReplayTextSaysWhereTheReplayIs() throws {
        let f = flight()
        let track = FlightReplay.demoTrack(for: f)
        let markers = FlightReplay.markers(track.points, flight: f)
        let takeoff = try XCTUnwrap(markers.first { $0.kind == .takeoff })
        let frame = try XCTUnwrap(FlightReplay.frame(track.points, elapsed: takeoff.elapsed + 3_600))
        XCTAssertEqual(ReplayText.elapsed(frame, takeoff: takeoff), "1h 00m after takeoff")
        let atTakeoff = try XCTUnwrap(FlightReplay.frame(track.points, elapsed: takeoff.elapsed))
        XCTAssertEqual(ReplayText.elapsed(atTakeoff, takeoff: takeoff), "At takeoff")
        XCTAssertEqual(ReplayText.altitude(0), "On the ground")
        XCTAssertEqual(ReplayText.speed(nil), "Not reported")
        XCTAssertTrue(ReplayText.spoken(frame, tz: TimeZone(identifier: "UTC")!).contains("percent of the recording"))
        XCTAssertTrue(ReplayText.summary(FlightReplay.summary(track.points)).hasPrefix("Recorded for"))
    }

    func testPhaseFollowsTheMilestones() {
        let m = [ReplayMarker(kind: .takeoff, elapsed: 600), ReplayMarker(kind: .topOfClimb, elapsed: 1800),
                 ReplayMarker(kind: .topOfDescent, elapsed: 9000), ReplayMarker(kind: .landing, elapsed: 10800)]
        XCTAssertEqual(ReplayPhase.at(100, markers: m), .beforeTakeoff)
        XCTAssertEqual(ReplayPhase.at(900, markers: m), .climbing)
        XCTAssertEqual(ReplayPhase.at(5000, markers: m), .cruising)
        XCTAssertEqual(ReplayPhase.at(9500, markers: m), .descending)
        XCTAssertEqual(ReplayPhase.at(10800, markers: m), .landed)
        // A recording that starts in the air has no takeoff: cruising until the descent.
        XCTAssertEqual(ReplayPhase.at(0, markers: []), .cruising)
        XCTAssertEqual(ReplayPhase.at(0, markers: [ReplayMarker(kind: .topOfDescent, elapsed: 0)]), .descending)
    }

    func testAxisStepKeepsAboutFiveLabels() {
        XCTAssertEqual(FlightReplay.axisStepMinutes(span: 50 * 60), 15)
        XCTAssertEqual(FlightReplay.axisStepMinutes(span: 2 * 3600), 30)
        XCTAssertEqual(FlightReplay.axisStepMinutes(span: 4.5 * 3600), 60)
        XCTAssertEqual(FlightReplay.axisStepMinutes(span: 8 * 3600), 120)
        XCTAssertEqual(FlightReplay.axisStepMinutes(span: 30 * 3600), 360)
    }

    func testReadoutSplitsTheUnitFromTheNumber() {
        XCTAssertEqual(ReplayText.altitudeParts(35_020).unit, "ft")
        XCTAssertNil(ReplayText.altitudeParts(10).unit)
        let s = ReplayText.speedParts(495)
        XCTAssertEqual(s.value, "495"); XCTAssertEqual(s.unit, "kt"); XCTAssertEqual(s.secondary, "917 km/h")
        XCTAssertNil(ReplayText.speedParts(nil).unit)
    }

    func testPinsGetNewIdsForEachGenerationAndStayApartOnARoundTrip() {
        let first = ReplayPin.pins(SIN, SYD, generation: 0)
        let again = ReplayPin.pins(SIN, SYD, generation: 1)
        XCTAssertEqual(first.map(\.code), ["SIN", "SYD"])
        XCTAssertEqual(first.map(\.coord), [SIN.coordinate, SYD.coordinate])
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: Set(again.map(\.id))))
        let roundTrip = ReplayPin.pins(SIN, SIN, generation: 0)
        XCTAssertEqual(Set(roundTrip.map(\.id)).count, 2)
    }
}
