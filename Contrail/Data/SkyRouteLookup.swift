import Foundation

// Who a plane in the sky view is, for one whose details open: its maker, model, owner and registration from adsbdb
// (https://www.adsbdb.com), a free community database with no key: GET https://api.adsbdb.com/v0/aircraft/{hex}.
// adsbdb credits PlaneBase for its aircraft records. Asked only when a plane's details open, with the app's own user
// agent (see `HTTP`). Answers are kept in memory, an aircraft found for 30 minutes and one not found for 2, and a
// database that answers 429 is left alone for three minutes. Screenshot runs never ask.
//
// Routes are not looked up. adsbdb's callsign routes (and, most likely, hexdb.io's) come from the route work of David
// Taylor and Jim Mason, which may not be used without David Taylor's permission, and he declined it for Contrail.
// hexdb.io also asks public apps for a paid plan. A plane on no flight in Contrail shows "Route not known" until a
// licensed route source is added (see docs/DATA-SOURCES.md).

/// Who an aircraft is, from adsbdb's aircraft record.
struct SkyAircraftIdentity: Hashable {
    var manufacturer: String?
    /// The model as the register gives it, e.g. "737-8 MAX" or "A321-211".
    var model: String?
    var icaoType: String?
    var registration: String?
    /// The registered owner, which for an airliner may be a bank or lessor rather than the airline.
    var owner: String?
    /// The ICAO code of the airline flying it, when the record has one, e.g. "SWA".
    var operatorCode: String?

    /// "Boeing 737-8 MAX": the maker and model, without saying the maker twice.
    var modelLine: String? {
        let maker: String = SkyRouteParser.clean(manufacturer) ?? ""
        guard let m = SkyRouteParser.clean(model) else { return maker.isEmpty ? nil : maker }
        if maker.isEmpty || m.lowercased().hasPrefix(maker.lowercased()) { return m }
        return "\(maker) \(m)"
    }

    /// The airline flying it: from the operator code when the airline directory knows it, else the owner unless
    /// that reads as a bank, trust or lessor.
    var operatorName: String? {
        if let code = SkyRouteParser.clean(operatorCode),
           let a = AirlineDirectory.all.first(where: { $0.icao == code }) {
            return a.name
        }
        guard let o = SkyRouteParser.clean(owner), !SkyRouteParser.looksLikeLessor(o) else { return nil }
        return o
    }

    /// "Boeing 737-8 MAX · Southwest Airlines", either part alone, or nil.
    var summary: String? {
        summary(omittingAirline: nil)
    }

