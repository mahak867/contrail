import XCTest
@testable import Contrail

private func tripAirport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: 0, lon: 0, tz: "UTC")
}

private func tripFlight(_ from: String, _ to: String, dep: Date, hours: Double = 2, friend: String? = nil) -> Flight {
    var f = Flight(number: "CT 1", airlineName: "Test", airlineIATA: "CT",
                   departure: FlightEndpoint(airport: tripAirport(from), scheduled: dep),
                   arrival: FlightEndpoint(airport: tripAirport(to), scheduled: dep.addingTimeInterval(hours * 3600)))
    f.friendName = friend
    return f
}

final class TripOverviewTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testConnectionsStayOneTripAndALaterFlightDoesNot() throws {
        let a = tripFlight("LHR", "DXB", dep: now.addingTimeInterval(2 * 3600), hours: 7)
        let b = tripFlight("DXB", "BLR", dep: now.addingTimeInterval(12 * 3600), hours: 4)
        let home = tripFlight("BLR", "LHR", dep: now.addingTimeInterval(9 * 86400), hours: 10)
        let trip = try XCTUnwrap(TripOverview.trip([home, b, a], now: now))
        XCTAssertEqual(trip.legs.map(\.id), [a.id, b.id])
        XCTAssertEqual(trip.currentIndex, 0)
        XCTAssertEqual(trip.remaining, 1)
        XCTAssertEqual(trip.route, "LHR → DXB → BLR")
    }

    func testCurrentLegMovesOnAfterTheFirstLands() throws {
        let a = tripFlight("LHR", "DXB", dep: now.addingTimeInterval(-10 * 3600), hours: 7)
        let b = tripFlight("DXB", "BLR", dep: now.addingTimeInterval(2 * 3600), hours: 4)
        let trip = try XCTUnwrap(TripOverview.trip([a, b], now: now))
        XCTAssertEqual(trip.legs.count, 2)
        XCTAssertEqual(trip.current.id, b.id)
        XCTAssertEqual(trip.currentIndex, 1)
    }

    func testFriendsFlightsAreNotPartOfYourTrip() {
        let friend = tripFlight("JFK", "SFO", dep: now.addingTimeInterval(3600), friend: "Sam")
        XCTAssertNil(TripOverview.trip([friend], now: now))
        XCTAssertNil(TripOverview.trip([], now: now))
    }

    func testRouteTitleShowsOpenJawsAndShortensLongTrips() {
        let d = now
        XCTAssertEqual(TripOverview.routeTitle([tripFlight("LHR", "JFK", dep: d), tripFlight("BOS", "LHR", dep: d)]), "LHR → JFK · BOS → LHR")
        let long = [tripFlight("AAA", "BBB", dep: d), tripFlight("BBB", "CCC", dep: d), tripFlight("CCC", "DDD", dep: d),
                    tripFlight("DDD", "EEE", dep: d), tripFlight("EEE", "FFF", dep: d)]
        XCTAssertEqual(TripOverview.routeTitle(long), "AAA → BBB → … → FFF")
        XCTAssertEqual(TripOverview.routeTitle([]), "")
    }

    func testVisibleLegsKeepTheCurrentLegAndLeanAhead() {
        XCTAssertEqual(TripOverview.visibleLegs(count: 2, current: 1, limit: 3), [0, 1])
        XCTAssertEqual(TripOverview.visibleLegs(count: 10, current: 0, limit: 3), [0, 1, 2])
        XCTAssertEqual(TripOverview.visibleLegs(count: 10, current: 5, limit: 3), [4, 5, 6])
        XCTAssertEqual(TripOverview.visibleLegs(count: 10, current: 9, limit: 3), [7, 8, 9])
        XCTAssertEqual(TripOverview.visibleLegs(count: 4, current: 2, limit: 0), [])
    }
}
