import XCTest
@testable import Contrail

private func airport(_ code: String, lat: Double = 0, lon: Double = 0) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "IN", lat: lat, lon: lon, tz: "UTC")
}

private let BLR = airport("BLR", lat: 13.20, lon: 77.71), DEL = airport("DEL", lat: 28.56, lon: 77.10)
private let XXX = airport("XXX")
private let now = Date(timeIntervalSince1970: 1_780_000_000)

private func flight(_ number: String, from: AirportRef = BLR, to: AirportRef = DEL, inHours h: Double,
                    minutes: Double = 150, friend: String? = nil) -> Flight {
    var f = Flight(number: number, airlineName: "Cobalt Air", airlineIATA: "CB",
                   departure: FlightEndpoint(airport: from, scheduled: now.addingTimeInterval(h * 3600)),
                   arrival: FlightEndpoint(airport: to, scheduled: now.addingTimeInterval(h * 3600 + minutes * 60)))
    f.friendName = friend
    return f
}

final class WatchSmartStackTests: XCTestCase {
    func testOneCardPerOwnFlightFromThreeHoursBeforeDepartureUntilLanding() throws {
        let f = flight("CB 1", inHours: 5)
        let cards = WatchSmartStack.cards(for: [f], now: now)
        let c = try XCTUnwrap(cards.first)
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(c.flightID, f.id)
        XCTAssertEqual(c.start, f.departure.best.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(c.end, FlightClock.landing(f))
        XCTAssertEqual(c.latitude, 13.20)
        XCTAssertEqual(c.longitude, 77.71)
        XCTAssertTrue(c.hasAirportPosition)
    }

    func testFriendsCancelledLandedAndFarOffFlightsGetNoCard() {
        var cancelled = flight("CB 2", inHours: 2)
        cancelled.phase = .cancelled
        let friends = flight("CB 3", inHours: 2, friend: "Asha")
        let landed = flight("CB 4", inHours: -4)
        let farOff = flight("CB 5", inHours: 60)
        XCTAssertTrue(WatchSmartStack.cards(for: [cancelled, friends, landed, farOff], now: now).isEmpty)
    }

    func testAFlightInTheAirKeepsItsCardUntilLanding() {
        let air = flight("CB 6", inHours: -1, minutes: 150)
        XCTAssertEqual(WatchSmartStack.cards(for: [air], now: now).map(\.flightID), [air.id])
        let justLanded = FlightClock.landing(air)
        XCTAssertTrue(WatchSmartStack.cards(for: [air], now: justLanded).isEmpty, "no card once it has landed")
    }

    func testCardsComeEarliestFirstAndAreCapped() {
        let flights = (0..<6).map { flight("CB \($0)", inHours: Double(10 - $0)) }
        let cards = WatchSmartStack.cards(for: flights, now: now)
        XCTAssertEqual(cards.count, WatchSmartStack.maxCards)
        XCTAssertEqual(cards.map(\.flightID), flights.reversed().prefix(4).map(\.id))
        XCTAssertEqual(cards.map(\.start), cards.map(\.start).sorted())
    }

    func testAnAirportWithoutCoordinatesHasNoLocationClue() throws {
        let c = try XCTUnwrap(WatchSmartStack.cards(for: [flight("CB 7", from: XXX, inHours: 1)], now: now).first)
        XCTAssertNil(c.latitude)
        XCTAssertNil(c.longitude)
        XCTAssertFalse(c.hasAirportPosition)
    }

    func testTheHorizonCountsFromWhenTheWindowOpens() {
        // Departs in 50 h: the window opens at 47 h, inside the 48 h horizon.
        XCTAssertEqual(WatchSmartStack.cards(for: [flight("CB 8", inHours: 50)], now: now).count, 1)
        XCTAssertTrue(WatchSmartStack.cards(for: [flight("CB 9", inHours: 52)], now: now).isEmpty)
    }
}
