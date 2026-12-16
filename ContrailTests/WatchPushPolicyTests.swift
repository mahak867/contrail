import XCTest
@testable import Contrail

private func airport(_ code: String, tz: String = "UTC") -> AirportRef {
    AirportRef(iata: code, icao: "", name: code, city: code, country: "IN", lat: 0, lon: 0, tz: tz)
}

private let BLR = airport("BLR"), DEL = airport("DEL"), BOM = airport("BOM")
private let start = Date(timeIntervalSince1970: 1_780_000_000)

private func flight(_ number: String = "CB 1", from: AirportRef = BLR, to: AirportRef = DEL, departs: Date = start, minutes: Double = 150) -> Flight {
    Flight(number: number, airlineName: "Cobalt Air", airlineIATA: "CB",
           departure: FlightEndpoint(airport: from, scheduled: departs),
           arrival: FlightEndpoint(airport: to, scheduled: departs.addingTimeInterval(minutes * 60)))
}

private func snap(_ f: Flight, hoursBefore h: Double) -> WatchPushSnapshot {
    WatchPushSnapshot(f, now: f.departure.scheduled.addingTimeInterval(-h * 3600))
}

final class WatchPushPolicyTests: XCTestCase {

    // MARK: Snapshot and changes

    func testDelayBands() {
        XCTAssertEqual(WatchPushPolicy.delayBand(0), 0)
        XCTAssertEqual(WatchPushPolicy.delayBand(14), 0)
        XCTAssertEqual(WatchPushPolicy.delayBand(15), 1)
        XCTAssertEqual(WatchPushPolicy.delayBand(45), 2)
        XCTAssertEqual(WatchPushPolicy.delayBand(90), 3)
        XCTAssertEqual(WatchPushPolicy.delayBand(300), 4)
        XCTAssertEqual(WatchPushPolicy.delayBand(-10), 0)
        XCTAssertEqual(WatchPushPolicy.delayBand(-20), -1)
    }

    func testStagesFoldPhases() {
        XCTAssertEqual(WatchStage(.scheduled), .before)
        XCTAssertEqual(WatchStage(.checkIn), .before)
        XCTAssertEqual(WatchStage(.gateClosed), .boarding)
        XCTAssertEqual(WatchStage(.taxiOut), .departed)
        XCTAssertEqual(WatchStage(.arrived), .landed)
        XCTAssertTrue(WatchStage.cancelled.isFinal)
        XCTAssertFalse(WatchStage.departed.isFinal)
    }

    func testSameFactsAreNoChangeAndGatesAreNormalized() {
        var f = flight()
        f.departure.gate = "b12 "
        let a = snap(f, hoursBefore: 2)
        f.departure.gate = "B12"
        f.departure.revised = f.departure.scheduled.addingTimeInterval(4 * 60)
        XCTAssertEqual(a.gate, "B12")
        XCTAssertTrue(WatchPushPolicy.changes(from: a, to: snap(f, hoursBefore: 2)).isEmpty, "a 4-minute wobble is not news")
    }

    func testGateMoveAndFirstAssignmentAreChangesButARemovedGateIsNot() {
        var f = flight()
        let none = snap(f, hoursBefore: 2)
        f.departure.gate = "B12"
        let b12 = snap(f, hoursBefore: 2)
        XCTAssertEqual(WatchPushPolicy.changes(from: none, to: b12), [.gate])
        f.departure.gate = "C3"
        XCTAssertEqual(WatchPushPolicy.changes(from: b12, to: snap(f, hoursBefore: 2)), [.gate])
        f.departure.gate = nil
        XCTAssertTrue(WatchPushPolicy.changes(from: b12, to: snap(f, hoursBefore: 2)).isEmpty)
    }

    func testADifferentFlightIsAFlightChange() {
        let a = snap(flight("CB 1"), hoursBefore: 2)
        let b = snap(flight("CB 2", from: DEL, to: BOM), hoursBefore: 2)
        XCTAssertEqual(WatchPushPolicy.changes(from: a, to: b), [.flight])
        XCTAssertEqual(WatchPushPolicy.changes(from: nil, to: b), [.flight])
    }

