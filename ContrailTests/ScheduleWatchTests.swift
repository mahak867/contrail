import XCTest
@testable import Contrail

final class ScheduleWatchTests: XCTestCase {
    private let dep = Date(timeIntervalSince1970: 1_790_000_000)

    private func leg(_ number: String, _ airline: String, _ from: String, _ to: String, hours: Double,
                     source: DataSource = .live) throws -> Flight {
        let db = AirportDatabase.shared
        var f = Flight(number: number, airlineName: "Test", airlineIATA: airline,
                       departure: FlightEndpoint(airport: try XCTUnwrap(db.airport(from)), scheduled: dep),
                       arrival: FlightEndpoint(airport: try XCTUnwrap(db.airport(to)), scheduled: dep.addingTimeInterval(hours * 3600)))
        f.source = source
        return f
    }

    /// The same flight as the source lists it with both times moved by `minutes`.
    private func moved(_ f: Flight, minutes: Double) -> Flight {
        var g = f
        g.id = UUID()
        g.source = .live
        g.departure.scheduled = f.departure.scheduled.addingTimeInterval(minutes * 60)
        g.arrival.scheduled = f.arrival.scheduled.addingTimeInterval(minutes * 60)
        return g
    }

    private func check(_ record: ScheduleRecord?, stored: Flight, fresh: Flight, now: Date) -> (ScheduleRecord, FlightEvent?) {
        let merged = FlightReconciler.merge(old: stored, new: fresh, now: now)
        return ScheduleWatch.update(record, stored: stored, fresh: fresh, merged: merged, now: now)
    }

    // MARK: Detecting a change

    func testRetimeWeeksAheadIsAlertedOnceWithTheUSRefundRule() throws {
        let booked = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5)
        let fresh = moved(booked, minutes: 210)
        let seen = dep.addingTimeInterval(-40 * 86_400)
        let (record, event) = check(nil, stored: booked, fresh: fresh, now: seen)
        let ev = try XCTUnwrap(event)
        XCTAssertEqual(ev.kind, .scheduleChange)
        XCTAssertEqual(record.changedAt, seen)

        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        XCTAssertEqual(change.departureMinutes, 210)
        XCTAssertEqual(change.arrivalMinutes, 210)
        XCTAssertEqual(change.noticeDays, 40)
        XCTAssertTrue(change.isReal)

        let rights = ScheduleWatch.rights(change, flight: booked)
        XCTAssertEqual(rights.map(\.regime), [.usDOT])
        XCTAssertEqual(rights.first?.items.count, 2)
        XCTAssertTrue(rights.first?.items.last?.contains("3 hours") == true, rights.first?.items.last ?? "")

