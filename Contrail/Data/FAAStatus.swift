import Foundation

// MARK: - FAA National Airspace System status (US airports, no key)
// One parser, one model. Callers: AppModel (via FAAStatus.current()), AirportDelayStore and DelayPredictor.

struct FAAProgram: Hashable, Identifiable {
    enum Category: Hashable { case groundStop, groundDelay, closure, arrivalDelay, departureDelay, delay }

    var category: Category
    var airport: String       // FAA code (matches IATA for most large airports), upper case
    var reason: String?
    var detail: String?       // "min 16 minutes, max 30 minutes, until 2:30 pm EDT, Increasing"
    var averageMinutes: Int?  // Avg, else Max
    var minMinutes: Int?      // Min
    var trend: String?

    var id: String { kind + airport + (reason ?? "") }

    /// Best single number for the delay: Avg, else Max, else Min.
    var minutes: Int? { averageMinutes ?? minMinutes }

    /// Stable English identifier (compared in several places); `kindLabel` is the text to show.
    var kind: String {
        switch category {
        case .groundStop: return "Ground stop"
        case .groundDelay: return "Ground delay program"
        case .closure: return "Airport closure"
        case .arrivalDelay: return "Arrival delays"
        case .departureDelay: return "Departure delays"
        case .delay: return "Arrival/departure delays"
        }
    }

    var kindLabel: String { DelayLogic.kindText(category) }

    var plain: String {
        var s = kindLabel
        if let a = averageMinutes { s += ", " + String(localized: "averaging \(Fmt.duration(Double(a) * 60))") }
        if let r = reason { s += ". " + String(localized: "Reason: \(r.lowercased())") }
        return s
    }
}

struct FAAFeed: Equatable {
    var items: [FAAProgram]
    var updated: Date?
}

enum FAAStatus {
    static let url = URL(string: "https://nasstatus.faa.gov/api/airport-status-information")!

    /// Fetches and parses the feed; empty on any failure.
    static func current() async -> [FAAProgram] {
        guard let data = try? await HTTP.get(url, headers: ["Accept": "application/xml"], ttl: 60) else { return [] }
        return FAAFeedParser.parse(data)?.items ?? []
    }
}

/// Parses https://nasstatus.faa.gov/api/airport-status-information. Tolerant: unknown elements are ignored.
/// nil only when the XML is malformed.
final class FAAFeedParser: NSObject, XMLParserDelegate {
    static func parse(_ data: Data) -> FAAFeed? {
        let p = FAAFeedParser()
        let x = XMLParser(data: data)
        x.delegate = p
        guard x.parse() else { return nil }
        return FAAFeed(items: p.items, updated: p.updated)
    }

    private var items: [FAAProgram] = []
    private var updated: Date?
    private var typeName = ""
    private var inName = false
    private var record: [String: String]?
    private var text = ""
    private var adType: String?
    private let recordElements: Set<String> = ["Program", "Ground_Delay", "Delay", "Airport"]

    static func parseUpdateTime(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE MMM d HH:mm:ss yyyy 'GMT'"
        return f.date(from: s.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if el == "Name" && record == nil { inName = true }
        if recordElements.contains(el) && record == nil { record = [:]; adType = nil }
        if el == "Arrival_Departure" { adType = attributes["Type"] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if el == "Update_Time" { updated = Self.parseUpdateTime(t) }
        if inName && el == "Name" { typeName = t; inName = false }
        if record != nil && !t.isEmpty && !recordElements.contains(el) { record?[el] = t }
        if recordElements.contains(el), let r = record {
            if let arpt = r["ARPT"] {
                let category: FAAProgram.Category
                let n = typeName.lowercased()
                if n.contains("ground stop") { category = .groundStop }
                else if n.contains("ground delay") { category = .groundDelay }
                else if n.contains("closure") { category = .closure }
                else if adType?.lowercased().hasPrefix("arr") == true { category = .arrivalDelay }
                else if adType?.lowercased().hasPrefix("dep") == true { category = .departureDelay }
                else { category = .delay }
                let detail = [r["Min"].map { "min \($0)" }, r["Max"].map { "max \($0)" }, r["End_Time"].map { "until \($0)" }, r["Trend"]]
                    .compactMap { $0 }.joined(separator: ", ")
                items.append(FAAProgram(category: category, airport: arpt.uppercased(), reason: r["Reason"],
                                        detail: detail.isEmpty ? nil : detail,
                                        averageMinutes: DateParse.minutes(fromPhrase: r["Avg"]) ?? DateParse.minutes(fromPhrase: r["Max"]),
                                        minMinutes: DateParse.minutes(fromPhrase: r["Min"]), trend: r["Trend"]))
            }
            record = nil
        }
        text = ""
    }
}
