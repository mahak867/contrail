import XCTest
@testable import Contrail

private let T0 = Date(timeIntervalSince1970: 1_780_000_000)

private func port(_ code: String, tz: String = "Europe/London", country: String = "United Kingdom") -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code == "JFK" ? "New York" : code, country: country,
               lat: 51, lon: 0, tz: tz)
}

/// A flight leaving `inHours` after T0 that is `hours` long gate to gate.
private func flight(_ number: String = "BA 117", inHours: Double = 10, hours: Double = 2, gate: String? = "B32") -> Flight {
    let dep = T0.addingTimeInterval(inHours * 3600)
    var f = Flight(number: number, airlineName: "Test Air", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: port("LHR"), scheduled: dep),
                   arrival: FlightEndpoint(airport: port("JFK", tz: "America/New_York", country: "United States"),
                                           scheduled: dep.addingTimeInterval(hours * 3600)))
    f.departure.gate = gate
    return f
}

// MARK: - Window plan

final class ActivityWindowTests: XCTestCase {
    func testShortHaulKeepsTheUsualFourHourLead() {
        let f = flight(hours: 2)
        let plan = ActivityWindow.plan(for: f, now: T0, supportsScheduledStart: false)
        XCTAssertEqual(plan.start, f.departure.best.addingTimeInterval(-4 * 3600))
        XCTAssertFalse(plan.trimmed)
        XCTAssertEqual(plan.end, FlightClock.landing(f).addingTimeInterval(15 * 60))
    }

    func testNineHourFlightStartsAtLandingMinusSevenAndAHalfHours() {
        let f = flight(hours: 9)
        let plan = ActivityWindow.plan(for: f, now: T0, supportsScheduledStart: false)
        let landing = FlightClock.landing(f)
        XCTAssertEqual(plan.start, landing.addingTimeInterval(-7.5 * 3600))
        XCTAssertTrue(plan.trimmed)
        XCTAssertGreaterThan(plan.start, f.departure.best.addingTimeInterval(-4 * 3600))
        XCTAssertLessThanOrEqual(landing.timeIntervalSince(plan.start), 8 * 3600, "it must still be alive at landing")
    }

    func testFlightJustUnderTheLimitIsNotTrimmed() {
        // 4 h lead + 3 h 30 m flight - 8 min taxi in = 7 h 22 m: fits.
        let plan = ActivityWindow.plan(for: flight(hours: 3.5), now: T0, supportsScheduledStart: false)
        XCTAssertFalse(plan.trimmed)
    }

    func testScheduledStartOnlyWhereSupportedAndWithinADay() {
        let f = flight(inHours: 10, hours: 2)   // start is 6 h ahead
        XCTAssertFalse(ActivityWindow.plan(for: f, now: T0, supportsScheduledStart: false).schedulesAhead, "before iOS 26")
        XCTAssertTrue(ActivityWindow.plan(for: f, now: T0, supportsScheduledStart: true).schedulesAhead, "iOS 26")
        let far = flight(inHours: 40, hours: 2)
        XCTAssertFalse(ActivityWindow.plan(for: far, now: T0, supportsScheduledStart: true).schedulesAhead, "more than a day out")
        let now = flight(inHours: 2, hours: 2)
        let p = ActivityWindow.plan(for: now, now: T0, supportsScheduledStart: true)
        XCTAssertFalse(p.schedulesAhead, "a start that has passed is a normal start")
        XCTAssertTrue(p.shouldBeRunning(at: T0))
    }

    func testShouldBeRunningEdges() {
        let f = flight(inHours: 10, hours: 2)
        let p = ActivityWindow.plan(for: f, now: T0, supportsScheduledStart: false)
        XCTAssertFalse(p.shouldBeRunning(at: p.start.addingTimeInterval(-1)))
        XCTAssertTrue(p.shouldBeRunning(at: p.start))
        XCTAssertTrue(p.shouldBeRunning(at: p.end.addingTimeInterval(-1)))
        XCTAssertFalse(p.shouldBeRunning(at: p.end))
    }
}

// MARK: - Phase groups

final class ActivityPhaseGroupTests: XCTestCase {
    private typealias State = FlightActivityAttributes.ContentState

