import Foundation

// Linked devices: a browser, an Android phone or another iPhone joins the feed account this device has, with a code
// that works once and for five minutes (backend/src/links.ts). The new device makes its own feed key and the code adds
// that key to the account, so no key ever leaves a device. Rules and request building are pure and unit-tested in
// FeedLinksTests; the state is in App/FeedLinksModel.swift and the screen in Views/FeedLinksView.swift.

// MARK: - Wire types

struct FeedLinkCode: Decodable, Equatable {
    /// As people see it, "ABCD-2345".
    var code: String
    /// Milliseconds since 1970, by the server's clock.
    var expiresAt: Double
}

struct FeedLinkedDevice: Decodable, Equatable, Identifiable {
    var id: String
    /// What the device called itself, or the server's "First device" and "Linked device".
    var name: String
    /// "device" for the one that made the account, "linked" for one that joined with a code.
    var kind: String
    var createdAt: Double
    var current: Bool

    var added: Date { Date(timeIntervalSince1970: createdAt / 1000) }

    /// The name to show: the server's stand-ins for a missing one in the reader's language, anything else as it is.
    var title: String {
        switch name {
        case "First device": return String(localized: "First device")
        case "Linked device": return String(localized: "Linked device")
        default: return name
        }
    }
}

struct FeedLinkedDevices: Decodable, Equatable {
    var devices: [FeedLinkedDevice]
}

extension FeedIdentity {
    /// The key of the account this device used before it joined another one (FlightFeedStore.switchAccount).
    static let otherKeychainKey = "feed.otherDeviceKey"
}

// MARK: - Rules

enum FeedLinkRules {
    /// The server's alphabet: no 0, O, 1, I or L, which are easy to mix up.
    static let alphabet = Set("23456789ABCDEFGHJKMNPQRSTUVWXYZ")
    static let codeLength = 8
    /// How long the server keeps a code.
    static let lifetime: TimeInterval = 5 * 60

    /// A typed code without its spaces and dashes, in capitals, or nil when it can't be one.
    static func cleanCode(_ raw: String) -> String? {
        let dashes = Set("-\u{2010}\u{2011}\u{2012}\u{2013}\u{2014}\u{2212}")
        let wide = raw.precomposedStringWithCompatibilityMapping.uppercased()
        let s = wide.filter { !$0.isWhitespace && !dashes.contains($0) }
        guard s.count == codeLength, s.allSatisfy({ alphabet.contains($0) }) else { return nil }
        return s
    }

    /// The code letter by letter, so VoiceOver spells it instead of trying to say it as a word.
    static func spoken(_ code: String) -> String {
        code.filter { $0.isLetter || $0.isNumber }.map { String($0) }.joined(separator: ", ")
    }

    /// When a code just received stops working, by this device's clock. The server's time is used as long as it makes
    /// sense here; with a wrong clock on either side it's five minutes from now.
    static func deadline(expiresAt: Double, receivedAt now: Date = .now) -> Date {
        let left = Date(timeIntervalSince1970: expiresAt / 1000).timeIntervalSince(now)
        return now.addingTimeInterval(left > 0 && left <= lifetime ? left : lifetime)
    }

    static func secondsLeft(until deadline: Date, now: Date = .now) -> Int {
        max(0, Int(deadline.timeIntervalSince(now).rounded(.up)))
    }

    /// "4:59".
    static func countdown(_ seconds: Int) -> String {
        Duration.seconds(max(0, seconds)).formatted(.time(pattern: .minuteSecond))
    }

    /// Device ids from the server: 16 hex digits. Anything else never goes into a URL path.
    static func isValidDeviceID(_ s: String) -> Bool {
        s.count == 16 && s.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

// MARK: - Errors

enum FeedLinkError: LocalizedError, Equatable {
    case codeInvalid, alreadyHasAccount, tooManyDevices, deviceGone, notOnServer, itemsWaiting
    case rateLimited(until: Date)

    var errorDescription: String? {
        switch self {
        case .codeInvalid: return String(localized: "That code doesn't work. Check it, or get a new one on the other device: each code works once and only for 5 minutes.")
        case .alreadyHasAccount: return String(localized: "This device already has a feed account.")
        case .tooManyDevices: return String(localized: "This account is on 10 devices already. Sign one out first.")
        case .deviceGone: return String(localized: "That device was signed out already.")
        case .notOnServer: return String(localized: "Your Keepsky server can't link devices yet. Update it to the latest version.")
        case .itemsWaiting: return String(localized: "Some posts, comments or likes are still waiting to be sent from this account. Send or delete them first.")
        case .rateLimited(let until): return FeedRetryAfter.label(until: until)
        }
    }

    /// What a server answer means here: the link routes' own codes first, then the feed's usual ones.
    static func from(status: Int, code: String?, retryAfter: String? = nil, now: Date = .now) -> Error {
        switch (status, code ?? "") {
        case (429, _): return FeedLinkError.rateLimited(until: now.addingTimeInterval(FeedRetryAfter.seconds(header: retryAfter, now: now)))
        case (_, "link_code_invalid"): return FeedLinkError.codeInvalid
        case (_, "already_has_account"): return FeedLinkError.alreadyHasAccount
        case (_, "too_many_devices"): return FeedLinkError.tooManyDevices
        case (_, "device_not_found"): return FeedLinkError.deviceGone
        case (404, _): return FeedLinkError.notOnServer
        default:
            let mapped = FlightFeedError.from(status: status, code: code)
            if status >= 500, case .server = mapped { return BackendError.http(status, code) }
            return mapped
        }
    }

    /// The failure to show for anything these screens throw.
    static func failure(_ error: Error) -> FeedFailure {
        guard let e = error as? FeedLinkError else { return FeedFailure.classify(error) }
        if case .rateLimited(let until) = e { return .rateLimited(until: until) }
        return .permanent(e.localizedDescription)
    }
}

// MARK: - Requests

extension FlightFeedClient {
    func linkCodeRequest() -> URLRequest { request("POST", "/v1/social/links") }

    func linkedDevicesRequest() -> URLRequest { request("GET", "/v1/social/links") }

    /// Nil when what was typed can't be a code, so no try is used up on it.
    func claimLinkRequest(code raw: String, name: String) -> URLRequest? {
        guard let code = FeedLinkRules.cleanCode(raw) else { return nil }
        struct Body: Encodable { var code: String; var name: String }
        return request("POST", "/v1/social/links/claim", json: Self.encode(Body(code: code, name: String(name.prefix(40)))))
    }

    func signOutDeviceRequest(deviceID: String) -> URLRequest? {
        guard FeedLinkRules.isValidDeviceID(deviceID) else { return nil }
        return request("DELETE", "/v1/social/links/\(deviceID)")
    }

    private struct LinkErrorBody: Decodable { var error: String }

    /// Like `send`, with the link routes' errors. A wait after a 429 here stays here: it says nothing about reading or
    /// posting, so the feed's own clock (FeedRateLimitClock) isn't told.
    /// `failing` reads another route's errors (Friends.swift).
    func sendLink<T: Decodable>(_ r: URLRequest, as type: T.Type,
                                failing: (Int, String?, String?) -> Error = { FeedLinkError.from(status: $0, code: $1, retryAfter: $2) }) async throws -> T {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await HTTP.session.data(for: r)
        } catch let e as URLError where e.code == .timedOut {
            throw e
        } catch {
            throw BackendError.unreachable
        }
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let reason = (try? JSONDecoder().decode(LinkErrorBody.self, from: data))?.error
            throw failing(status, reason, http?.value(forHTTPHeaderField: "Retry-After"))
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw BackendError.decoding }
    }
}

