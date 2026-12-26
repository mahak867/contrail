import XCTest
@testable import Keepsky

private func airport(_ iata: String, _ country: String, _ lat: Double, _ lon: Double, _ tz: String) -> AirportRef {
    AirportRef(iata: iata, icao: "", name: iata, city: iata, country: country, lat: lat, lon: lon, tz: tz)
}
private let maa = airport("MAA", "India", 12.99, 80.17, "Asia/Kolkata")
private let sin_ = airport("SIN", "Singapore", 1.36, 103.99, "Asia/Singapore")
private let kul = airport("KUL", "Malaysia", 2.75, 101.71, "Asia/Kuala_Lumpur")
private let lost = airport("ZZZ", "", 0, 0, "UTC")

private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
private let now = date("2026-12-26T06:00:00Z")

private func flight(_ from: AirportRef, _ to: AirportRef, _ leaves: String, hours: Double = 4, source: DataSource = .manual) -> Flight {
    let d = date(leaves)
    var f = Flight(number: "XX 1", airlineName: "Test", airlineIATA: "XX",
                   departure: FlightEndpoint(airport: from, scheduled: d),
                   arrival: FlightEndpoint(airport: to, scheduled: d.addingTimeInterval(hours * 3600)))
    f.source = source
    return f
}

/// Friends and comparing (Services/Friends.swift): what leaves the iPhone, and what the server's answers mean.
final class FriendsTests: XCTestCase {
    private let client = FlightFeedClient(baseURL: URL(string: "https://example.com")!, identity: FeedIdentity.generate())
    private let id = "localpriya000000000000"

    private func json(_ r: URLRequest?) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(r?.httpBody)) as? [String: Any])
    }

    // MARK: Totals

    func testCountsOnlyYourOwnLandedFlights() {
        var friends = flight(maa, sin_, "2026-03-01T00:00:00Z")
        friends.friendName = "Priya"
        var cancelled = flight(maa, sin_, "2026-03-02T00:00:00Z")
        cancelled.phase = .cancelled
        let card = FriendRules.card(from: [
            flight(maa, sin_, "2026-02-01T00:00:00Z"), friends, cancelled,
            flight(maa, sin_, "2026-03-03T00:00:00Z", source: .demo),
            flight(maa, sin_, "2026-12-27T00:00:00Z"),
        ], now: now)
        XCTAssertEqual(card.all.flights, 1)
        XCTAssertEqual(card.all.hours, 4)
        XCTAssertEqual(card.all.airports, 2)
        XCTAssertEqual(card.countries, ["India", "Singapore"])
        XCTAssertEqual(Double(card.all.km), GeoMath.distanceKm(maa.coordinate, sin_.coordinate), accuracy: 1)
        XCTAssertEqual(card.all.longestKm, card.all.km)
    }

    /// 1 January 01:00 in Chennai is still 31 December in UTC: the year is the one on the calendar where it left.
    func testYearIsTheOneWhereTheFlightLeft() {
        let card = FriendRules.card(from: [flight(maa, sin_, "2025-12-31T19:30:00Z"), flight(maa, sin_, "2025-06-01T00:00:00Z")], now: now)
        XCTAssertEqual(card.all.flights, 2)
        XCTAssertEqual(card.year, CompareCard.Year(year: 2026, totals: FriendRules.card(from: [flight(maa, sin_, "2025-12-31T19:30:00Z")], now: now).all))
    }

    func testADivertedFlightCountsToWhereItWent() {
        var f = flight(maa, sin_, "2026-02-01T00:00:00Z")
        f.divertedTo = kul
        XCTAssertEqual(FriendRules.card(from: [f], now: now).countries, ["India", "Malaysia"])
    }

    func testAnUnknownPlaceAddsNoDistance() {
        let card = FriendRules.card(from: [flight(maa, lost, "2026-02-01T00:00:00Z")], now: now)
        XCTAssertEqual(card.all.km, 0)
        XCTAssertEqual(card.countries, ["India"])
    }

    /// Only totals and country names: no flight number, date, airport or seat.
    func testCardHoldsNothingAboutAFlight() throws {
        let body = try json(client.compareRequest(id, card: FriendRules.card(from: [flight(maa, sin_, "2026-02-01T00:00:00Z")], now: now)))
        XCTAssertEqual(Set(body.keys), ["card"])
        let card = try XCTUnwrap(body["card"] as? [String: Any]), keys: Set = ["flights", "km", "hours", "countries", "airports", "longestKm"]
        XCTAssertEqual(Set(card.keys), ["all", "year", "countries"])
        XCTAssertEqual(Set(try XCTUnwrap(card["all"] as? [String: Any]).keys), keys)
        XCTAssertEqual(Set(try XCTUnwrap(card["year"] as? [String: Any]).keys), keys.union(["year"]))
    }

    // MARK: Codes and requests

    func testReadsACodeOrAWholeLink() {
        for raw in ["HR7M-2QXK", " hr7m 2qxk ", "https://keepsky.mahakf.xyz/f/HR7M2QXK", "keepsky.mahakf.xyz/f/HR7M-2QXK?x=1"] {
            XCTAssertEqual(FriendRules.readCode(raw), "HR7M2QXK", raw)
        }
        for raw in ["", "HR7M-2QX", "https://keepsky.mahakf.xyz/f/", "../me"] { XCTAssertNil(FriendRules.readCode(raw), raw) }
    }

    func testRequests() throws {
        XCTAssertEqual(client.friendsRequest().url?.path, "/v1/social/friends")
        XCTAssertEqual(client.invitePersonRequest(code: "hr7m-2qxk")?.url?.path, "/v1/social/friends/invites/HR7M2QXK")
        let ask = client.askToConnectRequest(code: "HR7M-2QXK")
        XCTAssertEqual(ask?.httpMethod, "POST")
        XCTAssertEqual(try json(ask) as? [String: String], ["code": "HR7M2QXK", "via": "code"])
        XCTAssertEqual(client.answerRequest(id, yes: true)?.httpMethod, "PUT")
        XCTAssertEqual(client.answerRequest(id, yes: false)?.httpMethod, "DELETE")
        XCTAssertEqual(client.stopComparingRequest(id)?.url?.path, "/v1/social/friends/\(id)/compare")
        for bad in ["", "../../me", "short"] {
            XCTAssertNil(client.answerRequest(bad, yes: true))
            XCTAssertNil(client.compareRequest(bad))
            XCTAssertNil(client.stopComparingRequest(bad))
        }
    }

    // MARK: Answers

    func testReadsTheServersAnswers() throws {
        let list = try JSONDecoder().decode(FriendsList.self, from: Data("""
        {"friends":[{"id":"\(id)","displayName":"Priya S","avatar":null,"comparing":"asks","totals":null}],
         "requests":[{"id":"\(id)","displayName":"Sam","avatar":null,"via":"link"}],
         "invite":{"code":"HR7M-2QXK","expiresAt":1900000000000,"url":"https://keepsky.mahakf.xyz/f/HR7M2QXK"},"mayAsk":false,"sharing":true}
        """.utf8))
        XCTAssertEqual(list.friends.first?.comparing, .asks)
        XCTAssertEqual(list.friends.first?.firstName, "Priya")
        XCTAssertEqual(list.invite?.link?.path, "/f/HR7M2QXK")
        XCTAssertNil(FriendInvite(code: "HR7M-2QXK", expiresAt: 0, url: "javascript:alert(1)").link)

        let t = #"{"flights":1,"km":2,"hours":3,"countries":4,"airports":5,"longestKm":6}"#
        let c = try JSONDecoder().decode(FriendComparison.self, from: Data("""
        {"friend":{"id":"\(id)","displayName":"Priya S","avatar":null},"year":2026,"me":{"all":\(t),"year":\(t)},"them":{"all":\(t),"year":null},"bothBeenTo":["India"]}
        """.utf8))
        XCTAssertEqual(c.me.year?.longestKm, 6)
        XCTAssertNil(c.them.year)
    }

    func testErrors() {
        func e(_ status: Int, _ code: String?) -> FriendsError? { FriendsError.from(status: status, code: code) as? FriendsError }
        XCTAssertEqual(e(404, "invite_invalid"), .inviteInvalid)
        XCTAssertEqual(e(400, "own_invite"), .ownInvite)
        XCTAssertEqual(e(404, "not_comparing"), .notComparing)
        XCTAssertEqual(e(404, "friend_not_found"), .notFriends)
        XCTAssertEqual(e(402, "premium_needed"), .premiumNeeded)
        XCTAssertEqual(e(429, "too_many_requests_waiting"), .theirListIsFull)
        XCTAssertEqual(e(404, "not_found"), .notOnServer)
        if case .rateLimited? = e(429, "rate_limited") {} else { XCTFail("a 429 is a wait") }
    }

    // MARK: Made-up friends (UI tests, screenshots)

    func testBothHaveToSayYes() async throws {
        let friends = LocalFriends(), kenji = "localkenji000000000000"
        do { _ = try await friends.comparison(with: kenji); XCTFail("Kenji hasn't said yes") } catch { XCTAssertEqual(error as? FriendsError, .notComparing) }
        let asked = await friends.agree(kenji)
        XCTAssertEqual(asked, .asked)
        do { _ = try await friends.comparison(with: kenji); XCTFail("Asking isn't enough") } catch { XCTAssertEqual(error as? FriendsError, .notComparing) }
        let answered = await friends.agree("localana00000000000000")
        XCTAssertEqual(answered, .on)
    }
}

