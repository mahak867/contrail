import XCTest
import CryptoKit
@testable import Contrail

// Fixed vectors shared with backend/test/crypto.test.ts (and checked a third time with Python's cryptography
// package): sync key 00 01 02 … 1f.
private let vectorKey = SyncIdentity(key: Data((0..<32).map { UInt8($0) }))!

private func airport(_ code: String, _ lat: Double, _ lon: Double, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "", lat: lat, lon: lon, tz: tz)
}

private let SFO = airport("SFO", 37.62, -122.38, tz: "America/Los_Angeles")
private let NRT = airport("NRT", 35.76, 140.39, tz: "Asia/Tokyo")

private func flight(_ number: String, dep: Date = Date(timeIntervalSince1970: 1_900_000_000), id: UUID = UUID()) -> Flight {
    var f = Flight(number: number, airlineName: "", airlineIATA: String(number.prefix(2)),
                   departure: FlightEndpoint(airport: SFO, scheduled: dep),
                   arrival: FlightEndpoint(airport: NRT, scheduled: dep.addingTimeInterval(11 * 3600)))
    f.id = id
    return f
}

final class SyncIdentityTests: XCTestCase {
    func testDerivationsMatchTheServerVectors() {
        XCTAssertEqual(vectorKey.authToken, "3f2d4bbd06cca589d53519ed1042cdb974d9e7dbd6f1761bfe7eb5a647e510d3")
        XCTAssertEqual(vectorKey.serverID, "abf785882a873185115300f4fa8b44630d2d4a41c01bcf9990d034f8ca0430a2")
        XCTAssertEqual(vectorKey.mailCode, "26snnhmcfzxz")
        XCTAssertEqual(vectorKey.encryptionKey.withUnsafeBytes { Data($0) }.hexString, "53a68597670a9b5f489339e6bc3627973cd9e828f069cf05f1f9542c95cc8414")
        XCTAssertEqual(vectorKey.inboxPublicKeyBase64, "Xgtw4rhABN251GCSrSVX+Bxf46X7CFEe6zV4Nsg4UlU=")
    }

    func testExportRoundTripAndChecksum() {
        let id = SyncIdentity.generate()
        let s = id.exportString
        XCTAssertTrue(s.hasPrefix("CS1-"))
        XCTAssertEqual(SyncIdentity(exported: s), id)
        // Line breaks and spaces from a paste are ignored.
        XCTAssertEqual(SyncIdentity(exported: " " + String(s.prefix(20)) + "\n" + String(s.dropFirst(20)) + " "), id)
        // One changed character fails the checksum; junk and truncation are refused.
        var chars = Array(s)
        chars[10] = chars[10] == "A" ? "B" : "A"
        XCTAssertNil(SyncIdentity(exported: String(chars)))
        XCTAssertNil(SyncIdentity(exported: String(s.dropLast(3))))
        XCTAssertNil(SyncIdentity(exported: "hello"))
        XCTAssertNil(SyncIdentity(key: Data(count: 31)))
    }

    func testGeneratedKeysDiffer() {
        XCTAssertNotEqual(SyncIdentity.generate(), SyncIdentity.generate())
    }

    func testBase32() {
        XCTAssertEqual(Base32.encode(Data("foobar".utf8)), "mzxw6ytboi")
        XCTAssertEqual(Base32.encode(Data()), "")
    }
}

