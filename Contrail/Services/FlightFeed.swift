import Foundation
import CoreGraphics
import CryptoKit

// Flight feed: a public feed of flight photos with captions, likes and comments, tied to Contrail flights.
// It runs on the user's own Contrail server (backend/src/social.ts), only once its FEED_SECRET is set.
//
// Accounts: Sign in with Apple needs the paid Apple Developer Program, so each device makes its own random 256-bit
// feed key (Keychain) and sends it as "Authorization: Bearer <64 hex>". The server stores only SHA-256 of it. The
// feed key is not the sync key, so a public post is never linked to anyone's synced flights. Everything here is
// pure (models, rules, request building) and unit-tested in FlightFeedTests.

// MARK: - Wire types

struct FeedAuthor: Codable, Hashable, Identifiable {
    var id: String
    var displayName: String
    /// Their profile photo, sent with posts by newer servers; nil shows the coloured initial.
    var avatar: FeedAvatarPhoto?
    /// True when they have Contrail Premium and show its mark; nil otherwise, and from older servers.
    var premium: Bool? = nil
}

/// The flight a post is about: filled in from one of your flights, never your seat or booking code.
struct FeedFlightTag: Codable, Hashable {
    var number: String
    var airline: String?
    var from: String
    var to: String
    /// Local departure day, "2026-12-20".
    var date: String
    var aircraft: String?
    var registration: String?

    var routeKey: String { "\(from)-\(to)" }

    init(number: String, airline: String? = nil, from: String, to: String, date: String, aircraft: String? = nil, registration: String? = nil) {
        self.number = number
        self.airline = airline
        self.from = from
        self.to = to
        self.date = date
        self.aircraft = aircraft
        self.registration = registration
    }

    /// The tag for one of your flights. Nil when it has no usable route (a code-less airport).
    init?(flight f: Flight) {
        let from = f.departure.airport.iata.uppercased(), to = f.arrival.airport.iata.uppercased()
        guard from.count == 3, to.count == 3, from != to else { return nil }
        let number = FlightNumber.display(f.number)
        guard !number.isEmpty else { return nil }
        let model = f.aircraft?.model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let reg = f.aircraft?.registration?.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        self.init(number: number,
                  airline: f.airlineName.isEmpty ? nil : String(f.airlineName.prefix(60)),
                  from: from, to: to,
                  date: DateParse.localDay(f.departure.scheduled, tz: f.departure.airport.timeZone),
                  aircraft: (model?.isEmpty ?? true) ? nil : model.map { String($0.prefix(60)) },
                  registration: (reg?.count ?? 0) >= 2 ? reg.map { String($0.prefix(10)) } : nil)
    }

    /// "18 Dec 2026", or the raw value when it can't be read.
    func displayDate(locale: Locale = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: date) else { return date }
        let out = DateFormatter()
        out.locale = locale
        out.timeZone = TimeZone(identifier: "UTC")
        out.setLocalizedDateFormatFromTemplate("dMMMyyyy")
        return out.string(from: d)
    }
}

struct FeedPhoto: Codable, Hashable {
    /// The full photo. In local mode (screenshots, UI tests) "sample:<n>" or "local:<post id>".
    var url: String
    /// A smaller copy made by the optional background helper; nil until (or unless) it exists.
    var thumbURL: String?
    var width: Int
    var height: Int
    /// The photo's main colour ("#rrggbb"), shown while it loads; nil for photos from older apps.
    var tint: String? = nil

    /// Width over height, kept between a tall 4:5 and a wide 2:1 so one photo never fills the whole screen.
    var displayAspect: CGFloat {
        guard width > 0, height > 0 else { return 4.0 / 3.0 }
        return min(2, max(0.8, CGFloat(width) / CGFloat(height)))
    }

    /// The frame a post card gives the photo: square or wide 16:10, whichever is nearest the photo's own shape, so the
    /// feed keeps a steady rhythm. A tall photo is shown square, so the caption and like row stay on screen.
    var cardAspect: CGFloat {
        guard width > 0, height > 0 else { return 1 }
        return CGFloat(width) / CGFloat(height) < 1.25 ? 1 : 1.6
    }

