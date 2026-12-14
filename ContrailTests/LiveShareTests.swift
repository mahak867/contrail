import XCTest
import CryptoKit
@testable import Contrail

// The live-page format is shared with the Worker and the page's script: backend/test/share.test.ts asserts the
// very same vector (key 00…1f, nonce a0…ab, share id = base64url of bytes 00…0f).
private let vectorKey = Data((0..<32).map { UInt8($0) })
private let vectorNonce = Data((0..<12).map { UInt8(0xa0 + $0) })
private let vectorID = "AAECAwQFBgcICQoLDA0ODw"
private let vectorPlain = #"{"v":1,"number":"UA 841"}"#
private let vectorBlob = "oKGio6SlpqeoqaqrnToKD3/6Lp0MEOqxYgji5FL5GDCqg3NO4dJW+qWY2f5ImuAB/hGjmX0="

private func airport(_ code: String, city: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: city, country: "", lat: 0, lon: 0, tz: tz)
}

private func sharedFlight(dep: Date = Date(timeIntervalSince1970: 1_900_000_000)) -> Flight {
    var f = Flight(number: "UA 841", airlineName: "United Airlines", airlineIATA: "UA",
                   departure: FlightEndpoint(airport: airport("SFO", city: "San Francisco", tz: "America/Los_Angeles"), scheduled: dep),
                   arrival: FlightEndpoint(airport: airport("NRT", city: "Tokyo", tz: "Asia/Tokyo"), scheduled: dep.addingTimeInterval(11 * 3600)))
    f.departure.gate = "G12"
    f.departure.terminal = "I"
    f.departure.revised = dep.addingTimeInterval(25 * 60)
    f.seat = "42K"
    f.cabin = "Economy"
    f.bookingCode = "QX7PZB"
    f.notes = "Meet Priya at arrivals"
    f.friendName = "Sam Rivera"
    f.travelReason = .business
    f.lastUpdated = dep.addingTimeInterval(-4 * 3600)
    return f
}

final class LiveShareTests: XCTestCase {
    func testSealsTheSharedVector() throws {
        let nonce = try AES.GCM.Nonce(data: vectorNonce)
        XCTAssertEqual(try LiveShare.seal(Data(vectorPlain.utf8), key: vectorKey, shareID: vectorID, nonce: nonce), vectorBlob)
    }

    func testOpensTheSharedVectorOnlyWithItsID() throws {
        XCTAssertEqual(String(data: try LiveShare.open(vectorBlob, key: vectorKey, shareID: vectorID), encoding: .utf8), vectorPlain)
        XCTAssertThrowsError(try LiveShare.open(vectorBlob, key: vectorKey, shareID: "BBECAwQFBgcICQoLDA0ODw"))
        XCTAssertThrowsError(try LiveShare.open(vectorBlob, key: Data(count: 32), shareID: vectorID))
    }

    func testRoundTripsASummary() throws {
        let key = LiveShare.random(32)
        let plain = try LiveShare.encode(LiveShare.summary(for: sharedFlight(), now: Date(timeIntervalSince1970: 1_899_990_000)))
        let blob = try LiveShare.seal(plain, key: key, shareID: vectorID)
        XCTAssertEqual(try LiveShare.open(blob, key: key, shareID: vectorID), plain)
    }

    func testLinkKeepsTheKeyInTheFragment() throws {
        let base = try XCTUnwrap(URL(string: "https://contrail-backend.me.workers.dev/"))
        let url = try XCTUnwrap(LiveShare.link(base: base, shareID: vectorID, pageKey: vectorKey.base64URLString))
        XCTAssertEqual(url.absoluteString, "https://contrail-backend.me.workers.dev/s/AAECAwQFBgcICQoLDA0ODw#AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8")
        XCTAssertEqual(url.path, "/s/AAECAwQFBgcICQoLDA0ODw")
        XCTAssertNil(LiveShare.link(base: base, shareID: "../v1/info", pageKey: "x"))
    }

    func testNewRecordsAreRandomAndWellFormed() throws {
        let base = try XCTUnwrap(URL(string: "https://x.example.dev"))
        let a = LiveShareRecord.make(flightID: UUID(), server: base, expiresAt: .now)
        let b = LiveShareRecord.make(flightID: UUID(), server: base, expiresAt: .now)
        XCTAssertTrue(LiveShare.isValidShareID(a.shareID))
        XCTAssertEqual(a.pageKey.count, 43)
        XCTAssertEqual(a.keyData?.count, 32)
        XCTAssertEqual(a.writeToken.count, 64)
        XCTAssertTrue(a.writeToken.allSatisfy { "0123456789abcdef".contains($0) })
        XCTAssertNotEqual(a.shareID, b.shareID)
        XCTAssertNotEqual(a.pageKey, b.pageKey)
        XCTAssertNotEqual(a.writeToken, b.writeToken)
        XCTAssertEqual(a.link?.fragment, a.pageKey)
    }

    func testSummaryLeavesOutEverythingPersonal() throws {
        let f = sharedFlight()
        let json = try XCTUnwrap(String(data: try LiveShare.encode(LiveShare.summary(for: f, now: Date(timeIntervalSince1970: 1_899_990_000))), encoding: .utf8))
        for secret in ["42K", "Economy", "QX7PZB", "Priya", "Sam Rivera", "business", "seat", "booking", "notes"] {
            XCTAssertFalse(json.contains(secret), "summary contains \(secret)")
        }
        let obj = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(Set(obj.keys), ["v", "number", "airline", "airlineCode", "status", "dep", "arr", "updated"])
    }