        // The same new schedule half a day later: nothing new to say, and it keeps the moment it was first seen.
        let (again, repeatEvent) = check(record, stored: booked, fresh: fresh, now: seen.addingTimeInterval(12 * 3600))
        XCTAssertNil(repeatEvent)
        XCTAssertEqual(again.changedAt, seen)
    }

    func testSmallRetimeIsIgnored() throws {
        let booked = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5)
        let (record, event) = check(nil, stored: booked, fresh: moved(booked, minutes: 10), now: dep.addingTimeInterval(-20 * 86_400))
        XCTAssertNil(event)
        XCTAssertNil(ScheduleWatch.change(in: record))
    }

    func testGoingBackToTheBookedTimesIsSaidOnce() throws {
        let booked = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5)
        let t = dep.addingTimeInterval(-30 * 86_400)
        let (changed, first) = check(nil, stored: booked, fresh: moved(booked, minutes: 90), now: t)
        XCTAssertNotNil(first)
        let (reverted, back) = check(changed, stored: booked, fresh: moved(booked, minutes: 0), now: t.addingTimeInterval(86_400))
        XCTAssertEqual(back?.kind, .scheduleChange)
        XCTAssertNil(reverted.alerted)
        XCTAssertNil(ScheduleWatch.change(in: reverted))
        let (_, quiet) = check(reverted, stored: booked, fresh: moved(booked, minutes: 0), now: t.addingTimeInterval(2 * 86_400))
        XCTAssertNil(quiet)
    }

    func testHandEnteredTimesTakeTheFirstSourcedScheduleAsBooked() throws {
        // Typed in five minutes off: the first time a source confirms the flight is what counts as booked.
        var typed = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5, source: .manual)
        typed.departure.scheduled = dep.addingTimeInterval(25 * 60)
        let fresh = moved(try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5), minutes: 0)
        let (record, event) = check(nil, stored: typed, fresh: fresh, now: dep.addingTimeInterval(-50 * 86_400))
        XCTAssertNil(event)
        XCTAssertEqual(record.booked.departure, dep)
        XCTAssertNil(ScheduleWatch.change(in: record))
    }

    func testRenumberMeansSameAirlineNewNumber() {
        XCTAssertTrue(ScheduleWatch.isRenumber("AA 100", "AA 1100"))
        XCTAssertTrue(ScheduleWatch.isRenumber("AA100", "AA 0101"))
        XCTAssertFalse(ScheduleWatch.isRenumber("AA 100", "AA 0100"))
        // A different airline is a codeshare, not a change.
        XCTAssertFalse(ScheduleWatch.isRenumber("AA 6155", "BA 117"))
    }

    func testNewDestinationIsARerouteWithTheUSRule() throws {
        let booked = try leg("UA 500", "UA", "ORD", "JFK", hours: 2.2)
        var fresh = moved(booked, minutes: 0)
        fresh.arrival.airport = try XCTUnwrap(AirportDatabase.shared.airport("EWR"))
        let (record, event) = check(nil, stored: booked, fresh: fresh, now: dep.addingTimeInterval(-15 * 86_400))
        XCTAssertNotNil(event)
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        XCTAssertTrue(change.destinationChanged)
        XCTAssertEqual(ScheduleWatch.headline(change, tz: .current), String(localized: "Now lands at \("EWR") instead of \("JFK")"))
        XCTAssertTrue(ScheduleWatch.rights(change, flight: booked).first?.items.contains { $0.contains("different airport") } == true)
    }

    func testCancellationShowsOnTheCardWithoutASecondAlert() throws {
        let booked = try leg("BA 117", "BA", "LHR", "JFK", hours: 8)
        var fresh = moved(booked, minutes: 0)
        fresh.phase = .cancelled
        fresh.phaseIsReported = true
        let (record, event) = check(nil, stored: booked, fresh: fresh, now: dep.addingTimeInterval(-5 * 86_400 - 3600))
        XCTAssertNil(event, "the cancellation alert already says it")
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        XCTAssertTrue(change.cancelled)
        XCTAssertEqual(change.noticeDays, 5)
        let rights = ScheduleWatch.rights(change, flight: booked)
        XCTAssertEqual(Set(rights.map(\.regime)), [.usDOT, .uk261])
        let uk = try XCTUnwrap(rights.first { $0.regime == .uk261 })
        XCTAssertTrue(uk.items.contains { $0.contains("£520") }, uk.items.joined(separator: " | "))
    }

    // MARK: EU rules for a departure brought forward

    func testEUEarlierDepartureWithTenDaysNoticeStaysWithinTheLimits() throws {
        let booked = try leg("KL 1673", "KL", "AMS", "BCN", hours: 2.25)
        let (record, _) = check(nil, stored: booked, fresh: moved(booked, minutes: -90), now: dep.addingTimeInterval(-10 * 86_400 - 3600))
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        let eu = try XCTUnwrap(ScheduleWatch.rights(change, flight: booked).first { $0.regime == .eu261 })
        XCTAssertEqual(eu.items.count, 3)
        XCTAssertTrue(eu.items[0].contains("more than 1 hour"), eu.items[0])
        XCTAssertTrue(eu.items[2].contains("no compensation"), eu.items[2])
    }

    func testEUEarlierDepartureWithFiveDaysNoticeMayBeOwed() throws {
        let booked = try leg("KL 1673", "KL", "AMS", "BCN", hours: 2.25)
        let (record, _) = check(nil, stored: booked, fresh: moved(booked, minutes: -90), now: dep.addingTimeInterval(-5 * 86_400 - 3600))
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        let eu = try XCTUnwrap(ScheduleWatch.rights(change, flight: booked).first { $0.regime == .eu261 })
        XCTAssertTrue(eu.items.last?.contains("€250") == true, eu.items.last ?? "")
    }

    func testEULaterDepartureIsNotTreatedAsACancellation() throws {
        let booked = try leg("KL 1673", "KL", "AMS", "BCN", hours: 2.25)
        let (record, _) = check(nil, stored: booked, fresh: moved(booked, minutes: 120), now: dep.addingTimeInterval(-5 * 86_400))
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        XCTAssertTrue(ScheduleWatch.rights(change, flight: booked).isEmpty)
    }

    func testInternationalUSBelowTheSixHourLine() throws {
        let booked = try leg("AA 100", "AA", "JFK", "LHR", hours: 7)
        let (record, _) = check(nil, stored: booked, fresh: moved(booked, minutes: 120), now: dep.addingTimeInterval(-20 * 86_400))
        let change = try XCTUnwrap(ScheduleWatch.change(in: record))
        let rights = ScheduleWatch.rights(change, flight: booked)
        XCTAssertEqual(rights.map(\.regime), [.usDOT])
        XCTAssertTrue(rights[0].items[0].contains("6 hours"), rights[0].items[0])
    }

    // MARK: Alerts and checks

    func testScheduleChangeReplacesTheDelayFromTheSameRetime() {
        let now = dep
        let delay = FlightEvent(date: now, kind: .delay, message: "Departure moved 90 min later")
        let gate = FlightEvent(date: now, kind: .gateChange, message: "Gate B2")
        let change = FlightEvent(date: now, kind: .scheduleChange, message: "Departs later", short: "Departs 11:00, was 09:30")
        XCTAssertEqual(ScheduleWatch.combine([delay, gate], with: change).map(\.kind), [.gateChange, .scheduleChange])
    }

    func testEachScheduleChangeIsAlertedOnce() throws {
        let f = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5)
        let a = FlightEvent(date: dep, kind: .scheduleChange, message: "Departs later", short: "Departs 11:00, was 09:30")
        let b = FlightEvent(date: dep, kind: .scheduleChange, message: "Departs later still", short: "Departs 12:00, was 09:30")
        var lastSent: [String: String] = [:]
        XCTAssertEqual(NotificationPolicy.apply([a], flight: f, lastSent: &lastSent).count, 1)
        XCTAssertEqual(NotificationPolicy.apply([a], flight: f, lastSent: &lastSent).count, 0)
        XCTAssertEqual(NotificationPolicy.apply([b], flight: f, lastSent: &lastSent).count, 1)
        XCTAssertEqual(NotificationPolicy.level(for: .scheduleChange, flight: f, now: dep.addingTimeInterval(-86_400 * 20)), .active)
        let m = try XCTUnwrap(NotificationPolicy.message(events: [a], flight: f, previous: f, now: dep.addingTimeInterval(-86_400)))
        XCTAssertEqual(m.title, String(localized: "\("AA 100") schedule changed"))
        XCTAssertEqual(m.body, "Departs later")
    }

    func testFarFlightsAreCheckedTwiceADayWithinTwoWeeksAndDailyBeyond() throws {
        var f = try leg("AA 100", "AA", "JFK", "LAX", hours: 6.5)
        let now40 = dep.addingTimeInterval(-40 * 86_400)
        XCTAssertTrue(ScheduleWatch.isDue(f, lastCheck: nil, now: now40))
        XCTAssertFalse(ScheduleWatch.isDue(f, lastCheck: now40.addingTimeInterval(-13 * 3600), now: now40))
        XCTAssertTrue(ScheduleWatch.isDue(f, lastCheck: now40.addingTimeInterval(-25 * 3600), now: now40))
        let now10 = dep.addingTimeInterval(-10 * 86_400)
        XCTAssertTrue(ScheduleWatch.isDue(f, lastCheck: now10.addingTimeInterval(-13 * 3600), now: now10))
        // Close flights are refreshed the normal way; very far ones aren't looked up yet.
        XCTAssertFalse(ScheduleWatch.isDue(f, lastCheck: nil, now: dep.addingTimeInterval(-2 * 86_400)))
        XCTAssertFalse(ScheduleWatch.isDue(f, lastCheck: nil, now: dep.addingTimeInterval(-200 * 86_400)))
        f.friendName = "Sam"
        XCTAssertFalse(ScheduleWatch.isDue(f, lastCheck: nil, now: now40))
    }
}
