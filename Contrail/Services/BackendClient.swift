import Foundation
import CryptoKit

// Client for the optional Contrail backend (a Cloudflare Worker the user deploys themselves, see backend/README.md).
// Nothing here runs unless a server address is set in Settings › Sync and email import.
//
// Keys: one random 256-bit sync key, kept in the Keychain and shared between your devices by QR code or copy and
// paste. Everything else is derived from it with HKDF-SHA256 (salt "contrail-sync-v1"):
//   "auth"  → the bearer token the server sees (it stores only SHA-256 of it)
//   "enc"   → the AES-256-GCM key that seals the synced flights and settings, so the server only holds ciphertext
//   "inbox" → an X25519 key pair; the server seals emailed flights to its public half
//   "mail"  → the short code in your import address, trips+<code>@your-domain
// backend/test/crypto.test.ts checks the same fixed vectors as BackendClientTests, so both sides stay in step.

// MARK: - Sync identity

struct SyncIdentity: Equatable {
    static let salt = Data("contrail-sync-v1".utf8)
    static let prefix = "CS1-"

    /// The 32-byte sync key.
    let key: Data

    init?(key: Data) {
        guard key.count == 32 else { return nil }
        self.key = key
    }

    /// A fresh random key.
    static func generate() -> SyncIdentity {
        let k = SymmetricKey(size: .bits256)
        return SyncIdentity(key: k.withUnsafeBytes { Data($0) })!
    }

    private func derive(_ info: String, bytes: Int = 32) -> Data {
        let k = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: Self.salt, info: Data(info.utf8), outputByteCount: bytes)
        return k.withUnsafeBytes { Data($0) }
    }

    /// Bearer token sent to the server, 64 hex digits.
    var authToken: String { derive("auth").hexString }

    /// What the server stores everything under: SHA-256 of the token's bytes.
    var serverID: String { Data(SHA256.hash(data: derive("auth"))).hexString }

    var encryptionKey: SymmetricKey { SymmetricKey(data: derive("enc")) }

    var inboxPrivateKey: Curve25519.KeyAgreement.PrivateKey {
        // Any 32 bytes are a valid X25519 private key; CryptoKit clamps them.
        (try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: derive("inbox"))) ?? Curve25519.KeyAgreement.PrivateKey()
    }

    var inboxPublicKeyBase64: String { inboxPrivateKey.publicKey.rawRepresentation.base64EncodedString() }

    /// 12 base32 letters for the import address. Email addresses are case-insensitive, so lowercase only.
    var mailCode: String { String(Base32.encode(derive("mail", bytes: 8)).prefix(12)) }

    /// "CS1-" and base64url of the key plus a 2-byte checksum, so a mistyped or truncated paste is caught.
    var exportString: String {
        let check = Data(SHA256.hash(data: key)).prefix(2)
        return Self.prefix + (key + check).base64URLString
    }

    /// Reads a key from a paste or a QR code. Spaces and line breaks are ignored.
    init?(exported raw: String) {
        let s = raw.filter { !$0.isWhitespace }
        guard s.uppercased().hasPrefix(Self.prefix), let data = Data(base64URL: String(s.dropFirst(Self.prefix.count))), data.count == 34 else { return nil }
        let k = data.prefix(32)
        guard Data(SHA256.hash(data: k)).prefix(2) == data.suffix(2) else { return nil }
        self.init(key: Data(k))
    }
}

enum Base32 {
    private static let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")

    /// RFC 4648 base32, lowercase, without padding.
    static func encode(_ data: Data) -> String {
        var out = "", bits = 0, value = 0
        for b in data {
            value = (value << 8) | Int(b)
            bits += 8
            while bits >= 5 {
                out.append(alphabet[(value >> (bits - 5)) & 31])
                bits -= 5
            }
            value &= (1 << bits) - 1
        }
        if bits > 0 { out.append(alphabet[(value << (5 - bits)) & 31]) }
        return out
    }
}

extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }

    var base64URLString: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URL s: String) {
        guard s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        self.init(base64Encoded: b)
    }
}

// MARK: - Encryption

enum SyncCrypto {
    static let documentAAD = Data("contrail-sync-v1".utf8)
    static let inboxInfo = Data("contrail-inbox-v1".utf8)