    /// The URL to show in the feed: the thumbnail when there is one.
    var feedURL: String { thumbURL ?? url }
}

struct FeedPost: Codable, Hashable, Identifiable {
    var id: String
    var author: FeedAuthor
    var caption: String
    var flight: FeedFlightTag?
    var photo: FeedPhoto?
    var likes: Int
    var comments: Int
    var likedByMe: Bool
    var mine: Bool
    /// "visible", or "held" (your own post, hidden from others until it is reviewed).
    var status: String
    /// Milliseconds since 1970.
    var createdAt: Double

    var isHeld: Bool { status == "held" }
    var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
}

struct FeedPage: Decodable, Equatable {
    var posts: [FeedPost]
    var next: String?
}

struct FeedComment: Codable, Hashable, Identifiable {
    var id: String
    var author: FeedAuthor
    var text: String
    var status: String
    var createdAt: Double
    var mine: Bool
    var canDelete: Bool

    var created: Date { Date(timeIntervalSince1970: createdAt / 1000) }
}

struct FeedCommentPage: Decodable, Equatable {
    var comments: [FeedComment]
    var next: String?
}

struct FeedAccount: Codable, Equatable {
    var id: String
    var displayName: String
    var createdAt: Double
}

struct FeedUploadTicket: Decodable, Equatable {
    var photoId: String
    var uploadURL: String
    var expiresAt: Double
    /// Where the app's own thumbnail goes (FeedMediaUpload.swift); nil from servers that don't take one.
    var thumbUploadURL: String? = nil
}

struct FeedLikeResult: Decodable, Equatable {
    var liked: Bool
    var likes: Int
}

/// Which posts the feed shows.
enum FeedScope: String, CaseIterable, Identifiable {
    case forYou, everyone, following, myRoutes, mine
    var id: String { rawValue }

    var title: String {
        switch self {
        case .forYou: return String(localized: "For You")
        case .everyone: return String(localized: "Everyone")
        case .following: return String(localized: "Following")
        case .myRoutes: return String(localized: "Your routes")
        case .mine: return String(localized: "Yours")
        }
    }
}

enum FeedReportReason: String, CaseIterable, Identifiable {
    case spam, offensive, unsafe, other
    var id: String { rawValue }

    var title: String {
        switch self {
        case .spam: return String(localized: "Spam or a scam")
        case .offensive: return String(localized: "Offensive or hateful")
        case .unsafe: return String(localized: "Unsafe or private information")
        case .other: return String(localized: "Something else")
        }
    }
}

// MARK: - Identity

/// This device's feed key. Not the sync key: a public post is never linked to synced flights.
struct FeedIdentity: Equatable {
    static let keychainKey = "feed.deviceKey"

    let key: Data

    init?(key: Data) {
        guard key.count == 32 else { return nil }
        self.key = key
    }

    static func generate() -> FeedIdentity {
        FeedIdentity(key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })!
    }

    /// Bearer token: the key as 64 hex digits. The server keeps only its SHA-256.
    var authToken: String { key.hexString }

    /// What the server files the account under: SHA-256 of the key's 32 bytes (backend idForToken).
    var serverKeyID: String { Data(SHA256.hash(data: key)).hexString }

    var stored: String { key.base64EncodedString() }

    init?(stored: String) {
        guard let d = Data(base64Encoded: stored) else { return nil }
        self.init(key: d)
    }
}

// MARK: - Rules

/// The server's limits, checked on the device first so the Post button can say why it's off.
enum FeedRules {
    static let maxCaption = 500
    static let maxComment = 300
    static let maxName = 30
    static let minName = 2
    /// Long side of an uploaded photo, in pixels.
    static let photoLongSide: CGFloat = 1600
    static let jpegQuality: CGFloat = 0.72
    /// The server refuses bigger uploads.
    static let maxPhotoBytes = 1_500_000
    /// Routes sent for "Your routes" (the server takes up to 40).
    static let maxRoutes = 40

