import XCTest
@testable import Contrail

// Siri / Shortcuts intents and the Next Flight widget's timeline, checked on their own data instead of the store.

private let T0 = Date(timeIntervalSince1970: 1_780_000_000)

private func port(_ code: String, country: String = "United Kingdom", tz: String = "Europe/London") -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: "\(code) City", country: country, lat: 51, lon: 0, tz: tz)
}

/// A two-hour domestic flight leaving `inHours` after T0.
private func flight(_ number: String = "BA 117", inHours: Double, to: AirportRef = port("EDI")) -> Flight {
    let dep = T0.addingTimeInterval(inHours * 3600)
    return Flight(number: number, airlineName: "Test Air", airlineIATA: String(number.prefix(2)),
                  departure: FlightEndpoint(airport: port("LHR"), scheduled: dep),
                  arrival: FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(2 * 3600)))
}

private func cancelled(_ f: Flight) -> Flight {
    var c = f
    c.phase = .cancelled
    c.phaseIsReported = true
    return c
}

final class IntentAnswerTests: XCTestCase {
    // MARK: Next flight

    func testNextFlightWithNothingSaved() {
        let r = NextFlightIntent.reply(flights: [], now: T0)
        XCTAssertEqual(r.value, "No upcoming flights")
        XCTAssertEqual(r.dialog, "You have no upcoming flights in Contrail.")
    }

    func testNextFlightNamesTheFlightAndCities() {
        let r = NextFlightIntent.reply(flights: [flight(inHours: 30), flight("BA 9", inHours: 4)], now: T0)
        XCTAssertTrue(r.value.hasPrefix("BA 9 from LHR City to EDI City"), r.value)
        XCTAssertEqual(r.value, r.dialog)
    }

    // MARK: Flight status

    func testFlightStatusOfAnUnknownNumber() {
        let line = FlightStatusIntent.answer(number: "zz 1", flights: [flight(inHours: 4)], now: T0)
        XCTAssertEqual(line, "ZZ 1 isn't in your flights. Add it in Contrail first.")
    }

    func testFlightStatusMatchesAnyWritingOfTheNumberAndGivesTheGate() {
        var f = flight(inHours: 4)
        f.departure.gate = "B12"
        let line = FlightStatusIntent.answer(number: "ba0117", flights: [f], now: T0)
        XCTAssertTrue(line.hasPrefix("BA 117, LHR to EDI:"), line)
        XCTAssertTrue(line.hasSuffix("Gate B12."), line)
    }

    func testFlightStatusOfACancelledFlightGivesNoGate() {
        var f = flight(inHours: 4)
        f.departure.gate = "B12"
        let line = FlightStatusIntent.answer(number: "BA 117", flights: [cancelled(f)], now: T0)
        XCTAssertFalse(line.contains("Gate"), line)
    }

    func testFlightStatusPrefersTheNextOfTwoFlightsWithTheSameNumber() {
        var later = flight(inHours: 48), next = flight(inHours: 4)
        later.departure.gate = "Z9"
        next.departure.gate = "A1"
        let line = FlightStatusIntent.answer(number: "BA 117", flights: [later, next], now: T0)
        XCTAssertTrue(line.contains("Gate A1."), line)
    }

    // MARK: When to leave

    func testWhenToLeaveWithNoDepartures() {
        XCTAssertEqual(WhenToLeaveIntent.answer(flights: [], now: T0), "You have no upcoming departures.")
        XCTAssertEqual(WhenToLeaveIntent.answer(flights: [flight(inHours: -5)], now: T0), "You have no upcoming departures.")
    }

    func testWhenToLeaveSkipsACancelledFlight() {
        let line = WhenToLeaveIntent.answer(flights: [cancelled(flight("BA 1", inHours: 3)), flight("BA 2", inHours: 9)], now: T0)
        XCTAssertTrue(line.hasPrefix("For BA 2 at"), line)
    }

    func testWhenToLeaveUsesYourOwnBuffers() {
        let f = flight(inHours: 6)   // domestic: both ends in the United Kingdom
        let leave = f.departure.best.addingTimeInterval(-Double(60 + 45) * 60)
        let line = WhenToLeaveIntent.answer(flights: [f], now: T0, bufferDomestic: 60, bufferInternational: 200)
        XCTAssertTrue(line.contains("aim to leave around \(WhenToLeaveIntent.leaveTime(leave, f))"), line)

        let abroad = flight(inHours: 6, to: port("CDG", country: "France", tz: "Europe/Paris"))
        let leaveAbroad = abroad.departure.best.addingTimeInterval(-Double(200 + 45) * 60)
        let line2 = WhenToLeaveIntent.answer(flights: [abroad], now: T0, bufferDomestic: 60, bufferInternational: 200)
        XCTAssertTrue(line2.contains("aim to leave around \(WhenToLeaveIntent.leaveTime(leaveAbroad, abroad))"), line2)
    }

