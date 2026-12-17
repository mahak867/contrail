import XCTest
@testable import Contrail

private let db = AirportDatabase.shared
// 2027-01-12 10:00 UTC
private let T0 = Date(timeIntervalSince1970: 1_799_748_000)

private func flight(depart: Date, hours: Double = 2, from: String = "LHR", to: String = "EDI", friend: String? = nil) -> Flight {
    var f = Flight(number: "BA 1", airlineName: "Test Air", airlineIATA: "BA",
                   departure: FlightEndpoint(airport: db.airport(from)!, scheduled: depart),
                   arrival: FlightEndpoint(airport: db.airport(to)!, scheduled: depart.addingTimeInterval(hours * 3600)))
    f.friendName = friend
    return f
}

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

final class FocusFilterTests: XCTestCase {
    func testOnlyTodayKeepsFlightsThatTouchToday() {
        let morning = flight(depart: T0.addingTimeInterval(-3 * 3600))                    // 07:00 today
        let overnight = flight(depart: T0.addingTimeInterval(-14 * 3600), hours: 12)      // left yesterday, lands today
        let tonight = flight(depart: T0.addingTimeInterval(11 * 3600))                    // 21:00 today
        let tomorrow = flight(depart: T0.addingTimeInterval(20 * 3600))                   // 06:00 tomorrow
        let lastWeek = flight(depart: T0.addingTimeInterval(-7 * 24 * 3600))
        let all = [lastWeek, overnight, morning, tonight, tomorrow]
        var s = FocusFilterState()
        XCTAssertEqual(s.visibleOwnFlights(all, now: T0, calendar: utc).map(\.id), all.map(\.id), "off: everything")
        XCTAssertTrue(s.showsPastFlights)
        s.onlyToday = true
        XCTAssertEqual(s.visibleOwnFlights(all, now: T0, calendar: utc).map(\.id), [overnight.id, morning.id, tonight.id])
        XCTAssertFalse(s.showsPastFlights)
    }

    func testQuietRoutineTurnsAllAlertsIntoUrgentOnly() {
        var s = FocusFilterState()
        XCTAssertEqual(s.effectiveAlertLevel(.everything), .everything)
        s.quietRoutine = true
        XCTAssertEqual(s.effectiveAlertLevel(.everything), .important)
        XCTAssertEqual(s.effectiveAlertLevel(.important), .important)
        XCTAssertEqual(s.effectiveAlertLevel(.muted), .muted, "a quieter choice for the flight stays")
        // What that means for reminders and alerts.
        let level = s.effectiveAlertLevel(.everything)
        XCTAssertFalse(NotificationPolicy.allowsReminder("checkin", level: level))
        XCTAssertFalse(NotificationPolicy.allowsReminder("brief", level: level))
        XCTAssertTrue(NotificationPolicy.allowsReminder("boarding", level: level))
        let routine = NotificationPolicy.Message(title: "", body: "", level: .active, category: .general, relevance: 0.5, critical: false)
        let urgent = NotificationPolicy.Message(title: "", body: "", level: .timeSensitive, category: .gate, relevance: 0.9, critical: false)
        XCTAssertFalse(NotificationPolicy.allows(routine, level: level))
        XCTAssertTrue(NotificationPolicy.allows(urgent, level: level))
    }

    func testLiveActivityGoesToTheNextFlightWithinSixHours() {
        let soon = flight(depart: T0.addingTimeInterval(2 * 3600))
        let later = flight(depart: T0.addingTimeInterval(4 * 3600))
        let tomorrow = flight(depart: T0.addingTimeInterval(26 * 3600))
        let friend = flight(depart: T0.addingTimeInterval(1 * 3600), friend: "Sam")
        var s = FocusFilterState()
        XCTAssertNil(s.liveActivityFlight(in: [soon], now: T0), "off")
        s.startLiveActivity = true
        XCTAssertEqual(s.liveActivityFlight(in: [later, tomorrow, soon, friend], now: T0)?.id, soon.id)
        XCTAssertNil(s.liveActivityFlight(in: [tomorrow, friend], now: T0))
        XCTAssertEqual(s.liveActivityFlight(in: [soon, later], now: T0, excluding: [soon.id])?.id, later.id, "sample flights are skipped")
        var cancelled = soon
        cancelled.phase = .cancelled
        XCTAssertNil(s.liveActivityFlight(in: [cancelled], now: T0))
        let inTheAir = flight(depart: T0.addingTimeInterval(-1 * 3600), hours: 3)
        XCTAssertEqual(s.liveActivityFlight(in: [inTheAir, later], now: T0)?.id, inTheAir.id)
    }

