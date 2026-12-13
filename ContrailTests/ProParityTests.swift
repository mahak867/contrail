import XCTest
@testable import Contrail

// MARK: - Helpers

private func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

private func airport(_ code: String, _ lat: Double = 0, _ lon: Double = 0, city: String = "", tz: String = "UTC") -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: city, country: "", lat: lat, lon: lon, tz: tz)
}

private let BLR = airport("BLR", 13.1979, 77.7063, tz: "Asia/Kolkata")
private let DEL = airport("DEL", 28.5665, 77.1031, tz: "Asia/Kolkata")
private let BOM = airport("BOM", 19.0887, 72.8679, tz: "Asia/Kolkata")
private let LHR = airport("LHR", 51.4700, -0.4543, tz: "Europe/London")
private let JFK = airport("JFK", 40.6398, -73.7789, tz: "America/New_York")
private let t0 = utc("2026-12-13T06:00:00Z")

/// A flight leaving `hours` after `t0`, arriving `late` minutes behind schedule.
private func flight(_ number: String = "AI 101", from: AirportRef = DEL, to: AirportRef = BOM, hours: Double = 0,
                    late: Int = 0, phase: FlightPhase = .arrived, source: DataSource = .live) -> Flight {
    let dep = t0.addingTimeInterval(hours * 3600)
    var arr = FlightEndpoint(airport: to, scheduled: dep.addingTimeInterval(2 * 3600))
    if late != 0 { arr.actual = arr.scheduled.addingTimeInterval(Double(late) * 60) }
    var f = Flight(number: number, airlineName: "Test", airlineIATA: "AI",
                   departure: FlightEndpoint(airport: from, scheduled: dep), arrival: arr)
    f.phase = phase
    f.source = source
    return f
}

private func leg(late: Int, hours: Double = 0) -> PlaneLeg {
    let dep = t0.addingTimeInterval(hours * 3600)
    let arr = dep.addingTimeInterval(2 * 3600)
    return PlaneLeg(number: "AI 1", from: DEL, to: BOM, departureScheduled: dep, departure: dep,
                    arrivalScheduled: arr, arrival: arr.addingTimeInterval(Double(late) * 60), phase: .arrived)
}

private func row(_ number: String, airline: String, to other: AirportRef, at s: String, late: Int = 0, status: String = "Departed") -> BoardRow {
    let sched = utc(s)
    return BoardRow(number: number, airline: airline, other: other, scheduled: sched,
                    revised: late == 0 ? nil : sched.addingTimeInterval(Double(late) * 60), status: status)
}

// MARK: - The plane's day

final class PlaneDayTests: XCTestCase {
    func testEarlierLegsKeepsTheLastFewWithinADayAndDropsDuplicates() {
        let inbound = flight("AI 9", hours: 10)
        let legs = [
            flight("AI 1", hours: -20),             // more than 24 h before: dropped
            flight("AI 2", hours: 1),
            flight("AI 2", hours: 1),               // the same leg listed twice
            flight("AI 3", hours: 4, late: 20),
            flight("AI 4", hours: 9.75),            // under 30 min before the inbound leg: dropped
            flight("AI 5", hours: 12),              // after: dropped
        ]
        let out = PlaneDay.earlierLegs(legs, before: inbound)
        XCTAssertEqual(out.map(\.number), ["AI 2", "AI 3"])
        XCTAssertEqual(out.last?.arrivalDelayMinutes, 20)
        XCTAssertEqual(PlaneDay.earlierLegs(legs, before: inbound, limit: 1).map(\.number), ["AI 3"])
    }

    func testTrend() {
        XCTAssertEqual(PlaneDay.trend([leg(late: 0), leg(late: 5), leg(late: 10)]), .onTime)
        XCTAssertEqual(PlaneDay.trend([leg(late: 5), leg(late: 20), leg(late: 40)]), .slipping)
        XCTAssertEqual(PlaneDay.trend([leg(late: 40), leg(late: 25), leg(late: 10)]), .catchingUp)
        XCTAssertEqual(PlaneDay.trend([leg(late: 20), leg(late: 22), leg(late: 20)]), .steadyLate)
        XCTAssertEqual(PlaneDay.trend([leg(late: 30), leg(late: 0), leg(late: 30)]), .mixed)
        XCTAssertEqual(PlaneDay.trend([leg(late: 60)]), .mixed)
        XCTAssertNil(PlaneDay.sentence(.mixed, legs: 3))
        XCTAssertNotNil(PlaneDay.sentence(.slipping, legs: 3))
    }
}