    /// The summary without the airline when the screen already names the same one just above it.
    func summary(omittingAirline shown: String?) -> String? {
        var op: String? = operatorName
        if let o = op, let s = shown?.trimmingCharacters(in: .whitespaces), !s.isEmpty,
           o.compare(s, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame {
            op = nil
        }
        let parts: [String] = [modelLine, op].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Reads adsbdb's aircraft answers. Pure, for tests.
enum SkyRouteParser {
    // MARK: Requests

    /// A six-digit ICAO 24-bit address, lower-cased; nil for anything else (such as adsb.fi's "~" non-ICAO ids).
    static func lookupHex(_ raw: String) -> String? {
        let h = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard h.count == 6, h.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return h
    }

    static func adsbdbAircraftURL(_ hex: String) -> URL? {
        URL(string: "https://api.adsbdb.com/v0/aircraft/\(hex.urlCode)")
    }

    // MARK: Answers

    fileprivate struct AdsbdbAircraftAnswer: Decodable {
        var response: Body?

        enum CodingKeys: String, CodingKey { case response }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            response = try? c.decode(Body.self, forKey: .response)
        }

        struct Body: Decodable {
            var aircraft: Aircraft?
        }

        struct Aircraft: Decodable {
            var type: String?
            var icaoType: String?
            var manufacturer: String?
            var registration: String?
            var registeredOwner: String?
            var operatorFlagCode: String?

            enum CodingKeys: String, CodingKey {
                case type, manufacturer, registration
                case icaoType = "icao_type"
                case registeredOwner = "registered_owner"
                case operatorFlagCode = "registered_owner_operator_flag_code"
            }
        }
    }

    /// The aircraft in an adsbdb aircraft answer; nil when there is none or it says nothing useful.
    static func aircraft(_ data: Data) -> SkyAircraftIdentity? {
        guard let answer = try? JSONDecoder().decode(AdsbdbAircraftAnswer.self, from: data),
              let a = answer.response?.aircraft else { return nil }
        let id = SkyAircraftIdentity(manufacturer: clean(a.manufacturer), model: clean(a.type),
                                     icaoType: clean(a.icaoType)?.uppercased(), registration: clean(a.registration),
                                     owner: clean(a.registeredOwner), operatorCode: clean(a.operatorFlagCode)?.uppercased())
        guard id.modelLine != nil || id.operatorName != nil || id.registration != nil else { return nil }
        return id
    }

    // MARK: Pieces

    /// Trimmed, or nil when empty.
    static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// True for an owner that reads as a bank, trust or leasing company rather than the airline flying the plane.
    static func looksLikeLessor(_ owner: String) -> Bool {
        let words: [String] = ["trust", "trustee", "bank", "leasing", "lease", "finance", "financial"]
        let parts = owner.lowercased().split(whereSeparator: { !$0.isLetter })
        return parts.contains { words.contains(String($0)) }
    }
}

/// Asks adsbdb, one lookup at a time per plane, and keeps the answers in memory.
actor SkyRouteLookup {
    static let shared = SkyRouteLookup()

    /// How long an answer is kept: found, and not found.
    static let foundTTL: TimeInterval = 30 * 60
    static let missTTL: TimeInterval = 2 * 60
    /// How long a database that answered 429 is left alone.
    static let restAfterRateLimit: TimeInterval = 3 * 60
    /// Answers kept at most; the oldest go first.
    static let maxEntries = 300

    private struct Entry<Value> {
        var value: Value?
        var until: Date
    }

    private var aircraftCache: [String: Entry<SkyAircraftIdentity>] = [:]
    /// When each database may be asked again after a 429, by host.
    private var restUntil: [String: Date] = [:]

    /// The aircraft with this ICAO 24-bit address, from adsbdb. Nil when it has no record or the request failed.
    func aircraft(hex raw: String) async -> SkyAircraftIdentity? {
        guard !ScreenshotScenario.isActive, let hex = SkyRouteParser.lookupHex(raw) else { return nil }
        if let e = aircraftCache[hex], e.until > Date() { return e.value }
        var found: SkyAircraftIdentity?
        if let url = SkyRouteParser.adsbdbAircraftURL(hex), let data = await get(url) {
            found = SkyRouteParser.aircraft(data)
        }
        let ttl: TimeInterval = found == nil ? Self.missTTL : Self.foundTTL
        aircraftCache[hex] = Entry(value: found, until: Date().addingTimeInterval(ttl))
        trim()
        return found
    }

    /// The body of a plain GET, or nil when it failed, wasn't found or the host is resting after a 429.
    private func get(_ url: URL) async -> Data? {
        let host: String = url.host ?? ""
        if let rest = restUntil[host], rest > Date() { return nil }
        do {
            return try await HTTP.get(url, ttl: Self.foundTTL)
        } catch NetError.rateLimited {
            restUntil[host] = Date().addingTimeInterval(Self.restAfterRateLimit)
            return nil
        } catch {
            return nil
        }
    }

    /// Drops expired answers, then the soonest to expire, past `maxEntries`.
    private func trim() {
        aircraftCache = Self.trimmed(aircraftCache, now: Date())
    }

    private static func trimmed<Value>(_ cache: [String: Entry<Value>], now: Date) -> [String: Entry<Value>] {
        guard cache.count > maxEntries else { return cache }
        var kept: [String: Entry<Value>] = cache.filter { $0.value.until > now }
        while kept.count > maxEntries, let oldest = kept.min(by: { $0.value.until < $1.value.until }) {
            kept[oldest.key] = nil
        }
        return kept
    }
}
