import XCTest
@testable import Contrail

private func airport(_ code: String, country: String = "IN", lat: Double = 0, lon: Double = 0) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: country, lat: lat, lon: lon, tz: "UTC")
}

private let BLR = airport("BLR"), DEL = airport("DEL"), BOM = airport("BOM")
private let FRA = airport("FRA", country: "Germany", lat: 50.03, lon: 8.57)
private let CDG = airport("CDG", country: "France", lat: 49.01, lon: 2.55)
private let start = Date(timeIntervalSince1970: 1_780_000_000)

private func flight(_ number: String, from: AirportRef, to: AirportRef, departs: Date, minutes: Double = 120) -> Flight {
    Flight(number: number, airlineName: "Cobalt Air", airlineIATA: "CB",
           departure: FlightEndpoint(airport: from, scheduled: departs),
           arrival: FlightEndpoint(airport: to, scheduled: departs.addingTimeInterval(minutes * 60)))
}

/// Two domestic legs through Delhi (minimum connection 60 min) with `layover` minutes between them.
private func legs(layover: Double) -> (Flight, Flight) {
    var a = flight("CB 1", from: BLR, to: DEL, departs: start, minutes: 150)
    var b = flight("CB 2", from: DEL, to: BOM, departs: a.arrival.scheduled.addingTimeInterval(layover * 60))
    a.arrival.gate = "C18"
    b.departure.gate = "M11"
    return (a, b)
}

final class WatchPayloadTests: XCTestCase {
    // MARK: Connection

    func testConnectionUsesTheUsualWalkUntilTheGatesAreMeasured() throws {
        let (a, b) = legs(layover: 70)
        let plans = ConnectionAnalyzer.plans(for: [a, b], citizenship: "")
        let info = WatchPayload.info(flights: [a, b], plans: plans)
        let c = try XCTUnwrap(info[a.id.uuidString]?.connection)
        XCTAssertNil(info[b.id.uuidString], "the last flight has no connection and no rights")
        XCTAssertEqual(c.nextNumber, "CB 2")
        XCTAssertEqual(c.nextGate, "M11")
        // Leave the aircraft 10 + walk 10 + boarding closes 15 = 35 of 70 minutes.
        XCTAssertEqual(c.marginMinutes, 35)
        XCTAssertEqual(c.risk, .normal)
        XCTAssertEqual(c.walkMinutes, 10)
        XCTAssertFalse(c.walkMeasured)
    }

    func testMeasuredLongWalkMakesTheConnectionTight() throws {
        let (a, b) = legs(layover: 60)
        let plans = ConnectionAnalyzer.plans(for: [a, b], citizenship: "")
        let gate = Coord(lat: 28.5562, lon: 77.1)
        let far = Coord(lat: 28.5562, lon: 77.1 + 3_000 / (111_320 * cos(28.5562 * .pi / 180)))
        let walk = GateWalk.estimate(from: gate, to: far, terminalChange: false)
        let c = try XCTUnwrap(WatchPayload.info(flights: [a, b], plans: plans, walks: [b.id: walk])[a.id.uuidString]?.connection)
        XCTAssertTrue(c.walkMeasured)
        XCTAssertTrue(c.likelyTrain)
        XCTAssertEqual(c.walkMinutes, walk.minutes)
        XCTAssertEqual(c.marginMinutes, 60 - (10 + walk.minutes + 15))
        XCTAssertEqual(c.risk, .tight)
        XCTAssertTrue(c.risk.needsAttention)
    }

    func testRiskyWhenShorterThanTheMinimumConnection() throws {
        let (a, b) = legs(layover: 50)
        let c = try XCTUnwrap(WatchPayload.info(flights: [a, b], plans: ConnectionAnalyzer.plans(for: [a, b], citizenship: ""))[a.id.uuidString]?.connection)
        XCTAssertEqual(c.risk, .risky)
    }

    func testWalkKeyChangesWithTheGate() {
        var (a, b) = legs(layover: 70)
        let key = WatchPayload.walkKey(ConnectionAnalyzer.plan(a, b, citizenship: ""))
        XCTAssertNotNil(key)
        b.departure.gate = "M12"
        XCTAssertNotEqual(WatchPayload.walkKey(ConnectionAnalyzer.plan(a, b, citizenship: "")), key)
        a.arrival.gate = nil
        XCTAssertNil(WatchPayload.walkKey(ConnectionAnalyzer.plan(a, b, citizenship: "")), "no estimate without both gates")
    }

    func testEveryRatingHasARisk() {
        XCTAssertEqual(WatchPayload.risk(.relaxed), .relaxed)
        XCTAssertEqual(WatchPayload.risk(.normal), .normal)
        XCTAssertEqual(WatchPayload.risk(.tight), .tight)
        XCTAssertEqual(WatchPayload.risk(.risky), .risky)
    }

    // MARK: Passenger rights

