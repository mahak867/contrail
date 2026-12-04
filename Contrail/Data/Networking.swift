import Foundation
import Security

enum NetError: LocalizedError {
    case noKey, http(Int, String), decoding(String), notFound, rateLimited

    var errorDescription: String? {
        switch self {
        case .noKey: return String(localized: "Add a flight-data API key in Settings to get live data.")
        case .http(let code, let body): return String(localized: "The flight-data service answered \(code). \(String(body.prefix(140)))")
        case .decoding(let what): return String(localized: "Couldn't read the \(what) response.")
        case .notFound: return String(localized: "No flight found for that number and date.")
        case .rateLimited: return String(localized: "The flight-data service's rate limit was reached. Try again in a minute.")
        }
    }
}

enum HTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 20
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    static func get(_ url: URL, headers: [String: String] = [:]) async throws -> Data {
        var r = URLRequest(url: url)
        r.setValue("Contrail-iOS/1.0", forHTTPHeaderField: "User-Agent")
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await session.data(for: r)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 204 || code == 404 { throw NetError.notFound }
        if code == 429 { throw NetError.rateLimited }
        guard (200..<300).contains(code) else { throw NetError.http(code, String(data: data, encoding: .utf8) ?? "") }
        return data
    }

    static func json(_ url: URL, headers: [String: String] = [:]) async throws -> Any {
        let data = try await get(url, headers: headers)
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

    static func parse(_ s: String?) -> Date? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        for f in formatters { if let d = f.date(from: s) { return d } }
        return ISO8601DateFormatter().date(from: s)
    }

    /// "yyyy-MM-dd" in a given time zone.
    static func localDay(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func localMinute(_ d: Date, tz: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = tz
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f.string(from: d)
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