    func testWhenToLeaveUsesThePlanWorkedOutInTheApp() {
        let f = flight(inHours: 6)
        let planned = f.departure.best.addingTimeInterval(-3 * 3600 - 7 * 60)
        let line = WhenToLeaveIntent.answer(flights: [f], now: T0, plannedLeave: [f.id: planned])
        XCTAssertTrue(line.contains("leave at \(WhenToLeaveIntent.leaveTime(planned, f))"), line)
        XCTAssertTrue(line.contains("includes the traffic"), line)
    }

    // MARK: Gate

    func testGateAnswers() {
        var f = flight(inHours: 4)
        XCTAssertTrue(NextGateIntent.answer(flights: [f], now: T0).hasPrefix("The gate for BA 117 at LHR hasn't been announced yet."))
        f.departure.gate = "B12"
        XCTAssertEqual(NextGateIntent.answer(flights: [f], now: T0), "BA 117 leaves from gate B12 at LHR.")
        f.departure.terminal = "5"
        XCTAssertEqual(NextGateIntent.answer(flights: [f], now: T0), "BA 117 leaves from terminal 5, gate B12 at LHR.")
        XCTAssertEqual(NextGateIntent.answer(flights: [], now: T0), "You have no upcoming flights in Contrail.")
    }

    func testGateSkipsACancelledFlightForTheNextOneThatGoes() {
        var gone = cancelled(flight("BA 1", inHours: 2)), next = flight("BA 2", inHours: 5)
        gone.departure.gate = "A1"
        next.departure.gate = "C3"
        XCTAssertEqual(NextGateIntent.answer(flights: [gone, next], now: T0), "BA 2 leaves from gate C3 at LHR.")
    }

    // MARK: Delayed?

    func testDelayedSaysACancelledNextFlightIsCancelled() {
        let line = IsMyFlightDelayedIntent.answer(flights: [cancelled(flight("BA 1", inHours: 2)), flight("BA 2", inHours: 5)], now: T0)
        XCTAssertEqual(line, "BA 1 is cancelled.")
    }

    func testDelayedGivesTheDelayOrNone() {
        var f = flight(inHours: 4)
        XCTAssertTrue(IsMyFlightDelayedIntent.answer(flights: [f], now: T0).hasPrefix("BA 117 shows no delay from the airline"))
        f.departure.revised = f.departure.scheduled.addingTimeInterval(40 * 60)
        let line = IsMyFlightDelayedIntent.answer(flights: [f], now: T0)
        XCTAssertTrue(line.hasPrefix("BA 117 is"), line)
        XCTAssertTrue(line.contains("late, now leaving LHR at \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone))"), line)
    }

