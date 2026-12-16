import Foundation
import CryptoKit

// Read-only client for the user's own Contrail sync server (backend/README.md). The Mac reads the flight list the
// iPhone and iPad keep there and the statuses the server's flight checks fetched; it never writes the shared document,
// so it can't undo an edit made on a phone.
//
// The key derivation and AES-GCM sealing are the iPhone's (SyncIdentity and SyncCrypto in
// Contrail/Services/BackendClient.swift): HKDF-SHA256 with salt "contrail-sync-v1", info "auth" for the bearer token
// and "enc" for the document key, additional data "contrail-sync-v1". ContrailMacTests checks the same fixed vectors
// as BackendClientTests and backend/test/crypto.test.ts, so the three can't drift apart unnoticed.

/// The 32-byte sync key the user pastes from another device ("CS1-…").
struct MacSyncKey: Equatable {
    static let salt = Data("contrail-sync-v1".utf8)
    static let documentAAD = Data("contrail-sync-v1".utf8)
    static let prefix = "CS1-"

    let key: Data

    init?(key: Data) {
        guard key.count == 32 else { return nil }
        self.key = key
    }

    /// Reads "CS1-" plus base64url of the key and a 2-byte SHA-256 checksum. Spaces and line breaks are ignored.
    init?(exported raw: String) {
        let s = raw.filter { !$0.isWhitespace }
        guard s.uppercased().hasPrefix(Self.prefix),
              let data = MacEncoding.base64URLDecode(String(s.dropFirst(Self.prefix.count))), data.count == 34 else { return nil }
        let k = data.prefix(32)
        guard Data(SHA256.hash(data: k)).prefix(2) == data.suffix(2) else { return nil }
        self.init(key: Data(k))
    }

    var exportString: String {
        let check = Data(SHA256.hash(data: key)).prefix(2)
        return Self.prefix + MacEncoding.base64URLEncode(key + check)
    }

    private func derive(_ info: String) -> Data {
        let k = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: Self.salt, info: Data(info.utf8), outputByteCount: 32)
        return k.withUnsafeBytes { Data($0) }
    }

    /// Bearer token the server sees, 64 hex digits.
    var authToken: String { MacEncoding.hex(derive("auth")) }

    var encryptionKey: SymmetricKey { SymmetricKey(data: derive("enc")) }

    /// Opens the synced document: base64 of nonce + ciphertext + tag.
    func open(_ blob: String) throws -> Data {
        guard let data = Data(base64Encoded: blob) else { throw MacSyncError.crypto }
        do {
            let box = try AES.GCM.SealedBox(combined: data)
            return try AES.GCM.open(box, using: encryptionKey, authenticating: Self.documentAAD)
        } catch {
            throw MacSyncError.crypto
        }
    }
}

enum MacEncoding {
    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }

    static func base64URLEncode(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64URLDecode(_ s: String) -> Data? {
        guard s.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return nil }
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}

enum MacSyncError: LocalizedError, Equatable {
    case badURL, crypto, decoding, http(Int), unreachable

    var errorDescription: String? {
        switch self {
        case .badURL: return String(localized: "Enter the https address of your Contrail server.")
        case .crypto: return String(localized: "Couldn't decrypt the synced data. Check that every device uses the same sync key.")
        case .decoding: return String(localized: "The server's answer couldn't be read. Is this a Contrail server?")
        case .http(let code):
            if code == 429 { return String(localized: "The server is busy. Try again in a minute.") }
            return String(localized: "The server answered \(code) (\("error")).")
        case .unreachable: return String(localized: "Couldn't reach the server.")
        }
    }
}

/// The synced document as the iPhone writes it (SyncDocument in Contrail/Services/SyncMerge.swift), read leniently:
/// a deleted entry or a flight written by a newer app version is skipped, not fatal.
struct MacSyncDocument: Decodable, Equatable {
    struct Entry: Decodable, Equatable {
        var id: UUID
        var deleted: Bool
        var flight: Flight?

        enum CodingKeys: String, CodingKey { case id, deleted, flight }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(UUID.self, forKey: .id)
            deleted = (try? c.decodeIfPresent(Bool.self, forKey: .deleted)) ?? false
            flight = try? c.decodeIfPresent(Flight.self, forKey: .flight)
        }
    }

    var entries: [Entry]

    enum CodingKeys: String, CodingKey { case entries }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = (try? c.decodeIfPresent([Entry].self, forKey: .entries)) ?? []
    }

    /// The flights still in the list, in the document's order.
    var flights: [Flight] { entries.compactMap { $0.deleted ? nil : $0.flight } }

    static func decode(_ data: Data) throws -> MacSyncDocument {
        do { return try SharedStore.decoder.decode(MacSyncDocument.self, from: data) } catch { throw MacSyncError.decoding }
    }
}

struct MacSyncState: Decodable, Equatable {
    var version: Int
    var blob: String?
}

struct MacFeed: Decodable, Equatable {
    struct Sync: Decodable, Equatable {
        var version: Int
    }
    struct Status: Decodable, Equatable {
        var key: String
        /// Milliseconds since 1970.
        var fetchedAt: Double
        /// The provider's JSON answer, as text.
        var data: String
    }
    var sync: Sync?
    var statuses: [Status]
}

/// Builds the two GET requests the Mac needs as pure functions, and sends them.
struct MacSyncClient {
    let baseURL: URL
    let key: MacSyncKey

    /// Accepts "https://host[/path]" only, without credentials, query or fragment. Trailing slashes are dropped.
    static func normalizedBaseURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        guard let c = URLComponents(string: s), c.scheme?.lowercased() == "https", let host = c.host, host.contains("."),
              c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else { return nil }
        return c.url
    }

    func request(_ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var c = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        c.path = c.path + path
        if !query.isEmpty { c.queryItems = query }
        var r = URLRequest(url: c.url!)
        r.httpMethod = "GET"
        r.timeoutInterval = 20
        r.cachePolicy = .reloadIgnoringLocalCacheData
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        r.setValue("Contrail-macOS/1.0", forHTTPHeaderField: "User-Agent")
        r.setValue("Bearer \(key.authToken)", forHTTPHeaderField: "Authorization")
        return r
    }

    func feedRequest(since: Double) -> URLRequest {
        request("/v1/feed", query: [URLQueryItem(name: "since", value: String(Int64(max(0, since))))])
    }

    func syncRequest() -> URLRequest { request("/v1/sync") }

    func send<T: Decodable>(_ r: URLRequest, as type: T.Type) async throws -> T {
        let data: Data, response: URLResponse
        do { (data, response) = try await HTTP.session.data(for: r) } catch { throw MacSyncError.unreachable }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw MacSyncError.http(code) }
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw MacSyncError.decoding }
    }

    /// The flight list from the server, opened with the sync key. Nil when nothing has been synced yet.
    func flights() async throws -> (version: Int, flights: [Flight]?) {
        let state = try await send(syncRequest(), as: MacSyncState.self)
        guard let blob = state.blob else { return (state.version, nil) }
        return (state.version, try MacSyncDocument.decode(try key.open(blob)).flights)
    }
}