// MARK: - Service

/// Linked devices from your own server or (screenshots, UI tests, previews) the made-up feed.
protocol FeedLinkService: Sendable {
    func makeLinkCode() async throws -> FeedLinkCode
    func linkedDevices() async throws -> [FeedLinkedDevice]
    func signOutDevice(_ id: String) async throws
    /// Joins the account another device made `code` for, under this client's own key.
    func claimLinkCode(_ code: String, name: String) async throws -> FeedAccount
}

extension RemoteFlightFeedService: FeedLinkService {
    private struct JoinedBody: Decodable { var account: FeedAccount }
    private struct SignedOut: Decodable { var signedOut: Bool }

    func makeLinkCode() async throws -> FeedLinkCode {
        try await client.sendLink(client.linkCodeRequest(), as: FeedLinkCode.self)
    }

    func linkedDevices() async throws -> [FeedLinkedDevice] {
        try await client.sendLink(client.linkedDevicesRequest(), as: FeedLinkedDevices.self).devices
    }

    func signOutDevice(_ id: String) async throws {
        guard let r = client.signOutDeviceRequest(deviceID: id) else { throw FeedLinkError.deviceGone }
        _ = try await client.sendLink(r, as: SignedOut.self)
    }

    func claimLinkCode(_ code: String, name: String) async throws -> FeedAccount {
        guard let r = client.claimLinkRequest(code: code, name: name) else { throw FeedLinkError.codeInvalid }
        return try await client.sendLink(r, as: JoinedBody.self).account
    }
}

/// The made-up feed: this device and a browser, a code that never changes, and any other code but "2222-2222" joins
/// the sample account.
extension LocalFlightFeedService: FeedLinkService {
    func makeLinkCode() async throws -> FeedLinkCode {
        guard me != nil else { throw FlightFeedError.needsAccount }
        return FeedLinkCode(code: "K7QM-3XVD", expiresAt: Date().addingTimeInterval(FeedLinkRules.lifetime).timeIntervalSince1970 * 1000)
    }

    func linkedDevices() async throws -> [FeedLinkedDevice] {
        guard me != nil else { throw FlightFeedError.needsAccount }
        return await LocalFeedDevices.shared.list
    }

    func signOutDevice(_ id: String) async throws {
        guard await LocalFeedDevices.shared.remove(id) else { throw FeedLinkError.deviceGone }
    }

    func claimLinkCode(_ code: String, name: String) async throws -> FeedAccount {
        guard me == nil else { throw FeedLinkError.alreadyHasAccount }
        guard let clean = FeedLinkRules.cleanCode(code), clean != "22222222" else { throw FeedLinkError.codeInvalid }
        let account = FlightFeedSamples.make().account
        me = account
        return account
    }
}

/// The made-up feed's devices. Kept apart from LocalFlightFeedService, whose stored state is its own.
actor LocalFeedDevices {
    static let shared = LocalFeedDevices()

    private(set) var list: [FeedLinkedDevice] = [
        FeedLinkedDevice(id: "00000000000000a1", name: "First device", kind: "device",
                         createdAt: Date().addingTimeInterval(-30 * 86400).timeIntervalSince1970 * 1000, current: true),
        FeedLinkedDevice(id: "00000000000000a2", name: "Chrome on Windows", kind: "linked",
                         createdAt: Date().addingTimeInterval(-2 * 86400).timeIntervalSince1970 * 1000, current: false),
    ]

    /// False when there is no such device, or it is this one.
    func remove(_ id: String) -> Bool {
        guard let i = list.firstIndex(where: { $0.id == id && !$0.current }) else { return false }
        list.remove(at: i)
        return true
    }
}
