import Foundation
import Observation

// MARK: - Model

/// How badly an airport is delayed. `unknown` means "no data", never "fine".
enum DelayLevel: Int, Comparable, CaseIterable, Hashable {
    case unknown = 0, normal, minor, moderate, severe, closed

    static func < (a: DelayLevel, b: DelayLevel) -> Bool { a.rawValue < b.rawValue }

    var label: String {
        switch self {
        case .unknown: String(localized: "No data")
        case .normal: String(localized: "Normal")
        case .minor: String(localized: "Minor delays")
        case .moderate: String(localized: "Moderate delays")
        case .severe: String(localized: "Severe delays")
        case .closed: String(localized: "Closed")
        }
    }

    /// Delay from a number of minutes: under 15 is normal.
    static func forMinutes(_ m: Int) -> DelayLevel {
        m < 15 ? .normal : m < 30 ? .minor : m < 60 ? .moderate : .severe
    }

    /// AeroDataBox-style 0…5 delay index (the app treats 1.5 and 3 as its "delays" and "disrupted" lines).
    static func forIndex(_ i: Double) -> DelayLevel {
        i < 1.5 ? .normal : i < 2.5 ? .minor : i < 3.5 ? .moderate : .severe
    }
}

struct AirportDelayStatus: Identifiable, Hashable {
    var code: String
    var level: DelayLevel
    var avgDelayMinutes: Int?
    var reason: String?
    /// Where this came from, shown to the user as is.
    var source: String
    var observedAt: Date
    var id: String { code }

    static func unknown(_ code: String) -> AirportDelayStatus {
        AirportDelayStatus(code: code, level: .unknown, avgDelayMinutes: nil, reason: nil, source: "", observedAt: .distantPast)
    }
}

// MARK: - FAA NAS Status feed

struct FAAItem: Equatable {
    enum Kind: Equatable { case groundStop, groundDelay, closure, arrivalDelay, departureDelay, delay }
    var airport: String
    var kind: Kind
    var reason: String?
    var minutes: Int?
    var trend: String?
}

struct FAAFeed: Equatable {
    var items: [FAAItem]
    var updated: Date?
}

/// Parses https://nasstatus.faa.gov/api/airport-status-information. The element names follow the app's existing
/// FAA parser (LiveSources.swift); the parser is tolerant, so unknown elements are ignored.
final class FAAFeedParser: NSObject, XMLParserDelegate {
    static func parse(_ data: Data) -> FAAFeed? {
        let p = FAAFeedParser()
        let x = XMLParser(data: data)
        x.delegate = p
        guard x.parse() else { return nil }
        return FAAFeed(items: p.items, updated: p.updated)
    }

    private var items: [FAAItem] = []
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
                let kind: FAAItem.Kind
                let n = typeName.lowercased()
                if n.contains("ground stop") { kind = .groundStop }
                else if n.contains("ground delay") { kind = .groundDelay }
                else if n.contains("closure") { kind = .closure }
                else if adType?.lowercased().hasPrefix("arr") == true { kind = .arrivalDelay }
                else if adType?.lowercased().hasPrefix("dep") == true { kind = .departureDelay }
                else { kind = .delay }
                let minutes = DateParse.minutes(fromPhrase: r["Avg"]) ?? DateParse.minutes(fromPhrase: r["Max"]) ?? DateParse.minutes(fromPhrase: r["Min"])
                items.append(FAAItem(airport: arpt.uppercased(), kind: kind, reason: r["Reason"], minutes: minutes, trend: r["Trend"]))
            }
            record = nil
        }
        text = ""
    }
}

// MARK: - Pure logic (tested)

enum DelayLogic {
    static let faaSource = "FAA NAS Status"
    static let adbSource = "AeroDataBox"
    static let ownSource = "Your flights"