    func testSummaryCarriesTheFlight() throws {
        let f = sharedFlight()
        let s = LiveShare.summary(for: f, now: Date(timeIntervalSince1970: 1_899_990_000))
        XCTAssertEqual(s.v, 1)
        XCTAssertEqual(s.number, "UA 841")
        XCTAssertEqual(s.airlineCode, "UA")
        // 2 h 47 min before departure: check-in is open.
        XCTAssertEqual(s.status, "checkIn")
        XCTAssertEqual(s.dep.code, "SFO")
        XCTAssertEqual(s.dep.city, "San Francisco")
        XCTAssertEqual(s.dep.tz, "America/Los_Angeles")
        XCTAssertEqual(s.dep.sched, 1_900_000_000_000)
        XCTAssertEqual(s.dep.est, 1_900_001_500_000)
        XCTAssertNil(s.dep.act)
        XCTAssertEqual(s.dep.gate, "G12")
        XCTAssertEqual(s.dep.terminal, "I")
        XCTAssertEqual(s.dep.delay, 25)
        XCTAssertEqual(s.arr.code, "NRT")
        XCTAssertNil(s.arr.gate)
        XCTAssertNil(s.pos)
        XCTAssertEqual(s.updated, 1_899_985_600_000)
    }

    func testPositionOnlyWhileFlyingAndRecent() {
        let dep = Date(timeIntervalSince1970: 1_900_000_000)
        var f = sharedFlight(dep: dep)
        f.departure.actual = dep
        f.phase = .enRoute
        f.phaseIsReported = true
        let now = dep.addingTimeInterval(3 * 3600)
        f.position = LivePosition(lat: 45.12345, lon: -160.98765, altitudeFt: 35000, groundSpeedKt: 480, trackDeg: 290, verticalRateFpm: 0,
                                  onGround: false, reportedAt: now.addingTimeInterval(-120), source: "test")
        let s = LiveShare.summary(for: f, now: now)
        XCTAssertEqual(s.pos?.lat, 45.123)
        XCTAssertEqual(s.pos?.lon, -160.988)
        XCTAssertEqual(s.pos?.alt, 35000)
        // A position older than 30 minutes is left out.
        XCTAssertNil(LiveShare.summary(for: f, now: now.addingTimeInterval(3600)).pos)
    }

    func testExpiresSixHoursAfterLanding() {
        let f = sharedFlight()
        XCTAssertEqual(LiveShare.expiry(for: f), f.arrival.best.addingTimeInterval(6 * 3600))
        XCTAssertNil(LiveShare.unavailableReason(f, now: f.departure.scheduled))
        XCTAssertNil(LiveShare.unavailableReason(f, now: f.arrival.best.addingTimeInterval(5 * 3600)))
        XCTAssertEqual(LiveShare.unavailableReason(f, now: f.arrival.best.addingTimeInterval(6 * 3600)), .ended)
        XCTAssertEqual(LiveShare.unavailableReason(f, now: f.arrival.best.addingTimeInterval(-40 * 86400)), .tooEarly)
    }

    func testRequestsUseThePagesOwnToken() throws {
        let c = BackendClient(baseURL: try XCTUnwrap(URL(string: "https://x.example.dev")), identity: SyncIdentity(key: vectorKey))
        let token = String(repeating: "d", count: 64)
        let put = c.putShareRequest(shareID: vectorID, writeToken: token, blob: "QUJD", arrival: Date(timeIntervalSince1970: 1_900_039_600))
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.url?.absoluteString, "https://x.example.dev/v1/share/AAECAwQFBgcICQoLDA0ODw")
        XCTAssertEqual(put.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
        XCTAssertEqual(put.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(put.httpBody.flatMap { String(data: $0, encoding: .utf8) }, #"{"arrival":1900039600,"blob":"QUJD"}"#)
        let del = c.deleteShareRequest(shareID: vectorID, writeToken: token)
        XCTAssertEqual(del.httpMethod, "DELETE")
        XCTAssertEqual(del.value(forHTTPHeaderField: "Authorization"), "Bearer \(token)")
    }

    func testServerRefusalsBecomePlainReasons() {
        XCTAssertEqual(LiveShareError.from(BackendError.http(410, "share_ended")) as? LiveShareError, .ended)
        XCTAssertEqual(LiveShareError.from(BackendError.http(404, "not_found")) as? LiveShareError, .serverTooOld)
        XCTAssertEqual(LiveShareError.from(BackendError.http(503, "too_many_shares")) as? LiveShareError, .full)
        XCTAssertEqual(LiveShareError.from(BackendError.http(400, "bad_arrival")) as? LiveShareError, .tooEarly)
        XCTAssertEqual(LiveShareError.from(BackendError.http(429, "rate_limited")) as? BackendError, .http(429, "rate_limited"))
    }

    func testDecodesServerInfoWithAndWithoutLivePages() throws {
        let old = #"{"api":1,"features":{"sync":true,"watch":false,"watchNeedsKey":false,"email":false},"email":null}"#
        let new = #"{"api":1,"features":{"sync":true,"watch":false,"watchNeedsKey":false,"email":false,"share":true},"email":null}"#
        XCTAssertNil(try JSONDecoder().decode(BackendInfo.self, from: Data(old.utf8)).features.share)
        XCTAssertEqual(try JSONDecoder().decode(BackendInfo.self, from: Data(new.utf8)).features.share, true)
    }
}
