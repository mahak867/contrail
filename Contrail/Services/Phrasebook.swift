import Foundation

/// The arrival phrasebook: six phrases for the first hour in another country, translated on the device into the
/// arrival country's main language. Everything here is pure so the choices can be unit tested; the card itself
/// (`PhrasebookCard`) does the translating with Apple's Translation framework on iOS 18 and later.
enum Phrasebook {

    // MARK: Phrases

    enum Phrase: String, CaseIterable, Identifiable {
        case baggage, taxi, train, connection, lostBag, thanks
        var id: String { rawValue }

        /// What the row shows in your own language. The taxi phrase names your hotel when you've typed one.
        func display(hotel: String) -> String {
            switch self {
            case .baggage: return String(localized: "Where is baggage claim?")
            case .taxi:
                let h = hotel.trimmingCharacters(in: .whitespacesAndNewlines)
                return h.isEmpty ? String(localized: "Taxi to my hotel") : String(localized: "Taxi to \(h)")
            case .train: return String(localized: "Where is the train to the city?")
            case .connection: return String(localized: "I have a connecting flight")
            case .lostBag: return String(localized: "My bag didn't arrive")
            case .thanks: return String(localized: "Thank you")
            }
        }

        /// The sentence sent to the translator. The hotel's name is never translated: it is shown as typed under the
        /// translated taxi phrase, so the driver can read it.
        var source: String {
            switch self {
            case .taxi: return String(localized: "Please take me to this address by taxi.")
            default: return display(hotel: "")
            }
        }

        var systemImage: String {
            switch self {
            case .baggage: return "suitcase.rolling"
            case .taxi: return "car"
            case .train: return "tram"
            case .connection: return "arrow.triangle.branch"
            case .lostBag: return "questionmark.folder"
            case .thanks: return "hand.wave"
            }
        }
    }

    // MARK: Country to language