    func testGroupAtEachMilestone() {
        let f = flight()
        let dep = f.departure.best
        func g(_ t: Date) -> ActivityPhaseGroup { State(flight: f, now: t).group(at: t) }
        XCTAssertEqual(g(dep.addingTimeInterval(-5 * 3600)), .preBoarding)
        XCTAssertEqual(g(FlightClock.boardingStart(f).addingTimeInterval(60)), .boarding)
        XCTAssertEqual(g(FlightClock.doorsClose(f).addingTimeInterval(60)), .boarding)
        XCTAssertEqual(g(dep.addingTimeInterval(60)), .airborne, "pushback and taxi count as leaving")
        XCTAssertEqual(g(FlightClock.takeoff(f).addingTimeInterval(3600)), .airborne)
        XCTAssertEqual(g(FlightClock.landing(f).addingTimeInterval(60)), .landed)
        XCTAssertEqual(g(f.arrival.best.addingTimeInterval(60)), .landed)
    }

    func testCancelledAndDivertedAreDisrupted() {
        var f = flight()
        f.phase = .cancelled
        XCTAssertEqual(State(flight: f, now: T0).group(at: T0), .disrupted)
        f.phase = .diverted
        f.divertedTo = port("MAN")
        let s = State(flight: f, now: T0)
        XCTAssertEqual(s.group(at: T0), .disrupted)
        XCTAssertEqual(s.divertedTo, "MAN")
    }

    func testGroupMovesOnFromDatesWithoutNewContent() {
        let f = flight()
        let s = State(flight: f, now: f.departure.best.addingTimeInterval(-5 * 3600))
        XCTAssertEqual(s.group(at: FlightClock.boardingStart(f).addingTimeInterval(1)), .boarding)
        XCTAssertEqual(s.group(at: f.departure.best.addingTimeInterval(1800)), .airborne)
        XCTAssertEqual(s.group(at: FlightClock.landing(f).addingTimeInterval(1)), .landed)
    }

    func testStaleDateIsTheNextPhaseBoundary() {
        let f = flight()
        let early = f.departure.best.addingTimeInterval(-5 * 3600)
        let s = State(flight: f, now: early)
        XCTAssertEqual(ActivityAlertPolicy.staleDate(s, now: early), FlightClock.boardingStart(f))
        let boarding = FlightClock.boardingStart(f).addingTimeInterval(60)
        XCTAssertEqual(ActivityAlertPolicy.staleDate(s, now: boarding), f.departure.best)
        let air = f.departure.best.addingTimeInterval(60)
        XCTAssertEqual(ActivityAlertPolicy.staleDate(s, now: air), FlightClock.landing(f))
        let late = FlightClock.landing(f).addingTimeInterval(3600)
        XCTAssertEqual(ActivityAlertPolicy.staleDate(s, now: late), FlightClock.landing(f).addingTimeInterval(15 * 60))
    }

    func testLastCheckedAgesAfterHalfAnHour() {
        var f = flight()
        f.lastUpdated = T0
        let s = State(flight: f, now: T0)
        XCTAssertEqual(s.checkedAt, T0)
        XCTAssertFalse(s.checkIsOld(at: T0.addingTimeInterval(29 * 60)))
        XCTAssertTrue(s.checkIsOld(at: T0.addingTimeInterval(31 * 60)))
    }

    func testOldPayloadWithoutNewFieldsStillDecodes() throws {
        let s = State(flight: flight(), now: T0)
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
        for k in ["checkedAt", "boardingAt", "doorsCloseAt", "leaveBy", "divertedTo"] { json[k] = nil }
        let back = try JSONDecoder().decode(State.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(back.checkedAt)
        XCTAssertEqual(back.gate, "B32")
    }
}

// MARK: - Alerts

final class ActivityAlertPolicyTests: XCTestCase {
    private typealias State = FlightActivityAttributes.ContentState

    private let attrs = FlightActivityAttributes(flightID: UUID(), number: "BA 117", fromCode: "LHR", toCode: "JFK",
                                                 fromCity: "London", toCity: "New York",
                                                 fromTZ: "Europe/London", toTZ: "America/New_York", seat: "14A")

