import XCTest
@testable import Contrail

// MARK: - Helpers

private func airport(_ code: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "", lat: 0, lon: 0, tz: tz)
}

private let LHR = airport("LHR", tz: "Europe/London")
private let JFK = airport("JFK", tz: "America/New_York")
private let london = TimeZone(identifier: "Europe/London")!
private let newYork = TimeZone(identifier: "America/New_York")!
private let t0 = ISO8601DateFormatter().date(from: "2026-06-01T10:00:00Z")!

/// A flight that departs `hours` after `t0`, with an optional delay in minutes and gate.
private func flight(hours: Double = 1, delay: Int = 0, gate: String? = "B12", friend: String? = nil) -> Flight {
    let dep = t0.addingTimeInterval(hours * 3600)
    var d = FlightEndpoint(airport: LHR, scheduled: dep)
    if delay != 0 { d.revised = dep.addingTimeInterval(Double(delay) * 60) }
    d.gate = gate
    var f = Flight(number: "BA 117", airlineName: "Test", airlineIATA: "BA", departure: d,
                   arrival: FlightEndpoint(airport: JFK, scheduled: dep.addingTimeInterval(8 * 3600)))
    f.friendName = friend
    return f
}

private func event(_ kind: FlightEvent.Kind, short: String? = nil) -> FlightEvent {
    FlightEvent(date: t0, kind: kind, message: "message", short: short)
}

final class NotificationPolicyTests: XCTestCase {

    // MARK: Priority

    func testGateChangeIsTimeSensitiveOnlyWithinTwoHours() {
        XCTAssertEqual(NotificationPolicy.level(for: .gateChange, flight: flight(hours: 1.5), now: t0), .timeSensitive)
        XCTAssertEqual(NotificationPolicy.level(for: .gateChange, flight: flight(hours: 3), now: t0), .active)
    }

    func testDelayNeedsThirtyMinutesAndSixHours() {
        XCTAssertEqual(NotificationPolicy.level(for: .delay, flight: flight(hours: 4, delay: 30), now: t0), .timeSensitive)
        XCTAssertEqual(NotificationPolicy.level(for: .delay, flight: flight(hours: 4, delay: 29), now: t0), .active)
        XCTAssertEqual(NotificationPolicy.level(for: .delay, flight: flight(hours: 8, delay: 60), now: t0), .active)
    }

    func testCancelledDivertedBoardingAlwaysTimeSensitive() {
        for k in [FlightEvent.Kind.cancelled, .diverted, .boarding] {
            XCTAssertEqual(NotificationPolicy.level(for: k, flight: flight(hours: 30), now: t0), .timeSensitive)
        }
    }

    func testQuietKindsAndFriends() {
        XCTAssertEqual(NotificationPolicy.level(for: .tailAssigned, flight: flight(), now: t0), .passive)
        XCTAssertEqual(NotificationPolicy.level(for: .baggageBelt, flight: flight(), now: t0), .active)
        XCTAssertEqual(NotificationPolicy.level(for: .cancelled, flight: flight(friend: "Sam"), now: t0), .active)
    }

    func testRelevanceRanksLouderAndNearerFlightsHigher() {
        let near = flight(hours: 1), far = flight(hours: 20)
        XCTAssertGreaterThan(NotificationPolicy.relevance(level: .timeSensitive, flight: far, now: t0),
                             NotificationPolicy.relevance(level: .active, flight: near, now: t0))
        XCTAssertGreaterThan(NotificationPolicy.relevance(level: .active, flight: near, now: t0),
                             NotificationPolicy.relevance(level: .active, flight: far, now: t0))
        XCTAssertLessThan(NotificationPolicy.relevance(level: .active, flight: flight(friend: "Sam"), now: t0),
                          NotificationPolicy.relevance(level: .active, flight: near, now: t0))
        XCTAssertLessThanOrEqual(NotificationPolicy.relevance(level: .timeSensitive, flight: near, now: t0), 1)
    }

    // MARK: Copy

    func testGateChangeCopy() throws {
        let old = flight(gate: "B12"), new = flight(gate: "C3")
        let m = try XCTUnwrap(NotificationPolicy.message(events: [event(.gateChange)], flight: new, previous: old, now: t0, device: london))
        XCTAssertEqual(m.title, "BA 117 gate now C3")
        XCTAssertLessThanOrEqual(m.title.split(separator: " ").count, 6)
        XCTAssertTrue(m.body.contains("B12") && m.body.contains("C3"))
        XCTAssertFalse((m.title + m.body).contains("!"))
        XCTAssertEqual(m.level, .timeSensitive)
        XCTAssertEqual(m.category, .gate)
        XCTAssertFalse(m.critical)
    }

    func testFirstGateAssignmentHasNoOldGate() throws {
        let m = try XCTUnwrap(NotificationPolicy.message(events: [event(.gateChange)], flight: flight(gate: "C3"), previous: flight(gate: nil), now: t0, device: london))
        XCTAssertTrue(m.body.hasPrefix("Gate C3"))
        XCTAssertFalse(m.body.contains("→"))
    }

    func testZoneShownOnlyWhenItDiffersFromDevice() throws {
        let new = flight(gate: "C3")
        let abbrev = Fmt.tzAbbrev(new.departure.best, tz: london)
        let away = try XCTUnwrap(NotificationPolicy.message(events: [event(.gateChange)], flight: new, previous: flight(), now: t0, device: newYork))
        XCTAssertTrue(away.body.contains(abbrev))
        let home = try XCTUnwrap(NotificationPolicy.message(events: [event(.gateChange)], flight: new, previous: flight(), now: t0, device: london))
        XCTAssertFalse(home.body.contains(abbrev))
    }