final class SyncCryptoTests: XCTestCase {
    func testOpensTheServerSyncVector() throws {
        let plain = try SyncCrypto.open("BwcHBwcHBwcHBwcHsZ8Yt4J/qE/vVchDI8zgCOvYhOVHpl0=", identity: vectorKey)
        XCTAssertEqual(String(data: plain, encoding: .utf8), #"{"v":1}"#)
    }

    func testSealsTheSameBytesAsTheServerVector() throws {
        let nonce = try AES.GCM.Nonce(data: Data(repeating: 7, count: 12))
        XCTAssertEqual(try SyncCrypto.seal(Data(#"{"v":1}"#.utf8), identity: vectorKey, nonce: nonce), "BwcHBwcHBwcHBwcHsZ8Yt4J/qE/vVchDI8zgCOvYhOVHpl0=")
    }

    func testRoundTripAndWrongKey() throws {
        let a = SyncIdentity.generate(), b = SyncIdentity.generate()
        let blob = try SyncCrypto.seal(Data("flights".utf8), identity: a)
        XCTAssertEqual(try SyncCrypto.open(blob, identity: a), Data("flights".utf8))
        XCTAssertThrowsError(try SyncCrypto.open(blob, identity: b))
        XCTAssertThrowsError(try SyncCrypto.open("not base64", identity: a))
    }

    func testOpensAnEmailSealedByTheServer() throws {
        let box = SealedInboxBox(v: 1, epk: "Pry2khSTRNxU5YFgz5C+2e6h3RToHI6R3lV699ev2RU=",
                                 ct: "CQkJCQkJCQkJCQkJB33rs/JdkJlQe+4/KDdS86NRIAqO2ortCM85CwBWgofJHTIEedTh")
        let plain = try SyncCrypto.openInbox(box, identity: vectorKey)
        XCTAssertEqual(String(data: plain, encoding: .utf8), #"{"v":1,"candidates":[]}"#)
        XCTAssertThrowsError(try SyncCrypto.openInbox(box, identity: SyncIdentity.generate()))
        XCTAssertThrowsError(try SyncCrypto.openInbox(SealedInboxBox(v: 2, epk: box.epk, ct: box.ct), identity: vectorKey))
    }
}

final class BackendClientTests: XCTestCase {
    private let base = URL(string: "https://contrail.example.workers.dev")!

    func testBaseURLMustBeHTTPS() {
        XCTAssertEqual(BackendClient.normalizedBaseURL(" https://contrail.example.workers.dev/ ")?.absoluteString, "https://contrail.example.workers.dev")
        XCTAssertEqual(BackendClient.normalizedBaseURL("contrail.example.workers.dev")?.absoluteString, "https://contrail.example.workers.dev")
        XCTAssertEqual(BackendClient.normalizedBaseURL("https://example.com/api")?.absoluteString, "https://example.com/api")
        XCTAssertNil(BackendClient.normalizedBaseURL("http://example.com"))
        XCTAssertNil(BackendClient.normalizedBaseURL("https://user:pw@example.com"))
        XCTAssertNil(BackendClient.normalizedBaseURL("https://example.com/?a=1"))
        XCTAssertNil(BackendClient.normalizedBaseURL("https://localhost"))
        XCTAssertNil(BackendClient.normalizedBaseURL(""))
    }

    func testInfoIsUnauthenticated() {
        let r = BackendClient(baseURL: base, identity: vectorKey).infoRequest()
        XCTAssertEqual(r.url?.absoluteString, "https://contrail.example.workers.dev/v1/info")
        XCTAssertEqual(r.httpMethod, "GET")
        XCTAssertNil(r.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(r.value(forHTTPHeaderField: "Origin"))
    }

    func testSyncRequestCarriesTheTokenAndJSON() throws {
        let c = BackendClient(baseURL: base, identity: vectorKey)
        let r = c.putSyncRequest(baseVersion: 3, blob: "QUJD")
        XCTAssertEqual(r.url?.path, "/v1/sync")
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer 3f2d4bbd06cca589d53519ed1042cdb974d9e7dbd6f1761bfe7eb5a647e510d3")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(String(data: try XCTUnwrap(r.httpBody), encoding: .utf8), #"{"baseVersion":3,"blob":"QUJD"}"#)
    }

    func testOtherRequests() throws {
        let c = BackendClient(baseURL: URL(string: "https://example.com/api")!, identity: vectorKey)
        XCTAssertEqual(c.feedRequest(since: 1234.9).url?.absoluteString, "https://example.com/api/v1/feed?since=1234")
        XCTAssertEqual(c.deleteDataRequest().httpMethod, "DELETE")
        let inbox = try XCTUnwrap(c.putInboxRequest())
        XCTAssertEqual(String(data: try XCTUnwrap(inbox.httpBody), encoding: .utf8),
                       #"{"code":"26snnhmcfzxz","publicKey":"Xgtw4rhABN251GCSrSVX+Bxf46X7CFEe6zV4Nsg4UlU="}"#)
        let ack = c.ackInboxRequest(["a"])
        XCTAssertEqual(ack.httpMethod, "POST")
        XCTAssertEqual(String(data: try XCTUnwrap(ack.httpBody), encoding: .utf8), #"{"ids":["a"]}"#)
        let watch = c.putWatchRequest([WatchItem(key: "UA841|2030-03-17", dep: 1, arr: 2)])
        XCTAssertEqual(String(data: try XCTUnwrap(watch.httpBody), encoding: .utf8), #"{"flights":[{"arr":2,"dep":1,"key":"UA841|2030-03-17"}]}"#)
        XCTAssertNil(BackendClient(baseURL: base, identity: nil).putInboxRequest())
    }

    func testWatchKeysUseTheOperatingFlightAndLocalDay() {
        // 2030-03-17 23:30 in San Francisco is already the 18th in UTC.
        var f = flight("UA 841", dep: Date(timeIntervalSince1970: 1_900_045_800))
        XCTAssertEqual(BackendClient.watchKey(for: f), "UA841|2030-03-17")
        f.operatingNumber = "NH 7"
        XCTAssertEqual(BackendClient.watchKey(for: f), "NH7|2030-03-17")
    }

    func testWatchItemsKeepOnlyUpcomingLiveFlights() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        var live = flight("UA 841", dep: now.addingTimeInterval(3600)); live.source = .live
        var manual = flight("UA 842", dep: now.addingTimeInterval(3600)); manual.source = .manual
        var past = flight("UA 843", dep: now.addingTimeInterval(-3 * 86400)); past.source = .live
        var dup = flight("UA 841", dep: now.addingTimeInterval(3600)); dup.source = .live
        let items = BackendClient.watchItems(for: [past, manual, dup, live], now: now)
        XCTAssertEqual(items.map(\.key), ["UA841|2030-03-17"])
        XCTAssertEqual(items.first?.dep, Int(now.timeIntervalSince1970) + 3600)
    }

    func testPicksTheMatchingLegFromTheServerCache() throws {
        let f = flight("UA 841", dep: Date(timeIntervalSince1970: 1_900_000_000))
        let json = """
        [{"number":"UA 841","status":"Boarding","departure":{"airport":{"iata":"SFO"},"scheduledTime":{"utc":"2030-03-17 17:46Z"},"gate":"G12"},
          "arrival":{"airport":{"iata":"NRT"},"scheduledTime":{"utc":"2030-03-18 04:46Z"}}},
         {"number":"UA 841","status":"Expected","departure":{"airport":{"iata":"NRT"},"scheduledTime":{"utc":"2030-03-18 06:00Z"}},
          "arrival":{"airport":{"iata":"SIN"},"scheduledTime":{"utc":"2030-03-18 13:00Z"}}}]
        """
        let at = Date(timeIntervalSince1970: 1_899_999_000)
        let picked = try XCTUnwrap(BackendClient.pick(statusJSON: json, for: f, fetchedAt: at))
        XCTAssertEqual(picked.departure.gate, "G12")
        XCTAssertEqual(picked.phase, .boarding)
        XCTAssertEqual(picked.number, "UA 841")
        XCTAssertEqual(picked.lastUpdated, at)
        XCTAssertNil(BackendClient.pick(statusJSON: "not json", for: f, fetchedAt: at))
        XCTAssertNil(BackendClient.pick(statusJSON: "[]", for: f, fetchedAt: at))
    }

    func testEmailCandidateBecomesAnImportCandidate() throws {
        let c = EmailCandidate(number: "ua841", date: "2030-03-17", time: "11:10", arrivalTime: "15:25", from: "SFO", to: "NRT", seat: "32A", bookingCode: "QX7Y2B")
        let ic = try XCTUnwrap(c.importCandidate())
        XCTAssertEqual(ic.number, "UA 841")
        XCTAssertEqual(ic.from?.code, "SFO")
        XCTAssertEqual(ic.to?.code, "NRT")
        XCTAssertEqual(ic.seat, "32A")
        XCTAssertEqual(ic.bookingCode, "QX7Y2B")
        // 11:10 in San Francisco (PDT, UTC-7) on 17 March 2030.
        XCTAssertEqual(ic.departureTime, Date(timeIntervalSince1970: 1_900_001_400))
        // 15:25 in Tokyo on the 17th is before departure in absolute time, so it's the next day: 18 March 06:25 UTC.
        XCTAssertEqual(ic.arrivalTime, Date(timeIntervalSince1970: 1_900_045_500))
        XCTAssertNil(EmailCandidate(number: "hello").importCandidate())
    }

    func testFeedDecodes() throws {
        let json = #"{"now":1,"sync":{"version":4,"updatedAt":2},"inbox":1,"statuses":[{"key":"UA841|2030-03-17","fetchedAt":3,"changedAt":3,"data":"[]"}]}"#
        let feed = try JSONDecoder().decode(FeedResponse.self, from: Data(json.utf8))
        XCTAssertEqual(feed.sync?.version, 4)
        XCTAssertEqual(feed.statuses.first?.key, "UA841|2030-03-17")
        let empty = try JSONDecoder().decode(FeedResponse.self, from: Data(#"{"now":1,"sync":null,"inbox":0,"statuses":[]}"#.utf8))
        XCTAssertNil(empty.sync)
    }
}

final class SyncMergeTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    func testLocalChangesBumpTheTimestampAndDeletesLeaveTombstones() {
        let a = flight("UA 841"), b = flight("BA 117")
        let s = AppSettings()
        let first = SyncMerge.localDocument(flights: [a, b], settings: s, ledger: SyncLedger(), now: t0)
        XCTAssertTrue(first.changed)
        XCTAssertEqual(first.doc.entries.filter { !$0.deleted }.map(\.updatedAt), [t0, t0])

        // Nothing changed: same timestamps, nothing to send.
        let t1 = t0.addingTimeInterval(60)
        let same = SyncMerge.localDocument(flights: [a, b], settings: s, ledger: first.ledger, now: t1)
        XCTAssertFalse(same.changed)
        XCTAssertEqual(same.doc.entries.map(\.updatedAt), [t0, t0])

        // Edit one, delete the other.
        var edited = a
        edited.seat = "12A"
        let next = SyncMerge.localDocument(flights: [edited], settings: s, ledger: same.ledger, now: t1)
        XCTAssertTrue(next.changed)
        XCTAssertEqual(next.doc.entries.first { $0.id == a.id }?.updatedAt, t1)
        XCTAssertEqual(next.doc.entries.first { $0.id == b.id }, SyncEntry(id: b.id, updatedAt: t1, deleted: true, flight: nil))
    }

    func testAFlightRestoredInTheSameTickAsItsDeleteSurvives() {
        let a = flight("UA 841")
        let s = AppSettings()
        let added = SyncMerge.localDocument(flights: [a], settings: s, ledger: SyncLedger(), now: t0)
        // Deleted and restored (Undo) before the clock moves on: each step is still stamped later than the one before.
        let deleted = SyncMerge.localDocument(flights: [], settings: s, ledger: added.ledger, now: t0)
        let tombstone = deleted.doc.entries.first { $0.id == a.id }
        XCTAssertEqual(tombstone?.deleted, true)
        XCTAssertGreaterThan(tombstone?.updatedAt ?? .distantPast, t0)
        let restored = SyncMerge.localDocument(flights: [a], settings: s, ledger: deleted.ledger, now: t0)
        let back = restored.doc.entries.first { $0.id == a.id }
        XCTAssertEqual(back?.deleted, false)
        XCTAssertGreaterThan(back?.updatedAt ?? .distantPast, tombstone?.updatedAt ?? .distantFuture)
        // The server still holds the delete from the sync in between: the restore wins, and the flight stays.
        let merged = SyncMerge.merge(local: restored.doc, remote: deleted.doc)
        XCTAssertEqual(merged.entries.first { $0.id == a.id }?.deleted, false)
        let applied = SyncMerge.apply(merged, localFlights: [a], localSettings: s)
        XCTAssertEqual(applied.flights.map(\.id), [a.id])
        // An edit made in the same tick as the last one also beats it.
        var edited = a
        edited.seat = "3C"
        let edit = SyncMerge.localDocument(flights: [edited], settings: s, ledger: restored.ledger, now: t0)
        XCTAssertGreaterThan(edit.doc.entries.first { $0.id == a.id }?.updatedAt ?? .distantPast, back?.updatedAt ?? .distantFuture)
    }

    func testNewerEntryWinsAndDeletesSpread() {
        let a = flight("UA 841")
        var newer = a
        newer.notes = "window"
        let local = SyncDocument(entries: [SyncEntry(id: a.id, updatedAt: t0, deleted: false, flight: a)])
        let remote = SyncDocument(entries: [SyncEntry(id: a.id, updatedAt: t0.addingTimeInterval(5), deleted: false, flight: newer)])
        XCTAssertEqual(SyncMerge.merge(local: local, remote: remote).entries.first?.flight?.notes, "window")
        XCTAssertEqual(SyncMerge.merge(local: remote, remote: local).entries.first?.flight?.notes, "window")

        let deleted = SyncDocument(entries: [SyncEntry(id: a.id, updatedAt: t0.addingTimeInterval(9), deleted: true, flight: nil)])
        let merged = SyncMerge.merge(local: remote, remote: deleted)
        XCTAssertEqual(merged.entries.first?.deleted, true)
        let applied = SyncMerge.apply(merged, localFlights: [a], localSettings: AppSettings())
        XCTAssertTrue(applied.flights.isEmpty)
        XCTAssertNotNil(applied.ledger.tombstones[a.id.uuidString])
    }

    func testTheSameFlightAddedOnTwoDevicesCollapses() {
        let low = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let high = UUID(uuidString: "FFFFFFFF-0000-0000-0000-000000000001")!
        let local = SyncDocument(entries: [SyncEntry(id: high, updatedAt: t0, deleted: false, flight: flight("UA 841", id: high))])
        let remote = SyncDocument(entries: [SyncEntry(id: low, updatedAt: t0, deleted: false, flight: flight("UA841", id: low))])
        let merged = SyncMerge.merge(local: local, remote: remote)
        XCTAssertEqual(merged.entries.filter { !$0.deleted }.map(\.id), [low])
        XCTAssertEqual(merged.entries.filter(\.deleted).map(\.id), [high])
        // Both devices reach the same answer.
        XCTAssertEqual(SyncMerge.merge(local: remote, remote: local).entries.filter { !$0.deleted }.map(\.id), [low])
    }

    func testApplyKeepsLocalOrderAndMakesTheLedgerClean() {
        let a = flight("UA 841", dep: t0), b = flight("BA 117", dep: t0.addingTimeInterval(-86400)), c = flight("LH 400", dep: t0.addingTimeInterval(86400))
        let doc = SyncDocument(entries: [a, b, c].map { SyncEntry(id: $0.id, updatedAt: t0, deleted: false, flight: $0) })
        let applied = SyncMerge.apply(doc, localFlights: [c, a], localSettings: AppSettings())
        XCTAssertEqual(applied.flights.map(\.number), ["LH 400", "UA 841", "BA 117"])
        // Right after applying, nothing counts as a local change.
        let again = SyncMerge.localDocument(flights: applied.flights, settings: applied.settings, ledger: applied.ledger, now: t0.addingTimeInterval(99))
        XCTAssertFalse(again.changed)
    }

    func testSettingsTravelButDeviceFieldsStay() {
        var phone = AppSettings()
        phone.usesMiles = true
        phone.useDemoData = false
        phone.appIcon = "Night"
        var pad = AppSettings()
        pad.useDemoData = true
        let fromPhone = SyncMerge.localDocument(flights: [], settings: phone, ledger: SyncLedger(), now: t0.addingTimeInterval(10)).doc
        let fromPad = SyncMerge.localDocument(flights: [], settings: pad, ledger: SyncLedger(), now: t0).doc
        let merged = SyncMerge.merge(local: fromPad, remote: fromPhone)
        let applied = SyncMerge.apply(merged, localFlights: [], localSettings: pad)
        XCTAssertTrue(applied.settings.usesMiles)
        XCTAssertTrue(applied.settings.useDemoData)
        XCTAssertNil(applied.settings.appIcon)
    }

    func testSettingsFromAnOlderVersionFillInDefaults() {
        let s = SyncMerge.settings(fromJSON: #"{"usesMiles":true}"#, keepingLocal: AppSettings())
        XCTAssertEqual(s?.usesMiles, true)
        XCTAssertEqual(s?.bufferDomestic, AppSettings().bufferDomestic)
        XCTAssertNil(SyncMerge.settings(fromJSON: "nope", keepingLocal: AppSettings()))
    }

    func testDocumentRoundTripsThroughEncryption() throws {
        let doc = SyncMerge.localDocument(flights: [flight("UA 841")], settings: AppSettings(), ledger: SyncLedger(), now: t0).doc
        let id = SyncIdentity.generate()
        let back = try SyncMerge.decode(try SyncCrypto.open(try SyncCrypto.seal(try SyncMerge.encode(doc), identity: id), identity: id))
        XCTAssertEqual(back, doc)
    }

    // MARK: Changes made while the sync is on the wire

    func testFlightAddedDuringTheSyncIsKept() {
        let a = flight("UA 841")
        let sent = SyncMerge.localDocument(flights: [a], settings: AppSettings(), ledger: SyncLedger(), now: t0)
        // While the server answered, a flight was added here; the merged document doesn't know it yet.
        let added = flight("BA 117")
        let applied = SyncMerge.apply(sent.doc, localFlights: [a, added], localSettings: AppSettings(),
                                      sentFlights: [a], sentSettings: AppSettings())
        XCTAssertEqual(applied.flights.map(\.id), [a.id, added.id])
        // And the next sync sends it.
        let next = SyncMerge.localDocument(flights: applied.flights, settings: applied.settings, ledger: applied.ledger, now: t0.addingTimeInterval(60))
        XCTAssertTrue(next.changed)
        XCTAssertNotNil(next.doc.entries.first { $0.id == added.id }?.flight)
    }

    func testEditMadeDuringTheSyncIsKeptAndSentNext() {
        let a = flight("UA 841")
        let sent = SyncMerge.localDocument(flights: [a], settings: AppSettings(), ledger: SyncLedger(), now: t0)
        var edited = a
        edited.seat = "31K"
        let applied = SyncMerge.apply(sent.doc, localFlights: [edited], localSettings: AppSettings(),
                                      sentFlights: [a], sentSettings: AppSettings())
        XCTAssertEqual(applied.flights.first?.seat, "31K")
        let next = SyncMerge.localDocument(flights: applied.flights, settings: applied.settings, ledger: applied.ledger, now: t0.addingTimeInterval(60))
        XCTAssertTrue(next.changed)
        XCTAssertEqual(next.doc.entries.first?.flight?.seat, "31K")
    }

    func testSettingChangedDuringTheSyncIsKeptAndSentNext() {
        var remote = AppSettings()
        remote.usesMiles = true
        let doc = SyncMerge.localDocument(flights: [], settings: remote, ledger: SyncLedger(), now: t0.addingTimeInterval(10)).doc
        let before = AppSettings()
        var now = before
        now.use24Hour = true
        let applied = SyncMerge.apply(doc, localFlights: [], localSettings: now, sentFlights: [], sentSettings: before)
        XCTAssertTrue(applied.settings.use24Hour)
        let next = SyncMerge.localDocument(flights: [], settings: applied.settings, ledger: applied.ledger, now: t0.addingTimeInterval(60))
        XCTAssertTrue(next.changed)
    }

    func testDeleteFromAnotherDeviceStillRemovesAFlightUnchangedHere() {
        let a = flight("UA 841")
        let doc = SyncDocument(entries: [SyncEntry(id: a.id, updatedAt: t0, deleted: true, flight: nil)])
        let applied = SyncMerge.apply(doc, localFlights: [a], localSettings: AppSettings(), sentFlights: [a], sentSettings: AppSettings())
        XCTAssertTrue(applied.flights.isEmpty)
    }

    // MARK: Mixed app versions

    func testFlightThisVersionCannotReadTravelsOnUnchanged() throws {
        let unknown = #"{"id":"00000000-0000-0000-0000-000000000001","number":"UA 841","phase":"someFuturePhase","nested":{"a":[1,2.5,"x",true,null]}}"#
        let json = #"{"v":1,"entries":[{"id":"00000000-0000-0000-0000-000000000001","updatedAt":1,"deleted":false,"flight":"# + unknown + "}]}"
        let remote = try SyncMerge.decode(Data(json.utf8))
        XCTAssertNil(remote.entries.first?.flight)
        // This device merges its own (empty) list with the server's and writes the result back.
        let local = SyncMerge.localDocument(flights: [], settings: AppSettings(), ledger: SyncLedger(), now: t0).doc
        let written = try SyncMerge.encode(SyncMerge.merge(local: local, remote: remote))
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: written) as? [String: Any])
        let entry = try XCTUnwrap((back["entries"] as? [[String: Any]])?.first)
        let flightBack = try XCTUnwrap(entry["flight"] as? [String: Any])
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(unknown.utf8)) as? [String: Any])
        XCTAssertEqual(NSDictionary(dictionary: flightBack), NSDictionary(dictionary: original))
        XCTAssertEqual(entry["deleted"] as? Bool, false)
    }

    func testUnreadableFlightIsSkippedNotFatal() throws {
        let json = #"{"v":1,"entries":[{"id":"00000000-0000-0000-0000-000000000001","updatedAt":1,"deleted":false,"flight":{"bogus":true}}]}"#
        let doc = try SyncMerge.decode(Data(json.utf8))
        XCTAssertNil(doc.entries.first?.flight)
        XCTAssertTrue(SyncMerge.apply(doc, localFlights: [], localSettings: AppSettings()).flights.isEmpty)
    }
}
