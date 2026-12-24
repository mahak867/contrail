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
        // ldg (the landing time) and units are new; the map's fields (places, track, estimate) need airports with a known place.
        XCTAssertEqual(Set(obj.keys), ["v", "number", "airline", "airlineCode", "status", "dep", "arr", "updated", "ldg", "units"])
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

// MARK: - The map, the landing estimate and the preview

private let SFO = AirportRef(iata: "SFO", icao: "KSFO", name: "San Francisco International", city: "San Francisco", country: "United States",
                             lat: 37.61899, lon: -122.37481, tz: "America/Los_Angeles")
private let NRT = AirportRef(iata: "NRT", icao: "RJAA", name: "Narita International", city: "Tokyo", country: "Japan",
                             lat: 35.76472, lon: 140.38639, tz: "Asia/Tokyo")

/// UA 841 three hours into an 11-hour flight, with a fix a minute old.
private func flyingFlight() -> (Flight, Date) {
    let dep = Date(timeIntervalSince1970: 1_900_000_000)
    var f = Flight(number: "UA 841", airlineName: "United Airlines", airlineIATA: "UA",
                   departure: FlightEndpoint(airport: SFO, scheduled: dep),
                   arrival: FlightEndpoint(airport: NRT, scheduled: dep.addingTimeInterval(11 * 3600)))
    f.departure.actual = dep
    f.arrival.baggageBelt = "7"
    f.departure.baggageBelt = "should not be sent"
    f.phase = .enRoute
    f.phaseIsReported = true
    let now = dep.addingTimeInterval(3 * 3600)
    f.lastUpdated = now
    f.position = LivePosition(lat: 47.5, lon: -160.25, altitudeFt: 36000, groundSpeedKt: 500, trackDeg: 285, verticalRateFpm: 0,
                              onGround: false, reportedAt: now.addingTimeInterval(-60), source: "adsb.fi")
    return (f, now)
}

private func longTrack(_ f: Flight, count: Int) -> FlightTrack {
    let a = f.departure.airport.coordinate
    let b = Coord(lat: 47.5, lon: -160.25)
    var t = FlightTrack()
    for i in 0..<count {
        let c = GeoMath.interpolate(a, b, Double(i) / Double(count - 1))
        t.points.append(TrackPoint(t: f.departure.scheduled.addingTimeInterval(Double(i) * 31), lat: c.lat, lon: c.lon, alt: 30000, gs: 480))
    }
    t.updatedAt = t.points.last?.t ?? .distantPast
    return t
}

final class LiveLinkTextTests: XCTestCase {
    func testShowsTheHostAndPathStartWithoutTheKey() throws {
        let url = try XCTUnwrap(URL(string: "https://contrail-backend.example.workers.dev/s/Q29udHJhaWxEZW1v#98KDHFgk10kGvdMRY8"))
        XCTAssertEqual(LiveLinkText.short(url), "contrail-backend.example.workers.dev/s/\u{2026}")
        XCTAssertFalse(LiveLinkText.short(url).contains("98KDH"))
        let bare = try XCTUnwrap(URL(string: "https://example.dev"))
        XCTAssertEqual(LiveLinkText.short(bare), "example.dev")
    }
}

final class LivePageMapTests: XCTestCase {
    func testAirportPlacesAndTheArrivalBelt() {
        let (f, now) = flyingFlight()
        let s = LiveShare.summary(for: f, now: now)
        XCTAssertEqual(s.dep.lat, 37.619)
        XCTAssertEqual(s.dep.lon, -122.375)
        XCTAssertEqual(s.arr.lat, 35.765)
        XCTAssertEqual(s.arr.lon, 140.386)
        XCTAssertEqual(s.arr.belt, "7")
        XCTAssertNil(s.dep.belt)
    }

    func testAnAirportWithNoKnownPlaceGetsNoMap() {
        let s = LiveShare.summary(for: sharedFlight(), now: Date(timeIntervalSince1970: 1_899_990_000))
        XCTAssertNil(s.dep.lat)
        XCTAssertNil(s.arr.lon)
        XCTAssertEqual(LivePagePreview.make(s).rows.last?.value, "No map: an airport's location is unknown")
    }

    func testLandingEstimateFromSpeedAndDistanceWhileFlying() throws {
        let (f, now) = flyingFlight()
        let s = LiveShare.summary(for: f, now: now)
        let eta = try XCTUnwrap(s.eta)
        let est = try XCTUnwrap(ADSBMilestones.arrivalEstimate(f, now: now))
        XCTAssertEqual(eta.at, Int64((est.landing.timeIntervalSince1970 * 1000).rounded()))
        XCTAssertEqual(eta.km, est.remainingKm.rounded())
        XCTAssertGreaterThan(eta.km, 3000)
        XCTAssertEqual(s.ldg, Int64((FlightClock.landing(f).timeIntervalSince1970 * 1000).rounded()))
        // Before takeoff there is no estimate, and a cancelled flight has no landing time.
        XCTAssertNil(LiveShare.summary(for: sharedFlight(), now: Date(timeIntervalSince1970: 1_899_990_000)).eta)
        var c = sharedFlight()
        c.phase = .cancelled
        XCTAssertNil(LiveShare.summary(for: c, now: Date(timeIntervalSince1970: 1_899_990_000)).ldg)
    }

