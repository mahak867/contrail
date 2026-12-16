import XCTest
import CryptoKit
@testable import ContrailMac

// The same fixed key as BackendClientTests and backend/test/crypto.test.ts: bytes 0...31.
private let vectorKey = MacSyncKey(key: Data((0..<32).map { UInt8($0) }))!

private func macAirport(_ code: String, tz: String = "UTC") -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "X", lat: 0, lon: 0, tz: tz)
}

private func macFlight(_ number: String = "UA 841", dep: Date, hours: Double = 2, from: String = "SFO", to: String = "NRT",
                       tz: String = "UTC", gate: String? = nil) -> Flight {
    var f = Flight(number: number, airlineName: "Test", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: macAirport(from, tz: tz), scheduled: dep),
                   arrival: FlightEndpoint(airport: macAirport(to), scheduled: dep.addingTimeInterval(hours * 3600)))
    f.departure.gate = gate
    return f
}

final class MacSyncTests: XCTestCase {
    func testKeyDerivationMatchesTheIPhone() {
        XCTAssertEqual(vectorKey.authToken, "3f2d4bbd06cca589d53519ed1042cdb974d9e7dbd6f1761bfe7eb5a647e510d3")
        XCTAssertEqual(MacEncoding.hex(vectorKey.encryptionKey.withUnsafeBytes { Data($0) }),
                       "53a68597670a9b5f489339e6bc3627973cd9e828f069cf05f1f9542c95cc8414")
    }