// MARK: - Your own record on a route

final class OnTimeSummaryTests: XCTestCase {
    func testCounts() {
        let s = OnTimeSummary([flight(late: 0), flight(late: 20), flight(late: -10), flight(phase: .cancelled)])
        XCTAssertEqual(s.flown, 3)
        XCTAssertEqual(s.cancelled, 1)
        XCTAssertEqual(s.onTime, 2)
        XCTAssertEqual(s.early, 1)
        XCTAssertEqual(s.averageDelay, 7)
        XCTAssertEqual(s.worstDelay, 20)
        XCTAssertEqual(s.total, 4)
        XCTAssertEqual(s.onTimeShare ?? 0, 0.5, accuracy: 0.0001)
        XCTAssertNil(OnTimeSummary([]).onTimeShare)
    }

    func testYoursOnlyCountsYourOwnFinishedTripsOnTheRoute() {
        let now = t0.addingTimeInterval(48 * 3600)
        let target = flight(hours: 40, phase: .scheduled)
        var friend = flight(hours: -24, late: 30)
        friend.friendName = "Sam"
        let all = [
            target,
            flight(hours: -24, late: 40),                    // counts
            friend,
            flight(hours: -48, source: .manual),
            flight(hours: -72, source: .imported),
            flight(from: BOM, to: DEL, hours: -96),          // the other direction
            flight(hours: 47, phase: .scheduled),            // not flown yet
        ]
        let s = OnTimeSummary.yours(all, like: target, now: now)
        XCTAssertEqual(s?.flown, 1)
        XCTAssertEqual(s?.worstDelay, 40)
        XCTAssertNil(OnTimeSummary.yours([target], like: target, now: now))
    }
}

// MARK: - Which side the sun is on

final class SunSideTests: XCTestCase {
    func testRelativeBearingAndSide() {
        XCTAssertEqual(SunSide.relativeBearing(sunAzimuth: 10, heading: 350), 20, accuracy: 0.0001)
        XCTAssertEqual(SunSide.relativeBearing(sunAzimuth: 350, heading: 10), -20, accuracy: 0.0001)
        XCTAssertEqual(SunSide.side(relative: 90), .right)
        XCTAssertEqual(SunSide.side(relative: -90), .left)
        XCTAssertNil(SunSide.side(relative: 5))
        XCTAssertNil(SunSide.side(relative: 180))
    }

    func testSeats() {
        XCTAssertEqual(SunSide.seatSide("14A", widebody: false), .left)
        XCTAssertEqual(SunSide.seatSide("14f", widebody: false), .right)
        XCTAssertNil(SunSide.seatSide("40E", widebody: true))
        XCTAssertEqual(SunSide.seatSide("40K", widebody: true), .right)
        XCTAssertNil(SunSide.seatSide(nil, widebody: false))
        XCTAssertTrue(SunSide.isWindow("14F", widebody: false))
        XCTAssertFalse(SunSide.isWindow("40F", widebody: true))
        XCTAssertTrue(SunSide.isWindow("40L", widebody: true))
        XCTAssertFalse(SunSide.isWindow("12C", widebody: false))
    }

    func testMainSide() {
        XCTAssertEqual(SunSide.Plan(leftMinutes: 50, rightMinutes: 10, otherMinutes: 0, darkMinutes: 0, events: []).mainSide, .left)
        XCTAssertNil(SunSide.Plan(leftMinutes: 30, rightMinutes: 25, otherMinutes: 0, darkMinutes: 0, events: []).mainSide)
        XCTAssertNil(SunSide.Plan(leftMinutes: 10, rightMinutes: 5, otherMinutes: 0, darkMinutes: 0, events: []).mainSide)
    }

