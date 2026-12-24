import XCTest
import CryptoKit
@testable import Contrail

private func airport(_ code: String, tz: String) -> AirportRef {
    AirportRef(iata: code, icao: "", name: "\(code) Airport", city: code, country: "", lat: 0, lon: 0, tz: tz)
}

/// A flight leaving Tokyo at 05:46 local on 17 March 2030 (still 16 March in UTC).
private func flight(_ number: String = "UA 838", from: String = "NRT", to: String = "SFO", dep: TimeInterval = 1_899_924_400,
                    friend: String? = nil) -> Flight {
    let d = Date(timeIntervalSince1970: dep)
    var f = Flight(number: number, airlineName: "United Airlines", airlineIATA: "UA",
                   departure: FlightEndpoint(airport: airport(from, tz: "Asia/Tokyo"), scheduled: d),
                   arrival: FlightEndpoint(airport: airport(to, tz: "America/Los_Angeles"), scheduled: d.addingTimeInterval(9 * 3600)))
    f.aircraft = AircraftInfo(registration: "n 2 7 9 5 1", model: "Boeing 787-9")
    f.seat = "42K"
    f.bookingCode = "QX7PZB"
    f.notes = "Meet Priya"
    f.friendName = friend
    return f
}

private let base = URL(string: "https://contrail.example.workers.dev")!
private let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
private let client = FlightFeedClient(baseURL: base, identity: identity)
private let postID = "AAECAwQFBgcICQoLDA0ODw"

final class FlightFeedTests: XCTestCase {
    // MARK: Flight tags

    func testTagsAFlightWithItsLocalDayAndNoPersonalDetails() throws {
        let tag = try XCTUnwrap(FeedFlightTag(flight: flight()))
        XCTAssertEqual(tag, FeedFlightTag(number: "UA 838", airline: "United Airlines", from: "NRT", to: "SFO", date: "2030-03-17",
                                          aircraft: "Boeing 787-9", registration: "N27951"))
        let json = String(data: FlightFeedClient.encode(tag), encoding: .utf8)!
        for secret in ["42K", "QX7PZB", "Priya"] { XCTAssertFalse(json.contains(secret), secret) }
        XCTAssertEqual(tag.routeKey, "NRT-SFO")
    }

    func testNoTagForAFlightWithoutAirportCodes() {
        XCTAssertNil(FeedFlightTag(flight: flight(from: "", to: "SFO")))
        XCTAssertNil(FeedFlightTag(flight: flight(from: "SFO", to: "SFO")))
    }

    func testShowsTheDayInTheReadersLanguage() {
        let tag = FeedFlightTag(number: "UA 838", from: "NRT", to: "SFO", date: "2030-03-17")
        XCTAssertEqual(tag.displayDate(locale: Locale(identifier: "en_GB")), "17 Mar 2030")
        XCTAssertEqual(FeedFlightTag(number: "UA 838", from: "NRT", to: "SFO", date: "soon").displayDate(), "soon")
    }

    // MARK: Server answers

