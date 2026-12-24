import Foundation
import Security

enum NetError: LocalizedError {
    case noKey, http(Int, String), decoding(String), notFound, rateLimited

    var errorDescription: String? {
        switch self {
        case .noKey: return String(localized: "Add a flight-data API key in Settings to get live data.")
        case .http(let code, _): return FriendlyError.httpMessage(code)
        case .decoding: return String(localized: "The flight-data service sent an answer Contrail couldn't read. Try again in a few minutes.")
        case .notFound: return String(localized: "No flight found for that number and date.")
        case .rateLimited: return String(localized: "The flight-data service's rate limit was reached. Try again in a minute.")
        }
    }
}

/// Plain words for a failed request, so nobody sees a status code, a server's raw reply or a system error domain.
/// Pure, so it is unit-tested.
enum FriendlyError {
    /// A status code the flight-data service answered with, in words.
    static func httpMessage(_ code: Int) -> String {
        switch code {
        case 401, 403:
            return String(localized: "Your flight-data key wasn't accepted. Check it in Settings > Flight data.")
        case 429:
            return String(localized: "The flight-data service's rate limit was reached. Try again in a minute.")
        case 500...599:
            return String(localized: "The flight-data service isn't answering right now. Contrail will try again shortly.")
        default:
            return String(localized: "The flight-data service couldn't answer that. Try again in a few minutes.")
        }
    }

    /// What to show for any error from a lookup or a refresh.
    static func message(for error: Error) -> String {
        if let net = error as? NetError { return net.errorDescription ?? fallback }
        if let url = error as? URLError { return message(for: url.code) }
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain { return message(for: URLError.Code(rawValue: ns.code)) }
        return fallback
    }

    static func message(for code: URLError.Code) -> String {
        switch code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
            return String(localized: "You're offline. Contrail will update your flights when you're back online.")
        case .timedOut:
            return String(localized: "The flight-data service took too long to answer. Try again in a moment.")
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return String(localized: "Contrail couldn't reach the flight-data service. Check your connection and try again.")
        case .cancelled:
            return String(localized: "The lookup was stopped. Try again.")
        default:
            return fallback
        }
    }

    static var fallback: String {
        String(localized: "Something went wrong getting flight data. Try again in a few minutes.")
    }
}

enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        // Responses were written to the shared URLCache (memory and disk) and never read back, because every request
        // ignores it. Our own small cache below replaces it, so skip that disk I/O.
        c.urlCache = nil
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    static let gate = HTTPGate()
    private static let coalescer = RequestCoalescer<String, Data>()

    /// Memory-only key: the URL plus the request headers (which include a user's key, so it is never written to disk).
    static func cacheKey(_ url: URL, headers: [String: String]) -> String {
        ([url.absoluteString] + headers.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }).joined(separator: "\n")
    }

    /// GET with three savings: a `ttl` (seconds) answers repeats from memory, identical requests already in flight
    /// share one round trip, and a host that answered 429 or 5xx is left alone for a while (answering from the last
    /// good copy when there is one). Expired copies are revalidated with If-None-Match / If-Modified-Since.
    static func get(_ url: URL, headers: [String: String] = [:], ttl: TimeInterval = 0) async throws -> Data {
        let key = cacheKey(url, headers: headers)
        let host = url.host ?? ""
        if ttl > 0, let hit = await gate.fresh(key) { return hit }
        if let blocked = await gate.blockedError(host) {
            if ttl > 0, let old = await gate.stale(key) { return old }
            throw blocked
        }
        return try await coalescer.run(key) { try await fetch(url, headers: headers, key: key, host: host, ttl: ttl) }
    }

    private static func fetch(_ url: URL, headers: [String: String], key: String, host: String, ttl: TimeInterval,
                              conditional: Bool = true) async throws -> Data {
        var r = URLRequest(url: url)
        r.setValue("Contrail-iOS/1.0", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if ttl > 0, conditional, let v = await gate.validators(key) {
            if let e = v.etag { r.setValue(e, forHTTPHeaderField: "If-None-Match") }
            if let m = v.lastModified { r.setValue(m, forHTTPHeaderField: "If-Modified-Since") }
        }
        let (data, resp) = try await session.data(for: r)
        let http = resp as? HTTPURLResponse
        let code = http?.statusCode ?? 0
        if code == 304 {
            if let kept = await gate.revalidated(key, ttl: ttl) {
                await gate.success(host)
                return kept
            }
            // The copy the validators came from was evicted while the request was out (other responses filled the
            // cache): "not modified" has nothing to answer with, so ask once more for the full body.
            if conditional { return try await fetch(url, headers: headers, key: key, host: host, ttl: ttl, conditional: false) }
        }
        if HostBackoff.backsOff(status: code) {
            await gate.failure(host, status: code, retryAfter: HostBackoff.retryAfter(http?.value(forHTTPHeaderField: "Retry-After"), now: .now))
            if code == 429 { throw NetError.rateLimited }
            throw NetError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        await gate.success(host)
        if code == 204 || code == 404 { throw NetError.notFound }
        guard (200..<300).contains(code) else { throw NetError.http(code, String(data: data, encoding: .utf8) ?? "") }
        if ttl > 0 {
            await gate.store(key, data: data, ttl: ttl, etag: http?.value(forHTTPHeaderField: "ETag"),
                             lastModified: http?.value(forHTTPHeaderField: "Last-Modified"))
        }
        return data
    }

    /// Decodes off the main actor: this is a nonisolated async function, so it runs on the global executor.
    static func json(_ url: URL, headers: [String: String] = [:], ttl: TimeInterval = 0) async throws -> Any {
        let data = try await get(url, headers: headers, ttl: ttl)
        guard !data.isEmpty else { throw NetError.notFound }
        return try JSONSerialization.jsonObject(with: data)
    }
}

/// Minimal Keychain wrapper for the API key.
enum Keychain {
    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let v = value, !v.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

extension String {
    /// Letters, digits and hyphen only, for a code that goes into a URL path or query (registration, ICAO, hex address).
    var urlCode: String { String(filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }) }
}

// MARK: - Loose JSON helpers

typealias JSONDict = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func dict(_ k: String) -> JSONDict? { self[k] as? JSONDict }
    func str(_ k: String) -> String? {
        if let s = self[k] as? String, !s.isEmpty { return s }
        if let n = self[k] as? NSNumber { return n.stringValue }
        return nil
    }
    func num(_ k: String) -> Double? {
        if let n = self[k] as? NSNumber { return n.doubleValue }
        if let s = self[k] as? String { return Double(s) }
        return nil
    }
    func bool(_ k: String) -> Bool? { (self[k] as? NSNumber)?.boolValue }
    func arr(_ k: String) -> [JSONDict] { self[k] as? [JSONDict] ?? [] }
}

enum DateParse {
    private static let formats = [
        "yyyy-MM-dd HH:mmX", "yyyy-MM-dd HH:mmxxx", "yyyy-MM-dd HH:mm:ssX", "yyyy-MM-dd'T'HH:mm:ssX",
        "yyyy-MM-dd'T'HH:mm:ss.SSSX", "yyyy-MM-dd'T'HH:mmX", "yyyy-MM-dd'T'HH:mm:ssxxx", "yyyy-MM-dd HH:mm:ssxxx"
    ]
    private static let formatters: [DateFormatter] = formats.map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = $0
        return f
    }

    private static let iso = ISO8601DateFormatter()

    static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        for f in formatters { if let d = f.date(from: s) { return d } }
        return iso.date(from: s)
    }

    /// "yyyy-MM-dd" in a given time zone.
    static func localDay(_ d: Date, tz: TimeZone) -> String {
        FormatterCache.shared.date(fixed: "yyyy-MM-dd", tz: tz).string(from: d)
    }

    static func localMinute(_ d: Date, tz: TimeZone) -> String {
        FormatterCache.shared.date(fixed: "yyyy-MM-dd'T'HH:mm", tz: tz).string(from: d)
    }

    /// "1 hour and 3 minutes" / "45 minutes" → minutes
    static func minutes(fromPhrase s: String?) -> Int? {
        guard let s = s?.lowercased() else { return nil }
        var total = 0
        let parts = s.replacingOccurrences(of: ",", with: " ").split(separator: " ")
        for (i, p) in parts.enumerated() {
            guard let n = Int(p), i + 1 < parts.count else { continue }
            let unit = parts[i + 1]
            if unit.hasPrefix("hour") { total += n * 60 } else if unit.hasPrefix("min") { total += n }
        }
        if total == 0, let hhmm = parseHHMMSS(s) { return hhmm }
        return total == 0 ? nil : total
    }

    /// "00:12:00" → 12
    static func parseHHMMSS(_ s: String) -> Int? {
        let p = s.split(separator: ":").compactMap { Int($0) }
        guard p.count >= 2 else { return nil }
        return p[0] * 60 + p[1]
    }
}
