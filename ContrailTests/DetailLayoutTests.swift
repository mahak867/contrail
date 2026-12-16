import XCTest
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, _ lat: Double, _ lon: Double, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: lat, lon: lon, tz: tz)
}

private let LHR = airport("LHR", 51.4700, -0.4543, tz: "Europe/London")
private let JFK = airport("JFK", 40.6398, -73.7789, tz: "America/New_York")

private func flight(friend: String? = nil, forecast: Bool = false) -> Flight {
    let dep = Date(timeIntervalSince1970: 1_780_000_000)
    var f = Flight(number: "BA 117", airlineName: "Test", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: LHR, scheduled: dep),
                   arrival: FlightEndpoint(airport: JFK, scheduled: dep.addingTimeInterval(8 * 3600)))
    f.friendName = friend
    if forecast {
        f.forecast = DelayForecast(expectedMinutes: 20, buckets: [0.5, 0.3, 0.1, 0.05, 0.05], reasons: ["Test"], confidence: .medium, computedAt: dep)
    }
    return f
}

// MARK: - Detail layout

final class DetailLayoutTests: XCTestCase {
    func testNoCardIsDuplicated() {
        for ph in FlightPhase.allCases {
            let c = DetailLayout.cards(for: ph, flight: flight(forecast: true), hasIncomingConnection: true, hasOutgoingConnection: true)
            XCTAssertEqual(c.count, Set(c).count, "duplicate card in \(ph)")
        }
    }

    func testOrderingNeverChangesWhichCardsAppear() {
        let f = flight(forecast: true)
        for ph in FlightPhase.allCases {
            let eligible = DetailLayout.eligible(phase: ph, flight: f, hasIncomingConnection: true, hasOutgoingConnection: true)
            XCTAssertEqual(Set(DetailLayout.cards(for: ph, flight: f, hasIncomingConnection: true, hasOutgoingConnection: true)), eligible)
        }
    }

    func testBeforeDeparturePutsLeaveForecastInboundGateFirst() {
        let c = DetailLayout.cards(for: .scheduled, flight: flight(forecast: true))
        XCTAssertEqual(Array(c.prefix(4)), [.leave, .forecast, .inbound, .gate])
    }

    func testBoardingLeadsWithGateAndMilestones() {
        let c = DetailLayout.cards(for: .boarding, flight: flight())
        XCTAssertEqual(Array(c.prefix(2)), [.gate, .milestones])
    }

    func testEnRouteLeadsWithTelemetryThenArrivalForecastThenConnection() {
        let c = DetailLayout.cards(for: .enRoute, flight: flight(), hasOutgoingConnection: true)
        XCTAssertEqual(Array(c.prefix(3)), [.telemetry, .arrivalForecast, .outgoingConnection])
    }

    func testLandedLeadsWithArrivalBaggageConnection() {
        let c = DetailLayout.cards(for: .landed, flight: flight(), hasOutgoingConnection: true)
        XCTAssertEqual(Array(c.prefix(3)), [.arrival, .gate, .outgoingConnection])
    }

    func testFinishedLeadsWithHistoryAndFootprint() {
        let c = DetailLayout.cards(for: .arrived, flight: flight())
        XCTAssertEqual(Array(c.prefix(2)), [.history, .footprint])
    }

