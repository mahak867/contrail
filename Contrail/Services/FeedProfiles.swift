import Foundation
import CoreGraphics

// Profiles and the follow graph for the flight feed (backend/src/profiles.ts): a person's header, counts, photo
// grid, followers and following, editing your own, and people to follow. Everything here is pure (wire types,
// rules, request building) and unit-tested in FeedProfileTests.

// MARK: - Wire types

/// An avatar photo's signed URLs. In local mode (screenshots, UI tests) "sample:<n>" or "local:avatar".
struct FeedAvatarPhoto: Codable, Hashable {
    var url: String
    var thumbURL: String?

    /// The small copy when there is one: an avatar is never shown large enough to need the full photo.
    var displayURL: String { thumbURL ?? url }
}

struct FeedProfileStats: Codable, Hashable {
    var posts: Int
    var followers: Int
    var following: Int
    /// Nil where a private profile keeps its travel counts to the people it follows.
    var flights: Int?
    var airports: Int?
    var routes: Int?
    var countries: Int?
}

/// How the reader relates to a profile.
struct FeedViewerRelation: Codable, Hashable {
    var isMe: Bool
    var following: Bool
    var followsMe: Bool
    var blockedByMe: Bool
    /// False on a private profile whose owner doesn't follow the reader: no lists, routes map or travel counts.
    var canSeeDetails: Bool
}

struct FeedProfile: Codable, Hashable, Identifiable {
    var id: String
    var displayName: String
    var bio: String
    var homeAirport: String?
    var avatar: FeedAvatarPhoto?
    var isPrivate: Bool
    /// Milliseconds since 1970.
    var createdAt: Double
    var stats: FeedProfileStats
    var viewer: FeedViewerRelation
    /// True when they have Contrail Premium and show its mark; nil otherwise, and from older servers.
    var premium: Bool? = nil

    var author: FeedAuthor { FeedAuthor(id: id, displayName: displayName, avatar: avatar, premium: premium) }
    var joined: Date { Date(timeIntervalSince1970: createdAt / 1000) }
}

/// One account in a followers, following or suggested list.
struct FeedPerson: Codable, Hashable, Identifiable {
    var id: String
    var displayName: String
    var avatar: FeedAvatarPhoto?
    /// The first line of their bio, cut to 80 characters.
    var bio: String
    var homeAirport: String?
    var followers: Int
    var posts: Int
    var followedByMe: Bool
    var isMe: Bool
    /// Suggested people only: "home", "airport", "route" or "popular", and the airport or route behind it.
    var reason: String?
    var reasonCode: String?

    var author: FeedAuthor { FeedAuthor(id: id, displayName: displayName, avatar: avatar) }
}

struct FeedPeoplePage: Decodable, Equatable {
    var accounts: [FeedPerson]
    var next: String?
    /// True when a private profile keeps this list to the people it follows.
    var hidden: Bool?
}

struct FeedSuggestions: Decodable, Equatable {
    var accounts: [FeedPerson]
}

struct FeedGridFlight: Codable, Hashable {
    var number: String
    var from: String
    var to: String
}

/// One tile of a profile's photo grid.
struct FeedGridPost: Codable, Hashable, Identifiable {
    var id: String
    var photo: FeedPhoto?
    var flight: FeedGridFlight?
    var likes: Int
    var comments: Int
    var status: String
    var createdAt: Double

    var isHeld: Bool { status == "held" }
}

struct FeedGridPage: Decodable, Equatable {
    var posts: [FeedGridPost]
    var next: String?
}

enum FeedPeopleKind: String, CaseIterable, Identifiable {
    case followers, following
    var id: String { rawValue }

    var title: String {
        switch self {
        case .followers: return String(localized: "Followers")
        case .following: return String(localized: "Following")
        }
    }
}

/// Why someone is suggested, best first.
enum FeedSuggestionReason: String {
    case home, airport, route, popular

