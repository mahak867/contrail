import XCTest
@testable import Contrail

private let london = TimeZone(identifier: "Europe/London")!

/// 10 March 2027 at `hour:minute` in London.
private func londonTime(_ hour: Int, _ minute: Int = 0, day: Int = 10) -> Date {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = london
    return cal.date(from: DateComponents(year: 2027, month: 3, day: day, hour: hour, minute: minute))!
}

private func airport(_ code: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "United Kingdom", lat: 51, lon: 0, tz: "Europe/London")
}

private func flight(departs: Date, friend: String? = nil) -> Flight {
    var f = Flight(number: "BA 1402", airlineName: "Test Air", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: airport("LHR"), scheduled: departs),
                   arrival: FlightEndpoint(airport: airport("EDI"), scheduled: departs.addingTimeInterval(90 * 60)))
    f.friendName = friend
    return f
}

/// The evening before.
private let now = londonTime(20, day: 9)

final class WakeAlarmPlanTests: XCTestCase {
    func testEarlyDepartureIsOffered() {
        let f = flight(departs: londonTime(6, 30))
        let wake = WakeAlarmPlan.make(f, leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: now)
        // 06:30 - 90 min buffer - 45 min assumed travel = 04:15 leave, minus 60 min to get ready.
        XCTAssertEqual(wake, londonTime(3, 15))
    }

    func testAfternoonDepartureIsNotOffered() {
        let f = flight(departs: londonTime(14))
        XCTAssertNil(WakeAlarmPlan.make(f, leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: now))
    }

    func testMidMorningFlightWithAnEarlyLeaveIsOffered() {
        let f = flight(departs: londonTime(10))
        XCTAssertNotNil(WakeAlarmPlan.make(f, leaveBy: londonTime(6, 30), getReadyMinutes: 45, bufferMinutes: 90, now: now))
        XCTAssertNil(WakeAlarmPlan.make(f, leaveBy: londonTime(7, 30), getReadyMinutes: 45, bufferMinutes: 90, now: now))
    }

    func testWorkedOutLeaveTimeWins() {
        let f = flight(departs: londonTime(6, 30))
        XCTAssertEqual(WakeAlarmPlan.wakeTime(f, leaveBy: londonTime(4), getReadyMinutes: 60, bufferMinutes: 90), londonTime(3))
        XCTAssertEqual(WakeAlarmPlan.wakeTime(f, leaveBy: londonTime(4), getReadyMinutes: 30, bufferMinutes: 90), londonTime(3, 30))
    }

    func testNotOfferedForFriendsCancelledFarOffOrPastWakeTimes() {
        let dep = londonTime(6, 30)
        XCTAssertNil(WakeAlarmPlan.make(flight(departs: dep, friend: "Sam"), leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: now))
        var c = flight(departs: dep)
        c.phase = .cancelled
        XCTAssertNil(WakeAlarmPlan.make(c, leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: now))
        let far = flight(departs: dep.addingTimeInterval(20 * 86400))
        XCTAssertNil(WakeAlarmPlan.make(far, leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: now))
        XCTAssertNil(WakeAlarmPlan.make(flight(departs: dep), leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90, now: londonTime(4)),
                     "the ring time has passed")
    }

    func testFirstScheduleAndSmallChangesLeaveItAlone() {
        let f = flight(departs: londonTime(6, 30))
        let wake = londonTime(3, 15)
        XCTAssertEqual(WakeAlarmPlan.action(f, current: nil, wake: wake, now: now), .schedule(wake))
        XCTAssertEqual(WakeAlarmPlan.action(f, current: wake, wake: wake, now: now), WakeAlarmPlan.Action.none)
        XCTAssertEqual(WakeAlarmPlan.action(f, current: wake, wake: wake.addingTimeInterval(10 * 60), now: now), WakeAlarmPlan.Action.none,
                       "a 10 minute slip doesn't move the alarm")
    }

    func testMovesByFifteenMinutesOrMore() {
        var f = flight(departs: londonTime(6, 30))
        f.departure.revised = londonTime(7, 10)
        let old = londonTime(3, 15)
        let new = WakeAlarmPlan.wakeTime(f, leaveBy: nil, getReadyMinutes: 60, bufferMinutes: 90)
        XCTAssertEqual(new, londonTime(3, 55))
        XCTAssertEqual(WakeAlarmPlan.action(f, current: old, wake: new, now: now), .move(to: londonTime(3, 55)))
    }

    func testNeverMovesIntoThePast() {
        let f = flight(departs: londonTime(6, 30))
        let current = londonTime(5)
        let at = londonTime(3, 50)
        // The flight moved so much earlier that the new ring time has already gone: ring in a minute instead.
        let action = WakeAlarmPlan.action(f, current: current, wake: londonTime(2), now: at)
        guard case .move(let d) = action else { return XCTFail("expected a move, got \(action)") }
        XCTAssertGreaterThan(d, at)
    }

    func testAlarmThatRangIsLeftAlone() {
        let f = flight(departs: londonTime(6, 30))
        XCTAssertEqual(WakeAlarmPlan.action(f, current: londonTime(3, 15), wake: londonTime(4), now: londonTime(3, 30)),
                       WakeAlarmPlan.Action.none)
    }

    func testCancelledFlightCancelsTheAlarm() {
        var f = flight(departs: londonTime(6, 30))
        f.phase = .cancelled
        XCTAssertEqual(WakeAlarmPlan.action(f, current: londonTime(3, 15), wake: londonTime(3, 15), now: now), .cancel)
        XCTAssertEqual(WakeAlarmPlan.action(f, current: nil, wake: londonTime(3, 15), now: now), WakeAlarmPlan.Action.none)
    }

    func testDepartedFlightCancelsTheAlarm() {
        let f = flight(departs: londonTime(6, 30))
        XCTAssertEqual(WakeAlarmPlan.action(f, current: londonTime(3, 15), wake: londonTime(3, 15), now: londonTime(7)), .cancel)
    }

    func testEarlyIsJudgedInTheDepartureAirportsTime() {
        // 07:30 in New York is 12:30 in London: early there, whatever the phone's own time zone.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let dep = cal.date(from: DateComponents(year: 2027, month: 3, day: 10, hour: 7, minute: 30))!
        var f = flight(departs: dep)
        f.departure.airport = AirportRef(iata: "JFK", icao: "", name: "JFK", city: "New York", country: "United States",
                                         lat: 40, lon: -73, tz: "America/New_York")
        XCTAssertTrue(WakeAlarmPlan.isEarly(f, leaveBy: nil, bufferMinutes: 90))
    }
}