    func testDelayBandChangeAndStageChange() {
        let base = flight()
        var f = base
        let now = start.addingTimeInterval(-2 * 3600)
        let a = WatchPushSnapshot(f, now: now)
        f.departure.revised = start.addingTimeInterval(40 * 60)
        XCTAssertEqual(WatchPushPolicy.changes(from: a, to: WatchPushSnapshot(f, now: now)), [.delay])
        // Same flight (same id), later on: boarding has started.
        let boarding = WatchPushSnapshot(base, now: start.addingTimeInterval(-20 * 60))
        XCTAssertEqual(WatchPushPolicy.changes(from: a, to: boarding), [.stage])
    }

    // MARK: Push decision

    func testGateChangeNearDepartureIsPushedEvenOnTheLastWakeUp() {
        var f = flight()
        f.departure.gate = "A1"
        let old = snap(f, hoursBefore: 2)
        f.departure.gate = "A9"
        let new = snap(f, hoursBefore: 2)
        let now = start.addingTimeInterval(-2 * 3600)
        XCTAssertTrue(WatchPushPolicy.shouldPush(old: old, new: new, remaining: 1, now: now))
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: old, new: new, remaining: 0, now: now), "no budget, no push")
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: new, new: new, remaining: 50, now: now), "nothing changed")
    }

    func testTheDayBeforeKeepsTheReserve() {
        var f = flight()
        f.departure.gate = "A1"
        let old = snap(f, hoursBefore: 12)
        f.departure.gate = "A9"
        let new = snap(f, hoursBefore: 12)
        let now = start.addingTimeInterval(-12 * 3600)
        XCTAssertTrue(WatchPushPolicy.shouldPush(old: old, new: new, remaining: WatchPushPolicy.reserve + 1, now: now))
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: old, new: new, remaining: WatchPushPolicy.reserve, now: now))
        let farNow = start.addingTimeInterval(-30 * 3600)
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: old, new: new, remaining: 50, now: farNow), "days ahead the context is enough")
    }

    func testNoPushForFriendsFlights() {
        var f = flight()
        f.friendName = "Sam"
        f.departure.gate = "A1"
        let old = snap(f, hoursBefore: 1)
        f.departure.gate = "A9"
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: old, new: snap(f, hoursBefore: 1), remaining: 50, now: start.addingTimeInterval(-3600)))
    }

    func testANewFeaturedFlightIsPushedOnlyWhenItLeavesSoon() {
        let a = snap(flight("CB 1"), hoursBefore: 0)
        let soon = flight("CB 2", from: DEL, to: BOM, departs: start.addingTimeInterval(3 * 3600))
        let later = flight("CB 3", from: DEL, to: BOM, departs: start.addingTimeInterval(20 * 3600))
        XCTAssertTrue(WatchPushPolicy.shouldPush(old: a, new: WatchPushSnapshot(soon, now: start), remaining: 30, now: start))
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: a, new: WatchPushSnapshot(later, now: start), remaining: 30, now: start))
    }

    func testFinishedFlightsStayQuietButABeltAfterLandingIsNews() {
        var f = flight()
        f.phase = .cancelled
        let old = snap(f, hoursBefore: 1)
        f.arrival.baggageBelt = "4"
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: old, new: snap(f, hoursBefore: 1), remaining: 50, now: start.addingTimeInterval(-3600)))

        let landed = flight()
        let afterLanding = FlightClock.landing(landed).addingTimeInterval(60)
        var g = landed
        let before = WatchPushSnapshot(g, now: afterLanding)
        g.arrival.baggageBelt = "7"
        XCTAssertTrue(WatchPushPolicy.shouldPush(old: before, new: WatchPushSnapshot(g, now: afterLanding), remaining: 5, now: afterLanding))
        let longAfter = landed.arrival.best.addingTimeInterval(3 * 3600)
        XCTAssertFalse(WatchPushPolicy.shouldPush(old: before, new: WatchPushSnapshot(g, now: longAfter), remaining: 50, now: longAfter))
    }

    // MARK: Haptics

    func testHapticWordsFromThePlan() {
        XCTAssertEqual(WatchHaptics.pattern(for: .gateChange).map(\.tap), [.directionUp, .directionDown])
        XCTAssertEqual(WatchHaptics.pattern(for: .boarding).map(\.tap), [.start])
        XCTAssertEqual(WatchHaptics.pattern(for: .delayWorse).map(\.tap), [.failure])
        XCTAssertEqual(WatchHaptics.pattern(for: .delayBetter).map(\.tap), [.success])
        XCTAssertEqual(WatchHaptics.pattern(for: .landed).map(\.tap), [.success, .success])
    }

    func testEveryAlertHasItsOwnShortPattern() {
        var seen = Set<[WatchHapticTap]>()
        for k in WatchAlertKind.allCases {
            let p = WatchHaptics.pattern(for: k)
            XCTAssertFalse(p.isEmpty, "\(k)")
            XCTAssertEqual(p.first?.delay, 0, "the first tap plays at once")
            XCTAssertLessThanOrEqual(WatchHaptics.duration(of: k), 1.0, "\(k) is a word, not a sentence")
            XCTAssertTrue(seen.insert(p.map(\.tap)).inserted, "\(k) feels like another alert")
            XCTAssertFalse(k.title.isEmpty)
        }
    }

    func testAlertForEachKindOfNews() {
        let now = start.addingTimeInterval(-2 * 3600)
        var f = flight()
        f.departure.gate = "A1"
        let base = WatchPushSnapshot(f, now: now)

        var g = f; g.departure.gate = "B4"
        XCTAssertEqual(WatchHaptics.alert(from: base, to: WatchPushSnapshot(g, now: now)), .gateChange)

        var d = f; d.departure.revised = start.addingTimeInterval(45 * 60)
        let late = WatchPushSnapshot(d, now: now)
        XCTAssertEqual(WatchHaptics.alert(from: base, to: late), .delayWorse)
        XCTAssertEqual(WatchHaptics.alert(from: late, to: base), .delayBetter)

        var both = d; both.departure.gate = "C2"
        XCTAssertEqual(WatchHaptics.alert(from: base, to: WatchPushSnapshot(both, now: now)), .gateChange, "the gate matters most")

        XCTAssertEqual(WatchHaptics.alert(from: base, to: WatchPushSnapshot(f, now: start.addingTimeInterval(-20 * 60))), .boarding)
        XCTAssertEqual(WatchHaptics.alert(from: WatchPushSnapshot(f, now: start.addingTimeInterval(30 * 60)),
                                          to: WatchPushSnapshot(f, now: FlightClock.landing(f).addingTimeInterval(60))), .landed)

        var c = f; c.phase = .cancelled
        XCTAssertEqual(WatchHaptics.alert(from: base, to: WatchPushSnapshot(c, now: now)), .cancelled)
        XCTAssertNil(WatchHaptics.alert(from: base, to: base))
        XCTAssertNil(WatchHaptics.alert(from: nil, to: base), "a first sighting is not news")
        XCTAssertNil(WatchHaptics.alert(from: base, to: WatchPushSnapshot(flight("CB 9"), now: now)), "another flight is not news")
    }

    func testStrongestAlertAcrossTheList() {
        let now = start.addingTimeInterval(-2 * 3600)
        var a = flight("CB 1"); a.departure.gate = "A1"
        var b = flight("CB 2", from: DEL, to: BOM, departs: start.addingTimeInterval(3600))
        let old = [a.id: WatchPushSnapshot(a, now: now), b.id: WatchPushSnapshot(b, now: now)]
        a.departure.revised = start.addingTimeInterval(20 * 60)
        b.phase = .cancelled
        let s = WatchHaptics.strongest(old: old, new: [WatchPushSnapshot(a, now: now), WatchPushSnapshot(b, now: now)])
        XCTAssertEqual(s?.flightID, b.id)
        XCTAssertEqual(s?.kind, .cancelled)
    }

    // MARK: Payload

    private func heavy(_ f: Flight, events: Int) -> Flight {
        var h = f
        h.notes = "Window seat please"
        h.bookingCode = "ABC123"
        h.seat = "14A"
        h.events = (0..<events).map { FlightEvent(date: start.addingTimeInterval(Double($0)), kind: .note, message: String(repeating: "x", count: 200)) }
        h.gateLog = (0..<6).map { GateSighting(side: "dep", gate: "G\($0)", norm: "G\($0)", at: start.addingTimeInterval(Double($0) * 60)) }
        return h
    }

    func testSlimKeepsWhatTheWatchShows() {
        var f = heavy(flight(), events: 10)
        f.departure.gate = "G5"
        let s = WatchSync.slim(f)
        XCTAssertTrue(s.events.isEmpty)
        XCTAssertNil(s.notes)
        XCTAssertNil(s.bookingCode)
        XCTAssertEqual(s.seat, "14A")
        XCTAssertEqual(s.departure.gate, "G5")
        XCTAssertEqual(s.gateLog?.count, 3)
        XCTAssertEqual(s.lastDepartureGateMove, f.lastDepartureGateMove, "the gate-change flag survives")
        XCTAssertEqual(s.previousDepartureGate, "G4")
    }

    func testContextStaysUnderTheWatchConnectivityLimit() throws {
        let small = [flight()]
        let fit = WatchSync.fit(small, now: start)
        XCTAssertEqual(fit.flights, small, "small lists go as they are")

        let many = (0..<40).map { heavy(flight("CB \($0)", departs: start.addingTimeInterval(Double($0) * 3600)), events: 30) }
        XCTAssertGreaterThan(try SharedStore.encoder.encode(many).count, WatchSync.contextBudget)
        let r = WatchSync.fit(many, now: start)
        XCTAssertLessThanOrEqual(r.data.count, WatchSync.contextBudget)
        XCTAssertFalse(r.flights.isEmpty)
        XCTAssertEqual(try SharedStore.decoder.decode([Flight].self, from: r.data).count, r.flights.count)

        let tight = WatchSync.fit(many, budget: 6_000, now: start)
        XCTAssertLessThanOrEqual(tight.data.count, 6_000)
        XCTAssertTrue(tight.flights.contains { $0.number == "CB 0" }, "the nearest flight is kept")
        XCTAssertFalse(tight.flights.contains { $0.number == "CB 39" }, "the furthest goes first")
    }

    func testFeaturedPayloadRoundTripsAndIsSmall() throws {
        var f = heavy(flight(), events: 40)
        f.departure.gate = "B7"
        let info = WatchFlightInfo(connection: WatchConnection(nextNumber: "CB 2", risk: .tight, marginMinutes: 10))
        let p = try XCTUnwrap(WatchSync.featuredPayload(f, info: info, alert: .gateChange, miles: true, sentAt: start))
        XCTAssertLessThanOrEqual(WatchSync.size(p), WatchSync.complicationBudget)
        let back = try XCTUnwrap(WatchSync.readFeatured(p))
        XCTAssertEqual(back.flight.id, f.id)
        XCTAssertEqual(back.flight.departure.gate, "B7")
        XCTAssertEqual(back.info, info)
        XCTAssertEqual(back.alert, .gateChange)
        XCTAssertEqual(back.miles, true)
        XCTAssertEqual(back.sentAt, start)
        XCTAssertNil(WatchSync.readFeatured([WatchSync.flightsKey: Data()]), "a full context is not a featured flight")
    }

    func testMergeReplacesOrAppends() {
        let a = flight("CB 1"), b = flight("CB 2")
        var a2 = a
        a2.departure.gate = "Z1"
        XCTAssertEqual(WatchSync.merge(a2, into: [a, b]).map(\.departure.gate), ["Z1", nil])
        XCTAssertEqual(WatchSync.merge(b, into: [a]).count, 2)
    }

    // MARK: Notifications

    func testNotificationCategoriesMatchTheIPhone() {
        XCTAssertEqual(Set(WatchNotificationCategory.allCases.map(\.rawValue)),
                       Set(NotificationPolicy.Category.allCases.map(\.rawValue)))
    }

    func testGateNotificationShowsNewGateOldGateAndWalk() {
        let now = start.addingTimeInterval(-3 * 3600)
        var first = flight("CB 1", from: BLR, to: DEL, departs: start.addingTimeInterval(-6 * 3600))
        first.arrival.gate = "C18"
        var next = flight("CB 2", from: DEL, to: BOM, departs: start)
        next.departure.gate = "M11"
        next.departure.terminal = "3"
        next.gateLog = [GateSighting(side: "dep", gate: "M4", norm: "M4", at: now.addingTimeInterval(-3600)),
                        GateSighting(side: "dep", gate: "M11", norm: "M11", at: now.addingTimeInterval(-60))]
        let info = [first.id.uuidString: WatchFlightInfo(connection: WatchConnection(nextNumber: "CB 2", nextGate: "M11", risk: .normal,
                                                                                         marginMinutes: 30, walkMinutes: 12, walkMeasured: true))]
        let m = WatchNotificationModel.make(category: NotificationPolicy.Category.gate.rawValue, title: "CB 2 gate now M11", body: "Was M4",
                                            flight: next, flights: [first, next], info: info, now: now)
        XCTAssertEqual(m.style, .gate)
        XCTAssertEqual(m.tileValue, "M11")
        XCTAssertEqual(m.oldValue, "M4")
        XCTAssertEqual(m.terminal, "3")
        XCTAssertEqual(m.walkMinutes, 12)
        XCTAssertEqual(m.walkText, "Gate to gate 12m")
        XCTAssertEqual(m.haptic, .gateChange)
        XCTAssertEqual(m.route, "DEL → BOM")
        XCTAssertNotNil(m.timeLine)
    }

    func testLandedAndUnknownFlightNotifications() {
        var f = flight()
        f.arrival.gate = "22"
        let m = WatchNotificationModel.make(category: NotificationPolicy.Category.general.rawValue, title: "CB 1 landed", body: "",
                                            flight: f, now: FlightClock.landing(f).addingTimeInterval(60))
        XCTAssertEqual(m.style, .landed)
        XCTAssertEqual(m.tileValue, "22")
        XCTAssertEqual(m.haptic, .landed)

        let plain = WatchNotificationModel.make(category: "something.else", title: "Hello", body: "World", flight: nil, now: start)
        XCTAssertEqual(plain.style, .general)
        XCTAssertNil(plain.tileValue)
        XCTAssertNil(plain.haptic)
    }

    func testDelayNotificationPicksWorseOrBetter() {
        var f = flight()
        f.departure.revised = start.addingTimeInterval(50 * 60)
        let now = start.addingTimeInterval(-3 * 3600)
        let worse = WatchNotificationModel.make(category: NotificationPolicy.Category.delay.rawValue, title: "", body: "", flight: f, now: now)
        XCTAssertEqual(worse.haptic, .delayWorse)
        XCTAssertEqual(worse.delayText, "50m late")
        f.departure.revised = start.addingTimeInterval(-20 * 60)
        XCTAssertEqual(WatchNotificationModel.make(category: NotificationPolicy.Category.delay.rawValue, title: "", body: "", flight: f, now: now).haptic,
                       .delayBetter)
    }

    func testPreviousGateNeedsAMove() {
        var f = flight()
        f.departure.gate = "A1"
        XCTAssertNil(f.previousDepartureGate)
        f.gateLog = [GateSighting(side: "dep", gate: "A1", norm: "A1", at: start)]
        XCTAssertNil(f.previousDepartureGate)
    }

    // MARK: Face (complications and Always On)

    func testFaceBeforeDeparture() {
        var f = flight()
        f.departure.gate = "B12"
        let two = WatchFace.make(f, at: start.addingTimeInterval(-2 * 3600))
        XCTAssertEqual(two.progress, 1.0 / 3.0, accuracy: 0.001)
        XCTAssertEqual(two.center, .text("2h"))
        XCTAssertEqual(two.tone, .calm)
        XCTAssertEqual(two.gate, "B12")
        XCTAssertEqual(two.gateKind, .departure)
        XCTAssertEqual(two.nextLabel, "Boards")
        XCTAssertNotNil(two.timerRange)
        XCTAssertEqual(two.inlineText(now: start.addingTimeInterval(-2 * 3600), tz: .gmt), "CB 1 · Gate B12 · 2h")

        let soon = WatchFace.make(f, at: start.addingTimeInterval(-30 * 60))
        XCTAssertEqual(soon.center, .countdown(start))
        XCTAssertEqual(soon.stage, .boarding)
        XCTAssertNil(WatchFace.make(f, at: start.addingTimeInterval(-10 * 3600)).timerRange, "the ring isn't running yet")
        XCTAssertEqual(WatchFace.make(f, at: start.addingTimeInterval(-50 * 3600)).center, .text("2d"))
    }

    func testFaceTonesAndCenters() {
        var f = flight()
        let now = start.addingTimeInterval(-3600)
        f.gateLog = [GateSighting(side: "dep", gate: "A1", norm: "A1", at: now.addingTimeInterval(-3600)),
                     GateSighting(side: "dep", gate: "B7", norm: "B7", at: now.addingTimeInterval(-5 * 60))]
        f.departure.gate = "B7"
        let moved = WatchFace.make(f, at: now)
        XCTAssertTrue(moved.gateChanged)
        XCTAssertEqual(moved.tone, .attention)
        XCTAssertFalse(WatchFace.make(f, at: now.addingTimeInterval(40 * 60)).gateChanged, "the flag lasts 30 minutes")

        let air = WatchFace.make(flight(), at: start.addingTimeInterval(60 * 60))
        XCTAssertEqual(air.center, .destination("DEL"))
        XCTAssertEqual(air.stage, .departed)
        XCTAssertGreaterThan(air.progress, 0)
        XCTAssertLessThan(air.progress, 1)

        var landed = flight()
        landed.arrival.baggageBelt = "5"
        let done = WatchFace.make(landed, at: landed.arrival.best.addingTimeInterval(60))
        XCTAssertEqual(done.center, .check)
        XCTAssertEqual(done.tone, .done)
        XCTAssertEqual(done.progress, 1)
        XCTAssertEqual(done.gateKind, .belt)

        var c = flight()
        c.phase = .cancelled
        let x = WatchFace.make(c, at: now)
        XCTAssertEqual(x.center, .cross)
        XCTAssertEqual(x.tone, .alert)
        XCTAssertEqual(x.progress, 0)
        XCTAssertNil(x.nextLabel)
    }

    func testFaceTurnsOrangeForATightConnectionOrABigDelay() {
        let now = start.addingTimeInterval(-2 * 3600)
        let tight = WatchFlightInfo(connection: WatchConnection(nextNumber: "CB 2", risk: .risky, marginMinutes: -5))
        XCTAssertEqual(WatchFace.make(flight(), info: tight, at: now).tone, .attention)
        var d = flight()
        d.departure.revised = start.addingTimeInterval(20 * 60)
        XCTAssertEqual(WatchFace.make(d, at: now).tone, .attention)
    }

    // MARK: Last-known state

    func testStaleGatesAndCheckedText() {
        var f = flight()
        f.source = .live
        f.departure.gate = "B12"
        let now = start.addingTimeInterval(-2 * 3600)
        f.setStamp(.depGate, source: "Test", at: now.addingTimeInterval(-2 * 3600), changed: true)
        f.setStamp(.status, source: "Test", at: now.addingTimeInterval(-25 * 60), changed: false)
        XCTAssertTrue(WatchFreshness.gateIsStale(f, now: now))
        XCTAssertTrue(WatchFace.make(f, at: now).gateStale)
        XCTAssertEqual(WatchFreshness.checkedText(f, now: now), "Checked 25m ago")
        f.setStamp(.depGate, source: "Test", at: now.addingTimeInterval(-60), changed: false)
        f.setStamp(.status, source: "Test", at: now.addingTimeInterval(-60), changed: false)
        XCTAssertFalse(WatchFreshness.gateIsStale(f, now: now))
        XCTAssertNil(WatchFreshness.checkedText(f, now: now))

        var manual = flight()
        manual.departure.gate = "A1"
        XCTAssertFalse(WatchFreshness.gateIsStale(manual, now: now), "your own entries never go stale")
    }

    func testOfflineAfterHalfAnHour() {
        XCTAssertFalse(WatchFreshness.isOffline(lastSync: nil, now: start))
        XCTAssertFalse(WatchFreshness.isOffline(lastSync: start.addingTimeInterval(-20 * 60), now: start))
        XCTAssertTrue(WatchFreshness.isOffline(lastSync: start.addingTimeInterval(-31 * 60), now: start))
        XCTAssertNil(WatchFreshness.offlineText(lastSync: start.addingTimeInterval(-60), now: start))
        XCTAssertNotNil(WatchFreshness.offlineText(lastSync: start.addingTimeInterval(-3600), now: start))
    }
}
