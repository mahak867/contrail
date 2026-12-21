import XCTest
@testable import Contrail

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: lat, lon: lon, tz: "UTC")
}

private let lhr = airport("LHR", 51.4700, -0.4543)
private let ams = airport("AMS", 52.3086, 4.7639)
private let rtm = airport("RTM", 51.9569, 4.4372)

private func leg(dep: Date, hours: Double = 1.25) -> Flight {
    var f = Flight(number: "HY 12", airlineName: "Test", airlineIATA: "HY",
                   departure: FlightEndpoint(airport: lhr, scheduled: dep),
                   arrival: FlightEndpoint(airport: ams, scheduled: dep.addingTimeInterval(hours * 3600)))
    f.source = .live
    return f
}

/// A London Heathrow to Amsterdam track as Contrail stores it (thinned, about one fix a minute, as polled): taxi out,
/// a roll down 27L, the climb out, cruise over the North Sea, the descent, touchdown on 18R and the taxi in.
/// Times are seconds after `t0`.
private func recordedLHRtoAMS(_ t0: Date) -> [TrackPoint] {
    let rows: [(Double, Double, Double, Double?, Double, Bool)] = [
        // seconds, lat, lon, altitude ft, ground speed kt, on ground
        (0, 51.4712, -0.4410, nil, 14, true),      // taxiing
        (65, 51.4775, -0.4335, nil, 9, true),
        (130, 51.4775, -0.4330, nil, 72, true),    // rolling, past 60 kt
        (162, 51.4776, -0.4790, 900, 168, false),  // first fix in the air
        (225, 51.4801, -0.5480, 3_400, 205, false),
        (290, 51.5120, -0.5610, 6_100, 248, false),
        (600, 51.6830, 0.1210, 18_500, 380, false),
        (1_200, 51.9010, 1.9200, 33_000, 455, false),
        (1_800, 52.0420, 3.2500, 28_000, 430, false),
        (2_400, 52.1720, 4.2300, 9_000, 290, false),
        (2_940, 52.2950, 4.6820, 1_600, 165, false),
        (3_005, 52.3110, 4.7610, nil, 128, true),  // touchdown, within 5 km of AMS
        (3_070, 52.3060, 4.7660, nil, 22, true),
        (3_400, 52.3080, 4.7640, nil, 0, true),    // at the gate
    ]
    return rows.map { TrackPoint(t: t0.addingTimeInterval($0.0), lat: $0.1, lon: $0.2, alt: $0.3, gs: $0.4, trk: 90, gnd: $0.5, src: "adsb.fi") }
}