    /// ISO 3166 country code → the language most useful to a visitor arriving there (BCP 47). Where a country has
    /// several official languages, the one most people at the airport and in taxis use. Countries missing from the
    /// table get no card.
    static let languageByCountry: [String: String] = [
        // East and Southeast Asia
        "JP": "ja", "KR": "ko", "CN": "zh-Hans", "TW": "zh-Hant", "HK": "zh-Hant", "MO": "zh-Hant", "SG": "en",
        "TH": "th", "VN": "vi", "ID": "id", "MY": "ms", "BN": "ms", "PH": "en", "KH": "km", "LA": "lo", "MM": "my",
        "MN": "mn", "TL": "pt",
        // South and Central Asia
        "IN": "hi", "PK": "ur", "BD": "bn", "LK": "si", "NP": "ne", "MV": "dv", "BT": "dz", "AF": "fa",
        "KZ": "ru", "KG": "ru", "UZ": "uz", "TJ": "tg", "TM": "ru",
        // Middle East and North Africa
        "AE": "ar", "SA": "ar", "QA": "ar", "KW": "ar", "BH": "ar", "OM": "ar", "JO": "ar", "LB": "ar", "IQ": "ar",
        "SY": "ar", "YE": "ar", "EG": "ar", "LY": "ar", "TN": "ar", "DZ": "ar", "MA": "ar", "SD": "ar", "EH": "ar",
        "IL": "he", "IR": "fa", "TR": "tr",
        // Europe
        "GB": "en", "IE": "en", "MT": "en", "GI": "en", "IM": "en", "JE": "en", "GG": "en",
        "FR": "fr", "MC": "fr", "LU": "fr", "BE": "nl", "NL": "nl", "DE": "de", "AT": "de", "CH": "de", "LI": "de",
        "ES": "es", "AD": "ca", "PT": "pt", "IT": "it", "SM": "it", "VA": "it", "GR": "el", "CY": "el",
        "PL": "pl", "CZ": "cs", "SK": "sk", "HU": "hu", "RO": "ro", "MD": "ro", "BG": "bg", "HR": "hr", "SI": "sl",
        "RS": "sr", "BA": "bs", "ME": "sr", "MK": "mk", "AL": "sq", "XK": "sq",
        "DK": "da", "FO": "da", "GL": "da", "NO": "nb", "SE": "sv", "FI": "fi", "IS": "is", "EE": "et", "LV": "lv", "LT": "lt",
        "RU": "ru", "UA": "uk", "BY": "ru", "GE": "ka", "AM": "hy", "AZ": "az",
        // Americas
        "US": "en", "CA": "en", "PR": "es", "MX": "es", "GT": "es", "HN": "es", "SV": "es", "NI": "es", "CR": "es",
        "PA": "es", "CU": "es", "DO": "es", "CO": "es", "VE": "es", "EC": "es", "PE": "es", "BO": "es", "CL": "es",
        "AR": "es", "UY": "es", "PY": "es", "BR": "pt-BR", "HT": "fr", "GF": "fr", "GP": "fr", "MQ": "fr",
        "BL": "fr", "MF": "fr", "PM": "fr", "SR": "nl", "CW": "nl", "AW": "nl", "BQ": "nl", "SX": "en",
        "JM": "en", "BS": "en", "BB": "en", "TT": "en", "BZ": "en", "GY": "en", "BM": "en", "KY": "en", "TC": "en",
        "VG": "en", "VI": "en", "AG": "en", "KN": "en", "LC": "en", "VC": "en", "GD": "en", "DM": "en", "AI": "en", "MS": "en",
        // Africa
        "ZA": "en", "NG": "en", "GH": "en", "KE": "sw", "TZ": "sw", "UG": "en", "RW": "en", "ET": "am", "ER": "ti",
        "ZM": "en", "ZW": "en", "BW": "en", "NA": "en", "MW": "en", "LS": "en", "SZ": "en", "LR": "en", "SL": "en",
        "GM": "en", "SS": "en", "SC": "en", "SH": "en", "MU": "fr", "RE": "fr", "YT": "fr", "MG": "fr", "KM": "fr",
        "SN": "fr", "CI": "fr", "CM": "fr", "CD": "fr", "CG": "fr", "GA": "fr", "ML": "fr", "BF": "fr", "NE": "fr",
        "TG": "fr", "BJ": "fr", "GN": "fr", "TD": "fr", "CF": "fr", "DJ": "fr", "BI": "fr", "MR": "ar", "SO": "so",
        "AO": "pt", "MZ": "pt", "CV": "pt", "GW": "pt", "ST": "pt", "GQ": "es",
        // Oceania
        "AU": "en", "NZ": "en", "FJ": "en", "PG": "en", "GU": "en", "MP": "en", "AS": "en", "PW": "en", "FM": "en",
        "MH": "en", "KI": "en", "NR": "en", "TV": "en", "SB": "en", "VU": "en", "TO": "en", "WS": "en", "CK": "en",
        "NU": "en", "NF": "en", "CX": "en", "CC": "en", "PF": "fr", "NC": "fr", "WF": "fr", "IO": "en", "FK": "en",
    ]

    /// Language for a country as the airport list names it ("Japan") or by its ISO code ("JP").
    static func language(forCountry country: String) -> String? {
        countryCode(for: country).flatMap { languageByCountry[$0] }
    }

    /// ISO code for an airport's country name. Beyond the names the holiday lookup knows, this also matches names
    /// written with "and" instead of "&", "Saint" instead of "St." and without accents ("Reunion", "Sao Tome and
    /// Principe", "Saint Kitts and Nevis").
    static func countryCode(for country: String) -> String? {
        if let c = Holidays.countryCode(for: country) { return c }
        let key = fold(country)
        return extraNames[key] ?? foldedNames[key]
    }

    static func fold(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        t = t.replacingOccurrences(of: "&", with: "and").replacingOccurrences(of: "\u{2019}", with: "'")
        t = t.replacingOccurrences(of: "st. ", with: "saint ")
        return t.split(separator: " ").joined(separator: " ")
    }

    private static let extraNames: [String: String] = [
        "virgin islands": "VI", "saint vincent and the grenadines": "VC", "kosovo": "XK", "reunion": "RE",
        "cote d'ivoire": "CI", "curacao": "CW", "caribbean netherlands": "BQ", "micronesia": "FM",
    ]