    func testMorningNorthboundInIndiaHasTheSunOnTheRight() {
        let takeoff = utc("2026-12-13T02:00:00Z")
        let p = SunSide.plan(from: BLR.coordinate, to: DEL.coordinate, takeoff: takeoff, landing: takeoff.addingTimeInterval(9000))
        XCTAssertGreaterThan(p.rightMinutes, 100)
        XCTAssertLessThan(p.leftMinutes, 10)
        XCTAssertEqual(p.mainSide, .right)
    }

    func testNightFlightIsDark() {
        let takeoff = utc("2026-12-13T18:00:00Z")
        let p = SunSide.plan(from: BLR.coordinate, to: DEL.coordinate, takeoff: takeoff, landing: takeoff.addingTimeInterval(9000))
        XCTAssertGreaterThan(p.darkMinutes, 140)
        XCTAssertEqual(p.sunnyMinutes, 0)
        XCTAssertNil(p.mainSide)
    }

    func testWinterWestboundAtlanticHasTheSunOnTheLeft() {
        let takeoff = utc("2026-12-13T11:00:00Z")
        let p = SunSide.plan(from: LHR.coordinate, to: JFK.coordinate, takeoff: takeoff, landing: takeoff.addingTimeInterval(8 * 3600))
        XCTAssertGreaterThan(p.leftMinutes, 400)
        XCTAssertEqual(p.mainSide, .left)
    }

    func testEveningFlightSeesSunset() {
        let takeoff = utc("2026-12-13T11:30:00Z")
        let p = SunSide.plan(from: DEL.coordinate, to: BOM.coordinate, takeoff: takeoff, landing: takeoff.addingTimeInterval(7200))
        XCTAssertEqual(p.events.first?.kind, .sunset)
        XCTAssertGreaterThan(p.darkMinutes, 30)
    }
}

// MARK: - Board at a glance

final class BoardInsightsTests: XCTestCase {
    private let goa = airport("GOI", city: "Goa")
    private let pune = airport("PNQ", city: "Pune")

    private var rows: [BoardRow] {
        [row("6E 1", airline: "IndiGo", to: goa, at: "2026-12-13T04:35:00Z", late: 40),
         row("6E 2", airline: "IndiGo", to: goa, at: "2026-12-13T04:50:00Z", late: 20),
         row("6E 3", airline: "IndiGo", to: pune, at: "2026-12-13T05:10:00Z"),
         row("AI 4", airline: "Air India", to: pune, at: "2026-12-13T05:40:00Z", late: 5),
         row("QP 5", airline: "Akasa Air", to: goa, at: "2026-12-13T05:45:00Z", status: "Canceled")]
    }

    func testSummary() {
        let s = BoardInsights.summary(rows)
        XCTAssertEqual(s.flights, 5)
        XCTAssertEqual(s.late, 2)
        XCTAssertEqual(s.cancelled, 1)
    }

    func testHoursFollowLocalClockHours() {
        // India is UTC+5:30, so 04:35Z and 04:50Z are 10:05 and 10:20 local, while 05:10Z is 10:40 local too.
        let h = BoardInsights.hours(rows, tz: TimeZone(identifier: "Asia/Kolkata")!)
        XCTAssertEqual(h.map(\.flights), [3, 2])
        XCTAssertEqual(h.first?.start, utc("2026-12-13T04:30:00Z"))
        XCTAssertEqual(h.first?.late, 2)
        XCTAssertEqual(h.first?.medianDelay, 20)
        XCTAssertEqual(h.last?.late, 1, "a cancellation counts against the hour")
    }

    func testBusiestAndMostDelayed() {
        let busy = BoardInsights.busiestAirlines(rows)
        XCTAssertEqual(busy.first?.name, "IndiGo")
        XCTAssertEqual(busy.first?.flights, 3)
        XCTAssertEqual(busy.count, 3)

        let slow = BoardInsights.mostDelayed(rows)
        XCTAssertEqual(slow.map(\.name), ["Goa (GOI)"], "Pune averages under 10 minutes; the cancellation isn't averaged")
        XCTAssertEqual(slow.first?.averageDelay, 30)
    }
}

