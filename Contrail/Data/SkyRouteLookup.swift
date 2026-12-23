import Foundation

// Routes and aircraft for planes in the sky view whose callsign doesn't match a flight in Contrail, from two free
// community databases with no key:
// - adsbdb (https://www.adsbdb.com): GET https://api.adsbdb.com/v0/callsign/{CALLSIGN} for the route, and
//   GET https://api.adsbdb.com/v0/aircraft/{hex} for the aircraft's maker, model, owner and registration.
// - hexdb.io (https://hexdb.io), asked for the route when adsbdb has none: GET
//   https://hexdb.io/api/v1/route/callsign/{CALLSIGN}, which answers a string of ICAO codes such as "KJFK-EGLL".
// Asked only when a plane's details open, with the app's own user agent (see `HTTP`). Answers are kept in memory, a
// route or aircraft found for 30 minutes and one not found for 2, and a database that answers 429 is left alone for
// three minutes. Screenshot runs never ask. A route is only drawn once `SkyRouteCheck` finds the plane on it.

/// Which database a looked-up route came from.
enum SkyRouteSource: String, Hashable {
    case adsbdb, hexdb

    /// The name to credit, as the service calls itself.
    var displayName: String {
        switch self {
        case .adsbdb: return "adsbdb"
        case .hexdb: return "hexdb.io"
        }
    }
}

/// A route as a database lists it for a callsign: its stops in order (origin, any stop on the way, destination).
struct SkyLookedUpRoute: Hashable {
    var callsign: String
    var stops: [AirportRef]
    var airlineName: String?
    /// The flight number the database gives, e.g. "DL 481".
    var flightNumber: String?
    var source: SkyRouteSource

    var origin: AirportRef? { stops.first }
    var destination: AirportRef? { stops.last }
}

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

/// Reads the databases' answers. Pure, for tests.
enum SkyRouteParser {
    // MARK: Requests

    /// The callsign to look up: an airline's (three letters, then a digit, up to eight characters), upper-cased.
    /// Nil for a registration or anything else no route database lists.
    static func lookupCallsign(_ raw: String?) -> String? {
        guard let c = raw?.trimmingCharacters(in: .whitespaces).uppercased(), c == c.urlCode,
              (4...8).contains(c.count) else { return nil }
        let chars = Array(c)
        guard chars[0...2].allSatisfy({ $0.isASCII && $0.isLetter }), chars[3].isASCII, chars[3].isNumber else { return nil }
        return c
    }

    /// A six-digit ICAO 24-bit address, lower-cased; nil for anything else (such as adsb.fi's "~" non-ICAO ids).
    static func lookupHex(_ raw: String) -> String? {
        let h = raw.trimmingCharacters(in: .whitespaces).lowercased()
        guard h.count == 6, h.allSatisfy({ $0.isHexDigit && $0.isASCII }) else { return nil }
        return h
    }

    static func adsbdbRouteURL(_ callsign: String) -> URL? {
        URL(string: "https://api.adsbdb.com/v0/callsign/\(callsign.urlCode)")
    }

    static func hexdbRouteURL(_ callsign: String) -> URL? {
        URL(string: "https://hexdb.io/api/v1/route/callsign/\(callsign.urlCode)")
    }

    static func adsbdbAircraftURL(_ hex: String) -> URL? {
        URL(string: "https://api.adsbdb.com/v0/aircraft/\(hex.urlCode)")
    }

    // MARK: Answers