    func testPhaseGatedCardsKeepTheirOldConditions() {
        let f = flight(forecast: true)
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f).contains(.forecast))
        XCTAssertFalse(DetailLayout.cards(for: .enRoute, flight: f).contains(.forecast))
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: flight()).contains(.forecast))
        XCTAssertTrue(DetailLayout.cards(for: .taxiOut, flight: f).contains(.telemetry))
        XCTAssertFalse(DetailLayout.cards(for: .landed, flight: f).contains(.telemetry))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: f).contains(.arrivalForecast))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: f).contains(.conditions))
        XCTAssertFalse(DetailLayout.cards(for: .boarding, flight: f).contains(.telemetry))
        XCTAssertFalse(DetailLayout.cards(for: .landed, flight: f).contains(.inbound))
    }

    func testConnectionsOnlyWhenPresent() {
        let f = flight()
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: f).contains(.incomingConnection))
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: f).contains(.outgoingConnection))
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f, hasIncomingConnection: true).contains(.incomingConnection))
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f, hasOutgoingConnection: true).contains(.outgoingConnection))
    }

    func testFriendFlightsGetPickupInsteadOfLeaveAndPersonal() {
        let friend = flight(friend: "Sam")
        let upcoming = DetailLayout.cards(for: .scheduled, flight: friend)
        XCTAssertTrue(upcoming.contains(.pickup))
        XCTAssertFalse(upcoming.contains(.leave))
        XCTAssertFalse(upcoming.contains(.personal))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: friend).contains(.pickup))
        let mine = DetailLayout.cards(for: .scheduled, flight: flight())
        XCTAssertTrue(mine.contains(.leave) && mine.contains(.personal) && !mine.contains(.pickup))
    }

    func testAlwaysPresentCards() {
        for ph in FlightPhase.allCases {
            let c = Set(DetailLayout.cards(for: ph, flight: flight()))
            for k in [DetailCardKind.header, .milestones, .gate, .aircraft, .history, .arrival, .footprint, .events] {
                XCTAssertTrue(c.contains(k), "\(k) missing in \(ph)")
            }
        }
    }

    func testPrintSitsAfterArrivalWhenJustLandedAndFirstOnceArrived() {
        let f = flight()
        let landing = FlightClock.landing(f)
        XCTAssertNil(DetailLayout.printPlacement(for: .enRoute, flight: f, now: landing.addingTimeInterval(-3600)))
        // Not ready until 15 minutes after landing.
        XCTAssertNil(DetailLayout.printPlacement(for: .landed, flight: f, now: landing.addingTimeInterval(5 * 60)))
        XCTAssertEqual(DetailLayout.printPlacement(for: .landed, flight: f, now: landing.addingTimeInterval(16 * 60)), .after(.arrival))
        XCTAssertEqual(DetailLayout.printPlacement(for: .arrived, flight: f, now: f.arrival.best.addingTimeInterval(3600)), .before(.history))
        XCTAssertNil(DetailLayout.printPlacement(for: .arrived, flight: flight(friend: "Sam"), now: f.arrival.best.addingTimeInterval(3600)))

        var diverted = flight()
        diverted.phase = .diverted
        diverted.phaseIsReported = true
        diverted.divertedTo = AirportRef(iata: "YHZ", icao: "", name: "YHZ", city: "Halifax", country: "", lat: 44.88, lon: -63.51, tz: "America/Halifax")
        XCTAssertEqual(DetailLayout.printPlacement(for: .diverted, flight: diverted, now: landing.addingTimeInterval(20 * 60)), .before(.history))
    }

    func testPrintHostCardIsAlwaysShownInItsPhase() {
        for (ph, host) in [(FlightPhase.landed, DetailCardKind.arrival), (.arrived, .history), (.diverted, .history)] {
            XCTAssertTrue(DetailLayout.cards(for: ph, flight: flight()).contains(host), "\(host) missing in \(ph)")
        }
        XCTAssertEqual(PrintPlacement.before(.history).host, .history)
        XCTAssertEqual(PrintPlacement.after(.arrival).host, .arrival)
    }

    func testDefaultDetent() {
        XCTAssertEqual(DetailLayout.defaultDetent(for: .enRoute), .collapsed)
        XCTAssertEqual(DetailLayout.defaultDetent(for: .taxiOut), .collapsed)
        XCTAssertEqual(DetailLayout.defaultDetent(for: .scheduled), .half)
        XCTAssertEqual(DetailLayout.defaultDetent(for: .landed), .half)
    }

    func testDetentStepping() {
        XCTAssertEqual(DetailDetent.collapsed.stepped(-1), .collapsed)
        XCTAssertEqual(DetailDetent.collapsed.stepped(1), .half)
        XCTAssertEqual(DetailDetent.half.stepped(1), .full)
        XCTAssertEqual(DetailDetent.full.stepped(1), .full)
        XCTAssertLessThan(DetailDetent.collapsed, .full)
    }
}