    /// Trimmed text with runs of spaces collapsed and at most two line breaks in a row.
    static func tidy(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: "\r\n", with: "\n")
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        while s.contains("\n\n\n") { s = s.replacingOccurrences(of: "\n\n\n", with: "\n\n") }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A display name the server will take, or nil.
    static func cleanName(_ raw: String) -> String? {
        let s = tidy(raw)
        guard !s.contains("\n"), s.count >= minName, s.count <= maxName else { return nil }
        return s
    }

    static func cleanCaption(_ raw: String) -> String? {
        let s = tidy(raw)
        return s.count <= maxCaption ? s : nil
    }

    static func cleanComment(_ raw: String) -> String? {
        let s = tidy(raw)
        return !s.isEmpty && s.count <= maxComment ? s : nil
    }

    /// A post needs a photo or some words.
    static func canPost(caption: String, hasPhoto: Bool) -> Bool {
        guard let c = cleanCaption(caption) else { return false }
        return hasPhoto || !c.isEmpty
    }

    /// The pixel size to upload a photo at: long side at most `photoLongSide`, never enlarged, whole pixels.
    static func uploadSize(for size: CGSize, longSide: CGFloat = photoLongSide) -> CGSize {
        guard size.width > 0, size.height > 0 else { return .zero }
        let scale = min(1, longSide / max(size.width, size.height))
        return CGSize(width: max(1, (size.width * scale).rounded()), height: max(1, (size.height * scale).rounded()))
    }

    /// Routes of your own flights for "Your routes": newest flights first, each route once, at most `maxRoutes`.
    static func routes(of flights: [Flight]) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for f in flights.filter({ !$0.isFriend }).sorted(by: { $0.departure.scheduled > $1.departure.scheduled }) {
            let a = f.departure.airport.iata.uppercased(), b = f.arrival.airport.iata.uppercased()
            guard a.count == 3, b.count == 3, a != b else { continue }
            // Either direction is the same route to the server.
            let key = a < b ? "\(a)-\(b)" : "\(b)-\(a)"
            if seen.insert(key).inserted { out.append(key) }
            if out.count == maxRoutes { break }
        }
        return out
    }

    /// Your flights to post from: flown or flying in the last year and the next day, newest first, at most 30.
    static func postableFlights(_ flights: [Flight], now: Date = .now) -> [Flight] {
        flights
            .filter { !$0.isFriend && $0.departure.scheduled < now.addingTimeInterval(86400) && $0.departure.scheduled > now.addingTimeInterval(-366 * 86400) }
            .filter { FeedFlightTag(flight: $0) != nil }
            .sorted { $0.departure.scheduled > $1.departure.scheduled }
            .prefix(30)
            .map { $0 }
    }

    /// Ids from the server: 22 characters of base64url. Anything else never goes into a URL path.
    static func isValidID(_ s: String) -> Bool {
        s.count == 22 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Initial for the round avatar: the first letter or digit of the name.
    static func initial(of name: String) -> String {
        name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "?"
    }

    /// One of six avatar hues, the same for a person on every device.
    static func avatarHue(for accountID: String) -> Int {
        Int(accountID.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value } % 6)
    }
}

// MARK: - Errors

enum FlightFeedError: LocalizedError, Equatable {
    case noServer, featureOff, needsAccount, nameNotAllowed, textNotAllowed, linksNotAllowed, rateLimited, notFound, suspended
    case photoTooLarge, photoUnreadable, photoShape, server(String)

    var errorDescription: String? {
        switch self {
        case .noServer: return String(localized: "The flight feed runs on your own Contrail server. Add its address in Settings › Sync and email import.")
        case .featureOff: return String(localized: "Your Contrail server hasn't turned the flight feed on yet. Its README says how (one secret and one migration).")
        case .needsAccount: return String(localized: "Pick a display name first.")
        case .nameNotAllowed: return String(localized: "That name can't be used. Try another.")
        case .textNotAllowed: return String(localized: "That text can't be posted.")
        case .linksNotAllowed: return String(localized: "Web addresses can't be posted, to keep spam out.")
        case .rateLimited: return String(localized: "That's a lot at once. Try again in a little while.")
        case .notFound: return String(localized: "That post isn't there any more.")
        case .suspended: return String(localized: "This feed account is suspended.")
        case .photoTooLarge: return String(localized: "That photo is too large to post.")
        case .photoUnreadable: return String(localized: "That photo couldn't be read.")
        case .photoShape: return String(localized: "That photo is too long and narrow for the feed. Crop it first, then try again.")
        case .server(let message): return message
        }
    }