    func testCancelledEuropeanFlightSendsTheCompensationHeadline() throws {
        var f = flight("CB 9", from: FRA, to: CDG, departs: start, minutes: 75)
        f.phase = .cancelled
        let info = try XCTUnwrap(WatchPayload.info(flights: [f], plans: [])[f.id.uuidString])
        let expected = try XCTUnwrap(PassengerRights.assess(f).first { $0.amount != nil })
        XCTAssertEqual(info.rightsHeadline, expected.headline)
        XCTAssertEqual(info.rightsRegime, PassengerRights.Regime.eu261.title)
        XCTAssertTrue(info.rightsHeadline?.contains("250") == true, info.rightsHeadline ?? "")
        XCTAssertNil(info.connection)
    }

    func testShortDelayAndFriendsSendNothing() {
        var late = flight("CB 9", from: FRA, to: CDG, departs: start, minutes: 75)
        late.departure.revised = start.addingTimeInterval(30 * 60)
        var friend = flight("CB 10", from: FRA, to: CDG, departs: start, minutes: 75)
        friend.phase = .cancelled
        friend.friendName = "Sam"
        XCTAssertTrue(WatchPayload.info(flights: [late, friend], plans: []).isEmpty)
    }

    // MARK: Wire format and text

    func testInfoSurvivesTheWatchContext() throws {
        let (a, b) = legs(layover: 70)
        let info = WatchPayload.info(flights: [a, b], plans: ConnectionAnalyzer.plans(for: [a, b], citizenship: ""))
        let data = try SharedStore.encoder.encode(info)
        XCTAssertEqual(try SharedStore.decoder.decode([String: WatchFlightInfo].self, from: data), info)
    }

    func testConnectionText() {
        var c = WatchConnection(nextNumber: "CB 2", nextGate: "M11", risk: .tight, marginMinutes: 25, walkMinutes: 12)
        XCTAssertEqual(c.marginText, "25m to spare")
        XCTAssertEqual(c.walkText, "Gate to gate about 12m")
        XCTAssertEqual(c.walkSymbol, "figure.walk")
        XCTAssertEqual(c.nextText, "Then CB 2 from gate M11")
        c.marginMinutes = -10
        c.walkMeasured = true
        c.likelyTrain = true
        c.nextGate = nil
        XCTAssertEqual(c.marginText, "10m short")
        XCTAssertEqual(c.walkText, "Gate to gate 12m")
        XCTAssertEqual(c.walkSymbol, "tram.fill")
        XCTAssertEqual(c.nextText, "Then CB 2")
        c.walkMinutes = nil
        XCTAssertNil(c.walkText)
    }

    // MARK: Smart Stack

    private func scored(_ f: Flight, _ info: WatchFlightInfo? = nil, hoursBefore h: Double) -> (score: Float, duration: TimeInterval) {
        WatchRelevance.score(f, info: info, at: f.departure.best.addingTimeInterval(-h * 3600))
    }

    func testRelevanceWindowRunsFromThreeHoursBeforeDepartureToLanding() {
        let f = flight("CB 1", from: BLR, to: DEL, departs: start)
        XCTAssertEqual(scored(f, hoursBefore: 4).score, 0)
        let r = scored(f, hoursBefore: 2)
        XCTAssertEqual(r.score, 90)
        XCTAssertEqual(r.duration, FlightClock.landing(f).timeIntervalSince(start.addingTimeInterval(-2 * 3600)), accuracy: 1)
        XCTAssertEqual(WatchRelevance.score(f, info: nil, at: FlightClock.landing(f)).score, 0)
    }

    func testRelevanceRisesWhenSomethingNeedsALook() {
        let f = flight("CB 1", from: BLR, to: DEL, departs: start)
        let tight = WatchFlightInfo(connection: WatchConnection(nextNumber: "CB 2", risk: .tight, marginMinutes: 10))
        let relaxed = WatchFlightInfo(connection: WatchConnection(nextNumber: "CB 2", risk: .relaxed, marginMinutes: 90))
        let rights = WatchFlightInfo(rightsHeadline: "Up to €250 compensation")
        XCTAssertEqual(scored(f, tight, hoursBefore: 1).score, 100)
        XCTAssertEqual(scored(f, relaxed, hoursBefore: 1).score, 90)
        XCTAssertEqual(scored(f, rights, hoursBefore: 1).score, 100)
        XCTAssertEqual(scored(f, tight, hoursBefore: 5).score, 0, "nothing outside the window, even when tight")
    }

    func testRelevanceForAGateThatJustMoved() {
        var f = flight("CB 1", from: BLR, to: DEL, departs: start)
        let now = start.addingTimeInterval(-3600)
        f.gateLog = [GateSighting(side: "dep", gate: "A1", norm: "A1", at: now.addingTimeInterval(-3600)),
                     GateSighting(side: "dep", gate: "B7", norm: "B7", at: now.addingTimeInterval(-10 * 60))]
        XCTAssertEqual(WatchRelevance.score(f, info: nil, at: now).score, 100)
        XCTAssertEqual(WatchRelevance.score(f, info: nil, at: now.addingTimeInterval(30 * 60)).score, 90, "only for 30 minutes")
    }

    func testCancelledAndFriendsFlightsAreNotRanked() {
        var f = flight("CB 1", from: BLR, to: DEL, departs: start)
        f.phase = .cancelled
        XCTAssertEqual(scored(f, hoursBefore: 1).score, 0)
        f.phase = .scheduled
        f.friendName = "Sam"
        XCTAssertEqual(scored(f, hoursBefore: 1).score, 0)
    }
}
