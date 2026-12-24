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

    func testDayOfDeparturePutsLeaveForecastInboundGateFirst() {
        var f = flight(forecast: true)
        f.departure.gate = "B12"
        let c = DetailLayout.cards(for: .checkIn, flight: f, now: f.departure.scheduled.addingTimeInterval(-3 * 3600))
        XCTAssertEqual(Array(c.prefix(4)), [.leave, .forecast, .inbound, .gate])
    }

    func testDaysBeforeLeadWithForecastConnectionTimesAndBooking() {
        let f = flight(forecast: true)
        let now = f.departure.scheduled.addingTimeInterval(-4 * 24 * 3600)
        let c = DetailLayout.cards(for: .scheduled, flight: f, hasOutgoingConnection: true, now: now)
        XCTAssertEqual(Array(c.prefix(4)), [.forecast, .outgoingConnection, .header, .personal])
        // The leave-time planner waits until later in the list: traffic days ahead means little.
        XCTAssertGreaterThan(c.firstIndex(of: .leave)!, c.firstIndex(of: .milestones)!)
    }

    func testDaysBeforeHideCardsThatCouldOnlySayNotYet() {
        let f = flight()
        let now = f.departure.scheduled.addingTimeInterval(-4 * 24 * 3600)
        let c = DetailLayout.cards(for: .scheduled, flight: f, now: now)
        for k in [DetailCardKind.inbound, .conditions, .outlook, .hazards, .gate, .aircraft] {
            XCTAssertFalse(c.contains(k), "\(k) should wait until it has something to show")
        }
    }

    func testTimedCardsAppearAsTheirDataComesIn() {
        let f = flight()
        let dep = f.departure.scheduled
        // Inside 30 hours: the airport forecasts reach the flight.
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: f, now: dep.addingTimeInterval(-29 * 3600)).contains(.outlook))
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: f, now: dep.addingTimeInterval(-31 * 3600)).contains(.outlook))
        // Inside 25 hours the incoming plane is tracked, and inside 24 hours the airports' conditions load.
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f, now: dep.addingTimeInterval(-24.5 * 3600)).contains(.inbound))
        XCTAssertFalse(DetailLayout.cards(for: .checkIn, flight: f, now: dep.addingTimeInterval(-24.5 * 3600)).contains(.conditions))
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f, now: dep.addingTimeInterval(-23 * 3600)).contains(.conditions))
        // Hazard forecasts reach about 12 hours ahead of takeoff.
        XCTAssertFalse(DetailLayout.cards(for: .checkIn, flight: f, now: dep.addingTimeInterval(-20 * 3600)).contains(.hazards))
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f, now: dep.addingTimeInterval(-6 * 3600)).contains(.hazards))
        // A known incoming plane shows whenever it is known.
        var tracked = f
        let inDep = dep.addingTimeInterval(-40 * 3600), inArr = dep.addingTimeInterval(-32 * 3600)
        tracked.inbound = InboundLeg(number: "BA 116", from: JFK, departure: inDep, departureScheduled: inDep,
                                     arrival: inArr, arrivalScheduled: inArr, phase: .scheduled)
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: tracked, now: dep.addingTimeInterval(-2 * 24 * 3600)).contains(.inbound))
    }

    func testGatesAndAircraftShowOnceAnythingIsKnown() {
        var f = flight()
        XCTAssertFalse(DetailLayout.cards(for: .checkIn, flight: f).contains(.gate))
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f, predictedGate: true).contains(.gate))
        f.arrival.baggageBelt = "7"
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f).contains(.gate))

        var desk = flight()
        desk.departure.checkInDesk = "D4"
        XCTAssertTrue(DetailLayout.knowsGates(desk, departed: false))
        XCTAssertFalse(DetailLayout.knowsGates(desk, departed: true), "the check-in desk stops mattering once the flight has left")

        var plane = flight()
        XCTAssertFalse(DetailLayout.cards(for: .checkIn, flight: plane).contains(.aircraft))
        plane.aircraft = AircraftInfo(registration: "", model: "")
        XCTAssertFalse(DetailLayout.knowsAircraft(plane))
        plane.aircraft = AircraftInfo(registration: "G-XWBA")
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: plane).contains(.aircraft))
    }

    func testCancelledFlightDropsTheFlightDay() {
        var f = flight()
        f.phase = .cancelled
        f.departure.gate = "B12"
        f.aircraft = AircraftInfo(registration: "G-XWBA", model: "Boeing 777")
        let c = DetailLayout.cards(for: .cancelled, flight: f)
        for k in [DetailCardKind.milestones, .gate, .aircraft, .arrival, .footprint] {
            XCTAssertFalse(c.contains(k), "\(k) means nothing for a cancelled flight")
        }
        XCTAssertTrue(c.contains(.history))
    }

    func testAlertHistoryOnlyOnceThereIsAnAlert() {
        var f = flight()
        XCTAssertFalse(DetailLayout.cards(for: .checkIn, flight: f).contains(.events))
        f.events = [FlightEvent(date: f.departure.scheduled, kind: .delay, message: "Departure moved 18 min later")]
        XCTAssertTrue(DetailLayout.cards(for: .checkIn, flight: f).contains(.events))
    }

    func testJustArrivedLeadsWithBagsAndTheNextFlight() {
        var f = flight()
        f.arrival.baggageBelt = "7"
        let c = DetailLayout.cards(for: .arrived, flight: f, hasOutgoingConnection: true, now: f.arrival.best.addingTimeInterval(20 * 60))
        XCTAssertEqual(Array(c.prefix(2)), [.gate, .outgoingConnection])
        let later = DetailLayout.cards(for: .arrived, flight: f, hasOutgoingConnection: true, now: f.arrival.best.addingTimeInterval(3 * 3600))
        XCTAssertEqual(Array(later.prefix(2)), [.history, .footprint])
    }

    func testReachMatchesTheCardsOwnLimits() {
        XCTAssertEqual(DetailLayout.outlookReach, OutlookSection.horizon)
    }

    func testBoardingLeadsWithGateAndMilestones() {
        var f = flight()
        f.departure.gate = "B12"
        let c = DetailLayout.cards(for: .boarding, flight: f)
        XCTAssertEqual(Array(c.prefix(2)), [.gate, .milestones])
    }

    func testEnRouteLeadsWithTelemetryThenArrivalForecastThenConnection() {
        let c = DetailLayout.cards(for: .enRoute, flight: flight(), hasOutgoingConnection: true)
        XCTAssertEqual(Array(c.prefix(3)), [.telemetry, .arrivalForecast, .outgoingConnection])
    }

    func testLandedLeadsWithArrivalBaggageConnection() {
        var f = flight()
        f.arrival.baggageBelt = "7"
        let c = DetailLayout.cards(for: .landed, flight: f, hasOutgoingConnection: true)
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
        var f = flight()
        f.departure.gate = "B12"
        f.aircraft = AircraftInfo(registration: "G-XWBA", model: "Boeing 777")
        f.events = [FlightEvent(date: f.departure.scheduled, kind: .delay, message: "Departure moved 18 min later")]
        for ph in FlightPhase.allCases {
            let c = Set(DetailLayout.cards(for: ph, flight: f))
            for k in [DetailCardKind.header, .history, .events] {
                XCTAssertTrue(c.contains(k), "\(k) missing in \(ph)")
            }
            guard ph != .cancelled else { continue }
            for k in [DetailCardKind.milestones, .gate, .aircraft, .arrival, .footprint] {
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

// MARK: - Cards show only what is known

final class DetailCardFactsTests: XCTestCase {
    func testAircraftFactsLeaveOutWhatIsUnknown() {
        XCTAssertTrue(AircraftCard.facts(AircraftInfo(), miles: false).isEmpty)
        let tail = AircraftCard.facts(AircraftInfo(registration: "G-XWBA"), miles: false)
        XCTAssertEqual(tail.map(\.key), [String(localized: "Tail number")])
        let full = AircraftCard.facts(AircraftInfo(registration: "G-XWBA", model: "Boeing 777-300ER", ageYears: 9.4, seats: 336), miles: false)
        XCTAssertEqual(full.map(\.key), [String(localized: "Tail number"), String(localized: "Age"), String(localized: "Seats"),
                                         String(localized: "Cruise speed"), String(localized: "Range")])
        XCTAssertFalse(full.contains { $0.value == String(localized: "Not available") })
    }

    func testAircraftSpeedFollowsTheDistanceSetting() {
        let a = AircraftInfo(model: "Boeing 777-300ER")
        let km = AircraftCard.facts(a, miles: false).first { $0.key == String(localized: "Cruise speed") }?.value ?? ""
        let mi = AircraftCard.facts(a, miles: true).first { $0.key == String(localized: "Cruise speed") }?.value ?? ""
        XCTAssertTrue(km.contains("km/h"), km)
        XCTAssertTrue(mi.contains("mph"), mi)
        XCTAssertFalse(km.contains("kt") || mi.contains("kt"))
    }

    func testBookingShowsOnlyWhatYouEntered() {
        var f = flight()
        XCTAssertTrue(PersonalCard.facts(f).isEmpty)
        f.seat = "31K"
        f.bookingCode = ""
        XCTAssertEqual(PersonalCard.facts(f).map(\.value), ["31K"])
    }

    func testWeatherCategoryInEverydayWords() {
        for code in ["VFR", "MVFR", "IFR", "LIFR", "ifr"] {
            let text = ConditionsCard.skyText(code)
            XCTAssertNotNil(text, code)
            XCTAssertFalse(text!.contains("VFR") || text!.contains("IFR"), "\(code) should be in plain words")
        }
        XCTAssertNil(ConditionsCard.skyText(nil))
        XCTAssertNil(ConditionsCard.skyText("XYZ"))
        XCTAssertNil(ConditionsCard.weatherLine(AirportWeather(raw: "")))
    }

    func testNonEmpty() {
        XCTAssertNil(GateCard.nonEmpty(nil))
        XCTAssertNil(GateCard.nonEmpty(""))
        XCTAssertEqual(GateCard.nonEmpty("B12"), "B12")
    }

    func testForecastBarIsEmptyAtZeroAndAtLeastADotOtherwise() {
        XCTAssertEqual(ForecastCard.barWidth(0, in: 200, height: 8), 0)
        // Rounds to 0%, so nothing is drawn beside the "0%".
        XCTAssertEqual(ForecastCard.barWidth(0.004, in: 200, height: 8), 0)
        XCTAssertEqual(ForecastCard.barWidth(0.01, in: 200, height: 8), 8)
        XCTAssertEqual(ForecastCard.barWidth(0.42, in: 200, height: 8), 84, accuracy: 0.001)
        XCTAssertEqual(ForecastCard.barWidth(1, in: 200, height: 8), 200)
        XCTAssertEqual(ForecastCard.barWidth(0.5, in: 0, height: 8), 0)
    }
}