    /// "thunderstorms" -> "Thunderstorms"; the feed's "WX:Wind" style codes keep their words.
    static func cleanReason(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        let spaced = s.replacingOccurrences(of: ":", with: " · ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    static func level(for item: FAAItem) -> DelayLevel {
        switch item.kind {
        case .closure: return .closed
        case .groundStop: return .severe
        case .groundDelay: return max(.moderate, item.minutes.map(DelayLevel.forMinutes) ?? .moderate)
        case .arrivalDelay, .departureDelay, .delay: return max(.minor, item.minutes.map(DelayLevel.forMinutes) ?? .minor)
        }
    }

    static func kindText(_ k: FAAItem.Kind) -> String {
        switch k {
        case .groundStop: String(localized: "Ground stop")
        case .groundDelay: String(localized: "Ground delay program")
        case .closure: String(localized: "Airport closure")
        case .arrivalDelay: String(localized: "Arrival delays")
        case .departureDelay: String(localized: "Departure delays")
        case .delay: String(localized: "Arrival/departure delays")
        }
    }

    /// The FAA lists exceptions only, so "no program" means normal for US airports and says nothing elsewhere.
    static func isFAACovered(_ a: AirportRef) -> Bool {
        let i = a.icao.uppercased()
        return ["K", "PA", "PH", "PG", "TJ", "TI"].contains { i.hasPrefix($0) }
    }

    static func faaStatuses(feed: FAAFeed, covering airports: [AirportRef], fetchedAt: Date) -> [String: AirportDelayStatus] {
        let observed = feed.updated ?? fetchedAt
        var out: [String: AirportDelayStatus] = [:]
        for item in feed.items {
            let lvl = level(for: item)
            let reason = [kindText(item.kind), cleanReason(item.reason)].compactMap { $0 }.joined(separator: " · ")
            if let old = out[item.airport], old.level >= lvl { continue }
            out[item.airport] = AirportDelayStatus(code: item.airport, level: lvl, avgDelayMinutes: item.minutes, reason: reason,
                                                  source: faaSource, observedAt: observed)
        }
        for a in airports where isFAACovered(a) && out[a.code] == nil {
            out[a.code] = AirportDelayStatus(code: a.code, level: .normal, avgDelayMinutes: nil,
                                             reason: String(localized: "No FAA delay programs"), source: faaSource, observedAt: observed)
        }
        return out
    }

    /// nil when the provider had nothing to say.
    static func adbStatus(code: String, stats: AirportDelayStats, observedAt: Date) -> AirportDelayStatus? {
        let index = [stats.departureIndex, stats.arrivalIndex].compactMap { $0 }.max()
        let median = stats.departureMedianMin
        guard index != nil || median != nil else { return nil }
        let level = max(index.map(DelayLevel.forIndex) ?? .unknown, median.map(DelayLevel.forMinutes) ?? .unknown)
        let reason = index.map { String(localized: "Delay index \(Fmt.number($0, digits: 1)) of 5") }
        return AirportDelayStatus(code: code, level: level, avgDelayMinutes: median.flatMap { $0 > 0 ? $0 : nil },
                                  reason: reason, source: adbSource, observedAt: observedAt)
    }

    static func median(_ v: [Int]) -> Int {
        let s = v.sorted(), n = s.count
        return n % 2 == 1 ? s[n / 2] : Int((Double(s[n / 2 - 1] + s[n / 2]) / 2).rounded())
    }

    /// Median departure delay per airport over the last two hours, from the user's own flights.
    /// Needs two or more departures: one late flight says little about an airport.
    static func derived(flights: [Flight], now: Date, window: TimeInterval = 2 * 3600) -> [String: AirportDelayStatus] {
        var byAirport: [String: [Int]] = [:]
        for f in flights {
            let d = f.departure
            guard d.actual != nil || f.phase.hasDeparted, d.best <= now, now.timeIntervalSince(d.best) <= window else { continue }
            byAirport[d.airport.code, default: []].append(d.delayMinutes)
        }
        var out: [String: AirportDelayStatus] = [:]
        for (code, delays) in byAirport where delays.count >= 2 {
            let m = median(delays)
            out[code] = AirportDelayStatus(code: code, level: .forMinutes(m), avgDelayMinutes: m > 0 ? m : nil,
                                           reason: String(localized: "Median of \(delays.count) of your departures in the last 2 hours"),
                                           source: ownSource, observedAt: now)
        }
        return out
    }

    /// The worst known level wins. On a tie the earlier list (FAA, then provider, then your flights) wins.
    static func merge(_ lists: [[String: AirportDelayStatus]]) -> [String: AirportDelayStatus] {
        var out: [String: AirportDelayStatus] = [:]
        for list in lists {
            for (code, s) in list where s.level != .unknown {
                if let cur = out[code], cur.level >= s.level { continue }
                out[code] = s
            }
        }
        return out
    }
}

// MARK: - Store

/// Merges FAA programs, the provider's delay statistics and your own flights into one status per airport.
/// Everything is cached for 15 minutes; provider calls are capped at 20 per 15 minutes.
@Observable @MainActor
final class AirportDelayStore {
    static let shared = AirportDelayStore()
    static let cacheSeconds: TimeInterval = 15 * 60
    static let providerCap = 20

    private(set) var statuses: [String: AirportDelayStatus] = [:]
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false
    /// False only after the latest FAA attempt failed.
    private(set) var faaReachable = true

    @ObservationIgnored private var feed: FAAFeed?
    @ObservationIgnored private var feedFetchedAt: Date?
    @ObservationIgnored private var providerObserved: [String: AirportDelayStatus] = [:]
    @ObservationIgnored private var providerAskedAt: [String: Date] = [:]
    @ObservationIgnored private var providerLog: [Date] = []

    func status(for code: String) -> AirportDelayStatus { statuses[code] ?? .unknown(code) }

    /// Airports at minor or worse, worst first.
    var delayed: [AirportDelayStatus] {
        statuses.values.filter { $0.level >= .minor }.sorted { ($0.level, $1.code) > ($1.level, $0.code) }
    }

    func refresh(airports: [AirportRef], model: AppModel, force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let now = Date()
        let minAge: TimeInterval = force ? 60 : Self.cacheSeconds

        if model.settings.useFAA, feedFetchedAt.map({ now.timeIntervalSince($0) > minAge }) ?? true {
            do {
                let data = try await HTTP.get(URL(string: "https://nasstatus.faa.gov/api/airport-status-information")!, headers: ["Accept": "application/xml"])
                guard let parsed = FAAFeedParser.parse(data) else { throw NetError.notFound }
                feed = parsed; feedFetchedAt = now; faaReachable = true
            } catch {
                faaReachable = false   // keep the last feed; its own age is shown
            }
        }

        if !model.provider.isDemo {
            providerLog.removeAll { now.timeIntervalSince($0) > Self.cacheSeconds }
            for a in airports.filter({ !$0.icao.isEmpty }).prefix(Self.providerCap) {
                guard providerLog.count < Self.providerCap, providerAskedAt[a.code].map({ now.timeIntervalSince($0) > minAge }) ?? true else { continue }
                providerAskedAt[a.code] = now
                providerLog.append(now)
                if let s = try? await model.provider.airportDelays(a), let st = DelayLogic.adbStatus(code: a.code, stats: s, observedAt: now) {
                    providerObserved[a.code] = st
                }
            }
        }

        let faa = (model.settings.useFAA ? feed : nil).map { DelayLogic.faaStatuses(feed: $0, covering: airports, fetchedAt: feedFetchedAt ?? now) } ?? [:]
        statuses = DelayLogic.merge([faa, providerObserved, DelayLogic.derived(flights: model.myFlights, now: now)])
        lastRefresh = now
    }
}