    func testTrackIsSentOnlyOnceThePlaneHasLeftThinnedAndEndToEnd() throws {
        let (f, now) = flyingFlight()
        let track = longTrack(f, count: 400)
        let s = LiveShare.summary(for: f, now: now, track: track)
        let trk = try XCTUnwrap(s.trk)
        XCTAssertLessThanOrEqual(trk.count, LiveShare.maxTrackPoints)
        XCTAssertEqual(trk.first, [37.619, -122.375])
        XCTAssertEqual(trk.last, [47.5, -160.25])
        XCTAssertTrue(trk.allSatisfy { $0.count == 2 })
        // Not before departure, and not from a track of one point.
        XCTAssertNil(LiveShare.summary(for: sharedFlight(), now: Date(timeIntervalSince1970: 1_899_990_000), track: track).trk)
        XCTAssertNil(LiveShare.trackPairs(longTrack(f, count: 1)))
    }

    func testABigSummaryIsThinnedToFitTheServersLimit() throws {
        let (flying, now) = flyingFlight()
        var f = flying
        f.airlineName = String(repeating: "Long Airline Name ", count: 10)
        var s = LiveShare.summary(for: f, now: now, track: longTrack(f, count: 400))
        // Far more points than any real summary, to force the thinning.
        s.trk = (0..<900).map { i in [LiveShare.round3(-33.123456 + Double(i) * 0.01), LiveShare.round3(-151.987654 + Double(i) * 0.01)] }
        let plain = try LiveShare.encodeFitted(s)
        XCTAssertLessThanOrEqual(plain.count, LiveShare.maxPlainBytes)
        let sealed = try LiveShare.seal(plain, key: LiveShare.random(32), shareID: vectorID)
        XCTAssertLessThan(sealed.count, 8_192)
        let back = try JSONDecoder().decode(LiveShareSummary.self, from: plain)
        let trk = try XCTUnwrap(back.trk)
        XCTAssertGreaterThan(trk.count, 10)
        XCTAssertEqual(trk.last, s.trk?.last, "the newest point is always kept")
        XCTAssertEqual(back.number, s.number)
        // A summary that fits is sent exactly as it is.
        let small = LiveShare.summary(for: f, now: now)
        XCTAssertEqual(try LiveShare.encodeFitted(small), try LiveShare.encode(small))
    }

    func testOlderSummariesStillDecode() throws {
        let old = #"{"v":1,"number":"UA 841","airline":"United","airlineCode":"UA","status":"enRoute","updated":1,"#
            + #""dep":{"code":"SFO","city":"San Francisco","tz":"America/Los_Angeles","sched":1,"delay":0},"#
            + #""arr":{"code":"NRT","city":"Tokyo","tz":"Asia/Tokyo","sched":2,"delay":0}}"#
        let s = try JSONDecoder().decode(LiveShareSummary.self, from: Data(old.utf8))
        XCTAssertNil(s.trk)
        XCTAssertNil(s.eta)
        XCTAssertNil(s.arr.lat)
    }

    func testPreviewSaysWhatThePageShows() {
        let (f, now) = flyingFlight()
        let rows = LivePagePreview.make(LiveShare.summary(for: f, now: now, track: longTrack(f, count: 50))).rows
        XCTAssertEqual(rows.map(\.label), ["Status", "Departure", "Arrival", "Landing estimate", "Map"])
        XCTAssertEqual(rows[0].value, "In the air")
        XCTAssertTrue(rows[1].value.hasPrefix("SFO · "), rows[1].value)
        XCTAssertTrue(rows[2].value.hasPrefix("NRT · "), rows[2].value)
        XCTAssertEqual(rows[2].details.last, "Belt 7")      // each of terminal, gate and belt on its own line
        XCTAssertFalse(rows[2].value.contains("Belt"), rows[2].value)
        XCTAssertTrue(rows[3].value.hasSuffix("from its speed and distance"), rows[3].value)
        XCTAssertEqual(rows[4].value, "Live position and the path flown")
        var waiting = f
        waiting.phase = .scheduled
        waiting.phaseIsReported = false
        waiting.departure.actual = nil
        waiting.position = nil
        let before = LivePagePreview.make(LiveShare.summary(for: waiting, now: f.departure.scheduled.addingTimeInterval(-3 * 3600))).rows
        XCTAssertEqual(before.last?.value, "The planned route")
        XCTAssertFalse(before.contains { $0.label == "Landing estimate" })
    }
}