    func testDecodesAPostAsTheServerSendsIt() throws {
        let json = """
        {"posts":[{"id":"\(postID)","author":{"id":"BBECAwQFBgcICQoLDA0ODw","displayName":"Ana"},"caption":"Wing view",
        "flight":{"number":"VL 12","airline":null,"from":"LHR","to":"DEL","date":"2026-12-20","aircraft":"Airbus A350-900","registration":null},
        "photo":{"url":"https://contrail.example.workers.dev/ph/x/full?exp=1&sig=a","thumbURL":null,"width":1600,"height":1200},
        "likes":3,"comments":1,"likedByMe":true,"mine":false,"status":"visible","createdAt":1766000000000}],"next":"1766000000000_\(postID)"}
        """
        let page = try JSONDecoder().decode(FeedPage.self, from: Data(json.utf8))
        let post = try XCTUnwrap(page.posts.first)
        XCTAssertEqual(post.author.displayName, "Ana")
        XCTAssertNil(post.author.avatar, "an older server sends no avatar: the initial shows")
        XCTAssertEqual(post.flight?.routeKey, "LHR-DEL")
        XCTAssertEqual(post.photo?.feedURL, "https://contrail.example.workers.dev/ph/x/full?exp=1&sig=a")
        XCTAssertEqual(post.photo?.displayAspect ?? 0, 4.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(post.created, Date(timeIntervalSince1970: 1_766_000_000))
        XCTAssertFalse(post.isHeld)
        XCTAssertEqual(page.next, "1766000000000_\(postID)")
    }

    func testDecodesTheAuthorsProfilePhotoOnAPost() throws {
        let json = """
        {"id":"\(postID)","author":{"id":"BBECAwQFBgcICQoLDA0ODw","displayName":"Ana",
        "avatar":{"url":"https://contrail.example.workers.dev/ph/a/full?exp=1&sig=b","thumbURL":"https://contrail.example.workers.dev/ph/a/thumb?exp=1&sig=c"}},
        "caption":"","flight":null,"photo":null,"likes":0,"comments":0,"likedByMe":false,"mine":false,"status":"visible","createdAt":1766000000000}
        """
        let post = try JSONDecoder().decode(FeedPost.self, from: Data(json.utf8))
        XCTAssertEqual(post.author.avatar?.displayURL, "https://contrail.example.workers.dev/ph/a/thumb?exp=1&sig=c")
        let none = try JSONDecoder().decode(FeedAuthor.self, from: Data(#"{"id":"x","displayName":"Ana","avatar":null}"#.utf8))
        XCTAssertNil(none.avatar)
    }

    func testKeepsOddPhotoShapesInBounds() {
        XCTAssertEqual(FeedPhoto(url: "", width: 400, height: 4000).displayAspect, 0.8)
        XCTAssertEqual(FeedPhoto(url: "", width: 9000, height: 1000).displayAspect, 2)
        XCTAssertEqual(FeedPhoto(url: "", width: 0, height: 0).displayAspect, 4.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(FeedPhoto(url: "full", thumbURL: "thumb", width: 1, height: 1).feedURL, "thumb")
    }

    func testCardFramesPhotosAsTallSquareOrWide() {
        XCTAssertEqual(FeedPhoto(url: "", width: 1200, height: 1500).cardAspect, 1, "a tall photo is shown square")
        XCTAssertEqual(FeedPhoto(url: "", width: 400, height: 4000).cardAspect, 1, "a very tall photo is shown square too")
        XCTAssertEqual(FeedPhoto(url: "", width: 1080, height: 1080).cardAspect, 1)
        XCTAssertEqual(FeedPhoto(url: "", width: 1200, height: 1000).cardAspect, 1)
        XCTAssertEqual(FeedPhoto(url: "", width: 1600, height: 1200).cardAspect, 1.6)
        XCTAssertEqual(FeedPhoto(url: "", width: 9000, height: 1000).cardAspect, 1.6)
        XCTAssertEqual(FeedPhoto(url: "", width: 0, height: 0).cardAspect, 1)
    }

    func testMapsServerErrorsToWhatThePersonCanDo() {
        XCTAssertEqual(FlightFeedError.from(status: 403, code: "no_account"), .needsAccount)
        XCTAssertEqual(FlightFeedError.from(status: 400, code: "links_not_allowed"), .linksNotAllowed)
        XCTAssertEqual(FlightFeedError.from(status: 501, code: "social_disabled"), .featureOff)
        XCTAssertEqual(FlightFeedError.from(status: 429, code: "rate_limited"), .rateLimited)
        XCTAssertEqual(FlightFeedError.from(status: 404, code: nil), .notFound)
        if case .server = FlightFeedError.from(status: 500, code: "server_error") {} else { XCTFail("500 should be a server error") }
    }

    // MARK: Identity

    func testFeedKeyMatchesTheServersStorageID() {
        // backend/test/social.test.ts stores this same key under the same id.
        XCTAssertEqual(identity.authToken, "000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
        XCTAssertEqual(identity.serverKeyID, "630dcd2966c4336691125448bbb25b4ff412a49c732db2c8abc1b8581bd710dd")
        XCTAssertEqual(FeedIdentity(stored: identity.stored), identity)
        XCTAssertNil(FeedIdentity(key: Data(count: 16)))
        XCTAssertNotEqual(FeedIdentity.generate(), FeedIdentity.generate())
    }

    // MARK: Rules

    func testNamesAndCaptions() {
        XCTAssertEqual(FeedRules.cleanName("  Roshini   K "), "Roshini K")
        XCTAssertNil(FeedRules.cleanName("R"))
        XCTAssertNil(FeedRules.cleanName(String(repeating: "a", count: 31)))
        XCTAssertNil(FeedRules.cleanName("two\nlines"))
        XCTAssertEqual(FeedRules.cleanCaption(" hi\n\n\n\nthere "), "hi\n\nthere")
        XCTAssertNil(FeedRules.cleanCaption(String(repeating: "x", count: 501)))
        XCTAssertTrue(FeedRules.canPost(caption: "", hasPhoto: true))
        XCTAssertTrue(FeedRules.canPost(caption: "Words", hasPhoto: false))
        XCTAssertFalse(FeedRules.canPost(caption: "   ", hasPhoto: false))
        XCTAssertNil(FeedRules.cleanComment("  "))
        XCTAssertEqual(FeedRules.cleanComment(" Nice "), "Nice")
    }

    func testUploadSizeKeepsTheShapeAndNeverEnlarges() {
        XCTAssertEqual(FeedRules.uploadSize(for: CGSize(width: 4032, height: 3024)), CGSize(width: 1600, height: 1200))
        XCTAssertEqual(FeedRules.uploadSize(for: CGSize(width: 3024, height: 4032)), CGSize(width: 1200, height: 1600))
        XCTAssertEqual(FeedRules.uploadSize(for: CGSize(width: 800, height: 600)), CGSize(width: 800, height: 600))
        XCTAssertEqual(FeedRules.uploadSize(for: .zero), .zero)
    }

    func testRoutesFromYourFlightsOnly() {
        let flights = [
            flight(from: "NRT", to: "SFO", dep: 1_800_000_000),
            flight(from: "SFO", to: "NRT", dep: 1_800_100_000),   // the same route, the other way
            flight(from: "LHR", to: "DEL", dep: 1_700_000_000),
            flight(from: "JFK", to: "LAX", dep: 1_900_000_000, friend: "Sam"),
        ]
        XCTAssertEqual(FeedRules.routes(of: flights), ["NRT-SFO", "DEL-LHR"])
    }

    func testPostableFlightsAreRecentAndYours() {
        let now = Date(timeIntervalSince1970: 1_900_000_000)
        let flights = [
            flight("UA 1", dep: 1_900_000_000 - 3600),
            flight("UA 2", dep: 1_900_000_000 + 3 * 86400),        // not yet
            flight("UA 3", dep: 1_900_000_000 - 400 * 86400),      // over a year ago
            flight("UA 4", dep: 1_900_000_000 - 86400, friend: "Sam"),
            flight("UA 5", dep: 1_900_000_000 - 10 * 86400),
        ]
        XCTAssertEqual(FeedRules.postableFlights(flights, now: now).map(\.number), ["UA 1", "UA 5"])
    }

    func testIDsInitialsAndAvatarColours() {
        XCTAssertTrue(FeedRules.isValidID(postID))
        XCTAssertFalse(FeedRules.isValidID("../v1/info"))
        XCTAssertFalse(FeedRules.isValidID(String(repeating: "a", count: 21)))
        XCTAssertEqual(FeedRules.initial(of: "  ana"), "A")
        XCTAssertEqual(FeedRules.initial(of: "😀"), "?")
        let hue = FeedRules.avatarHue(for: postID)
        XCTAssertTrue((0..<6).contains(hue))
        XCTAssertEqual(hue, FeedRules.avatarHue(for: postID))
    }

    // MARK: Requests

    func testRequestsCarryTheFeedKey() throws {
        let r = client.meRequest()
        XCTAssertEqual(r.url?.absoluteString, "https://contrail.example.workers.dev/v1/social/me")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer " + identity.authToken)
        let put = client.putMeRequest(displayName: "Ana")
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(String(data: try XCTUnwrap(put.httpBody), encoding: .utf8), #"{"displayName":"Ana"}"#)
    }

    func testFeedQueries() throws {
        func query(_ r: URLRequest) -> [String: String] {
            Dictionary(uniqueKeysWithValues: (URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        }
        XCTAssertEqual(query(client.postsRequest(scope: .everyone)), ["scope": "all", "limit": "20"])
        XCTAssertEqual(query(client.postsRequest(scope: .following, before: "1_x")), ["scope": "following", "before": "1_x", "limit": "20"])
        XCTAssertEqual(query(client.postsRequest(scope: .mine, limit: 500)), ["scope": "mine", "limit": "50"])
        XCTAssertEqual(query(client.postsRequest(scope: .myRoutes, routes: ["NRT-SFO", "DEL-LHR"])), ["scope": "all", "routes": "NRT-SFO,DEL-LHR", "limit": "20"])
    }

    func testPostRequestsOnlyTakeServerIDs() throws {
        XCTAssertEqual(client.likeRequest(postID: postID, liked: true)?.httpMethod, "PUT")
        XCTAssertEqual(client.likeRequest(postID: postID, liked: false)?.url?.path, "/v1/social/posts/\(postID)/like")
        XCTAssertNil(client.likeRequest(postID: "../../v1/data", liked: true))
        XCTAssertNil(client.deleteCommentRequest(commentID: "x"))
        XCTAssertNil(client.reportRequest(kind: "account", id: postID, reason: .spam))
        let report = try XCTUnwrap(client.reportRequest(kind: "post", id: postID, reason: .offensive))
        XCTAssertEqual(String(data: try XCTUnwrap(report.httpBody), encoding: .utf8), #"{"id":"\#(postID)","kind":"post","reason":"offensive"}"#)
        let comment = try XCTUnwrap(client.addCommentRequest(postID: postID, text: "Nice"))
        XCTAssertEqual(comment.url?.path, "/v1/social/posts/\(postID)/comments")
        XCTAssertEqual(client.blockRequest(accountID: postID, on: false)?.httpMethod, "DELETE")
    }

    func testReportsAPersonByTheirAccountID() throws {
        let r = try XCTUnwrap(client.reportAccountRequest(accountID: postID, reason: .offensive))
        XCTAssertEqual(r.httpMethod, "POST")
        XCTAssertEqual(r.url?.path, "/v1/social/reports")
        XCTAssertEqual(String(data: try XCTUnwrap(r.httpBody), encoding: .utf8), #"{"id":"\#(postID)","kind":"account","reason":"offensive"}"#)
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer " + identity.authToken)
        XCTAssertNil(client.reportAccountRequest(accountID: "../me", reason: .spam), "only ids from the server reach the path")
        XCTAssertEqual(FeedRateLimitClock.bucket(method: "POST", path: r.url?.path ?? ""), .report)
    }

    func testLocalFeedTakesAReportOnAPersonOnlyWithAnAccount() async throws {
        let sample = FlightFeedSamples.make(now: Date(timeIntervalSince1970: 1_900_000_000))
        let feed = LocalFlightFeedService(account: nil, posts: sample.posts, comments: sample.comments)
        let someone = sample.posts[1].author.id
        do {
            try await feed.reportAccount(id: someone, reason: .spam)
            XCTFail("reporting without an account should fail")
        } catch {
            XCTAssertEqual(error as? FlightFeedError, .needsAccount)
        }
        _ = try await feed.setDisplayName("Roshini")
        try await feed.reportAccount(id: someone, reason: .spam)
    }

    func testCreatesAPostWithItsFlight() throws {
        let tag = FeedFlightTag(number: "UA 838", from: "NRT", to: "SFO", date: "2030-03-17")
        let r = client.createPostRequest(caption: "Hi", photoID: postID, flight: tag)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(r.httpBody)) as? [String: Any])
        XCTAssertEqual(body["caption"] as? String, "Hi")
        XCTAssertEqual(body["photoId"] as? String, postID)
        XCTAssertEqual((body["flight"] as? [String: Any])?["from"] as? String, "NRT")
    }

    func testUploadsOnlyToThisServersSignedURL() throws {
        let jpeg = Data([0xff, 0xd8, 0xff, 0xe0])
        let good = FeedUploadTicket(photoId: postID, uploadURL: "https://contrail.example.workers.dev/v1/social/uploads/\(postID)?exp=1&sig=ab", expiresAt: 0)
        let r = try XCTUnwrap(client.uploadRequest(ticket: good, jpeg: jpeg))
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "image/jpeg")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer " + identity.authToken)
        XCTAssertEqual(r.httpBody, jpeg)
        for bad in ["https://evil.example/v1/social/uploads/\(postID)", "http://contrail.example.workers.dev/v1/social/uploads/\(postID)",
                    "https://contrail.example.workers.dev/v1/sync", "not a url"] {
            XCTAssertNil(client.uploadRequest(ticket: FeedUploadTicket(photoId: postID, uploadURL: bad, expiresAt: 0), jpeg: jpeg), bad)
        }
        let ticket = client.uploadTicketRequest(bytes: 1234, width: 1600, height: 1200)
        XCTAssertEqual(String(data: try XCTUnwrap(ticket.httpBody), encoding: .utf8), #"{"bytes":1234,"height":1200,"type":"image/jpeg","width":1600}"#)
    }

    func testLoadsPhotosOnlyFromThisServer() {
        XCTAssertTrue(client.isOwnPhotoURL("https://contrail.example.workers.dev/ph/\(postID)/thumb?exp=1&sig=a"))
        XCTAssertFalse(client.isOwnPhotoURL("https://tracker.example/ph/\(postID)/thumb"))
        XCTAssertFalse(client.isOwnPhotoURL("https://contrail.example.workers.dev/v1/social/me"))
    }

    // MARK: Local feed

    func testLocalFeedFollowsTheServersRules() async throws {
        let sample = FlightFeedSamples.make(now: Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertEqual(sample.posts.count, 5)
        XCTAssertTrue(sample.posts.allSatisfy { FeedRules.isValidID($0.id) && FeedRules.isValidID($0.author.id) })
        let feed = LocalFlightFeedService(account: nil, posts: sample.posts, comments: sample.comments)

        // Writing needs a name first.
        do {
            _ = try await feed.setLiked(true, postID: sample.posts[1].id)
            XCTFail("liking without an account should fail")
        } catch {
            XCTAssertEqual(error as? FlightFeedError, .needsAccount)
        }
        let me = try await feed.setDisplayName(" Roshini ")
        XCTAssertEqual(me.displayName, "Roshini")

        // Likes count once.
        let first = try await feed.setLiked(true, postID: sample.posts[1].id)
        let again = try await feed.setLiked(true, postID: sample.posts[1].id)
        XCTAssertEqual(first.likes, sample.posts[1].likes + 1)
        XCTAssertEqual(again.likes, first.likes)

        // Newest first, your routes in either direction, and blocked people gone.
        let all = try await feed.posts(scope: .everyone, routes: [], before: nil)
        XCTAssertEqual(all.posts.map(\.id), sample.posts.map(\.id))
        let routes = try await feed.posts(scope: .myRoutes, routes: ["DEL-LHR"], before: nil)
        XCTAssertEqual(routes.posts.map(\.flight?.number), ["VL 12"])
        try await feed.setBlocked(true, accountID: sample.posts[0].author.id)
        let afterBlock = try await feed.posts(scope: .everyone, routes: [], before: nil)
        XCTAssertFalse(afterBlock.posts.contains { $0.author.id == sample.posts[0].author.id })
        let blocked = try await feed.blocked()
        XCTAssertEqual(blocked.map(\.displayName), ["Ana Lima"])

        // Posting and commenting.
        let post = try await feed.createPost(caption: "New", jpeg: Data([1, 2, 3]), pixelWidth: 1600, pixelHeight: 1200, flight: nil)
        XCTAssertEqual(post.photo?.url, "local:\(post.id)")
        XCTAssertTrue(post.mine)
        let comment = try await feed.addComment(" Lovely ", postID: post.id)
        XCTAssertEqual(comment.text, "Lovely")
        let mine = try await feed.posts(scope: .mine, routes: [], before: nil)
        XCTAssertEqual(mine.posts.first?.comments, 1)
    }
}