    func testOnTimeQuestionInTheAirTalksAboutTheArrival() {
        var f = flight(inHours: -1)
        let arrT = Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)
        XCTAssertEqual(IsMyFlightDelayedIntent.answer(flights: [f], now: T0), "BA 117 is in the air, due at EDI at \(arrT), on time.")
        f.arrival.revised = f.arrival.scheduled.addingTimeInterval(25 * 60)
        let late = IsMyFlightDelayedIntent.answer(flights: [f], now: T0)
        XCTAssertEqual(late, "BA 117 is in the air, due at EDI at \(Fmt.time(f.arrival.best, tz: f.arrival.airport.timeZone)), \(Fmt.spokenDelay(25)).")
        XCTAssertFalse(late.contains("leaving"), late)
    }

    func testOnTimeQuestionAfterLanding() {
        // Landed an hour ago: Siri says so, not when it leaves.
        let f = flight(inHours: -3)
        let line = IsMyFlightDelayedIntent.answer(flights: [f], now: T0)
        XCTAssertEqual(line, "BA 117 has landed at EDI, on time.")
    }

    func testOnTimeQuestionKeepsTheForecastBeforeDeparture() {
        var f = flight(inHours: 4)
        f.departure.revised = f.departure.scheduled.addingTimeInterval(30 * 60)
        let line = IsMyFlightDelayedIntent.answer(flights: [f], now: T0)
        XCTAssertTrue(line.hasPrefix("BA 117 is 30m late, now leaving LHR at"), line)
    }

    // MARK: Snippets

    func testGateSnippetHighlightsTheGate() {
        var f = flight(inHours: 4)
        f.departure.gate = "B12"
        f.departure.terminal = "5"
        let s = FlightSnippet.make(f, now: T0, focus: .gate)
        XCTAssertEqual(s.number, "BA 117")
        XCTAssertEqual(s.from, "LHR")
        XCTAssertEqual(s.to, "EDI")
        XCTAssertEqual(s.facts.map(\.label), ["Terminal", "Gate", "Departs"])
        XCTAssertEqual(s.facts.first { $0.highlight }?.value, "B12")
        XCTAssertNil(s.progress)
        XCTAssertEqual(s.tone, .ok)
    }

    func testGateSnippetWithoutAGateShowsADash() {
        let s = FlightSnippet.make(flight(inHours: 4), now: T0, focus: .gate)
        XCTAssertEqual(s.facts.first { $0.highlight }?.value, "\u{2014}")
    }

    func testLandingSnippetInTheAir() {
        var f = flight(inHours: -1)
        f.arrival.gate = "22"
        let s = FlightSnippet.make(f, now: T0, focus: .landing)
        XCTAssertEqual(s.facts.first?.label, "Lands")
        XCTAssertTrue(s.facts.first?.highlight == true)
        XCTAssertEqual(s.facts.first?.value, Fmt.time(FlightClock.landing(f), tz: f.arrival.airport.timeZone))
        XCTAssertEqual(s.facts.first { $0.label == "Arrival gate" }?.value, "22")
        XCTAssertEqual(s.tone, .live)
        XCTAssertNotNil(s.progress)
    }

    func testDelaySnippetForACancelledFlight() {
        let s = FlightSnippet.make(cancelled(flight(inHours: 2)), now: T0, focus: .delay)
        XCTAssertEqual(s.facts.first?.value, "Cancelled")
        XCTAssertEqual(s.tone, .bad)
        XCTAssertLessThanOrEqual(s.facts.count, 3)
    }

    func testLandingAnswerAddsTheArrivalGateAndBelt() {
        var flying = flight(inHours: -1)
        flying.arrival.terminal = "2"
        flying.arrival.gate = "B22"
        XCTAssertTrue(LandingAnswer.answer(flights: [flying], now: T0).line.hasSuffix("It arrives at terminal 2, gate B22."))
        var down = flight(inHours: -3)
        down.arrival.gate = "4"
        down.arrival.baggageBelt = "5"
        let line = LandingAnswer.answer(flights: [down], now: T0).line
        XCTAssertTrue(line.hasPrefix("Yes. BA 117 landed in EDI City"), line)
        XCTAssertTrue(line.hasSuffix("It's at gate 4. Bags come out on belt 5."), line)
    }

    // MARK: Where's my plane

    func testWheresMyPlaneWithoutAnInboundLegOrInTheAir() {
        let f = flight(inHours: 4)
        XCTAssertEqual(WheresMyPlaneIntent.answer(flights: [f], now: T0),
                       "Contrail doesn't know where the plane for BA 117 is coming from yet. It looks about a day ahead.")
        let flying = flight(inHours: -1)
        XCTAssertEqual(WheresMyPlaneIntent.answer(flights: [flying], now: T0), "BA 117 is already on its way.")
    }

    // MARK: The demo trip

    /// Every spoken answer works on the demo trip and talks about the flight it should.
    func testAnswersOnTheDemoTrip() {
        let now = Date()
        let sample = DemoProvider.sampleFlights(now: now)
        XCTAssertFalse(sample.isEmpty)
        // HY 431 is the next departure; CB 515 (cancelled) and VL 12 (in the air) must not be picked for a gate or a leave time.
        XCTAssertTrue(NextGateIntent.answer(flights: sample, now: now).contains("HY 431"))
        XCTAssertTrue(WhenToLeaveIntent.answer(flights: sample, now: now).hasPrefix("For HY 431"))
        XCTAssertTrue(IsMyFlightDelayedIntent.answer(flights: sample, now: now).contains("HY 431"))
        let plane = WheresMyPlaneIntent.answer(flights: sample, now: now)
        XCTAssertTrue(plane.contains("HY 431") || plane.contains("brings your plane"), plane)
        XCTAssertFalse(FlightStatusIntent.answer(number: "CB 515", flights: sample, now: now).contains("Gate"))
        XCTAssertFalse(NextFlightIntent.reply(flights: sample, now: now).value.isEmpty)
    }

    // MARK: perform()

    /// Each intent runs from start to end against the app's own store without throwing. Network-bound refresh is left out.
    func testPerformRunsForEveryQuestion() async throws {
        _ = try await NextFlightIntent().perform()
        var status = FlightStatusIntent()
        status.number = "ZZ 1"
        _ = try await status.perform()
        _ = try await WhenToLeaveIntent().perform()
        _ = try await NextGateIntent().perform()
        _ = try await IsMyFlightDelayedIntent().perform()
        _ = try await WheresMyPlaneIntent().perform()
        _ = try await OpenContrailIntent().perform()
    }

    @MainActor
    func testImportFromTextWithoutFlightsAddsNothing() async throws {
        let before = AppModel.shared.flights.count
        var intent = ImportFlightsFromTextIntent()
        intent.text = "Thanks for your order. Your parcel ships on Tuesday."
        _ = try await intent.perform()
        XCTAssertEqual(AppModel.shared.flights.count, before)
    }

    @MainActor
    func testFocusFilterSavesAndAppliesThenRestores() async throws {
        var on = ContrailFocusFilter()
        on.hideFriends = true
        on.muteFriendAlerts = true
        _ = try await on.perform()
        XCTAssertEqual(FocusFilterState.load(), FocusFilterState(hideFriends: true, muteFriendAlerts: true))
        XCTAssertTrue(AppModel.shared.focusFilter.hideFriends)
        XCTAssertFalse(AppModel.shared.focusFilter.allowsFriendAlert())

        var off = ContrailFocusFilter()
        off.hideFriends = false
        off.muteFriendAlerts = false
        _ = try await off.perform()
        XCTAssertEqual(FocusFilterState.load(), FocusFilterState())
        XCTAssertEqual(AppModel.shared.focusFilter, FocusFilterState())
    }
}

