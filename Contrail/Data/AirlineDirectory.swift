import Foundation

/// A static table of major airlines: codes, name and home country. Facts only, no logos.
/// Checked December 2026: Riyadh Air, Alliance Air, Star Air and Fly91 added; Air Malta became KM Malta Airlines;
/// Czech Airlines (Oct 2024) and Jetstar Asia (Jul 2025) stopped flying. An empty ICAO code means none is known.
struct Airline: Identifiable, Hashable {
    var iata: String
    var icao: String
    var name: String
    /// ISO 3166 alpha-2 country code.
    var country: String
    var id: String { iata }
}

enum AirlineDirectory {
    static let all: [Airline] = [
        Airline(iata: "G9", icao: "ABY", name: "Air Arabia", country: "AE"),
        Airline(iata: "3L", icao: "ADY", name: "Air Arabia Abu Dhabi", country: "AE"),
        Airline(iata: "EK", icao: "UAE", name: "Emirates", country: "AE"),
        Airline(iata: "FZ", icao: "FDB", name: "flydubai", country: "AE"),
        Airline(iata: "EY", icao: "ETD", name: "Etihad Airways", country: "AE"),
        Airline(iata: "QR", icao: "QTR", name: "Qatar Airways", country: "QA"),
        Airline(iata: "GF", icao: "GFA", name: "Gulf Air", country: "BH"),
        Airline(iata: "WY", icao: "OMA", name: "Oman Air", country: "OM"),
        Airline(iata: "OV", icao: "OMS", name: "SalamAir", country: "OM"),
        Airline(iata: "SV", icao: "SVA", name: "Saudia", country: "SA"),
        Airline(iata: "F3", icao: "FAD", name: "flyadeal", country: "SA"),
        Airline(iata: "XY", icao: "KNE", name: "flynas", country: "SA"),
        Airline(iata: "RX", icao: "RXI", name: "Riyadh Air", country: "SA"),
        Airline(iata: "KU", icao: "KAC", name: "Kuwait Airways", country: "KW"),
        Airline(iata: "J9", icao: "JZR", name: "Jazeera Airways", country: "KW"),
        Airline(iata: "6E", icao: "IGO", name: "IndiGo", country: "IN"),
        Airline(iata: "AI", icao: "AIC", name: "Air India", country: "IN"),
        Airline(iata: "IX", icao: "AXB", name: "Air India Express", country: "IN"),
        Airline(iata: "QP", icao: "AKJ", name: "Akasa Air", country: "IN"),
        Airline(iata: "SG", icao: "SEJ", name: "SpiceJet", country: "IN"),
        Airline(iata: "9I", icao: "LLR", name: "Alliance Air", country: "IN"),
        Airline(iata: "S5", icao: "SDG", name: "Star Air", country: "IN"),
        Airline(iata: "IC", icao: "", name: "Fly91", country: "IN"),
        Airline(iata: "RJ", icao: "RJA", name: "Royal Jordanian", country: "JO"),
        Airline(iata: "MS", icao: "MSR", name: "EgyptAir", country: "EG"),
        Airline(iata: "SM", icao: "SMC", name: "Air Cairo", country: "EG"),
        Airline(iata: "ME", icao: "MEA", name: "Middle East Airlines", country: "LB"),
        Airline(iata: "TK", icao: "THY", name: "Turkish Airlines", country: "TR"),
        Airline(iata: "PC", icao: "PGT", name: "Pegasus Airlines", country: "TR"),
        Airline(iata: "XQ", icao: "SXS", name: "SunExpress", country: "TR"),
        Airline(iata: "LY", icao: "ELY", name: "El Al", country: "IL"),
        Airline(iata: "IR", icao: "IRA", name: "Iran Air", country: "IR"),
        Airline(iata: "W5", icao: "IRM", name: "Mahan Air", country: "IR"),
        Airline(iata: "IA", icao: "IAW", name: "Iraqi Airways", country: "IQ"),
        Airline(iata: "BA", icao: "BAW", name: "British Airways", country: "GB"),
        Airline(iata: "VS", icao: "VIR", name: "Virgin Atlantic", country: "GB"),
        Airline(iata: "LS", icao: "EXS", name: "Jet2", country: "GB"),
        Airline(iata: "LM", icao: "LOG", name: "Loganair", country: "GB"),
        Airline(iata: "LH", icao: "DLH", name: "Lufthansa", country: "DE"),
        Airline(iata: "EW", icao: "EWG", name: "Eurowings", country: "DE"),
        Airline(iata: "DE", icao: "CFG", name: "Condor", country: "DE"),
        Airline(iata: "4Y", icao: "OCN", name: "Discover Airlines", country: "DE"),
        Airline(iata: "AF", icao: "AFR", name: "Air France", country: "FR"),
        Airline(iata: "SS", icao: "CRL", name: "Corsair", country: "FR"),
        Airline(iata: "BF", icao: "FBU", name: "French Bee", country: "FR"),
        Airline(iata: "TO", icao: "TVF", name: "Transavia France", country: "FR"),
        Airline(iata: "KL", icao: "KLM", name: "KLM", country: "NL"),
        Airline(iata: "HV", icao: "TRA", name: "Transavia", country: "NL"),
        Airline(iata: "IB", icao: "IBE", name: "Iberia", country: "ES"),
        Airline(iata: "UX", icao: "AEA", name: "Air Europa", country: "ES"),
        Airline(iata: "VY", icao: "VLG", name: "Vueling", country: "ES"),
        Airline(iata: "V7", icao: "VOE", name: "Volotea", country: "ES"),
        Airline(iata: "TP", icao: "TAP", name: "TAP Air Portugal", country: "PT"),
        Airline(iata: "AZ", icao: "ITY", name: "ITA Airways", country: "IT"),
        Airline(iata: "EN", icao: "DLA", name: "Air Dolomiti", country: "IT"),
        Airline(iata: "LX", icao: "SWR", name: "Swiss", country: "CH"),
        Airline(iata: "WK", icao: "EDW", name: "Edelweiss Air", country: "CH"),
        Airline(iata: "OS", icao: "AUA", name: "Austrian Airlines", country: "AT"),
        Airline(iata: "SN", icao: "BEL", name: "Brussels Airlines", country: "BE"),
        Airline(iata: "SK", icao: "SAS", name: "Scandinavian Airlines", country: "SE"),
        Airline(iata: "DY", icao: "NOZ", name: "Norwegian", country: "NO"),
        Airline(iata: "WF", icao: "WIF", name: "Widerøe", country: "NO"),
        Airline(iata: "AY", icao: "FIN", name: "Finnair", country: "FI"),
        Airline(iata: "FI", icao: "ICE", name: "Icelandair", country: "IS"),
        Airline(iata: "OG", icao: "PTR", name: "Play", country: "IS"),
        Airline(iata: "EI", icao: "EIN", name: "Aer Lingus", country: "IE"),
        Airline(iata: "FR", icao: "RYR", name: "Ryanair", country: "IE"),
        Airline(iata: "U2", icao: "EZY", name: "easyJet", country: "GB"),
        Airline(iata: "W6", icao: "WZZ", name: "Wizz Air", country: "HU"),
        Airline(iata: "LO", icao: "LOT", name: "LOT Polish Airlines", country: "PL"),
        Airline(iata: "QS", icao: "TVS", name: "Smartwings", country: "CZ"),
        Airline(iata: "A3", icao: "AEE", name: "Aegean Airlines", country: "GR"),
        Airline(iata: "BT", icao: "BTI", name: "airBaltic", country: "LV"),
        Airline(iata: "JU", icao: "ASL", name: "Air Serbia", country: "RS"),
        Airline(iata: "RO", icao: "ROT", name: "Tarom", country: "RO"),
        Airline(iata: "OU", icao: "CTN", name: "Croatia Airlines", country: "HR"),
        Airline(iata: "KM", icao: "KMM", name: "KM Malta Airlines", country: "MT"),
        Airline(iata: "LG", icao: "LGL", name: "Luxair", country: "LU"),
        Airline(iata: "BY", icao: "TOM", name: "TUI Airways", country: "GB"),
        Airline(iata: "SU", icao: "AFL", name: "Aeroflot", country: "RU"),
        Airline(iata: "S7", icao: "SBI", name: "S7 Airlines", country: "RU"),
        Airline(iata: "KC", icao: "KZR", name: "Air Astana", country: "KZ"),
        Airline(iata: "HY", icao: "UZB", name: "Uzbekistan Airways", country: "UZ"),
        Airline(iata: "J2", icao: "AHY", name: "Azerbaijan Airlines", country: "AZ"),
        Airline(iata: "B2", icao: "BRU", name: "Belavia", country: "BY"),
        Airline(iata: "SQ", icao: "SIA", name: "Singapore Airlines", country: "SG"),
        Airline(iata: "TR", icao: "TGW", name: "Scoot", country: "SG"),
        Airline(iata: "CX", icao: "CPA", name: "Cathay Pacific", country: "HK"),
        Airline(iata: "UO", icao: "HKE", name: "HK Express", country: "HK"),
        Airline(iata: "JL", icao: "JAL", name: "Japan Airlines", country: "JP"),
        Airline(iata: "NH", icao: "ANA", name: "All Nippon Airways", country: "JP"),
        Airline(iata: "MM", icao: "APJ", name: "Peach Aviation", country: "JP"),
        Airline(iata: "KE", icao: "KAL", name: "Korean Air", country: "KR"),
        Airline(iata: "OZ", icao: "AAR", name: "Asiana Airlines", country: "KR"),
        Airline(iata: "CI", icao: "CAL", name: "China Airlines", country: "TW"),
        Airline(iata: "BR", icao: "EVA", name: "EVA Air", country: "TW"),
        Airline(iata: "CA", icao: "CCA", name: "Air China", country: "CN"),
        Airline(iata: "MU", icao: "CES", name: "China Eastern Airlines", country: "CN"),
        Airline(iata: "CZ", icao: "CSN", name: "China Southern Airlines", country: "CN"),
        Airline(iata: "HU", icao: "CHH", name: "Hainan Airlines", country: "CN"),
        Airline(iata: "3U", icao: "CSC", name: "Sichuan Airlines", country: "CN"),
        Airline(iata: "TG", icao: "THA", name: "Thai Airways", country: "TH"),
        Airline(iata: "PG", icao: "BKP", name: "Bangkok Airways", country: "TH"),
        Airline(iata: "FD", icao: "AIQ", name: "Thai AirAsia", country: "TH"),
        Airline(iata: "SL", icao: "TLM", name: "Thai Lion Air", country: "TH"),
        Airline(iata: "VZ", icao: "TVJ", name: "Thai Vietjet Air", country: "TH"),
        Airline(iata: "MH", icao: "MAS", name: "Malaysia Airlines", country: "MY"),
        Airline(iata: "AK", icao: "AXM", name: "AirAsia", country: "MY"),
        Airline(iata: "D7", icao: "XAX", name: "AirAsia X", country: "MY"),
        Airline(iata: "OD", icao: "MXD", name: "Batik Air Malaysia", country: "MY"),
        Airline(iata: "GA", icao: "GIA", name: "Garuda Indonesia", country: "ID"),
        Airline(iata: "ID", icao: "BTK", name: "Batik Air", country: "ID"),
        Airline(iata: "JT", icao: "LNI", name: "Lion Air", country: "ID"),
        Airline(iata: "QZ", icao: "AWQ", name: "Indonesia AirAsia", country: "ID"),
        Airline(iata: "PR", icao: "PAL", name: "Philippine Airlines", country: "PH"),
        Airline(iata: "5J", icao: "CEB", name: "Cebu Pacific", country: "PH"),
        Airline(iata: "VN", icao: "HVN", name: "Vietnam Airlines", country: "VN"),
        Airline(iata: "VJ", icao: "VJC", name: "VietJet Air", country: "VN"),
        Airline(iata: "QH", icao: "BAV", name: "Bamboo Airways", country: "VN"),
        Airline(iata: "BG", icao: "BBC", name: "Biman Bangladesh Airlines", country: "BD"),
        Airline(iata: "UL", icao: "ALK", name: "SriLankan Airlines", country: "LK"),
        Airline(iata: "PK", icao: "PIA", name: "Pakistan International Airlines", country: "PK"),
        Airline(iata: "RA", icao: "RNA", name: "Nepal Airlines", country: "NP"),
        Airline(iata: "BI", icao: "RBA", name: "Royal Brunei Airlines", country: "BN"),
        Airline(iata: "QV", icao: "LAO", name: "Lao Airlines", country: "LA"),
        Airline(iata: "K6", icao: "KHV", name: "Cambodia Angkor Air", country: "KH"),
        Airline(iata: "OM", icao: "MGL", name: "MIAT Mongolian Airlines", country: "MN"),
        Airline(iata: "QF", icao: "QFA", name: "Qantas", country: "AU"),
        Airline(iata: "JQ", icao: "JST", name: "Jetstar Airways", country: "AU"),
        Airline(iata: "VA", icao: "VOZ", name: "Virgin Australia", country: "AU"),
        Airline(iata: "NZ", icao: "ANZ", name: "Air New Zealand", country: "NZ"),
        Airline(iata: "FJ", icao: "FJI", name: "Fiji Airways", country: "FJ"),
        Airline(iata: "AA", icao: "AAL", name: "American Airlines", country: "US"),
        Airline(iata: "DL", icao: "DAL", name: "Delta Air Lines", country: "US"),
        Airline(iata: "UA", icao: "UAL", name: "United Airlines", country: "US"),
        Airline(iata: "WN", icao: "SWA", name: "Southwest Airlines", country: "US"),
        Airline(iata: "B6", icao: "JBU", name: "JetBlue", country: "US"),
        Airline(iata: "AS", icao: "ASA", name: "Alaska Airlines", country: "US"),
        Airline(iata: "NK", icao: "NKS", name: "Spirit Airlines", country: "US"),
        Airline(iata: "F9", icao: "FFT", name: "Frontier Airlines", country: "US"),
        Airline(iata: "HA", icao: "HAL", name: "Hawaiian Airlines", country: "US"),
        Airline(iata: "G4", icao: "AAY", name: "Allegiant Air", country: "US"),
        Airline(iata: "SY", icao: "SCX", name: "Sun Country Airlines", country: "US"),
        Airline(iata: "XP", icao: "VXP", name: "Avelo Airlines", country: "US"),
        Airline(iata: "MX", icao: "MNX", name: "Breeze Airways", country: "US"),
        Airline(iata: "AC", icao: "ACA", name: "Air Canada", country: "CA"),
        Airline(iata: "WS", icao: "WJA", name: "WestJet", country: "CA"),
        Airline(iata: "TS", icao: "TSC", name: "Air Transat", country: "CA"),
        Airline(iata: "PD", icao: "POE", name: "Porter Airlines", country: "CA"),
        Airline(iata: "AM", icao: "AMX", name: "Aeroméxico", country: "MX"),
        Airline(iata: "Y4", icao: "VOI", name: "Volaris", country: "MX"),
        Airline(iata: "VB", icao: "VIV", name: "Viva Aerobus", country: "MX"),
        Airline(iata: "CM", icao: "CMP", name: "Copa Airlines", country: "PA"),
        Airline(iata: "AV", icao: "AVA", name: "Avianca", country: "CO"),
        Airline(iata: "LA", icao: "LAN", name: "LATAM Airlines", country: "CL"),
        Airline(iata: "G3", icao: "GLO", name: "GOL Linhas Aéreas", country: "BR"),
        Airline(iata: "AD", icao: "AZU", name: "Azul Brazilian Airlines", country: "BR"),
        Airline(iata: "AR", icao: "ARG", name: "Aerolíneas Argentinas", country: "AR"),
        Airline(iata: "JA", icao: "JAT", name: "JetSMART", country: "CL"),
        Airline(iata: "H2", icao: "SKU", name: "Sky Airline", country: "CL"),
        Airline(iata: "CU", icao: "CUB", name: "Cubana", country: "CU"),
        Airline(iata: "BW", icao: "BWA", name: "Caribbean Airlines", country: "TT"),
        Airline(iata: "ET", icao: "ETH", name: "Ethiopian Airlines", country: "ET"),
        Airline(iata: "SA", icao: "SAA", name: "South African Airways", country: "ZA"),
        Airline(iata: "FA", icao: "SFR", name: "FlySafair", country: "ZA"),
        Airline(iata: "KQ", icao: "KQA", name: "Kenya Airways", country: "KE"),
        Airline(iata: "AT", icao: "RAM", name: "Royal Air Maroc", country: "MA"),
        Airline(iata: "WB", icao: "RWD", name: "RwandAir", country: "RW"),
        Airline(iata: "MK", icao: "MAU", name: "Air Mauritius", country: "MU"),
        Airline(iata: "TC", icao: "ATC", name: "Air Tanzania", country: "TZ"),
        Airline(iata: "DT", icao: "DTA", name: "TAAG Angola Airlines", country: "AO"),
        Airline(iata: "P4", icao: "APK", name: "Air Peace", country: "NG"),
        Airline(iata: "AH", icao: "DAH", name: "Air Algérie", country: "DZ"),
        Airline(iata: "TU", icao: "TAR", name: "Tunisair", country: "TN"),
    ]

    private static let byIATA: [String: Airline] = Dictionary(all.map { ($0.iata, $0) }, uniquingKeysWith: { a, _ in a })

    /// Lowercased, diacritic-free form used for matching.
    static func fold(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }

    static func airline(iata: String) -> Airline? {
        byIATA[iata.trimmingCharacters(in: .whitespaces).uppercased()]
    }

    /// Matches an IATA or ICAO code prefix, or the start of any word in the name.
    /// Code matches come first (exact before prefix), then name matches, each in table order.
    static func search(_ q: String, limit: Int) -> [Airline] {
        let query = fold(q.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty, limit > 0 else { return [] }
        var exact: [Airline] = [], code: [Airline] = [], name: [Airline] = []
        for a in all {
            let i = a.iata.lowercased(), o = a.icao.lowercased()
            if i == query || o == query { exact.append(a) }
            else if i.hasPrefix(query) || o.hasPrefix(query) { code.append(a) }
            else if fold(a.name).split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(query) })
                        || (query.contains(" ") && fold(a.name).hasPrefix(query)) { name.append(a) }
        }
        return Array((exact + code + name).prefix(limit))
    }
}
