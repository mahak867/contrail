import XCTest
@testable import Contrail

private func airport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "IN", lat: 0, lon: 0, tz: "Asia/Kolkata")
}

private let start = Date(timeIntervalSince1970: 1_780_000_000)

private func leg(_ number: String, _ from: String, _ to: String, departsInHours h: Double, hours: Double = 2) -> Flight {
    let dep = start.addingTimeInterval(h * 3600)
    return Flight(number: number, airlineName: "Test", airlineIATA: "TT",
                  departure: FlightEndpoint(airport: airport(from), scheduled: dep),
                  arrival: FlightEndpoint(airport: airport(to), scheduled: dep.addingTimeInterval(hours * 3600)))
}

final class ConnectionAnalyzerTests: XCTestCase {
    func testPairsNeighbouringLegs() {
        let plans = ConnectionAnalyzer.plans(for: [leg("TT 1", "BLR", "DEL", departsInHours: 0), leg("TT 2", "DEL", "BOM", departsInHours: 3.5)], citizenship: "")
        XCTAssertEqual(plans.map { "\($0.first.number)>\($0.next.number)" }, ["TT 1>TT 2"])
    }

    func testFindsTheConnectionWhenAnotherTripSitsInBetween() {
        let flights = [leg("TT 1", "BLR", "DEL", departsInHours: 0),
                       leg("XX 9", "BOM", "GOI", departsInHours: 1),      // someone else's trip, same day
                       leg("TT 2", "DEL", "BOM", departsInHours: 3.5)]
        let plans = ConnectionAnalyzer.plans(for: flights, citizenship: "")
        XCTAssertEqual(plans.map { "\($0.first.number)>\($0.next.number)" }, ["TT 1>TT 2"])
    }

    func testIgnoresFlightsFromOtherAirportsOrDaysLater() {
        let flights = [leg("TT 1", "BLR", "DEL", departsInHours: 0), leg("TT 2", "BOM", "DEL", departsInHours: 3),
                       leg("TT 3", "DEL", "BOM", departsInHours: 30)]
        XCTAssertTrue(ConnectionAnalyzer.plans(for: flights, citizenship: "").isEmpty)
    }

    func testEachFlightIsTheNextLegOfOnlyOneConnection() {
        // Two arrivals into DEL, one departure: only the earlier arrival gets it.
        let flights = [leg("TT 1", "BLR", "DEL", departsInHours: 0), leg("TT 4", "MAA", "DEL", departsInHours: 0.5),
                       leg("TT 2", "DEL", "BOM", departsInHours: 4)]
        let plans = ConnectionAnalyzer.plans(for: flights, citizenship: "")
        XCTAssertEqual(plans.map { "\($0.first.number)>\($0.next.number)" }, ["TT 1>TT 2"])
    }
}