    /// "Based at MAA", "Flies BOM–MAA". The code is the airport or route the server gave, shown as it came.
    func label(code: String?) -> String {
        let c = code ?? ""
        switch self {
        case .home: return c.isEmpty ? String(localized: "From your airport") : String(localized: "Based at \(c)")
        case .airport: return c.isEmpty ? String(localized: "Posts from your airport") : String(localized: "Posts from \(c)")
        case .route: return c.isEmpty ? String(localized: "Flies your routes") : String(localized: "Flies \(FeedProfileRules.routeLabel(c))")
        case .popular: return String(localized: "Popular on the feed")
        }
    }
}

/// A change to your own profile. Only the fields set are sent; `.clear` sends null, which clears that field.
struct FeedProfileEdit: Encodable, Equatable {
    enum Change<T: Equatable>: Equatable {
        case set(T)
        case clear
    }

    var displayName: String?
    var bio: String?
    var homeAirport: Change<String>?
    var avatarPhotoID: Change<String>?
    var isPrivate: Bool?

    var isEmpty: Bool { displayName == nil && bio == nil && homeAirport == nil && avatarPhotoID == nil && isPrivate == nil }

    private enum Keys: String, CodingKey {
        case displayName, bio, homeAirport, avatarPhotoId, isPrivate
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        if let displayName { try c.encode(displayName, forKey: .displayName) }
        if let bio { try c.encode(bio, forKey: .bio) }
        try Self.encode(homeAirport, key: .homeAirport, in: &c)
        try Self.encode(avatarPhotoID, key: .avatarPhotoId, in: &c)
        if let isPrivate { try c.encode(isPrivate, forKey: .isPrivate) }
    }

    private static func encode(_ change: Change<String>?, key: Keys, in c: inout KeyedEncodingContainer<Keys>) throws {
        guard let change else { return }
        switch change {
        case .set(let value): try c.encode(value, forKey: key)
        case .clear: try c.encodeNil(forKey: key)
        }
    }
}

// MARK: - Rules

/// The server's profile limits, checked on the device first so Save can say why it's off.
enum FeedProfileRules {
    static let maxBio = 160
    static let maxBioLines = 4
    /// Side of the square avatar photo that is uploaded, in pixels.
    static let avatarSide: CGFloat = 640

    /// A bio the server will take (tidied like a caption), or nil. Empty is fine: it clears the bio.
    static func cleanBio(_ raw: String) -> String? {
        let s = FeedRules.tidy(raw)
        guard s.count <= maxBio else { return nil }
        guard s.split(separator: "\n", omittingEmptySubsequences: false).count <= maxBioLines else { return nil }
        return s
    }

    /// An airport code as typed ("maa ") made into "MAA", nil for an empty field, or nil with `valid` false.
    static func cleanAirport(_ raw: String) -> (code: String?, valid: Bool) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.isEmpty { return (nil, true) }
        let ok = s.count == 3 && s.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
        return ok ? (s, true) : (nil, false)
    }

    /// "BOM-MAA" as "BOM–MAA" (an en dash between the codes).
    static func routeLabel(_ code: String) -> String {
        code.replacingOccurrences(of: "-", with: "\u{2013}")
    }

    /// The follower count to show after the reader follows or unfollows on this screen: the server's count, moved by
    /// one when the reader's own follow changed since it was read. Never below zero.
    static func followers(server: Int, wasFollowing: Bool, isFollowing: Bool) -> Int {
        if wasFollowing == isFollowing { return server }
        return max(0, server + (isFollowing ? 1 : -1))
    }

    /// The centred square to crop an avatar from a photo of this size, in the photo's pixels.
    static func avatarCrop(for size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let side = min(size.width, size.height)
        return CGRect(x: ((size.width - side) / 2).rounded(.down), y: ((size.height - side) / 2).rounded(.down), width: side, height: side)
    }

    /// The uploaded avatar's side: `avatarSide`, or the crop's own side when the photo is smaller (never enlarged).
    static func avatarUploadSide(crop: CGRect) -> CGFloat {
        max(1, min(avatarSide, crop.width).rounded(.down))
    }

    /// Grid tiles per row: three on a phone, more on a wide window, each at least `minTile` points.
    static func gridColumns(width: CGFloat, minTile: CGFloat = 110) -> Int {
        guard width > 0 else { return 3 }
        return min(6, max(3, Int(width / minTile)))
    }

    /// A count in a stat column: "1,204" up to 9,999, then "12K" style, in the reader's language.
    static func count(_ n: Int, locale: Locale = .current) -> String {
        if n < 10_000 { return n.formatted(.number.locale(locale)) }
        return n.formatted(.number.notation(.compactName).locale(locale))
    }
}