    /// Maps the server's error code ({"error": "..."}) to what the person can do about it.
    static func from(status: Int, code: String?) -> FlightFeedError {
        switch (status, code ?? "") {
        case (_, "no_account"): return .needsAccount
        case (_, "account_suspended"): return .suspended
        case (_, "bad_name"), (_, "name_not_allowed"): return .nameNotAllowed
        case (_, "text_not_allowed"), (_, "bad_text"): return .textNotAllowed
        case (_, "links_not_allowed"): return .linksNotAllowed
        case (_, "social_disabled"): return .featureOff
        case (_, "too_large"), (_, "bad_size"): return .photoTooLarge
        case (_, "not_an_image"), (_, "bad_type"), (_, "dimensions_mismatch"): return .photoUnreadable
        case (_, "odd_shape"): return .photoShape
        case (429, _): return .rateLimited
        case (404, _): return .notFound
        default: return .server(BackendError.http(status, code).localizedDescription)
        }
    }
}

// MARK: - Client

/// Builds every feed request as a pure function (tested in FlightFeedTests) and sends it with URLSession.
struct FlightFeedClient {
    let baseURL: URL
    let identity: FeedIdentity

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], json body: Data? = nil) -> URLRequest {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.path = c.path + path
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 20
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Contrail-iOS/1.0", forHTTPHeaderField: "User-Agent")
        r.setValue("Bearer \(identity.authToken)", forHTTPHeaderField: "Authorization")
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    static func encode<T: Encodable>(_ value: T) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(value)) ?? Data("{}".utf8)
    }

    func meRequest() -> URLRequest { request("GET", "/v1/social/me") }
    func putMeRequest(displayName: String) -> URLRequest {
        struct Body: Encodable { var displayName: String }
        return request("PUT", "/v1/social/me", json: Self.encode(Body(displayName: displayName)))
    }
    func deleteMeRequest() -> URLRequest { request("DELETE", "/v1/social/me") }

    func postsRequest(scope: FeedScope, routes: [String] = [], before: String? = nil, limit: Int = 20) -> URLRequest {
        var q: [URLQueryItem] = []
        switch scope {
        case .forYou: q.append(URLQueryItem(name: "scope", value: "foryou"))
        case .everyone, .myRoutes: q.append(URLQueryItem(name: "scope", value: "all"))
        case .following: q.append(URLQueryItem(name: "scope", value: "following"))
        case .mine: q.append(URLQueryItem(name: "scope", value: "mine"))
        }
        if scope == .myRoutes { q.append(URLQueryItem(name: "routes", value: routes.prefix(FeedRules.maxRoutes).joined(separator: ","))) }
        if let before { q.append(URLQueryItem(name: "before", value: before)) }
        q.append(URLQueryItem(name: "limit", value: String(min(50, max(1, limit)))))
        return request("GET", "/v1/social/posts", query: q)
    }

    func createPostRequest(caption: String, photoID: String?, flight: FeedFlightTag?) -> URLRequest {
        struct Body: Encodable {
            var caption: String
            var photoId: String?
            var flight: FeedFlightTag?
        }
        return request("POST", "/v1/social/posts", json: Self.encode(Body(caption: caption, photoId: photoID, flight: flight)))
    }

    /// Nil for an id that didn't come from the server, so nothing odd ever reaches a URL path.
    func postRequest(_ method: String, postID: String, suffix: String = "", json: Data? = nil) -> URLRequest? {
        guard FeedRules.isValidID(postID) else { return nil }
        return request(method, "/v1/social/posts/\(postID)\(suffix)", json: json)
    }

    func deletePostRequest(postID: String) -> URLRequest? { postRequest("DELETE", postID: postID) }
    func likeRequest(postID: String, liked: Bool) -> URLRequest? { postRequest(liked ? "PUT" : "DELETE", postID: postID, suffix: "/like") }
    func commentsRequest(postID: String) -> URLRequest? { postRequest("GET", postID: postID, suffix: "/comments") }
    func addCommentRequest(postID: String, text: String) -> URLRequest? {
        struct Body: Encodable { var text: String }
        return postRequest("POST", postID: postID, suffix: "/comments", json: Self.encode(Body(text: text)))
    }
    func deleteCommentRequest(commentID: String) -> URLRequest? {
        guard FeedRules.isValidID(commentID) else { return nil }
        return request("DELETE", "/v1/social/comments/\(commentID)")
    }

    func reportRequest(kind: String, id: String, reason: FeedReportReason) -> URLRequest? {
        guard kind == "post" || kind == "comment", FeedRules.isValidID(id) else { return nil }
        struct Body: Encodable { var kind: String; var id: String; var reason: String }
        return request("POST", "/v1/social/reports", json: Self.encode(Body(kind: kind, id: id, reason: reason.rawValue)))
    }

    /// A report on a person (their photo, name or bio) goes through the same reports route as posts and comments.
    func reportAccountRequest(accountID: String, reason: FeedReportReason) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        struct Body: Encodable { var kind: String; var id: String; var reason: String }
        return request("POST", "/v1/social/reports", json: Self.encode(Body(kind: "account", id: accountID, reason: reason.rawValue)))
    }

    func followRequest(accountID: String, on: Bool) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        return request(on ? "PUT" : "DELETE", "/v1/social/follows/\(accountID)")
    }
    func blockRequest(accountID: String, on: Bool) -> URLRequest? {
        guard FeedRules.isValidID(accountID) else { return nil }
        return request(on ? "PUT" : "DELETE", "/v1/social/blocks/\(accountID)")
    }
    func followsRequest() -> URLRequest { request("GET", "/v1/social/follows") }
    func blocksRequest() -> URLRequest { request("GET", "/v1/social/blocks") }

    func uploadTicketRequest(bytes: Int, width: Int, height: Int) -> URLRequest {
        struct Body: Encodable { var type: String; var bytes: Int; var width: Int; var height: Int }
        return request("POST", "/v1/social/uploads", json: Self.encode(Body(type: "image/jpeg", bytes: bytes, width: width, height: height)))
    }

    /// The PUT of the photo's bytes to the signed URL the server gave. Nil unless that URL is on this same server
    /// (https, same host) under /v1/social/uploads/, so a tampered answer can't send the photo elsewhere.
    func uploadRequest(ticket: FeedUploadTicket, jpeg: Data) -> URLRequest? {
        guard let url = URL(string: ticket.uploadURL), url.scheme?.lowercased() == "https",
              url.host?.lowercased() == baseURL.host?.lowercased(), url.port == baseURL.port,
              url.path.hasPrefix(baseURL.path + "/v1/social/uploads/") else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "PUT"
        r.timeoutInterval = 60
        r.httpBody = jpeg
        r.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Bearer \(identity.authToken)", forHTTPHeaderField: "Authorization")
        return r
    }

    /// Photos load from the server's own signed URLs only (https, same host, under /ph/).
    func isOwnPhotoURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw), url.scheme?.lowercased() == "https", url.host?.lowercased() == baseURL.host?.lowercased() else { return false }
        return url.path.hasPrefix(baseURL.path + "/ph/")
    }

    // MARK: Sending

    private struct ErrorBody: Decodable { var error: String }

    func send<T: Decodable>(_ r: URLRequest?, as type: T.Type) async throws -> T {
        guard let r else { throw FlightFeedError.notFound }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await HTTP.session.data(for: r)
        } catch let e as URLError where e.code == .timedOut {
            throw e
        } catch {
            throw BackendError.unreachable
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            if code == 429 { FeedRateLimitClock.shared.record(header: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After"), request: r) }
            let reason = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
            let mapped = FlightFeedError.from(status: code, code: reason)
            // A 5xx with no reason the app knows stays an HTTP error, so the feed can say the server is having trouble.
            if code >= 500, case .server = mapped { throw BackendError.http(code, reason) }
            throw mapped
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw BackendError.decoding }
    }
}
