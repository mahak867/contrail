import XCTest
@testable import Contrail

private func airport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "IN", lat: 0, lon: 0, tz: "Asia/Kolkata")
}

private let BLR = airport("BLR"), DEL = airport("DEL"), BOM = airport("BOM")
private let now = Date(timeIntervalSince1970: 1_780_000_000)

private func flight(delay: Int = 0, number: String = "CB 515") -> Flight {
    let dep = now.addingTimeInterval(3600)
    var departure = FlightEndpoint(airport: BLR, scheduled: dep)
    if delay != 0 { departure.revised = dep.addingTimeInterval(Double(delay) * 60) }
    return Flight(number: number, airlineName: "Cobalt Air", airlineIATA: "CB",
                  departure: departure, arrival: FlightEndpoint(airport: DEL, scheduled: dep.addingTimeInterval(2.5 * 3600)))
}

private func row(_ number: String, to: AirportRef = DEL, inMinutes m: Double, status: String = "Expected", revisedBy late: Double? = nil) -> BoardRow {
    let t = now.addingTimeInterval(m * 60)
    return BoardRow(number: number, airline: "Test", other: to, scheduled: t, revised: late.map { t.addingTimeInterval($0 * 60) },
                    status: status, terminal: nil, gate: nil, aircraft: nil)
}

final class AlternateFlightsTests: XCTestCase {
    func testShowsForCancelledOrLongDelayOnly() {
        XCTAssertTrue(AlternateFlights.applies(to: flight(), phase: .cancelled))
        XCTAssertTrue(AlternateFlights.applies(to: flight(delay: 120), phase: .scheduled))
        XCTAssertFalse(AlternateFlights.applies(to: flight(delay: 119), phase: .scheduled))
        XCTAssertFalse(AlternateFlights.applies(to: flight(delay: 200), phase: .enRoute))
        var friend = flight(delay: 200)
        friend.friendName = "Asha"
        XCTAssertFalse(AlternateFlights.applies(to: friend, phase: .scheduled))
    }

    func testKeepsSameDestinationSoonestFirst() {
        let board = [row("AI 501", inMinutes: 300), row("XX 9", to: BOM, inMinutes: 90), row("CB 517", inMinutes: 120)]
        let o = AlternateFlights.options(for: flight(), cancelled: true, departures: board, now: now)
        XCTAssertEqual(o.map(\.row.number), ["CB 517", "AI 501"])
        XCTAssertEqual(o.map(\.sameAirline), [true, false])
        XCTAssertNil(o[0].minutesEarlier)
    }

    func testSkipsYourOwnFlightGoneFlightsAndTooSoon() {
        let board = [row("CB515", inMinutes: 60), row("AI 1", inMinutes: 90, status: "Departed"),
                     row("AI 2", inMinutes: 100, status: "Canceled"), row("AI 3", inMinutes: 20),
                     row("AI 4", inMinutes: 150, status: "GateClosed"), row("AI 5", inMinutes: 200)]
        let o = AlternateFlights.options(for: flight(), cancelled: true, departures: board, now: now)
        XCTAssertEqual(o.map(\.row.number), ["AI 5"])
    }

    func testCollapsesCodesharesOfOnePlane() {
        let board = [row("AI 801", inMinutes: 180), row("UA 7001", inMinutes: 180), row("LH 9002", inMinutes: 180)]
        XCTAssertEqual(AlternateFlights.options(for: flight(), cancelled: true, departures: board, now: now).count, 1)
    }

    func testDelayedFlightOnlyGetsEarlierOptions() {
        // Yours now leaves 60 + 180 = 240 minutes from now.
        let board = [row("AI 1", inMinutes: 90), row("AI 2", inMinutes: 200, revisedBy: 60), row("AI 3", inMinutes: 230)]
        let o = AlternateFlights.options(for: flight(delay: 180), cancelled: false, departures: board, now: now)
        XCTAssertEqual(o.map(\.row.number), ["AI 1", "AI 3"])
        XCTAssertEqual(o.map(\.minutesEarlier), [150, 10])
    }

    func testRevisedTimeDecidesOrderAndLimit() {
        let board = (0..<8).map { row("AI \($0)", inMinutes: Double(400 - $0 * 30)) }
        let o = AlternateFlights.options(for: flight(), cancelled: true, departures: board, now: now, limit: 3)
        XCTAssertEqual(o.map(\.row.number), ["AI 7", "AI 6", "AI 5"])
    }

    func testNumbersAndAirlineCodes() {
        XCTAssertEqual(AlternateFlights.normalized("cb  515"), "CB515")
        XCTAssertEqual(AlternateFlights.airline(of: "6E2134"), "6E")
        XCTAssertEqual(AlternateFlights.airline(of: "CB 515"), "CB")
    }

    func testCancelledLayoutPutsAlternatesAfterRights() {
        var f = flight()
        f.phase = .cancelled
        let c = DetailLayout.cards(for: .cancelled, flight: f)
        XCTAssertTrue(c.contains(.alternates))
        XCTAssertEqual(c.firstIndex(of: .alternates), (c.firstIndex(of: .rights) ?? c.firstIndex(of: .header)!) + 1)
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: flight()).contains(.alternates))
    }
}
