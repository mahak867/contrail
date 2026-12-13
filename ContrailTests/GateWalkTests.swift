import XCTest
@testable import Contrail

private func airport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "IN", lat: 0, lon: 0, tz: "Asia/Kolkata")
}

private let BLR = airport("BLR"), DEL = airport("DEL"), BOM = airport("BOM")
private let start = Date(timeIntervalSince1970: 1_780_000_000)

/// Two domestic legs through Delhi with `layover` minutes between them.
private func plan(layover: Double, gates: (String?, String?) = ("C18", "M11"), terminals: (String?, String?) = (nil, nil)) -> ConnectionPlan {
    var a = Flight(number: "CB 1", airlineName: "Cobalt Air", airlineIATA: "CB",
                   departure: FlightEndpoint(airport: BLR, scheduled: start),
                   arrival: FlightEndpoint(airport: DEL, scheduled: start.addingTimeInterval(2.5 * 3600)))
    var b = Flight(number: "CB 2", airlineName: "Cobalt Air", airlineIATA: "CB",
                   departure: FlightEndpoint(airport: DEL, scheduled: a.arrival.scheduled.addingTimeInterval(layover * 60)),
                   arrival: FlightEndpoint(airport: BOM, scheduled: a.arrival.scheduled.addingTimeInterval((layover + 120) * 60)))
    a.arrival.gate = gates.0; b.departure.gate = gates.1
    a.arrival.terminal = terminals.0; b.departure.terminal = terminals.1
    return ConnectionAnalyzer.plan(a, b, citizenship: "")
}

/// A point `meters` east of `c` along its parallel.
private func east(_ c: Coord, _ meters: Double) -> Coord {
    Coord(lat: c.lat, lon: c.lon + meters / (111_320 * cos(c.lat * .pi / 180)))
}

private let gateA = Coord(lat: 28.5562, lon: 77.1000)

final class GateWalkTests: XCTestCase {
    func testShortWalkInOneTerminal() {
        let e = GateWalk.estimate(from: gateA, to: east(gateA, 300), terminalChange: false)
        XCTAssertEqual(e.straightMeters, 300, accuracy: 2)
        XCTAssertEqual(e.walkMeters, 420, accuracy: 3)
        XCTAssertEqual(e.minutes, 6)          // 420 m at 75 m a minute, rounded up
        XCTAssertFalse(e.likelyTrain)
    }

    func testLongDistanceAssumesATrain() {
        let e = GateWalk.estimate(from: gateA, to: east(gateA, 2_000), terminalChange: true)
        XCTAssertTrue(e.likelyTrain)
        // 6 min wait + 2,800 m at 250 m a minute + 5 min for the terminal change = 22.2, rounded up.
        XCTAssertEqual(e.minutes, 23)
    }

    func testSameSpotStillTakesTwoMinutes() {
        XCTAssertEqual(GateWalk.estimate(from: gateA, to: gateA, terminalChange: false).minutes, 2)
    }

    func testAppliesOnlyWithBothGatesAtOneAirport() {
        XCTAssertTrue(GateWalk.applies(to: plan(layover: 90)))
        XCTAssertFalse(GateWalk.applies(to: plan(layover: 90, gates: ("C18", nil))))
        XCTAssertFalse(GateWalk.applies(to: plan(layover: 90, gates: (nil, "M11"))))
    }

    func testTerminalChangeIgnoresSpellings() {
        XCTAssertFalse(GateWalk.terminalChange(plan(layover: 90, terminals: ("T1", "1"))))
        XCTAssertTrue(GateWalk.terminalChange(plan(layover: 90, terminals: ("1", "3"))))
        XCTAssertFalse(GateWalk.terminalChange(plan(layover: 90, terminals: ("1", nil))))
    }

    func testRealWalkReplacesTheGuessAndRedoesTheMargin() {
        let p = plan(layover: 60)
        XCTAssertEqual(p.steps.filter(\.isGateWalk).count, 1)
        XCTAssertEqual(p.steps.first(where: \.isGateWalk)?.minutes, 10)

        let far = GateWalk.estimate(from: gateA, to: east(gateA, 2_000), terminalChange: false)
        let q = p.withGateWalk(far)
        XCTAssertEqual(q.steps.count, p.steps.count)
        XCTAssertEqual(q.steps.first(where: \.isGateWalk)?.minutes, far.minutes)
        XCTAssertEqual(q.neededMinutes, p.neededMinutes - 10 + far.minutes)
        XCTAssertEqual(q.marginMinutes, 60 - q.neededMinutes)
        XCTAssertEqual(q.rating, ConnectionAnalyzer.rate(layover: 60, minimum: q.minimumConnection, margin: q.marginMinutes))
        XCTAssertEqual(q.gateWalk, far)
        XCTAssertEqual(q.steps.first(where: \.isGateWalk)?.icon, "tram")
    }

    func testCloseGatesCanMakeAConnectionLessTight() {
        let p = plan(layover: 50, terminals: ("1", "1"))
        let near = GateWalk.estimate(from: gateA, to: east(gateA, 120), terminalChange: false)
        XCTAssertEqual(near.minutes, 3)
        XCTAssertEqual(p.withGateWalk(near).marginMinutes, p.marginMinutes + 7)
    }

    func testWalkDistanceUnits() {
        let short = Fmt.walkDistanceParts(meters: 446, miles: false)
        XCTAssertEqual(short.value, 450); XCTAssertEqual(short.unit, .meters); XCTAssertEqual(short.fractionDigits, 0)
        let long = Fmt.walkDistanceParts(meters: 1_480, miles: false)
        XCTAssertEqual(long.value, 1.48, accuracy: 0.001); XCTAssertEqual(long.unit, .kilometers); XCTAssertEqual(long.fractionDigits, 1)
        let feet = Fmt.walkDistanceParts(meters: 300, miles: true)
        XCTAssertEqual(feet.value, 980); XCTAssertEqual(feet.unit, .feet)
        let mi = Fmt.walkDistanceParts(meters: 3_000, miles: true)
        XCTAssertEqual(mi.value, 1.864, accuracy: 0.001); XCTAssertEqual(mi.unit, .miles)
        XCTAssertFalse(Fmt.walkDistance(meters: 446, miles: false).isEmpty)
    }
}