    /// Seals a sync document: AES-256-GCM, base64 of nonce + ciphertext + tag. `nonce` is only fixed in tests.
    static func seal(_ plain: Data, identity: SyncIdentity, nonce: AES.GCM.Nonce? = nil) throws -> String {
        let box = try AES.GCM.seal(plain, using: identity.encryptionKey, nonce: nonce, authenticating: documentAAD)
        guard let combined = box.combined else { throw BackendError.crypto }
        return combined.base64EncodedString()
    }

    static func open(_ blob: String, identity: SyncIdentity) throws -> Data {
        guard let data = Data(base64Encoded: blob) else { throw BackendError.crypto }
        let box = try AES.GCM.SealedBox(combined: data)
        return try AES.GCM.open(box, using: identity.encryptionKey, authenticating: documentAAD)
    }

    /// Opens an email-import item the server sealed to this device's X25519 key.
    static func openInbox(_ box: SealedInboxBox, identity: SyncIdentity) throws -> Data {
        guard box.v == 1, let epkData = Data(base64Encoded: box.epk), let ct = Data(base64Encoded: box.ct) else { throw BackendError.crypto }
        let priv = identity.inboxPrivateKey
        let epk = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: epkData)
        let shared = try priv.sharedSecretFromKeyAgreement(with: epk)
        let salt = epkData + priv.publicKey.rawRepresentation
        let key = shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: inboxInfo, outputByteCount: 32)
        return try AES.GCM.open(try AES.GCM.SealedBox(combined: ct), using: key)
    }
}

// MARK: - Wire types

struct BackendInfo: Decodable, Equatable {
    struct Features: Decodable, Equatable {
        var sync: Bool
        var watch: Bool
        var watchNeedsKey: Bool
        var email: Bool
        /// Live pages (/s/<id>). Missing on servers deployed before live pages.
        var share: Bool?
        /// The flight feed (FEED_SECRET set). Missing on servers deployed before it.
        var social: Bool?
        /// Contrail Premium: "off", "test" or "live". Missing on servers without Premium.
        var plans: String?
        /// The payment providers set up on the server ("apple", "razorpay" ...). Missing on servers without Premium.
        var payments: [String]?
    }
    struct Email: Decodable, Equatable {
        var local: String
        var domain: String
    }
    var api: Int
    var features: Features
    var email: Email?
}

struct SyncState: Decodable, Equatable {
    var version: Int
    var updatedAt: Double?
    var blob: String?
}

struct SyncPutResult: Decodable, Equatable {
    var version: Int
    var updatedAt: Double
}

struct FeedResponse: Decodable, Equatable {
    struct Sync: Decodable, Equatable {
        var version: Int
        var updatedAt: Double
    }
    struct Status: Decodable, Equatable {
        var key: String
        /// Milliseconds since 1970.
        var fetchedAt: Double
        var changedAt: Double?
        /// The provider's JSON answer, as text.
        var data: String
    }
    var now: Double
    var sync: Sync?
    var inbox: Int
    var statuses: [Status]
}

struct SealedInboxBox: Codable, Equatable {
    var v: Int
    var epk: String
    var ct: String
}

struct InboxResponse: Decodable, Equatable {
    struct Item: Decodable, Equatable {
        var id: String
        var receivedAt: Double
        var box: SealedInboxBox
    }
    var items: [Item]
}

struct InboxAddress: Decodable, Equatable {
    var address: String
}

struct WatchItem: Codable, Equatable {
    var key: String
    var dep: Int
    var arr: Int
}

/// A flight the server found in a forwarded email. Dates and times are the airport's local wall clock.
struct EmailCandidate: Codable, Equatable {
    var number: String
    var date: String?
    var time: String?
    var arrivalTime: String?
    var from: String?
    var to: String?
    var seat: String?
    var bookingCode: String?

