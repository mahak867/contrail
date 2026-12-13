import Foundation

/// Offline airport lookup (5,500+ airports with IATA codes, from OpenFlights, ODbL).
final class AirportDatabase {
    static let shared = AirportDatabase()

    private struct Row: Decodable {
        let i: String, c: String, n: String, t: String, k: String, la: Double, lo: Double, z: String
    }

    private(set) var all: [AirportRef] = []
    private var byIATA: [String: AirportRef] = [:]
    private var byICAO: [String: AirportRef] = [:]
    /// Lower-cased city and name per airport, built once, so typing in search doesn't lower-case 11,000 strings a keystroke.
    private var searchKeys: [(city: String, name: String, iata: String)] = []

    private init() {
        guard let url = Bundle.main.url(forResource: "airports", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([Row].self, from: data) else { return }
        all = rows.map { AirportRef(iata: $0.i, icao: $0.c, name: $0.n, city: $0.t, country: $0.k, lat: $0.la, lon: $0.lo, tz: $0.z) }
        for a in all {
            // An ICAO-only airport has an empty IATA code; keying on "" would make airport("") return a random one.
            if !a.iata.isEmpty { byIATA[a.iata] = a }
            if !a.icao.isEmpty { byICAO[a.icao] = a }
        }
        searchKeys = all.map { ($0.city.lowercased(), $0.name.lowercased(), $0.iata.lowercased()) }
    }

    func airport(_ code: String) -> AirportRef? {
        let c = code.uppercased().trimmingCharacters(in: .whitespaces)
        guard !c.isEmpty else { return nil }
        return c.count == 4 ? (byICAO[c] ?? byIATA[c]) : (byIATA[c] ?? byICAO[c])
    }

    func search(_ q: String, limit: Int = 30) -> [AirportRef] {
        let s = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !s.isEmpty else { return [] }
        if s.count <= 4, let exact = airport(s) {
            return [exact] + all.indices.lazy.filter { self.all[$0].id != exact.id && self.searchKeys[$0].city.hasPrefix(s) }
                .prefix(limit - 1).map { self.all[$0] }
        }
        return Array(all.indices.lazy.filter {
            let k = self.searchKeys[$0]
            return k.city.contains(s) || k.name.contains(s) || k.iata == s
        }.prefix(limit).map { self.all[$0] })
    }

    /// Fill in an airport from an API response, preferring our offline record.
    func resolve(iata: String?, icao: String?, name: String?, city: String?, countryCode: String?, lat: Double?, lon: Double?, tz: String?) -> AirportRef {
        if let i = iata, let a = byIATA[i.uppercased()] { return a }
        if let i = icao, let a = byICAO[i.uppercased()] { return a }
        let country = countryCode.flatMap { Locale(identifier: "en_US").localizedString(forRegionCode: $0) } ?? ""
        return AirportRef(iata: iata ?? "", icao: icao ?? "", name: name ?? (iata ?? icao ?? "Airport"), city: city ?? name ?? "",
                          country: country, lat: lat ?? 0, lon: lon ?? 0, tz: tz ?? TimeZone.current.identifier)
    }

    /// Rough minimum connection time in minutes for an airport and connection type.
    func minimumConnection(at a: AirportRef, international: Bool) -> Int {
        let big: [String: (Int, Int)] = [
            "LHR": (60, 90), "CDG": (60, 90), "FRA": (45, 45), "AMS": (40, 50), "JFK": (60, 90), "LAX": (60, 90),
            "ORD": (50, 90), "ATL": (45, 75), "DFW": (45, 75), "DXB": (75, 75), "DOH": (45, 60), "SIN": (60, 60),
            "HKG": (60, 60), "NRT": (60, 90), "HND": (60, 90), "IST": (60, 60), "MUC": (30, 45), "ZRH": (40, 40),
            "SFO": (45, 90), "EWR": (45, 90), "IAH": (45, 75), "DEN": (40, 75), "YYZ": (60, 90), "SYD": (60, 90),
            "DEL": (60, 120), "BOM": (75, 120), "BLR": (60, 120), "ICN": (60, 60), "MAD": (45, 60), "FCO": (45, 60)
        ]
        if let v = big[a.iata] { return international ? v.1 : v.0 }
        return international ? 75 : 45
    }
}