final class WidgetTimelineTests: XCTestCase {
    func testEmptyTimelineHasOneQuietEntry() {
        let t = WidgetSchedule.timeline([], now: T0)
        XCTAssertFalse(t.slots.isEmpty)
        XCTAssertNil(t.slots[0].flight)
        XCTAssertEqual(t.slots[0].date, T0)
        XCTAssertTrue(t.slots.allSatisfy { $0.score == 0 })
        XCTAssertGreaterThan(t.reloadAfter, T0)
    }

    /// On the demo trip the widget gets 5-minute entries for two hours, each scored for the Smart Stack and featuring
    /// a flight of yours, and asks to be rebuilt after the last one.
    func testDemoTripTimeline() {
        let now = Date()
        let sample = DemoProvider.sampleFlights(now: now)
        let t = WidgetSchedule.timeline(sample, now: now)
        XCTAssertEqual(t.slots.count, 24)
        XCTAssertEqual(t.slots.first?.date, now)
        XCTAssertEqual(t.reloadAfter, now.addingTimeInterval(2 * 3600))
        for (i, s) in t.slots.enumerated() {
            XCTAssertNotNil(s.flight, "entry \(i) features nothing")
            XCTAssertFalse(s.flight?.isFriend ?? true)
            XCTAssertTrue((0...100).contains(s.score))
            XCTAssertGreaterThanOrEqual(s.duration, 60)
            XCTAssertLessThan(s.date, t.reloadAfter)
            if i > 0 { XCTAssertGreaterThan(s.date, t.slots[i - 1].date) }
        }
        // The flight in the air leads, and in the air is what the Smart Stack ranks highest.
        XCTAssertEqual(t.slots[0].flight?.number, SharedStore.featuredFlight(in: sample, now: now)?.number)
        XCTAssertEqual(t.slots[0].score, 100)
    }

    /// The snapshot (widget gallery) shows what the first timeline entry shows.
    func testSnapshotMatchesTheFirstEntry() {
        let now = Date()
        let sample = DemoProvider.sampleFlights(now: now)
        XCTAssertEqual(SharedStore.featuredFlight(in: sample, now: now)?.id, WidgetSchedule.timeline(sample, now: now).slots.first?.flight?.id)
    }

    /// A quiet week: hourly entries, rebuilt once a flight comes within a day.
    func testQuietTimelineIsHourlyUntilTheFlightComesClose() {
        let f = flight(inHours: 30)
        let t = WidgetSchedule.timeline([f], now: T0)
        XCTAssertEqual(t.reloadAfter, T0.addingTimeInterval(6 * 3600))
        XCTAssertEqual(t.slots.count, 6)
        XCTAssertTrue(t.slots.allSatisfy { $0.flight?.id == f.id && $0.duration == 3600 })
    }

    func testControlShowsTheGateOrTime() {
        var f = flight(inHours: 4)
        XCTAssertEqual(NextFlightControlValue.current(flights: [], now: T0).title, "No upcoming flights")
        XCTAssertEqual(NextFlightControlValue.current(flights: [f], now: T0).title,
                       "BA 117 · \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone))")
        f.departure.gate = "B12"
        XCTAssertEqual(NextFlightControlValue.current(flights: [f], now: T0).title, "BA 117 · Gate B12")
    }
}