    /// Runs a sequence of flight states through the policy the way `LiveActivities.update` does, keeping the sent keys.
    private func run(_ flights: [(Flight, Date)], level: NotificationPolicy.FlightLevel = .everything,
                     switches: ActivityAlertSwitches = ActivityAlertSwitches()) -> [ActivityAlert?] {
        var old: State?
        var sent: Set<String> = []
        var out: [ActivityAlert?] = []
        for (f, t) in flights {
            let s = State(flight: f, now: t)
            if old == nil { sent = ActivityAlertPolicy.initialKeys(s, now: t) }
            let a = ActivityAlertPolicy.alert(attributes: attrs, old: old, new: s, level: level, switches: switches, sent: sent, now: t)
            if let a { sent.insert(a.key) }
            out.append(a)
            old = s
        }
        return out
    }

    private func withGate(_ g: String?, _ base: Flight = flight()) -> Flight { var f = base; f.departure.gate = g; return f }

    func testNewActivityNeverAlerts() {
        let f = flight()
        let s = State(flight: f, now: T0)
        XCTAssertNil(ActivityAlertPolicy.alert(attributes: attrs, old: nil, new: s, level: .everything,
                                               switches: ActivityAlertSwitches(), sent: [], now: T0))
    }

    func testGateChangeAlertsWithOldAndNewGate() {
        let t = flight().departure.best.addingTimeInterval(-3 * 3600)
        let r = run([(withGate("B32"), t), (withGate("C4"), t.addingTimeInterval(60))])
        XCTAssertNil(r[0])
        XCTAssertEqual(r[1]?.kind, .gate)
        XCTAssertEqual(r[1]?.title, "Gate C4")
        XCTAssertTrue(r[1]?.body.contains("B32") == true && r[1]?.body.contains("C4") == true)
    }

    func testRepeatedGateFlipAlertsOnce() {
        let t = flight().departure.best.addingTimeInterval(-3 * 3600)
        let seq = ["B32", "C4", "B32", "C4", "c 4"].enumerated().map { (withGate($0.element), t.addingTimeInterval(Double($0.offset) * 60)) }
        let alerts = run(seq).compactMap { $0 }
        XCTAssertEqual(alerts.count, 1, "the first gate is known, C4 alerts once, flipping back and forth says nothing new")
        XCTAssertEqual(alerts.first?.key, "gate|C4")
    }

    func testMutedFlightNeverAlerts() {
        let t = flight().departure.best.addingTimeInterval(-1 * 3600)
        var cancelled = withGate("C4")
        cancelled.phase = .cancelled
        let r = run([(withGate("B32"), t), (withGate("C4"), t.addingTimeInterval(60)), (cancelled, t.addingTimeInterval(120))], level: .muted)
        XCTAssertTrue(r.allSatisfy { $0 == nil })
    }

    func testUrgentOnlyKeepsGateChangesNearDeparture() {
        let base = flight()
        let far = base.departure.best.addingTimeInterval(-5 * 3600)
        XCTAssertNil(run([(withGate("B32"), far), (withGate("C4"), far)], level: .important)[1])
        let near = base.departure.best.addingTimeInterval(-90 * 60)
        XCTAssertEqual(run([(withGate("B32"), near), (withGate("C4"), near)], level: .important)[1]?.kind, .gate)
    }

    func testGateSwitchOffSilencesGateAlerts() {
        let t = flight().departure.best.addingTimeInterval(-60 * 60)
        let r = run([(withGate("B32"), t), (withGate("C4"), t)], switches: ActivityAlertSwitches(gates: false))
        XCTAssertNil(r[1])
    }

    func testDelayAlertsAtFifteenMinutesAndThenEachNewQuarterHour() {
        let base = flight()
        let t = base.departure.scheduled.addingTimeInterval(-5 * 3600)
        func late(_ m: Double) -> Flight { var f = base; f.departure.revised = f.departure.scheduled.addingTimeInterval(m * 60); return f }
        let r = run([(late(0), t), (late(10), t), (late(20), t), (late(25), t), (late(40), t), (late(20), t), (late(40), t)])
        XCTAssertNil(r[1], "10 minutes is not worth an alert")
        XCTAssertEqual(r[2]?.kind, .delay)
        XCTAssertEqual(r[2]?.key, "delay|1")
        XCTAssertNil(r[3], "same quarter hour")
        XCTAssertEqual(r[4]?.key, "delay|2")
        XCTAssertNil(r[5], "getting better is not an alert")
        XCTAssertNil(r[6], "already said")
    }