    func testDelayCopyStatesNewAndOldTime() throws {
        let old = flight(hours: 4), new = flight(hours: 4, delay: 35)
        let m = try XCTUnwrap(NotificationPolicy.message(events: [event(.delay)], flight: new, previous: old, now: t0, device: london))
        XCTAssertEqual(m.title, "BA 117 delayed 35 min")
        XCTAssertTrue(m.body.contains(Fmt.time(new.departure.best, tz: london)))
        XCTAssertTrue(m.body.contains(Fmt.time(old.departure.best, tz: london)))
        XCTAssertEqual(m.level, .timeSensitive)
    }

    func testCancelledIsCritical() throws {
        var new = flight()
        new.phase = .cancelled
        let m = try XCTUnwrap(NotificationPolicy.message(events: [event(.cancelled)], flight: new, previous: flight(), now: t0, device: london))
        XCTAssertTrue(m.critical)
        XCTAssertEqual(m.category, .cancelled)
        XCTAssertTrue(m.body.contains("JFK"))
    }

    func testSeveralChangesBecomeOneNotification() throws {
        let old = flight(hours: 1, gate: "B12"), new = flight(hours: 1, delay: 25, gate: "C3")
        let events = [event(.delay, short: "Delayed 25 min"), event(.gateChange, short: "Gate B12 → C3")]
        let m = try XCTUnwrap(NotificationPolicy.message(events: events, flight: new, previous: old, now: t0, device: london))
        XCTAssertEqual(m.category, .combined)
        XCTAssertEqual(m.title, "BA 117 gate now C3 (+1)")
        XCTAssertTrue(m.body.contains("Gate B12 → C3") && m.body.contains("Delayed 25 min"))
        XCTAssertEqual(m.level, .timeSensitive)
        XCTAssertNil(NotificationPolicy.message(events: [], flight: new, previous: old, now: t0))
    }

    func testFriendTitleIsPrefixedAndNeverTimeSensitive() throws {
        let f = flight(friend: "Sam")
        let m = try XCTUnwrap(NotificationPolicy.message(events: [event(.landed)], flight: f, previous: f, now: t0, device: london))
        XCTAssertTrue(m.title.hasPrefix("Sam: "))
        XCTAssertNotEqual(m.level, .timeSensitive)
    }

    // MARK: Dedupe

    func testSameFactIsSentOnce() {
        let f = flight(gate: "C3")
        var last: [String: String] = [:]
        XCTAssertEqual(NotificationPolicy.apply([event(.gateChange)], flight: f, lastSent: &last).count, 1)
        XCTAssertTrue(NotificationPolicy.apply([event(.gateChange)], flight: f, lastSent: &last).isEmpty)
        // A different gate is a new fact.
        XCTAssertEqual(NotificationPolicy.apply([event(.gateChange)], flight: flight(gate: "D1").withID(f.id), lastSent: &last).count, 1)
    }

    func testSameGateWrittenDifferentlyIsTheSameFact() {
        var last: [String: String] = [:]
        let a = flight(gate: "B12"), b = flight(gate: "b-12").withID(a.id)
        XCTAssertEqual(NotificationPolicy.apply([event(.gateChange)], flight: a, lastSent: &last).count, 1)
        XCTAssertTrue(NotificationPolicy.apply([event(.gateChange)], flight: b, lastSent: &last).isEmpty)
    }

    func testDuplicateKindsInOneRefreshCollapse() {
        var last: [String: String] = [:]
        let kept = NotificationPolicy.apply([event(.delay), event(.delay), event(.cancelled)], flight: flight(delay: 40), lastSent: &last)
        XCTAssertEqual(kept.map(\.kind), [.delay, .cancelled])
    }

    func testGateFlipBackIsSuppressed() {
        var f = flight(gate: "C3")
        f.gateLog = [GateSighting(side: "dep", gate: "C3", norm: "C3", at: t0),
                     GateSighting(side: "dep", gate: "B12", norm: "B12", at: t0.addingTimeInterval(300)),
                     GateSighting(side: "dep", gate: "C3", norm: "C3", at: t0.addingTimeInterval(600))]
        var last: [String: String] = [:]
        XCTAssertTrue(NotificationPolicy.apply([event(.gateChange)], flight: f, lastSent: &last).isEmpty)
        XCTAssertTrue(last.isEmpty)
    }

    func testRemindersCountElapsedTimeSoATimeZoneChangeDoesNotMoveThem() {
        let boarding = t0.addingTimeInterval(5 * 3600)
        XCTAssertEqual(NotificationPolicy.reminderDelay(until: boarding, now: t0), 5 * 3600)
        // The same moment, whatever zone the device is in when it fires: nothing here depends on a calendar.
        XCTAssertEqual(NotificationPolicy.reminderDelay(until: boarding, now: t0.addingTimeInterval(3600)), 4 * 3600)
        // A moment that has passed is not scheduled; one a fraction of a second away still goes off.
        XCTAssertNil(NotificationPolicy.reminderDelay(until: t0, now: t0))
        XCTAssertNil(NotificationPolicy.reminderDelay(until: t0.addingTimeInterval(-60), now: t0))
        XCTAssertEqual(NotificationPolicy.reminderDelay(until: t0.addingTimeInterval(0.2), now: t0), 1)
    }
}

private extension Flight {
    func withID(_ id: UUID) -> Flight { var f = self; f.id = id; return f }
}