    /// A number sent as a number or a string.
    fileprivate struct LooseDouble: Decodable {
        var value: Double?

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let d = try? c.decode(Double.self) {
                value = d
            } else if let s = try? c.decode(String.self) {
                value = Double(s.trimmingCharacters(in: .whitespaces))
            } else {
                value = nil
            }
        }
    }

    /// adsbdb's answer: `response` is an object when found and a string ("unknown callsign") when not.
    fileprivate struct AdsbdbRouteAnswer: Decodable {
        var response: Body?

        enum CodingKeys: String, CodingKey { case response }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            response = try? c.decode(Body.self, forKey: .response)
        }

        struct Body: Decodable {
            var flightroute: Route?
        }

        struct Route: Decodable {
            var callsign: String?
            var callsignIATA: String?
            var airline: Airline?
            var origin: Airport?
            var midpoint: Airport?
            var destination: Airport?

            enum CodingKeys: String, CodingKey {
                case callsign, airline, origin, midpoint, destination
                case callsignIATA = "callsign_iata"
            }
        }

        struct Airline: Decodable {
            var name: String?
        }

        struct Airport: Decodable {
            var iataCode: String?
            var icaoCode: String?
            var name: String?
            var municipality: String?
            var countryISO: String?
            var latitude: LooseDouble?
            var longitude: LooseDouble?

            enum CodingKeys: String, CodingKey {
                case name, municipality, latitude, longitude
                case iataCode = "iata_code"
                case icaoCode = "icao_code"
                case countryISO = "country_iso_name"
            }
        }
    }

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

    fileprivate struct HexdbRouteAnswer: Decodable {
        var flight: String?
        var route: String?
    }

    /// The route in an adsbdb callsign answer, its airports resolved through the airport list (or, for one the list
    /// doesn't have, from the position adsbdb sends). Nil when there is none or an airport can't be placed.
    static func adsbdbRoute(_ data: Data, callsign: String, db: AirportDatabase = .shared) -> SkyLookedUpRoute? {
        guard let answer = try? JSONDecoder().decode(AdsbdbRouteAnswer.self, from: data),
              let r = answer.response?.flightroute,
              let o = r.origin, let d = r.destination else { return nil }
        var ends: [AdsbdbRouteAnswer.Airport] = [o]
        if let m = r.midpoint { ends.append(m) }
        ends.append(d)
        var stops: [AirportRef] = []
        for e in ends {
            guard let a = airport(iata: e.iataCode, icao: e.icaoCode, name: e.name, city: e.municipality,
                                  country: e.countryISO, lat: e.latitude?.value, lon: e.longitude?.value, db: db) else {
                return nil
            }
            stops.append(a)
        }
        stops = withoutRepeats(stops)
        guard stops.count >= 2 else { return nil }
        let call: String = clean(r.callsign) ?? callsign
        return SkyLookedUpRoute(callsign: call, stops: stops, airlineName: clean(r.airline?.name),
                                flightNumber: displayFlightNumber(r.callsignIATA), source: .adsbdb)
    }

    /// The route in a hexdb answer such as {"flight":"DAL481","route":"KSLC-PHNL"}, each ICAO code resolved through
    /// the airport list. Nil when there is none or a code isn't in the list.
    static func hexdbRoute(_ data: Data, callsign: String, db: AirportDatabase = .shared) -> SkyLookedUpRoute? {
        guard let answer = try? JSONDecoder().decode(HexdbRouteAnswer.self, from: data),
              let route = clean(answer.route) else { return nil }
        let codes: [String] = route.split(separator: "-").compactMap { clean(String($0)) }
        guard codes.count >= 2 else { return nil }
        var stops: [AirportRef] = []
        for code in codes {
            guard let a = db.airport(code) else { return nil }
            stops.append(a)
        }
        stops = withoutRepeats(stops)
        guard stops.count >= 2 else { return nil }
        return SkyLookedUpRoute(callsign: clean(answer.flight) ?? callsign, stops: stops, airlineName: nil,
                                flightNumber: nil, source: .hexdb)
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

    /// An airport from the list by ICAO, then IATA code; else from the name and position sent, when there is a code
    /// and a real position. Nil otherwise.
    static func airport(iata: String?, icao: String?, name: String?, city: String?, country: String?, lat: Double?,
                        lon: Double?, db: AirportDatabase = .shared) -> AirportRef? {
        let i: String? = clean(iata)?.uppercased()
        let c: String? = clean(icao)?.uppercased()
        if let c, let a = db.airport(c) { return a }
        if let i, let a = db.airport(i) { return a }
        guard i != nil || c != nil, let lat, let lon, lat.isFinite, lon.isFinite,
              (-90.0...90.0).contains(lat), (-180.0...180.0).contains(lon), !(lat == 0 && lon == 0) else { return nil }
        return db.resolve(iata: i, icao: c, name: clean(name), city: clean(city), countryCode: clean(country),
                          lat: lat, lon: lon, tz: nil)
    }

    /// Stops with the same airport twice in a row dropped.
    static func withoutRepeats(_ stops: [AirportRef]) -> [AirportRef] {
        var out: [AirportRef] = []
        for s in stops where out.last?.code != s.code {
            out.append(s)
        }
        return out
    }

    /// "DL481" as "DL 481": the two-character airline code, a space, then the number. Nil for anything else.
    static func displayFlightNumber(_ raw: String?) -> String? {
        guard let s = clean(raw)?.uppercased().replacingOccurrences(of: " ", with: ""), s.count >= 3 else { return nil }
        let chars = Array(s)
        let code = String(chars[0...1])
        let number = String(chars[2...])
        guard code.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }),
              let first = number.first, first.isASCII, first.isNumber,
              number.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else { return nil }
        return "\(code) \(number)"
    }

    /// True for an owner that reads as a bank, trust or leasing company rather than the airline flying the plane.
    static func looksLikeLessor(_ owner: String) -> Bool {
        let words: [String] = ["trust", "trustee", "bank", "leasing", "lease", "finance", "financial"]
        let parts = owner.lowercased().split(whereSeparator: { !$0.isLetter })
        return parts.contains { words.contains(String($0)) }
    }
}

/// Asks the databases, one lookup at a time per plane, and keeps the answers in memory.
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

    private var routeCache: [String: Entry<SkyLookedUpRoute>] = [:]
    private var aircraftCache: [String: Entry<SkyAircraftIdentity>] = [:]
    /// When each database may be asked again after a 429, by host.
    private var restUntil: [String: Date] = [:]

    /// The route listed for an airline callsign, from adsbdb, else hexdb.io. Nil when neither lists one, the callsign
    /// isn't an airline's, or the request failed. The caller checks that the plane is on it.
    func route(callsign raw: String?) async -> SkyLookedUpRoute? {
        guard !ScreenshotScenario.isActive, let callsign = SkyRouteParser.lookupCallsign(raw) else { return nil }
        if let e = routeCache[callsign], e.until > Date() { return e.value }
        var found: SkyLookedUpRoute?
        if let url = SkyRouteParser.adsbdbRouteURL(callsign), let data = await get(url) {
            found = SkyRouteParser.adsbdbRoute(data, callsign: callsign)
        }
        if found == nil, let url = SkyRouteParser.hexdbRouteURL(callsign), let data = await get(url) {
            found = SkyRouteParser.hexdbRoute(data, callsign: callsign)
        }
        let ttl: TimeInterval = found == nil ? Self.missTTL : Self.foundTTL
        routeCache[callsign] = Entry(value: found, until: Date().addingTimeInterval(ttl))
        trim()
        return found
    }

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

    /// Drops expired answers, then the soonest to expire, past `maxEntries` of each kind.
    private func trim() {
        routeCache = Self.trimmed(routeCache, now: Date())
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