    func testUrgentOnlyNeedsThirtyMinutesOfDelay() {
        let base = flight()
        let t = base.departure.scheduled.addingTimeInterval(-5 * 3600)
        func late(_ m: Double) -> Flight { var f = base; f.departure.revised = f.departure.scheduled.addingTimeInterval(m * 60); return f }
        let r = run([(late(0), t), (late(20), t), (late(35), t)], level: .important)
        XCTAssertNil(r[1])
        XCTAssertEqual(r[2]?.kind, .delay)
    }

    func testBoardingAlertsOnce() {
        let f = flight()
        let before = FlightClock.boardingStart(f).addingTimeInterval(-60)
        let during = FlightClock.boardingStart(f).addingTimeInterval(60)
        let r = run([(f, before), (f, during), (f, during.addingTimeInterval(300))])
        XCTAssertEqual(r[1]?.kind, .boarding)
        XCTAssertTrue(r[1]?.body.contains("B32") == true)
        XCTAssertNil(r[2])
    }

    func testActivityStartedDuringBoardingDoesNotAlertBoarding() {
        let f = flight()
        let during = FlightClock.boardingStart(f).addingTimeInterval(60)
        XCTAssertTrue(run([(f, during), (f, during.addingTimeInterval(60))]).allSatisfy { $0 == nil })
    }

    func testLandedAlertsButNotOnUrgentOnly() {
        var f = flight()
        f.arrival.baggageBelt = "7"
        let air = FlightClock.takeoff(f).addingTimeInterval(3600)
        let down = FlightClock.landing(f).addingTimeInterval(60)
        let r = run([(f, air), (f, down)])
        XCTAssertEqual(r[1]?.kind, .landed)
        XCTAssertEqual(r[1]?.title, "Welcome to New York")
        XCTAssertTrue(r[1]?.body.contains("7") == true)
        XCTAssertNil(run([(f, air), (f, down)], level: .important)[1])
        XCTAssertNil(run([(f, air), (f, down)], switches: ActivityAlertSwitches(landing: false))[1])
    }

    func testCancellationAlertsEvenOnUrgentOnly() {
        let f = flight()
        var c = f
        c.phase = .cancelled
        let t = f.departure.best.addingTimeInterval(-6 * 3600)
        let r = run([(f, t), (c, t), (c, t)], level: .important)
        XCTAssertEqual(r[1]?.kind, .cancelled)
        XCTAssertNil(r[2])
    }

    func testDiversionNamesTheNewAirport() {
        let f = flight()
        var d = f
        d.phase = .diverted
        d.divertedTo = port("BOS", tz: "America/New_York", country: "United States")
        let t = FlightClock.takeoff(f).addingTimeInterval(3600)
        let r = run([(f, t), (d, t)])
        XCTAssertEqual(r[1]?.kind, .diverted)
        XCTAssertTrue(r[1]?.body.contains("BOS") == true)
    }

    func testSwitchesFollowSettings() {
        var s = AppSettings()
        s.alertGates = false
        s.alertTakeoffLanding = false
        let w = ActivityAlertSwitches(settings: s)
        XCTAssertFalse(w.gates)
        XCTAssertFalse(w.landing)
        XCTAssertTrue(w.delays)
        XCTAssertTrue(w.boarding)
    }
}

// MARK: - Controls

final class TravelDayControlTests: XCTestCase {
    func testRefreshControlShowsTheLatestCheck() {
        XCTAssertNil(RefreshControlValue.current(foreground: nil, background: nil).checkedAt)
        let v = RefreshControlValue.current(foreground: T0, background: T0.addingTimeInterval(600))
        XCTAssertEqual(v.checkedAt, T0.addingTimeInterval(600))
        XCTAssertTrue(v.title.contains(Fmt.time(T0.addingTimeInterval(600), tz: .current)))
    }

    func testLiveActivityControlIsOnOnlyForTheFeaturedFlight() {
        let next = flight("BA 1", inHours: 2)
        let later = flight("BA 2", inHours: 30)
        XCTAssertTrue(LiveActivityControlState.isOn(flights: [later, next], running: [next.id.uuidString], now: T0))
        XCTAssertFalse(LiveActivityControlState.isOn(flights: [later, next], running: [later.id.uuidString], now: T0))
        XCTAssertFalse(LiveActivityControlState.isOn(flights: [], running: [], now: T0))
    }
}