    func testBriefHoldEndsWhenTheSleepFocusEnds() {
        let asleep = FocusFilterState(briefAfterFocus: true)
        XCTAssertTrue(FocusFilterState().endsBriefHold(from: asleep))
        XCTAssertTrue(FocusFilterState(onlyToday: true).endsBriefHold(from: asleep), "switching to another Focus ends it too")
        XCTAssertFalse(asleep.endsBriefHold(from: asleep))
        XCTAssertFalse(asleep.endsBriefHold(from: FocusFilterState()))
        XCTAssertFalse(FocusFilterState().endsBriefHold(from: FocusFilterState()))
    }

    func testMorningBriefOnWakeOnlyOnDepartureDay() {
        let london = TimeZone(identifier: "Europe/London")!
        let wake = T0.addingTimeInterval(-3 * 3600)    // 07:00 London
        XCTAssertTrue(SleepBrief.deliversOnWake(departure: T0.addingTimeInterval(5 * 3600), departureTZ: london, now: wake))
        XCTAssertFalse(SleepBrief.deliversOnWake(departure: T0.addingTimeInterval(20 * 3600), departureTZ: london, now: wake), "tomorrow")
        XCTAssertFalse(SleepBrief.deliversOnWake(departure: wake.addingTimeInterval(30 * 60), departureTZ: london, now: wake), "too close")
        let night = T0.addingTimeInterval(-9 * 3600)   // 01:00 London: a nap ending, not the morning
        XCTAssertFalse(SleepBrief.deliversOnWake(departure: T0.addingTimeInterval(5 * 3600), departureTZ: london, now: night))
        XCTAssertFalse(SleepBrief.deliversOnWake(departure: wake.addingTimeInterval(-1800), departureTZ: london, now: wake), "already gone")
    }

    func testOnWakeRecordIsPerFlightAndDay() throws {
        let suite = "contrail.tests.sleepbrief.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let f = flight(depart: T0.addingTimeInterval(5 * 3600))
        XCTAssertFalse(SleepBrief.deliveredToday(f, now: T0, defaults: defaults))
        SleepBrief.markDelivered(f, now: T0, defaults: defaults)
        XCTAssertTrue(SleepBrief.deliveredToday(f, now: T0.addingTimeInterval(3600), defaults: defaults))
        XCTAssertFalse(SleepBrief.deliveredToday(f, now: T0.addingTimeInterval(24 * 3600), defaults: defaults), "next day")
        XCTAssertFalse(SleepBrief.deliveredToday(flight(depart: T0), now: T0, defaults: defaults), "another flight")
    }

    func testOlderSavedStateStillLoads() throws {
        let suite = "contrail.tests.focus2.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"hideFriends":true,"muteFriendAlerts":false}"#.utf8), forKey: "focus.filter")
        let s = FocusFilterState.load(defaults)
        XCTAssertTrue(s.hideFriends)
        XCTAssertFalse(s.onlyToday || s.quietRoutine || s.startLiveActivity || s.briefAfterFocus)
        let full = FocusFilterState(hideFriends: false, muteFriendAlerts: true, onlyToday: true, startLiveActivity: true, quietRoutine: true, briefAfterFocus: true)
        full.save(defaults)
        XCTAssertEqual(FocusFilterState.load(defaults), full)
    }
}