// MARK: - Errors

enum FeedProfileError: LocalizedError, Equatable {
    case notFound, badBio, badAirport, badAvatar, notAvailable

    var errorDescription: String? {
        switch self {
        case .notFound: return String(localized: "This profile isn't available.")
        case .badBio: return String(localized: "A bio can be up to 160 characters on 4 lines.")
        case .badAirport: return String(localized: "Enter a three-letter airport code, like MAA.")
        case .badAvatar: return String(localized: "That photo can't be used. Pick another.")
        case .notAvailable: return String(localized: "Your Contrail server doesn't have profiles yet. Update it to the latest version.")
        }
    }

    /// The server's profile error codes, or the feed's own mapping for anything else.
    static func from(status: Int, code: String?) -> Error {
        switch code ?? "" {
        case "profile_not_found": return FeedProfileError.notFound
        case "bad_bio": return FeedProfileError.badBio
        case "bad_airport": return FeedProfileError.badAirport
        case "bad_avatar": return FeedProfileError.badAvatar
        // An older server without profiles answers its catch-all "not_found".
        case "not_found" where status == 404: return FeedProfileError.notAvailable
        default: return FlightFeedError.from(status: status, code: code)
        }
    }
}

// MARK: - Requests

extension FlightFeedClient {
    func profileRequest(accountID: String) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        return request("GET", "/v1/social/profiles/\(accountID)")
    }

    func editProfileRequest(_ edit: FeedProfileEdit) -> URLRequest {
        request("PUT", "/v1/social/me/profile", json: Self.encode(edit))
    }

    func profilePostsRequest(accountID: String, before: String? = nil, limit: Int = 24) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        var q: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(min(48, max(1, limit))))]
        if let before { q.append(URLQueryItem(name: "before", value: before)) }
        return request("GET", "/v1/social/profiles/\(accountID)/posts", query: q)
    }

    func peopleRequest(_ kind: FeedPeopleKind, accountID: String, after: String? = nil, limit: Int = 30) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        var q: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(min(50, max(1, limit))))]
        if let after { q.append(URLQueryItem(name: "after", value: after)) }
        return request("GET", "/v1/social/profiles/\(accountID)/\(kind.rawValue)", query: q)
    }

    func suggestedPeopleRequest() -> URLRequest { request("GET", "/v1/social/profiles/suggested") }

    func singlePostRequest(postID: String) -> URLRequest? { postRequest("GET", postID: postID) }

    private struct ProfileErrorBody: Decodable { var error: String }

    /// Like `send`, with the profile error codes mapped to messages that fit a profile screen.
    func sendProfile<T: Decodable>(_ r: URLRequest?, as type: T.Type) async throws -> T {
        guard let r else { throw FeedProfileError.notFound }
        let data: Data, response: URLResponse
        do { (data, response) = try await HTTP.session.data(for: r) } catch { throw BackendError.unreachable }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw FeedProfileError.from(status: code, code: (try? JSONDecoder().decode(ProfileErrorBody.self, from: data))?.error)
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw BackendError.decoding }
    }
}
