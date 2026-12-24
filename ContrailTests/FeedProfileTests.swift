import XCTest
import CoreGraphics
@testable import Contrail

private let base = URL(string: "https://contrail.example.workers.dev")!
private let identity = FeedIdentity(key: Data((0..<32).map { UInt8($0) }))!
private let client = FlightFeedClient(baseURL: base, identity: identity)
private let accountID = "AAECAwQFBgcICQoLDA0ODw"

final class FeedProfileTests: XCTestCase {
    // MARK: Wire types

    func testProfileDecodesTheServersShape() throws {
        let json = """
        {"profile":{"id":"\(accountID)","displayName":"Ana Lima","bio":"Window seat","homeAirport":"LHR",
          "avatar":{"url":"https://contrail.example.workers.dev/ph/x/full?exp=1&sig=a","thumbURL":null},"isPrivate":true,
          "createdAt":1700000000000,
          "stats":{"posts":4,"followers":12,"following":3,"flights":null,"airports":null,"routes":null,"countries":null},
          "viewer":{"isMe":false,"following":true,"followsMe":false,"blockedByMe":false,"canSeeDetails":false}}}
        """
        struct Body: Decodable { var profile: FeedProfile }
        let p = try JSONDecoder().decode(Body.self, from: Data(json.utf8)).profile
        XCTAssertEqual(p.author.id, accountID)
        XCTAssertEqual(p.author.displayName, "Ana Lima")
        XCTAssertEqual(p.avatar?.displayURL, "https://contrail.example.workers.dev/ph/x/full?exp=1&sig=a")
        XCTAssertNil(p.stats.flights)
        XCTAssertEqual(p.stats.followers, 12)
        XCTAssertFalse(p.viewer.canSeeDetails)
        XCTAssertEqual(p.joined, Date(timeIntervalSince1970: 1_700_000_000))

        let people = """
        {"accounts":[{"id":"\(accountID)","displayName":"Kenji","avatar":null,"bio":"","homeAirport":null,"followers":2,"posts":1,
          "followedByMe":false,"isMe":false,"reason":"route","reasonCode":"HND-SFO"}],"next":null,"hidden":false}
        """
        let page = try JSONDecoder().decode(FeedPeoplePage.self, from: Data(people.utf8))
        XCTAssertEqual(page.accounts.first?.reason, "route")
        XCTAssertEqual(page.hidden, false)
        // An older list answer without "hidden" still reads.
        let old = try JSONDecoder().decode(FeedPeoplePage.self, from: Data(#"{"accounts":[],"next":null}"#.utf8))
        XCTAssertNil(old.hidden)
    }

    func testEditSendsOnlyWhatChangedAndNullToClear() throws {
        var edit = FeedProfileEdit()
        XCTAssertTrue(edit.isEmpty)
        edit.bio = "Hi"
        edit.homeAirport = .clear
        edit.avatarPhotoID = .set(accountID)
        edit.isPrivate = false
        XCTAssertFalse(edit.isEmpty)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: FlightFeedClient.encode(edit)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["bio", "homeAirport", "avatarPhotoId", "isPrivate"])
        XCTAssertTrue(body["homeAirport"] is NSNull)
        XCTAssertEqual(body["avatarPhotoId"] as? String, accountID)
        XCTAssertEqual(body["isPrivate"] as? Bool, false)
        XCTAssertNil(body["displayName"])
    }

    // MARK: Requests

    func testRequestsGoToTheProfileRoutes() throws {
        let p = try XCTUnwrap(client.profileRequest(accountID: accountID))
        XCTAssertEqual(p.httpMethod, "GET")
        XCTAssertEqual(p.url?.path, "/v1/social/profiles/\(accountID)")
        XCTAssertNil(client.profileRequest(accountID: "../me"))

        let grid = try XCTUnwrap(client.profilePostsRequest(accountID: accountID, before: "12_abc", limit: 500))
        let gq = URLComponents(url: grid.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(grid.url?.path, "/v1/social/profiles/\(accountID)/posts")
        XCTAssertEqual(gq.first { $0.name == "limit" }?.value, "48")
        XCTAssertEqual(gq.first { $0.name == "before" }?.value, "12_abc")

        let followers = try XCTUnwrap(client.peopleRequest(.followers, accountID: accountID, after: "9_x"))
        XCTAssertEqual(followers.url?.path, "/v1/social/profiles/\(accountID)/followers")
        XCTAssertTrue(followers.url?.query?.contains("after=9_x") ?? false)
        XCTAssertEqual(client.peopleRequest(.following, accountID: accountID)?.url?.path, "/v1/social/profiles/\(accountID)/following")

        let edit = client.editProfileRequest(FeedProfileEdit(bio: "x"))
        XCTAssertEqual(edit.httpMethod, "PUT")
        XCTAssertEqual(edit.url?.path, "/v1/social/me/profile")
        XCTAssertEqual(edit.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(client.suggestedPeopleRequest().url?.path, "/v1/social/profiles/suggested")
        XCTAssertEqual(client.singlePostRequest(postID: accountID)?.url?.path, "/v1/social/posts/\(accountID)")
    }

    func testProfileErrorsSayWhatToDo() {
        XCTAssertEqual(FeedProfileError.from(status: 404, code: "profile_not_found") as? FeedProfileError, .notFound)
        XCTAssertEqual(FeedProfileError.from(status: 400, code: "bad_bio") as? FeedProfileError, .badBio)
        XCTAssertEqual(FeedProfileError.from(status: 400, code: "bad_airport") as? FeedProfileError, .badAirport)
        XCTAssertEqual(FeedProfileError.from(status: 400, code: "bad_avatar") as? FeedProfileError, .badAvatar)
        XCTAssertEqual(FeedProfileError.from(status: 404, code: "not_found") as? FeedProfileError, .notAvailable)
        XCTAssertEqual(FeedProfileError.from(status: 429, code: "rate_limited") as? FlightFeedError, .rateLimited)
        XCTAssertEqual(FeedProfileError.from(status: 400, code: "links_not_allowed") as? FlightFeedError, .linksNotAllowed)
    }

    // MARK: Rules

    func testBioAndAirportRules() {
        XCTAssertEqual(FeedProfileRules.cleanBio("  Window  seat \n\n\n always "), "Window seat \n\n always")
        XCTAssertEqual(FeedProfileRules.cleanBio(""), "")
        XCTAssertNil(FeedProfileRules.cleanBio(String(repeating: "x", count: 161)))
        XCTAssertNil(FeedProfileRules.cleanBio("a\nb\nc\nd\ne"))
        XCTAssertNotNil(FeedProfileRules.cleanBio("a\nb\nc\nd"))

        XCTAssertEqual(FeedProfileRules.cleanAirport(" maa ").code, "MAA")
        XCTAssertTrue(FeedProfileRules.cleanAirport("").valid)
        XCTAssertNil(FeedProfileRules.cleanAirport("").code)
        XCTAssertFalse(FeedProfileRules.cleanAirport("LOND").valid)
        XCTAssertFalse(FeedProfileRules.cleanAirport("M1A").valid)
        XCTAssertFalse(FeedProfileRules.cleanAirport("ÉMA").valid)
    }

    func testFollowerCountMovesWithTheReadersOwnFollow() {
        XCTAssertEqual(FeedProfileRules.followers(server: 10, wasFollowing: false, isFollowing: true), 11)
        XCTAssertEqual(FeedProfileRules.followers(server: 10, wasFollowing: true, isFollowing: false), 9)
        XCTAssertEqual(FeedProfileRules.followers(server: 10, wasFollowing: true, isFollowing: true), 10)
        XCTAssertEqual(FeedProfileRules.followers(server: 0, wasFollowing: true, isFollowing: false), 0)
    }

    func testAvatarCropIsTheCentredSquareNeverEnlarged() {
        XCTAssertEqual(FeedProfileRules.avatarCrop(for: CGSize(width: 4000, height: 3000)), CGRect(x: 500, y: 0, width: 3000, height: 3000))
        XCTAssertEqual(FeedProfileRules.avatarCrop(for: CGSize(width: 801, height: 1200)), CGRect(x: 0, y: 199, width: 801, height: 801))
        XCTAssertEqual(FeedProfileRules.avatarCrop(for: .zero), .zero)
        XCTAssertEqual(FeedProfileRules.avatarUploadSide(crop: CGRect(x: 0, y: 0, width: 3000, height: 3000)), 640)
        XCTAssertEqual(FeedProfileRules.avatarUploadSide(crop: CGRect(x: 0, y: 0, width: 300, height: 300)), 300)
    }

    func testLabels() {
        let en = Locale(identifier: "en_US")
        XCTAssertEqual(FeedProfileRules.count(1204, locale: en), "1,204")
        XCTAssertEqual(FeedProfileRules.count(12_000, locale: en), "12K")
        XCTAssertEqual(FeedProfileRules.routeLabel("BOM-MAA"), "BOM\u{2013}MAA")
        XCTAssertTrue(FeedSuggestionReason.route.label(code: "BOM-MAA").contains("BOM\u{2013}MAA"))
        XCTAssertTrue(FeedSuggestionReason.home.label(code: "MAA").contains("MAA"))
        XCTAssertFalse(FeedSuggestionReason.popular.label(code: nil).isEmpty)
    }

    // MARK: Made-up profiles

    func testSampleProfilesAreWellFormed() {
        let book = LocalProfileBook.sample(now: Date(timeIntervalSince1970: 1_900_000_000))
        XCTAssertTrue(book.seeds.keys.allSatisfy(FeedRules.isValidID))
        XCTAssertTrue(book.extraPosts.allSatisfy { FeedRules.isValidID($0.id) })
        XCTAssertEqual(Set(book.extraPosts.map(\.id)).count, book.extraPosts.count)
        // Everyone in a list has a profile, and the feed's sample authors all do.
        for id in book.followersOf.values.joined() { XCTAssertNotNil(book.seeds[id], id) }
        for id in book.followingOf.values.joined() { XCTAssertNotNil(book.seeds[id], id) }
        let feed = FlightFeedSamples.make(now: Date(timeIntervalSince1970: 1_900_000_000))
        for post in feed.posts { XCTAssertNotNil(book.seeds[post.author.id], post.author.displayName) }
        for seed in book.seeds.values { XCTAssertNotNil(FeedProfileRules.cleanBio(seed.bio), seed.author.displayName) }
    }

    func testLocalProfilesFollowTheServersRules() async throws {
        let sample = FlightFeedSamples.make(now: Date(timeIntervalSince1970: 1_900_000_000))
        let feed = LocalFlightFeedService(account: sample.account, posts: sample.posts, comments: sample.comments)
        let ana = LocalProfileBook.ana

        // A profile, its grid newest first, and following from it.
        var p = try await feed.profile(accountID: ana)
        XCTAssertEqual(p.displayName, "Ana Lima")
        XCTAssertFalse(p.viewer.following)
        let before = p.stats.followers
        let grid = try await feed.profilePosts(accountID: ana, before: nil)
        XCTAssertEqual(grid.posts.count, p.stats.posts)
        XCTAssertEqual(grid.posts.map(\.createdAt), grid.posts.map(\.createdAt).sorted(by: >))
        let opened = try await feed.post(id: grid.posts.last!.id)
        XCTAssertEqual(opened.author.id, ana)

        try await feed.setFollowing(true, accountID: ana)
        p = try await feed.profile(accountID: ana)
        XCTAssertTrue(p.viewer.following)
        XCTAssertEqual(p.stats.followers, before + 1)
        let followers = try await feed.people(.followers, accountID: ana, after: nil)
        XCTAssertEqual(followers.accounts.first?.id, sample.account.id)
        let mine = try await feed.people(.following, accountID: sample.account.id, after: nil)
        XCTAssertEqual(mine.accounts.map(\.id), [ana])

        // Someone with no feed post can be followed too.
        try await feed.setFollowing(true, accountID: LocalProfileBook.mei)
        let following = try await feed.following()
        XCTAssertTrue(following.contains { $0.id == LocalProfileBook.mei })

        // A private profile keeps its details and lists from people it doesn't follow.
        let nora = try await feed.profile(accountID: LocalProfileBook.nora)
        XCTAssertTrue(nora.isPrivate)
        XCTAssertFalse(nora.viewer.canSeeDetails)
        XCTAssertNil(nora.stats.flights)
        let hidden = try await feed.people(.followers, accountID: LocalProfileBook.nora, after: nil)
        XCTAssertEqual(hidden.hidden, true)
        XCTAssertTrue(hidden.accounts.isEmpty)

        // Suggestions: your airport first, never you, people you follow or private profiles.
        let suggested = try await feed.suggestedPeople()
        XCTAssertEqual(suggested.first?.id, LocalProfileBook.arjun)
        XCTAssertEqual(suggested.first?.reason, "home")
        let ids = Set(suggested.map(\.id))
        XCTAssertFalse(ids.contains(sample.account.id))
        XCTAssertFalse(ids.contains(ana))
        XCTAssertFalse(ids.contains(LocalProfileBook.nora))
        XCTAssertLessThanOrEqual(suggested.count, 12)

        // Editing your own.
        var edit = FeedProfileEdit()
        edit.bio = " Night flights "
        edit.homeAirport = .set("blr")
        edit.isPrivate = true
        let edited = try await feed.editProfile(edit)
        XCTAssertEqual(edited.bio, "Night flights")
        XCTAssertEqual(edited.homeAirport, "BLR")
        XCTAssertTrue(edited.isPrivate)
        XCTAssertTrue(edited.viewer.canSeeDetails)
        let avatarID = try await feed.uploadAvatar(jpeg: Data([1]), side: 640)
        let withPhoto = try await feed.editProfile(FeedProfileEdit(avatarPhotoID: .set(avatarID)))
        XCTAssertEqual(withPhoto.avatar?.url, "local:avatar")
        do {
            _ = try await feed.editProfile(FeedProfileEdit(bio: String(repeating: "x", count: 200)))
            XCTFail("a long bio should be refused")
        } catch {
            XCTAssertEqual(error as? FeedProfileError, .badBio)
        }

        // Blocking empties their grid.
        try await feed.setBlocked(true, accountID: ana)
        let blockedGrid = try await feed.profilePosts(accountID: ana, before: nil)
        XCTAssertTrue(blockedGrid.posts.isEmpty)
        let blockedProfile = try await feed.profile(accountID: ana)
        XCTAssertTrue(blockedProfile.viewer.blockedByMe)
    }

    func testYourOwnLocalProfileExistsBeforeYouEditIt() async throws {
        let feed = LocalFlightFeedService(account: nil)
        let me = try await feed.setDisplayName("New Flyer")
        let p = try await feed.profile(accountID: me.id)
        XCTAssertTrue(p.viewer.isMe)
        XCTAssertEqual(p.displayName, "New Flyer")
        XCTAssertEqual(p.bio, "")
    }
}