final class ADSBMilestonesTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_766_230_000)

    // MARK: Takeoff and landing

    func testRecordedFlightGivesTakeoffAndLanding() throws {
        let pts = recordedLHRtoAMS(t0)
        let off = try XCTUnwrap(ADSBMilestones.takeoff(in: pts, departure: lhr.coordinate))
        XCTAssertEqual(off.time, t0.addingTimeInterval(162))
        XCTAssertEqual(off.bracket, 32)
        let down = try XCTUnwrap(ADSBMilestones.landing(in: pts, airports: [ams], after: off.time))
        XCTAssertEqual(down.time, t0.addingTimeInterval(3_005))
        XCTAssertEqual(down.bracket, 65)
        XCTAssertEqual(down.airportCode, "AMS")

        let obs = ADSBMilestones.observe(FlightTrack(points: pts), flight: leg(dep: t0))
        XCTAssertEqual(obs.takeoff, off)
        XCTAssertEqual(obs.landing, down)
        XCTAssertFalse(obs.isEmpty)
    }

    func testNoTakeoffWhenTheRollFellBetweenFixesUnlessThePlaneIsClearlyFlying() {
        var pts = recordedLHRtoAMS(t0)
        pts.remove(at: 2)   // the 72 kt roll fix
        let off = ADSBMilestones.takeoff(in: pts, departure: lhr.coordinate)
        XCTAssertEqual(off?.time, t0.addingTimeInterval(162), "168 kt and still airborne on the next fix")

        // A single airborne flicker while taxiing at 20 kt isn't a takeoff.
        let taxi = [
            TrackPoint(t: t0, lat: 51.4712, lon: -0.4410, gs: 14, gnd: true),
            TrackPoint(t: t0.addingTimeInterval(40), lat: 51.4720, lon: -0.4400, alt: 75, gs: 20, gnd: false),
            TrackPoint(t: t0.addingTimeInterval(80), lat: 51.4730, lon: -0.4390, gs: 18, gnd: true),
        ]
        XCTAssertNil(ADSBMilestones.takeoff(in: taxi, departure: lhr.coordinate))
    }

    func testTakeoffTooLongAfterTheLastGroundFixIsNotShown() {
        let pts = [
            TrackPoint(t: t0, lat: 51.4775, lon: -0.4330, gs: 90, gnd: true),
            TrackPoint(t: t0.addingTimeInterval(900), lat: 51.68, lon: 0.12, alt: 18_000, gs: 380, gnd: false),
        ]
        XCTAssertNil(ADSBMilestones.takeoff(in: pts, departure: lhr.coordinate))
    }

    func testAGroundFlagGlitchAtCruiseIsNeitherTakeoffNorLanding() {
        let pts = [
            TrackPoint(t: t0, lat: 51.90, lon: 1.90, alt: 33_000, gs: 455, gnd: false),
            TrackPoint(t: t0.addingTimeInterval(60), lat: 51.93, lon: 2.10, gs: 455, gnd: true),
            TrackPoint(t: t0.addingTimeInterval(120), lat: 51.96, lon: 2.30, alt: 33_000, gs: 455, gnd: false),
            TrackPoint(t: t0.addingTimeInterval(180), lat: 51.99, lon: 2.50, alt: 33_000, gs: 455, gnd: false),
        ]
        XCTAssertNil(ADSBMilestones.takeoff(in: pts, departure: lhr.coordinate))
        XCTAssertNil(ADSBMilestones.landing(in: pts, airports: [ams]))
    }

    func testLandingAtTheDiversionAirportAndAfterALongGap() throws {
        let diverted = [
            TrackPoint(t: t0, lat: 51.90, lon: 4.20, alt: 2_000, gs: 170, gnd: false),
            TrackPoint(t: t0.addingTimeInterval(70), lat: 51.9560, lon: 4.4400, gs: 120, gnd: true),
        ]
        let down = try XCTUnwrap(ADSBMilestones.landing(in: diverted, airports: [ams, rtm]))
        XCTAssertEqual(down.airportCode, "RTM")
        XCTAssertNil(ADSBMilestones.landing(in: diverted, airports: [ams]))
        XCTAssertNil(ADSBMilestones.landing(in: diverted, airports: [airport("???", 0, 0)]))

        // Out of coverage for 40 minutes, then seen at the gate: landed, but when isn't known.
        let gap = [
            TrackPoint(t: t0, lat: 52.17, lon: 4.23, alt: 9_000, gs: 290, gnd: false),
            TrackPoint(t: t0.addingTimeInterval(2_400), lat: 52.3080, lon: 4.7640, gs: 0, gnd: true),
        ]
        XCTAssertNil(ADSBMilestones.landing(in: gap, airports: [ams]))
    }

    func testTrackThatStartsInTheAirHasALandingOnly() {
        let pts = Array(recordedLHRtoAMS(t0).dropFirst(4))
        let obs = ADSBMilestones.observe(FlightTrack(points: pts), flight: leg(dep: t0))
        XCTAssertNil(obs.takeoff)
        XCTAssertEqual(obs.landing?.time, t0.addingTimeInterval(3_005))
        XCTAssertEqual(ADSBMilestones.observe(nil, flight: leg(dep: t0)), .empty)
    }

    // MARK: Filling runway times without overriding the airline

    func testADSBFillsMissingRunwayTimesButNeverReplacesTheAirlines() throws {
        let obs = ADSBMilestones.observe(FlightTrack(points: recordedLHRtoAMS(t0)), flight: leg(dep: t0))
        var f = leg(dep: t0)
        XCTAssertTrue(FlightReconciler.applyADSB(obs, to: &f))
        XCTAssertEqual(f.departure.runway, t0.addingTimeInterval(162))
        XCTAssertEqual(f.arrival.runway, t0.addingTimeInterval(3_005))
        XCTAssertTrue(FlightReconciler.runwayIsADSB(f.departure, observed: obs.takeoff))

        var airline = leg(dep: t0)
        let reported = t0.addingTimeInterval(240)
        airline.departure.runway = reported
        FlightReconciler.applyADSB(obs, to: &airline)
        XCTAssertEqual(airline.departure.runway, reported)
        XCTAssertFalse(FlightReconciler.runwayIsADSB(airline.departure, observed: obs.takeoff))

        // When the airline reports its own time later, the merge takes it over ours.
        var fresh = f
        fresh.departure.runway = reported
        let merged = FlightReconciler.merge(old: f, new: fresh, now: t0.addingTimeInterval(4_000))
        XCTAssertEqual(merged.departure.runway, reported)
        // And a refresh that has no runway time keeps the ADS-B one.
        var silent = f
        silent.departure.runway = nil
        silent.arrival.runway = nil
        let kept = FlightReconciler.merge(old: f, new: silent, now: t0.addingTimeInterval(4_000))
        XCTAssertEqual(kept.departure.runway, t0.addingTimeInterval(162))
        XCTAssertEqual(kept.arrival.runway, t0.addingTimeInterval(3_005))
    }

    func testALandingElsewhereOrAVagueTimeIsNotFilledIn() {
        var f = leg(dep: t0)
        let elsewhere = ADSBObservation(takeoff: nil, landing: ADSBMilestone(time: t0, bracket: 30, coord: rtm.coordinate, airportCode: "RTM"))
        XCTAssertFalse(FlightReconciler.applyADSB(elsewhere, to: &f))
        let vague = ADSBObservation(takeoff: ADSBMilestone(time: t0, bracket: 400, coord: lhr.coordinate, airportCode: nil), landing: nil)
        XCTAssertFalse(FlightReconciler.applyADSB(vague, to: &f))
        XCTAssertNil(f.departure.runway)
        XCTAssertNil(f.arrival.runway)
    }

    // MARK: Independent arrival estimate

    func testEstimateIsDistanceOverGroundSpeedPlusApproach() throws {
        let dest = Coord(lat: 0, lon: 0)
        let start = GeoMath.destination(from: dest, bearingDeg: 270, distanceKm: 833.4)
        let p = LivePosition(lat: start.lat, lon: start.lon, altitudeFt: 36_000, groundSpeedKt: 450, onGround: false,
                             reportedAt: t0, source: "adsb.fi")
        let est = try XCTUnwrap(ADSBMilestones.arrivalEstimate(from: p, to: dest))
        // 833.4 km at 450 kt (833.4 km/h) is one hour, plus 10 minutes to slow down for the approach.
        XCTAssertEqual(est.landing.timeIntervalSince(t0), 3_600 + 600, accuracy: 5)
        XCTAssertEqual(est.remainingKm, 833.4, accuracy: 0.5)
        XCTAssertEqual(est.fixTime, t0)
        XCTAssertEqual(est.source, "adsb.fi")
    }

    func testApproachAllowanceShrinksNearTheEndAndAtLowSpeed() {
        XCTAssertEqual(ADSBMilestones.approachAllowance(remainingKm: 500, groundSpeedKt: 450), 600)
        XCTAssertEqual(ADSBMilestones.approachAllowance(remainingKm: 90, groundSpeedKt: 450), 300, accuracy: 1e-9)
        XCTAssertEqual(ADSBMilestones.approachAllowance(remainingKm: 90, groundSpeedKt: 200), 0)
    }

    func testNoEstimateOnTheGroundWhenSlowOrOverTheAirport() {
        let dest = ams.coordinate
        func fix(_ c: Coord, gs: Double?, ground: Bool = false) -> LivePosition {
            LivePosition(lat: c.lat, lon: c.lon, groundSpeedKt: gs, onGround: ground, reportedAt: t0, source: "adsb.fi")
        }
        let away = lhr.coordinate
        XCTAssertNil(ADSBMilestones.arrivalEstimate(from: fix(away, gs: 120, ground: true), to: dest))
        XCTAssertNil(ADSBMilestones.arrivalEstimate(from: fix(away, gs: 80), to: dest))
        XCTAssertNil(ADSBMilestones.arrivalEstimate(from: fix(away, gs: nil), to: dest))
        XCTAssertNil(ADSBMilestones.arrivalEstimate(from: fix(dest, gs: 150), to: dest))
        XCTAssertNotNil(ADSBMilestones.arrivalEstimate(from: fix(away, gs: 300), to: dest))
    }

    // MARK: Sources disagree

    func testDisagreementOverTenMinutesSaysWhichIsNewer() throws {
        let est = ADSBArrivalEstimate(landing: t0.addingTimeInterval(14 * 60), fixTime: t0, remainingKm: 300, groundSpeedKt: 420, source: "adsb.fi")
        let d = try XCTUnwrap(ADSBMilestones.disagreement(est, scheduleLanding: t0, scheduleObservedAt: t0.addingTimeInterval(-600)))
        XCTAssertEqual(d.minutes, 14)
        XCTAssertEqual(d.newer, .adsb)
        let schedNewer = try XCTUnwrap(ADSBMilestones.disagreement(est, scheduleLanding: t0, scheduleObservedAt: t0.addingTimeInterval(60)))
        XCTAssertEqual(schedNewer.newer, .schedule)
        let early = try XCTUnwrap(ADSBMilestones.disagreement(est, scheduleLanding: t0.addingTimeInterval(40 * 60), scheduleObservedAt: nil))
        XCTAssertEqual(early.minutes, -26)
        XCTAssertEqual(early.newer, .adsb)
        XCTAssertNil(ADSBMilestones.disagreement(est, scheduleLanding: t0.addingTimeInterval(4 * 60), scheduleObservedAt: nil), "exactly 10 min is not flagged")
        XCTAssertNil(ADSBMilestones.disagreement(est, scheduleLanding: t0.addingTimeInterval(14 * 60), scheduleObservedAt: nil))
    }

    func testFlightInTheAirIsComparedWithTheScheduleFeedsLandingTime() throws {
        let now = t0.addingTimeInterval(1_800)
        var f = leg(dep: t0)
        f.departure.runway = t0.addingTimeInterval(162)
        f.setStamp(.arrTime, source: "AeroDataBox", at: t0.addingTimeInterval(600), changed: false)
        // Over the North Sea, 1 h after the fix still to go at 150 kt: far later than the schedule's landing.
        let start = GeoMath.destination(from: ams.coordinate, bearingDeg: 250, distanceKm: 150 * 1.852)
        f.position = LivePosition(lat: start.lat, lon: start.lon, altitudeFt: 9_000, groundSpeedKt: 150, onGround: false,
                                  reportedAt: now.addingTimeInterval(-30), source: "adsb.fi")
        let d = try XCTUnwrap(ADSBMilestones.disagreement(f, now: now))
        XCTAssertEqual(d.scheduleLanding, FlightClock.landing(f))
        XCTAssertEqual(d.newer, .adsb)
        XCTAssertGreaterThan(d.minutes, 10)
        XCTAssertTrue(d.text(tz: TimeZone(identifier: "UTC")!).contains("Sources disagree"))

        // A fix older than 30 minutes, a diversion or a landed flight give no estimate to compare.
        var old = f
        old.position?.reportedAt = now.addingTimeInterval(-31 * 60)
        XCTAssertNil(ADSBMilestones.disagreement(old, now: now))
        var diverted = f
        diverted.divertedTo = rtm
        XCTAssertNil(ADSBMilestones.disagreement(diverted, now: now))
        var landed = f
        landed.arrival.actual = now
        XCTAssertNil(ADSBMilestones.arrivalEstimate(landed, now: now))
    }
}