    func testOpensADocumentSealedByTheIPhone() throws {
        let plain = try vectorKey.open("BwcHBwcHBwcHBwcHsZ8Yt4J/qE/vVchDI8zgCOvYhOVHpl0=")
        XCTAssertEqual(String(data: plain, encoding: .utf8), #"{"v":1}"#)
        XCTAssertThrowsError(try MacSyncKey(key: Data(repeating: 9, count: 32))!.open("BwcHBwcHBwcHBwcHsZ8Yt4J/qE/vVchDI8zgCOvYhOVHpl0="))
        XCTAssertThrowsError(try vectorKey.open("not base64"))
    }

    func testReadsAnExportedKeyAndRejectsATypo() {
        let s = "CS1-AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh9jDQ"
        XCTAssertEqual(vectorKey.exportString, s)
        XCTAssertEqual(MacSyncKey(exported: " " + String(s.prefix(20)) + "\n" + String(s.dropFirst(20))), vectorKey)
        XCTAssertNil(MacSyncKey(exported: String(s.dropLast()) + "A"))
        XCTAssertNil(MacSyncKey(exported: "hello"))
    }

    func testDecodesTheSyncedListSkippingDeletedAndUnreadableFlights() throws {
        let f = macFlight(dep: Date(timeIntervalSince1970: 1_900_000_000))
        let flightJSON = try JSONSerialization.jsonObject(with: SharedStore.encoder.encode(f))
        let entries: [[String: Any]] = [
            ["id": f.id.uuidString, "updatedAt": 1, "deleted": false, "flight": flightJSON],
            ["id": UUID().uuidString, "updatedAt": 2, "deleted": true],
            ["id": UUID().uuidString, "updatedAt": 3, "deleted": false, "flight": ["writtenBy": "a newer version"]],
        ]
        let doc: [String: Any] = ["v": 1, "entries": entries, "settingsJSON": "{}"]
        let data = try JSONSerialization.data(withJSONObject: doc)
        // Sealed the way the iPhone seals it, then opened by the Mac.
        let box = try AES.GCM.seal(data, using: vectorKey.encryptionKey, authenticating: MacSyncKey.documentAAD)
        let blob = try XCTUnwrap(box.combined).base64EncodedString()
        let flights = try MacSyncDocument.decode(try vectorKey.open(blob)).flights
        XCTAssertEqual(flights, [f])
        XCTAssertThrowsError(try MacSyncDocument.decode(Data("[]".utf8)))
    }

    func testServerAddressAndRequests() throws {
        XCTAssertEqual(MacSyncClient.normalizedBaseURL(" contrail.example.workers.dev/ ")?.absoluteString, "https://contrail.example.workers.dev")
        XCTAssertNil(MacSyncClient.normalizedBaseURL("http://contrail.example.workers.dev"))
        XCTAssertNil(MacSyncClient.normalizedBaseURL("https://localhost"))
        XCTAssertNil(MacSyncClient.normalizedBaseURL("https://a.example.com/?x=1"))
        let c = MacSyncClient(baseURL: URL(string: "https://example.com/api")!, key: vectorKey)
        let feed = c.feedRequest(since: 1234.9)
        XCTAssertEqual(feed.url?.absoluteString, "https://example.com/api/v1/feed?since=1234")
        XCTAssertEqual(feed.httpMethod, "GET")
        XCTAssertEqual(feed.value(forHTTPHeaderField: "Authorization"), "Bearer 3f2d4bbd06cca589d53519ed1042cdb974d9e7dbd6f1761bfe7eb5a647e510d3")
        XCTAssertEqual(c.syncRequest().url?.path, "/api/v1/sync")
    }
}

final class MacLogicTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)

    func testMenuBarTitle() {
        XCTAssertEqual(MacMenuBar.title(for: nil, now: now), "")
        let soon = macFlight(dep: now.addingTimeInterval(2 * 3600 + 300), gate: "G12")
        let t = MacMenuBar.title(for: soon, now: now)
        XCTAssertTrue(t.hasPrefix("UA 841"), t)
        XCTAssertTrue(t.contains("G12"), t)
        XCTAssertTrue(t.hasSuffix(Fmt.duration(2 * 3600 + 300)), t)

        var late = soon
        late.departure.revised = soon.departure.scheduled.addingTimeInterval(40 * 60)
        XCTAssertTrue(MacMenuBar.title(for: late, now: now).contains(Fmt.delay(40)))

        let far = macFlight(dep: now.addingTimeInterval(3 * 86400))
        XCTAssertTrue(MacMenuBar.title(for: far, now: now).hasSuffix(Fmt.day(far.departure.best, tz: far.departure.airport.timeZone)))

        let air = macFlight(dep: now.addingTimeInterval(-3600), hours: 5)
        XCTAssertTrue(MacMenuBar.title(for: air, now: now).contains(Fmt.relative(FlightClock.landing(air), now: now)))
    }

    func testCountdownSwitchesToADayFarAhead() {
        XCTAssertEqual(MacMenuBar.countdown(to: now.addingTimeInterval(3900), tz: .gmt, now: now), Fmt.duration(3900))
        XCTAssertEqual(MacMenuBar.countdown(to: now.addingTimeInterval(30 * 3600), tz: .gmt, now: now),
                       Fmt.day(now.addingTimeInterval(30 * 3600), tz: .gmt))
    }

    func testGateChangeAndFirstGate() {
        let old = macFlight(dep: now.addingTimeInterval(3 * 3600), gate: "A1")
        var new = old
        new.departure.gate = "B2"
        let alerts = MacAlerts.changes(old: [old], new: [new], previousCheck: now.addingTimeInterval(-300), now: now)
        XCTAssertEqual(alerts.map(\.kind), [.gate])
        XCTAssertTrue(alerts[0].key.hasSuffix("|gate|B2"))
        XCTAssertTrue(alerts[0].body.contains("A1") && alerts[0].body.contains("B2"), alerts[0].body)

        var none = old
        none.departure.gate = nil
        let first = MacAlerts.changes(old: [none], new: [new], previousCheck: now.addingTimeInterval(-300), now: now)
        XCTAssertEqual(first.map(\.kind), [.gate])
        XCTAssertFalse(first[0].body.contains("A1"))

        var same = old
        same.departure.gate = "Gate a01"
        XCTAssertTrue(MacAlerts.changes(old: [old], new: [same], previousCheck: now, now: now).isEmpty)
    }

    func testDelayAlertsOnlyForARealJump() {
        let old = macFlight(dep: now.addingTimeInterval(4 * 3600))
        var late = old
        late.departure.revised = old.departure.scheduled.addingTimeInterval(25 * 60)
        let a = MacAlerts.changes(old: [old], new: [late], previousCheck: now, now: now)
        XCTAssertEqual(a.map(\.kind), [.delay])
        XCTAssertTrue(a[0].key.hasSuffix("|delay|1"))

        var slightlyLater = late
        slightlyLater.departure.revised = old.departure.scheduled.addingTimeInterval(35 * 60)
        XCTAssertTrue(MacAlerts.changes(old: [late], new: [slightlyLater], previousCheck: now, now: now).isEmpty)
    }

    func testBoardingStartsAndOnlyOnce() {
        let f = macFlight(dep: now.addingTimeInterval(30 * 60), gate: "C3")
        let a = MacAlerts.changes(old: [f], new: [f], previousCheck: now.addingTimeInterval(-10 * 60), now: now)
        XCTAssertEqual(a.map(\.kind), [.boarding])
        XCTAssertTrue(a[0].body.contains("C3"))
        XCTAssertTrue(MacAlerts.changes(old: [f], new: [f], previousCheck: now.addingTimeInterval(-60), now: now).isEmpty)
    }

    func testNoAlertsForFriendsOrAfterDeparture() {
        var friend = macFlight(dep: now.addingTimeInterval(3 * 3600), gate: "A1")
        friend.friendName = "Sam"
        var moved = friend
        moved.departure.gate = "B2"
        XCTAssertTrue(MacAlerts.changes(old: [friend], new: [moved], previousCheck: now, now: now).isEmpty)

        let gone = macFlight(dep: now.addingTimeInterval(-3600), hours: 5, gate: "A1")
        var goneMoved = gone
        goneMoved.departure.gate = "B2"
        XCTAssertTrue(MacAlerts.changes(old: [gone], new: [goneMoved], previousCheck: now, now: now).isEmpty)
    }

    func testMergeKeepsYourDetailsAndKnownGates() {
        var mine = macFlight("UA 841", dep: now.addingTimeInterval(3600), gate: "G1")
        mine.seat = "12A"
        mine.notes = "Window"
        mine.departure.terminal = "I"
        var fresh = macFlight("UA841", dep: now.addingTimeInterval(3600))
        fresh.departure.revised = fresh.departure.scheduled.addingTimeInterval(600)
        fresh.arrival.gate = "55"
        let m = MacFlightMerge.apply(fresh, onto: mine)
        XCTAssertEqual(m.id, mine.id)
        XCTAssertEqual(m.number, "UA 841")
        XCTAssertEqual(m.seat, "12A")
        XCTAssertEqual(m.notes, "Window")
        XCTAssertEqual(m.departure.gate, "G1")
        XCTAssertEqual(m.departure.terminal, "I")
        XCTAssertEqual(m.arrival.gate, "55")
        XCTAssertEqual(m.departure.delayMinutes, 10)

        let otherDay = macFlight("UA 841", dep: now.addingTimeInterval(3 * 86400))
        XCTAssertEqual(MacFlightMerge.apply(otherDay, onto: mine), mine)
    }

    func testCombineKeepsFresherDataTheMacAlreadyHas() {
        var remote = macFlight(dep: now.addingTimeInterval(3600), gate: "A1")
        remote.lastUpdated = now.addingTimeInterval(-3600)
        remote.seat = "3C"
        var current = remote
        current.departure.gate = "B7"
        current.lastUpdated = now
        XCTAssertEqual(MacFlightMerge.combine(remote: [remote], current: [current])[0].departure.gate, "B7")
        XCTAssertEqual(MacFlightMerge.combine(remote: [remote], current: [current])[0].seat, "3C")
        current.lastUpdated = now.addingTimeInterval(-7200)
        XCTAssertEqual(MacFlightMerge.combine(remote: [remote], current: [current])[0].departure.gate, "A1")
    }

    func testFeedKeyAndPick() throws {
        let la = "America/Los_Angeles"
        // 21:00 UTC on 17 March is 14:00 in San Francisco.
        var f = macFlight("UA 841", dep: Date(timeIntervalSince1970: 1_900_000_000), from: "SFO", to: "NRT", tz: la)
        f.departure.scheduled = try XCTUnwrap(DateParse.parse("2030-03-17 21:00Z"))
        XCTAssertEqual(MacFeedPick.watchKey(for: f), "UA841|2030-03-17")
        f.operatingNumber = "NH 7"
        XCTAssertEqual(MacFeedPick.watchKey(for: f), "NH7|2030-03-17")

        let json = """
        [{"number":"UA 841","status":"Expected","departure":{"airport":{"iata":"SFO"},"scheduledTime":{"utc":"2030-03-17 21:00Z"},"gate":"G1"},
          "arrival":{"airport":{"iata":"NRT"},"scheduledTime":{"utc":"2030-03-18 07:00Z"}}},
         {"number":"UA 841","status":"Expected","departure":{"airport":{"iata":"LAX"},"scheduledTime":{"utc":"2030-03-17 21:00Z"},"gate":"X9"},
          "arrival":{"airport":{"iata":"NRT"},"scheduledTime":{"utc":"2030-03-18 07:00Z"}}}]
        """
        let at = Date(timeIntervalSince1970: 1_900_000_000)
        let picked = try XCTUnwrap(MacFeedPick.pick(statusJSON: json, for: f, fetchedAt: at))
        XCTAssertEqual(picked.departure.gate, "G1")
        XCTAssertEqual(picked.lastUpdated, at)
        XCTAssertNil(MacFeedPick.pick(statusJSON: "nonsense", for: f, fetchedAt: at))
    }

    func testProviderRefreshOnlyWhenItMatters() {
        var f = macFlight(dep: now.addingTimeInterval(2 * 3600))
        XCTAssertFalse(MacSchedule.needsProviderRefresh(f, now: now), "only live flights")
        f.source = .live
        XCTAssertTrue(MacSchedule.needsProviderRefresh(f, now: now), "never updated")
        f.lastUpdated = now.addingTimeInterval(-10 * 60)
        XCTAssertFalse(MacSchedule.needsProviderRefresh(f, now: now))
        f.lastUpdated = now.addingTimeInterval(-20 * 60)
        XCTAssertTrue(MacSchedule.needsProviderRefresh(f, now: now))

        var close = f
        close.departure.scheduled = now.addingTimeInterval(40 * 60)
        close.arrival.scheduled = now.addingTimeInterval(3 * 3600)
        close.lastUpdated = now.addingTimeInterval(-6 * 60)
        XCTAssertTrue(MacSchedule.needsProviderRefresh(close, now: now))

        var far = f
        far.departure.scheduled = now.addingTimeInterval(20 * 3600)
        far.arrival.scheduled = now.addingTimeInterval(22 * 3600)
        far.lastUpdated = nil
        XCTAssertFalse(MacSchedule.needsProviderRefresh(far, now: now))
    }

    func testListsAndCombining() {
        let mine = macFlight("UA 841", dep: now.addingTimeInterval(3 * 3600))
        var friend = macFlight("BA 117", dep: now.addingTimeInterval(3600))
        friend.friendName = "Sam"
        let earlier = macFlight("LH 400", dep: now.addingTimeInterval(-2 * 86400))
        XCTAssertEqual(MacUpcoming.list([friend, earlier, mine], now: now).map(\.id), [mine.id, friend.id])
        XCTAssertEqual(MacUpcoming.past([friend, earlier, mine], now: now).map(\.id), [earlier.id])

        let sameOnMac = macFlight("UA841", dep: now.addingTimeInterval(3 * 3600))
        let otherDayOnMac = macFlight("UA 841", dep: now.addingTimeInterval(3 * 86400))
        XCTAssertEqual(MacUpcoming.combined(synced: [mine], local: [sameOnMac, otherDayOnMac]).map(\.id), [mine.id, otherDayOnMac.id])
    }
}