    /// The import-sheet candidate, with local times turned into instants in each airport's time zone.
    func importCandidate(db: AirportDatabase = .shared) -> ImportCandidate? {
        guard FlightNumber.parse(number) != nil else { return nil }
        let a = from.flatMap { db.airport($0) }, b = to.flatMap { db.airport($0) }
        let tz = a?.timeZone ?? .current
        let day = date.flatMap { Self.instant(day: $0, time: nil, tz: tz) }
        let dep = date.flatMap { d in time.flatMap { Self.instant(day: d, time: $0, tz: tz) } }
        var arr: Date?
        if let d = date, let t = arrivalTime, let b, let dep, var x = Self.instant(day: d, time: t, tz: b.timeZone) {
            // An arrival clock time before departure is on the next day; more than a day later is a misread.
            while x <= dep { x = x.addingTimeInterval(86400) }
            arr = x.timeIntervalSince(dep) <= 24 * 3600 ? x : nil
        }
        return ImportCandidate(number: FlightNumber.display(number), date: day, from: a, to: b, departureTime: dep ?? day,
                               arrivalTime: arr, seat: seat, bookingCode: bookingCode, source: String(localized: "Email import"))
    }

    static func instant(day: String, time: String?, tz: TimeZone) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = time == nil ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        return f.date(from: time.map { "\(day) \($0)" } ?? day)
    }
}

struct EmailPayload: Decodable {
    var v: Int
    var receivedAt: Double?
    var candidates: [EmailCandidate]
}

// MARK: - Errors

enum BackendError: LocalizedError, Equatable {
    case badURL, crypto, decoding, conflict(SyncState), http(Int, String?), unreachable

    var errorDescription: String? {
        switch self {
        case .badURL: return String(localized: "Enter the https address of your Contrail server.")
        case .crypto: return String(localized: "Couldn't decrypt the synced data. Check that every device uses the same sync key.")
        case .decoding: return String(localized: "The server's answer couldn't be read. Is this a Contrail server?")
        case .conflict: return String(localized: "Another device saved at the same time. Try again.")
        case .http(let code, let what):
            if code == 429 { return String(localized: "The server is busy. Try again in a minute.") }
            let reason = what ?? "error"
            return String(localized: "The server answered \(code) (\(reason)).")
        case .unreachable: return String(localized: "Couldn't reach the server.")
        }
    }
}

/// The server's error answer: {"error": "rate_limited"}.
private struct BackendErrorBody: Decodable {
    var error: String
}

// MARK: - Client

/// Builds every request as a pure function (tested in BackendClientTests) and sends it with URLSession.
struct BackendClient {
    let baseURL: URL
    let identity: SyncIdentity?

