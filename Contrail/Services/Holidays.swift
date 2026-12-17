import Foundation

/// Public holidays from Nager.Date (free, no key), cached on disk per country and year.
enum Holidays {
    private static let aliases: [String: String] = [
        "united states of america": "US", "united states": "US", "south korea": "KR", "korea, south": "KR", "north korea": "KP",
        "russia": "RU", "czech republic": "CZ", "czechia": "CZ", "burma": "MM", "myanmar": "MM", "ivory coast": "CI",
        "cape verde": "CV", "swaziland": "SZ", "macedonia": "MK", "east timor": "TL", "vietnam": "VN", "laos": "LA",
        "syria": "SY", "iran": "IR", "taiwan": "TW", "hong kong": "HK", "macau": "MO", "palestine": "PS",
        "congo (kinshasa)": "CD", "congo (brazzaville)": "CG", "brunei": "BN", "moldova": "MD", "bolivia": "BO",
        "venezuela": "VE", "tanzania": "TZ", "vatican": "VA", "turkey": "TR", "turkiye": "TR", "united kingdom": "GB",
        // Recent iOS names CN "China mainland", so plain "China" (as airport lists spell it) needs an alias.
        "china": "CN", "china mainland": "CN"
    ]

    private static let namesToCodes: [String: String] = {
        var map: [String: String] = [:]
        let en = Locale(identifier: "en_US")
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2, let name = en.localizedString(forRegionCode: code) else { continue }
            map[name.lowercased()] = code
        }
        return map
    }()

    /// ISO 3166 alpha-2 code for the country name stored on an airport ("United States" → "US").
    static func countryCode(for country: String) -> String? {
        let key = country.trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty else { return nil }
        if key.count == 2, namesToCodes.values.contains(key.uppercased()) { return key.uppercased() }
        return namesToCodes[key] ?? aliases[key]
    }

    private static func cacheURL(_ code: String, _ year: Int) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("holidays-\(code)-\(year).json")
    }

    /// Date ("yyyy-MM-dd") → holiday name for one country and year.
    static func holidays(code: String, year: Int) async -> [String: String] {
        let cache = cacheURL(code, year)
        if let cache, let data = try? Data(contentsOf: cache),
           let cached = try? JSONDecoder().decode([String: String].self, from: data) { return cached }
        guard let url = URL(string: "https://date.nager.at/api/v3/PublicHolidays/\(year)/\(code)"),
              let arr = try? await HTTP.json(url) as? [JSONDict] else { return [:] }
        var out: [String: String] = [:]
        for h in arr {
            guard let d = h.str("date"), let n = h.str("name") ?? h.str("localName") else { continue }
            out[d] = n
        }
        if !out.isEmpty, let cache, let data = try? JSONEncoder().encode(out) { try? data.write(to: cache, options: .atomic) }
        return out
    }

    /// Name of a public holiday on the departure day or the day before (local to the departure airport), if any.
    static func holiday(for f: Flight) async -> String? {
        guard let code = countryCode(for: f.departure.airport.country) else { return nil }
        let tz = f.departure.airport.timeZone
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        let dep = f.departure.best
        let eve = dep.addingTimeInterval(-86400)
        var table: [String: String] = [:]
        for year in Set([cal.component(.year, from: dep), cal.component(.year, from: eve)]) {
            table.merge(await holidays(code: code, year: year)) { a, _ in a }
        }
        return table[DateParse.localDay(dep, tz: tz)] ?? table[DateParse.localDay(eve, tz: tz)]
    }
}