    private static let foldedNames: [String: String] = {
        var map: [String: String] = [:]
        let en = Locale(identifier: "en_US")
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2, let name = en.localizedString(forRegionCode: code) else { continue }
            map[fold(name)] = code
        }
        return map
    }()

    /// "zh-Hans" → "zh", "pt-BR" → "pt", "en_US" → "en".
    static func baseLanguage(_ identifier: String) -> String {
        let cut = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? identifier
        return cut.lowercased()
    }

    /// Whether a language is one the person reads already (any of their preferred languages, compared by base language).
    static func isOwnLanguage(_ target: String, preferred: [String]) -> Bool {
        let base = baseLanguage(target)
        return preferred.contains { baseLanguage($0) == base }
    }

    /// The language to translate the phrases into for this flight, or nil for no card: a friend's flight, a cancelled
    /// one, a trip that stays in one country, a country with no entry, a language you already read, or a flight that
    /// landed more than a day ago.
    static func target(for f: Flight, preferred: [String], now: Date = .now) -> String? {
        guard !f.isFriend, f.phase != .cancelled else { return nil }
        guard f.arrival.best > now.addingTimeInterval(-24 * 3600) else { return nil }
        let arrival = f.divertedTo ?? f.arrival.airport
        guard let to = countryCode(for: arrival.country) else { return nil }
        if let from = countryCode(for: f.departure.airport.country), from == to { return nil }
        guard let lang = languageByCountry[to], !isOwnLanguage(lang, preferred: preferred) else { return nil }
        return lang
    }

    /// The language the phrases are written in before translating: the app's own language, which is one of the
    /// languages Contrail ships.
    static func sourceLanguage(appLocalizations: [String] = Bundle.main.preferredLocalizations) -> String {
        let first = appLocalizations.first ?? "en"
        return first == "Base" ? "en" : first
    }

    /// The target language's name in the reader's own language ("Japanese").
    static func languageName(_ identifier: String, in locale: Locale = .current) -> String {
        locale.localizedString(forIdentifier: identifier) ?? locale.localizedString(forLanguageCode: baseLanguage(identifier)) ?? identifier
    }

    // MARK: Where the card sits

    enum Placement: Equatable { case beforeArrivalCard, afterArrivalCard }

    /// Before the "On arrival" card while planning, and after it once the plane is down, when that card leads.
    static func placement(for ph: FlightPhase) -> Placement {
        ph == .landed || ph == .arrived || ph == .diverted ? .afterArrivalCard : .beforeArrivalCard
    }

    // MARK: Saved translations

    /// Translations are kept once made, so the card works offline and on the next trip to the same country.
    static func cacheKey(source: String, target: String) -> String { "phrasebook.v1.\(source).\(target)" }

    static func cached(source: String, target: String, defaults: UserDefaults = .standard) -> [Phrase: String]? {
        guard let d = defaults.dictionary(forKey: cacheKey(source: source, target: target)) as? [String: String] else { return nil }
        var out: [Phrase: String] = [:]
        for p in Phrase.allCases {
            guard let t = d[p.rawValue], !t.isEmpty else { return nil }
            out[p] = t
        }
        return out
    }

    static func store(_ translations: [Phrase: String], source: String, target: String, defaults: UserDefaults = .standard) {
        guard Phrase.allCases.allSatisfy({ !(translations[$0] ?? "").isEmpty }) else { return }
        var d: [String: String] = [:]
        for (p, t) in translations { d[p.rawValue] = t }
        defaults.set(d, forKey: cacheKey(source: source, target: target))
    }

    /// Your hotel, kept per flight on this device only.
    static func hotelKey(_ id: UUID) -> String { "phrasebook.hotel.\(id.uuidString)" }

    // MARK: Screenshot runs

    /// The simulator can't translate, so screenshot runs use these fixed Japanese lines.
    static let sampleJapanese: [Phrase: String] = [
        .baggage: "手荷物受取所はどこですか？",
        .taxi: "タクシーでこの住所までお願いします。",
        .train: "市内へ行く電車はどこですか？",
        .connection: "乗り継ぎ便があります。",
        .lostBag: "荷物が届きませんでした。",
        .thanks: "ありがとうございます。",
    ]

    static let sampleHotel = "Hotel Contrail, Shinjuku"
}