/// The contrails around the Earth (Services/CompareTrails.swift).
final class CompareTrailsTests: XCTestCase {
    func testOneLapIsOneTurn() throws {
        let trail = try XCTUnwrap(CompareTrails.make(laps: [1, 0]).first)
        XCTAssertEqual(trail.bits.count, 120)
        // The same direction from the Earth's middle, further out.
        let c = CompareTrails.centre, a = try XCTUnwrap(trail.bits.first).from
        XCTAssertEqual(atan2(a.y - c.y, a.x - c.x), atan2(trail.end.y - c.y, trail.end.x - c.x), accuracy: 0.001)
        XCTAssertGreaterThan(hypot(trail.end.x - c.x, trail.end.y - c.y), hypot(a.x - c.x, a.y - c.y))
    }

    func testStaysOnTheCanvasAndKeepsThePlanesInSight() {
        for laps in [[0.0, 0.0], [0.02, 3], [1.5, 2.1], [12, 7.3], [900, 30]] {
            for trail in CompareTrails.make(laps: laps) {
                XCTAssertLessThanOrEqual(trail.bits.count, 2_880)
                for p in trail.bits.map(\.to) { XCTAssertTrue(CGRect(origin: .zero, size: CompareTrails.size).contains(p), "\(laps)") }
                let far = hypot(trail.end.x - CompareTrails.centre.x, trail.end.y - CompareTrails.centre.y)
                XCTAssertTrue(trail.endsInFront || far > CompareTrails.earth, "\(laps)")
            }
        }
    }

    func testLandIsOnTheGlobe() {
        XCTAssertGreaterThan(CompareGlobeLand.rings.count, 20)
        for ring in CompareGlobeLand.rings {
            XCTAssertEqual(ring.count % 2, 0)
            XCTAssertTrue(ring.allSatisfy { abs($0) <= 1.001 })
        }
    }
}