    /// Accepts "https://host[/path]" only, without credentials, query or fragment. Trailing slashes are dropped.
    static func normalizedBaseURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let c = URLComponents(string: s), c.scheme?.lowercased() == "https", let host = c.host, host.contains("."),
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        return c.url
    }

    func request(_ method: String, _ path: String, query: [URLQueryItem] = [], json body: Data? = nil, authorized: Bool = true) -> URLRequest {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.path = c.path + path
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = method
        r.timeoutInterval = 20
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Contrail-iOS/1.0", forHTTPHeaderField: "User-Agent")
        if authorized, let identity { r.setValue("Bearer \(identity.authToken)", forHTTPHeaderField: "Authorization") }
        if let body {
            r.httpBody = body
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return r
    }

    private static func encode<T: Encodable>(_ value: T) -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(value)) ?? Data("{}".utf8)
    }

    func infoRequest() -> URLRequest { request("GET", "/v1/info", authorized: false) }
    func getSyncRequest() -> URLRequest { request("GET", "/v1/sync") }
    func putSyncRequest(baseVersion: Int, blob: String) -> URLRequest {
        struct Body: Encodable { var baseVersion: Int; var blob: String }
        return request("PUT", "/v1/sync", json: Self.encode(Body(baseVersion: baseVersion, blob: blob)))
    }
    func deleteDataRequest() -> URLRequest { request("DELETE", "/v1/data") }
    func putWatchRequest(_ items: [WatchItem]) -> URLRequest {
        struct Body: Encodable { var flights: [WatchItem] }
        return request("PUT", "/v1/watch", json: Self.encode(Body(flights: items)))
    }
    func putProviderKeyRequest(_ key: String) -> URLRequest {
        struct Body: Encodable { var key: String }
        return request("PUT", "/v1/provider-key", json: Self.encode(Body(key: key)))
    }
    func deleteProviderKeyRequest() -> URLRequest { request("DELETE", "/v1/provider-key") }
    func feedRequest(since: Double) -> URLRequest {
        request("GET", "/v1/feed", query: [URLQueryItem(name: "since", value: String(Int64(max(0, since))))])
    }
    func putInboxRequest() -> URLRequest? {
        guard let identity else { return nil }
        struct Body: Encodable { var code: String; var publicKey: String }
        return request("PUT", "/v1/inbox", json: Self.encode(Body(code: identity.mailCode, publicKey: identity.inboxPublicKeyBase64)))
    }
    func getInboxRequest() -> URLRequest { request("GET", "/v1/inbox") }
    func ackInboxRequest(_ ids: [String]) -> URLRequest {
        struct Body: Encodable { var ids: [String] }
        return request("POST", "/v1/inbox/ack", json: Self.encode(Body(ids: ids)))
    }

    // MARK: Sending

    func send<T: Decodable>(_ r: URLRequest, as type: T.Type) async throws -> T {
        let data: Data, response: URLResponse
        do { (data, response) = try await HTTP.session.data(for: r) } catch { throw BackendError.unreachable }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 409, let state = try? JSONDecoder().decode(SyncState.self, from: data) { throw BackendError.conflict(state) }
        guard (200..<300).contains(code) else {
            throw BackendError.http(code, (try? JSONDecoder().decode(BackendErrorBody.self, from: data))?.error)
        }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw BackendError.decoding }
    }

    // MARK: Flight checks

    /// "UA841|2025-01-15": the operating number when the flight is a codeshare, and the local departure day.
    static func watchKey(for f: Flight) -> String {
        "\(FlightNumber.compact(f.operatingNumber ?? f.number))|\(DateParse.localDay(f.departure.scheduled, tz: f.departure.airport.timeZone))"
    }

    /// Live flights still to come or in the air, soonest first, at most 30 (the server's limit).
    static func watchItems(for flights: [Flight], now: Date = .now) -> [WatchItem] {
        var seen = Set<String>()
        return flights
            .filter { $0.source == .live && $0.arrival.best > now.addingTimeInterval(-2 * 3600) && $0.departure.scheduled < now.addingTimeInterval(365 * 86400) }
            .sorted { $0.departure.scheduled < $1.departure.scheduled }
            .compactMap { f -> WatchItem? in
                let key = watchKey(for: f)
                guard FlightNumber.parse(f.operatingNumber ?? f.number) != nil, seen.insert(key).inserted else { return nil }
                let dep = Int(f.departure.scheduled.timeIntervalSince1970)
                let arr = max(dep + 60, Int(f.arrival.scheduled.timeIntervalSince1970))
                return WatchItem(key: key, dep: dep, arr: arr)
            }
            .prefix(30)
            .map { $0 }
    }

    /// The leg in the server's cached AeroDataBox answer that is this flight: same origin, then closest departure.
    static func pick(statusJSON: String, for flight: Flight, fetchedAt: Date) -> Flight? {
        guard let data = statusJSON.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items = (json as? [JSONDict]) ?? ((json as? JSONDict).map { [$0] } ?? [])
        let legs = items.compactMap(AeroDataBoxProvider.parseFlight)
        func score(_ a: Flight) -> Double {
            var s = abs(a.departure.scheduled.timeIntervalSince(flight.departure.scheduled))
            if a.departure.airport.code != flight.departure.airport.code { s += 1e8 }
            if a.arrival.airport.code != flight.arrival.airport.code { s += 1e6 }
            return s
        }
        guard var best = legs.min(by: { score($0) < score($1) }), score(best) < 1e6 else { return nil }
        best.number = flight.number
        best.operatingNumber = flight.operatingNumber
        best.isCodeshared = flight.isCodeshared ?? best.isCodeshared
        best.operatingVerified = flight.operatingVerified
        best.marketingNumbers = flight.marketingNumbers
        best.lastUpdated = fetchedAt
        Provenance.stampProvided(&best, source: "AeroDataBox (sync server)", at: fetchedAt)
        return best
    }
}
