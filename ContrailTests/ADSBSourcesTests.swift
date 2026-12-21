import XCTest
@testable import Contrail

/// An adsb.fi /v2/hex answer as the API returns it (ADSBexchange v2 format, "now" in milliseconds), recorded for a
/// Ryanair 737 over the southern North Sea and trimmed to the fields Contrail reads plus a few it ignores.
private let adsbFiAnswer = #"""
{"ac":[{"hex":"4ca7b5","type":"adsb_icao","flight":"RYR12AB ","r":"EI-DCL","t":"B738","alt_baro":34000,"alt_geom":34650,
"gs":452.3,"ias":272,"tas":464,"mach":0.788,"track":87.1,"true_heading":85.4,"baro_rate":-64,"geom_rate":-32,"squawk":"2263",
"emergency":"none","category":"A3","nav_qnh":1013.6,"lat":51.912354,"lon":1.204414,"nic":8,"rc":186,"seen_pos":1.4,
"version":2,"nac_p":9,"sil":3,"gva":2,"sda":2,"mlat":[],"tisb":[],"messages":11536,"seen":0.3,"rssi":-21.4}],
"msg":"No error","now":1766233200000,"total":1,"ctime":1766233200123,"ptime":2}
"""#

/// The same aircraft at the gate after landing: on the ground, current position missing, last one kept in "lastPosition".
private let groundAnswerWithLastPosition = #"""
{"ac":[{"hex":"~4ca7b5","flight":"RYR12AB ","alt_baro":"ground","gs":0,"squawk":"2000","seen":2.1,
"lastPosition":{"lat":52.309,"lon":4.762,"nic":8,"rc":186,"seen_pos":95.0}}],"now":1766236800,"total":1}
"""#

private func json(_ s: String) -> Any { try! JSONSerialization.jsonObject(with: Data(s.utf8)) }

private func airport(_ code: String, _ lat: Double, _ lon: Double) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: lat, lon: lon, tz: "UTC")
}

private func flight(dep: Date, hours: Double = 1.25, hex: String? = "4ca7b5", friend: String? = nil) -> Flight {
    var f = Flight(number: "FR 12", airlineName: "Test", airlineIATA: "FR",
                   departure: FlightEndpoint(airport: airport("LHR", 51.4700, -0.4543), scheduled: dep),
                   arrival: FlightEndpoint(airport: airport("AMS", 52.3086, 4.7639), scheduled: dep.addingTimeInterval(hours * 3600)))
    f.aircraft = AircraftInfo(registration: "EI-DCL", icao24: hex)
    f.friendName = friend
    return f
}

private func point(_ t: Date, gnd: Bool = false, gs: Double? = 450, sqk: String? = nil) -> TrackPoint {
    TrackPoint(t: t, lat: 52, lon: 2, alt: gnd ? nil : 30_000, gs: gs, trk: 90, gnd: gnd, sqk: sqk, src: "adsb.fi")
}

final class ADSBSourcesTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_233_200)

    // MARK: Parsing

    func testReadsAnAdsbFiAnswer() throws {
        let fix = try XCTUnwrap(ADSBParser.fix(from: json(adsbFiAnswer), hex: "4CA7B5", source: "adsb.fi", received: .distantPast))
        let p = fix.position
        XCTAssertEqual(p.lat, 51.912354, accuracy: 1e-9)
        XCTAssertEqual(p.lon, 1.204414, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(p.altitudeFt), 34_000)
        XCTAssertEqual(try XCTUnwrap(p.groundSpeedKt), 452.3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(p.trackDeg), 87.1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(p.verticalRateFpm), -64)
        XCTAssertFalse(p.onGround)
        XCTAssertEqual(p.source, "adsb.fi")
        XCTAssertEqual(fix.squawk, "2263")
        // "now" is in milliseconds, and the fix is seen_pos seconds older than the answer.
        XCTAssertEqual(p.reportedAt.timeIntervalSince1970, 1_766_233_200 - 1.4, accuracy: 0.001)
    }

    func testGroundAnswerUsesLastPositionAndSecondsClock() throws {
        let fix = try XCTUnwrap(ADSBParser.fix(from: json(groundAnswerWithLastPosition), hex: "4ca7b5", source: "adsb.lol", received: .distantPast))
        XCTAssertTrue(fix.position.onGround)
        XCTAssertNil(fix.position.altitudeFt)
        XCTAssertEqual(fix.position.lat, 52.309, accuracy: 1e-9)
        XCTAssertEqual(fix.position.reportedAt.timeIntervalSince1970, 1_766_236_800 - 95, accuracy: 0.001)
        XCTAssertEqual(fix.squawk, "2000")
    }

    func testNoFixForAnotherAircraftAnEmptyAnswerOrAnOldPosition() {
        XCTAssertNil(ADSBParser.fix(from: json(adsbFiAnswer), hex: "abcdef", source: "adsb.fi", received: now))
        XCTAssertNil(ADSBParser.fix(from: json(#"{"ac":[],"msg":"No error","now":1766233200000,"total":0}"#), hex: "4ca7b5", source: "adsb.fi", received: now))
        XCTAssertNil(ADSBParser.fix(from: json("[]"), hex: "4ca7b5", source: "adsb.fi", received: now))
        let old = #"{"ac":[{"hex":"4ca7b5","alt_baro":30000,"lat":51.9,"lon":1.2,"seen_pos":4000}],"now":1766233200000}"#
        XCTAssertNil(ADSBParser.fix(from: json(old), hex: "4ca7b5", source: "adsb.fi", received: now))
        let noPosition = #"{"ac":[{"hex":"4ca7b5","alt_baro":30000,"seen":1}],"now":1766233200000}"#
        XCTAssertNil(ADSBParser.fix(from: json(noPosition), hex: "4ca7b5", source: "adsb.fi", received: now))
    }

    func testMissingClockFallsBackToReceiptTime() throws {
        let s = #"{"ac":[{"hex":"4ca7b5","alt_baro":12000,"lat":51.9,"lon":1.2,"seen_pos":3}]}"#
        let fix = try XCTUnwrap(ADSBParser.fix(from: json(s), hex: "4ca7b5", source: "adsb.fi", received: now))
        XCTAssertEqual(fix.position.reportedAt, now.addingTimeInterval(-3))
    }

    func testFreshestKeepsTheNewestAndPrefersTheFirstOnATie() {
        func fix(_ age: TimeInterval, _ src: String) -> ADSBFix {
            ADSBFix(position: LivePosition(lat: 0, lon: 0, onGround: false, reportedAt: now.addingTimeInterval(-age), source: src), squawk: nil)
        }
        XCTAssertNil(ADSBParser.freshest([]))
        XCTAssertEqual(ADSBParser.freshest([fix(90, "adsb.fi"), fix(20, "OpenSky ADS-B")])?.position.source, "OpenSky ADS-B")
        XCTAssertEqual(ADSBParser.freshest([fix(20, "adsb.fi"), fix(20, "adsb.lol")])?.position.source, "adsb.fi")
        XCTAssertTrue(ADSBParser.isFreshEnough(fix(30, "adsb.fi"), now: now))
        XCTAssertFalse(ADSBParser.isFreshEnough(fix(120, "adsb.fi"), now: now))
    }

    // MARK: Networks and settings

    func testNetworksAreAskedInOrderAsSwitchedOn() {
        XCTAssertEqual(ADSBNetwork.order(adsbFi: true, adsbLol: false, openSky: true), [.adsbFi, .openSky])
        XCTAssertEqual(ADSBNetwork.order(adsbFi: true, adsbLol: true, openSky: true), [.adsbFi, .adsbLol, .openSky])
        XCTAssertEqual(ADSBNetwork.order(adsbFi: false, adsbLol: false, openSky: false), [])
        XCTAssertEqual(ADSBNetwork.adsbFi.url(hex: "4CA7B5")?.absoluteString, "https://opendata.adsb.fi/api/v2/hex/4ca7b5")
        XCTAssertEqual(ADSBNetwork.adsbLol.url(hex: "4ca7b5")?.absoluteString, "https://api.adsb.lol/v2/hex/4ca7b5")
        XCTAssertNil(ADSBNetwork.adsbFi.url(hex: "4ca7"))
        XCTAssertNil(ADSBNetwork.openSky.url(hex: "4ca7b5"))
        XCTAssertTrue(ADSBNetwork.isADSB("adsb.fi"))
        XCTAssertFalse(ADSBNetwork.isADSB("AeroDataBox"))
        XCTAssertEqual(ADSBNetwork.adsbFi.homepage.absoluteString, "https://adsb.fi")
    }

    func testAdsbFiIsOnAndAdsbLolOffByDefaultAlsoForOlderSettings() {
        let s = AppSettings()
        XCTAssertTrue(s.useADSBFi)
        XCTAssertFalse(s.useADSBLol)
        XCTAssertEqual(s.liveNetworks, [.adsbFi, .openSky])
        XCTAssertTrue(s.usesLivePositions)
        let old = AppSettings.decode(stored: Data(#"{"useOpenSky":false}"#.utf8))
        XCTAssertEqual(old.liveNetworks, [.adsbFi])
        var none = AppSettings()
        none.useADSBFi = false
        none.useOpenSky = false
        XCTAssertFalse(none.usesLivePositions)
    }

    func testSpacerWaitsForTheNextFreeSlot() {
        XCTAssertEqual(ADSBRequestSpacer.wait(slot: nil, now: now), 0)
        XCTAssertEqual(ADSBRequestSpacer.wait(slot: now.addingTimeInterval(0.6), now: now), 0.6, accuracy: 1e-3)
        XCTAssertEqual(ADSBRequestSpacer.wait(slot: now.addingTimeInterval(-5), now: now), 0)
        XCTAssertGreaterThanOrEqual(ADSBNetwork.adsbFi.minSpacing, 1)
    }

    func testPollsFromJustBeforeDepartureUntilTheLandingIsSeen() {
        let dep = now.addingTimeInterval(3600)
        let f = flight(dep: dep)
        XCTAssertFalse(LivePositions.shouldPoll(f, now: dep.addingTimeInterval(-20 * 60), landingSeen: false))
        XCTAssertTrue(LivePositions.shouldPoll(f, now: dep.addingTimeInterval(-10 * 60), landingSeen: false))
        XCTAssertTrue(LivePositions.shouldPoll(f, now: dep.addingTimeInterval(80 * 60), landingSeen: false))
        XCTAssertFalse(LivePositions.shouldPoll(f, now: dep.addingTimeInterval(80 * 60), landingSeen: true))
        XCTAssertFalse(LivePositions.shouldPoll(f, now: f.arrival.scheduled.addingTimeInterval(61 * 60), landingSeen: false))
        XCTAssertFalse(LivePositions.shouldPoll(flight(dep: dep, hex: nil), now: dep, landingSeen: false))
        var cancelled = f
        cancelled.phase = .cancelled
        XCTAssertFalse(LivePositions.shouldPoll(cancelled, now: dep, landingSeen: false))
        // A schedule feed that still shows the old time doesn't hide a delayed flight's landing.
        var late = f
        late.arrival.revised = f.arrival.scheduled.addingTimeInterval(90 * 60)
        XCTAssertTrue(LivePositions.shouldPoll(late, now: f.arrival.scheduled.addingTimeInterval(120 * 60), landingSeen: false))
    }

    // MARK: Track

    func testTrackIsThinnedToAboutOnePointEvery30Seconds() {
        var t = FlightTrack()
        for s in stride(from: 0.0, through: 180, by: 10) { t.append(point(now.addingTimeInterval(s))) }
        XCTAssertEqual(t.points.map { $0.t.timeIntervalSince(now) }, [0, 30, 60, 90, 120, 150, 180])
        XCTAssertEqual(t.updatedAt, now.addingTimeInterval(180))
        // An older or repeated fix is ignored.
        XCTAssertFalse(t.append(point(now.addingTimeInterval(100))))
        XCTAssertFalse(t.append(point(now.addingTimeInterval(180))))
    }

    func testTrackKeepsGroundChangesSquawkChangesAndTheTakeoffRoll() {
        var t = FlightTrack()
        t.append(point(now, gnd: true, gs: 12))
        XCTAssertTrue(t.append(point(now.addingTimeInterval(8), gnd: true, gs: 75)), "roll reaches 60 kt")
        XCTAssertFalse(t.append(point(now.addingTimeInterval(14), gnd: true, gs: 110)), "still rolling, nothing new")
        XCTAssertTrue(t.append(point(now.addingTimeInterval(20), gnd: false, gs: 160)), "lifted off")
        XCTAssertTrue(t.append(point(now.addingTimeInterval(25), gnd: false, gs: 170, sqk: "7700")), "squawk changed")
        XCTAssertEqual(t.points.count, 4)
    }

    func testDecimateKeepsEndsAndTransitions() {
        var pts: [TrackPoint] = []
        for i in 0..<11 { pts.append(point(now.addingTimeInterval(Double(i) * 60), gnd: i == 0 || i == 10)) }
        let out = FlightTrack.decimate(pts)
        XCTAssertEqual(out.first, pts.first)
        XCTAssertEqual(out.last, pts.last)
        XCTAssertTrue(out.contains(pts[1]), "first airborne fix stays")
        XCTAssertTrue(out.contains(pts[9]), "last airborne fix stays")
        XCTAssertLessThan(out.count, pts.count)
    }

    func testDrawableIsCappedAndKeepsTheEnds() {
        var pts: [TrackPoint] = []
        for i in 0..<1_000 { pts.append(TrackPoint(t: now.addingTimeInterval(Double(i) * 30), lat: Double(i) / 100, lon: 0)) }
        let t = FlightTrack(points: pts)
        let d = t.drawable(limit: 100)
        XCTAssertEqual(d.count, 100)
        XCTAssertEqual(d.first, pts.first?.coord)
        XCTAssertEqual(d.last, pts.last?.coord)
        XCTAssertEqual(FlightTrack(points: Array(pts.prefix(5))).drawable(limit: 100).count, 5)
    }

    func testTrackSurvivesTheStoreFormat() throws {
        var t = FlightTrack()
        t.append(point(now, gnd: true, gs: 80, sqk: "1000"))
        t.append(point(now.addingTimeInterval(40)))
        let id = UUID()
        let data = try SharedStore.encoder.encode([id: t])
        let back = try SharedStore.decoder.decode([UUID: FlightTrack].self, from: data)
        XCTAssertEqual(back[id], t)
    }

    func testRetentionKeepsPassportFlightsAndDropsOthersAfter30Days() {
        let mine = flight(dep: now.addingTimeInterval(-90 * 86_400))
        let friend = flight(dep: now.addingTimeInterval(-40 * 86_400), friend: "Sam")
        var cancelled = flight(dep: now.addingTimeInterval(-40 * 86_400))
        cancelled.phase = .cancelled
        let oldTrack = FlightTrack(points: [point(now.addingTimeInterval(-35 * 86_400))])
        let recent = FlightTrack(points: [point(now.addingTimeInterval(-10 * 86_400))])
        XCTAssertTrue(TrackRetention.keeps(oldTrack, flight: mine, now: now))
        XCTAssertFalse(TrackRetention.keeps(oldTrack, flight: friend, now: now))
        XCTAssertFalse(TrackRetention.keeps(oldTrack, flight: cancelled, now: now))
        XCTAssertFalse(TrackRetention.keeps(oldTrack, flight: nil, now: now), "deleted flight")
        XCTAssertTrue(TrackRetention.keeps(recent, flight: friend, now: now))
        let gone = UUID()
        let kept = TrackRetention.prune([mine.id: oldTrack, friend.id: oldTrack, gone: recent], flights: [mine, friend], now: now)
        XCTAssertEqual(Set(kept.keys), [mine.id, gone])
    }

    func testDemoTrackHasATakeoffAndEndsAtThePlane() throws {
        var f = flight(dep: now.addingTimeInterval(-3 * 3600), hours: 7)
        f.source = .demo
        let t = DemoTrack.track(for: f, now: now)
        XCTAssertGreaterThan(t.points.count, 100)
        let end = try XCTUnwrap(t.points.last?.coord)
        XCTAssertLessThan(GeoMath.distanceKm(end, FlightClock.position(f, at: now).coord), 1)
        let off = try XCTUnwrap(ADSBMilestones.observe(t, flight: f).takeoff)
        XCTAssertEqual(off.time, FlightClock.takeoff(f))
    }
}