// MARK: - Per-flight alert level and the leave-soon nudge

final class FlightAlertLevelTests: XCTestCase {
    private func message(_ level: NotificationPolicy.Level, critical: Bool = false) -> NotificationPolicy.Message {
        NotificationPolicy.Message(title: "t", body: "b", level: level, category: .general, relevance: 0.5, critical: critical)
    }

    func testLevels() {
        typealias P = NotificationPolicy
        XCTAssertTrue(P.allows(message(.passive), level: .everything))
        XCTAssertFalse(P.allows(message(.active), level: .important))
        XCTAssertTrue(P.allows(message(.timeSensitive), level: .important))
        XCTAssertFalse(P.allows(message(.timeSensitive), level: .muted))
        XCTAssertTrue(P.allows(message(.active, critical: true), level: .muted))

        XCTAssertTrue(P.allowsReminder("checkin", level: .everything))
        XCTAssertFalse(P.allowsReminder("checkin", level: .important))
        XCTAssertTrue(P.allowsReminder("leavesoon", level: .important))
        XCTAssertFalse(P.allowsReminder("boarding", level: .muted))
    }

    func testLeaveSoonTime() {
        let leave = t0.addingTimeInterval(3600)
        XCTAssertEqual(NotificationPolicy.leaveSoonTime(leaveAt: leave, now: t0), leave.addingTimeInterval(-20 * 60))
        XCTAssertNil(NotificationPolicy.leaveSoonTime(leaveAt: t0.addingTimeInterval(25 * 60), now: t0))
    }
}

// MARK: - Where the new cards appear

final class ProParityLayoutTests: XCTestCase {
    func testOutlookAndWindowSide() {
        let f = flight(from: LHR, to: JFK, phase: .scheduled)
        let before = DetailLayout.cards(for: .scheduled, flight: f)
        XCTAssertTrue(before.contains(.outlook))
        XCTAssertTrue(before.contains(.windowSide))
        XCTAssertTrue(DetailLayout.cards(for: .enRoute, flight: f).contains(.outlook), "the landing forecast still matters in the air")
        XCTAssertFalse(DetailLayout.cards(for: .landed, flight: f).contains(.outlook))
        XCTAssertFalse(DetailLayout.cards(for: .arrived, flight: f).contains(.windowSide))
        var friend = f
        friend.friendName = "Sam"
        XCTAssertFalse(DetailLayout.cards(for: .scheduled, flight: friend).contains(.windowSide))
        XCTAssertTrue(DetailLayout.cards(for: .scheduled, flight: friend).contains(.outlook))
    }
}

// MARK: - Demo data behind the screenshots

final class DemoPlaneDayTests: XCTestCase {
    func testDemoInboundCarriesEarlierLegsThroughSaving() async throws {
        let sample = try XCTUnwrap(DemoProvider.sampleFlights().first { $0.number == "HY 431" })
        let found = try await DemoProvider().inbound(for: sample)
        let inb = try XCTUnwrap(found)
        XCTAssertEqual(inb.earlier?.count, 2)
        XCTAssertEqual(inb.earlier?.last?.to.code, inb.from.code, "the earlier legs end where the inbound leg starts")
        var f = sample
        f.inbound = inb
        let data = try JSONEncoder().encode(f)
        let back = try JSONDecoder().decode(Flight.self, from: data)
        XCTAssertEqual(back.inbound?.earlier?.count, 2)
        XCTAssertEqual(PlaneDay.legs(inb, to: sample.departure.airport).count, 3)
    }
}

final class ModernAirportsTests: XCTestCase {
    func testNewerAirportsAreInTheDatabase() {
        for (iata, icao) in [("DOH", "OTHH"), ("HYD", "VOHS"), ("GOX", "VOGA"), ("IST", "LTFM"), ("BER", "EDDB"), ("PKX", "ZBAD"), ("TFU", "ZUTF")] {
            XCTAssertEqual(AirportDatabase.shared.airport(iata)?.icao, icao, iata)
            XCTAssertEqual(AirportDatabase.shared.airport(icao)?.iata, iata, icao)
        }
    }
}
