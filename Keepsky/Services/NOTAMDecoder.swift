import Foundation

// MARK: - Plain-word NOTAMs
// Turns raw ICAO or FAA NOTAM text into one short sentence a passenger understands, and drops the routine
// ones (taxiway lights, apron works, obstacle lights, procedure amendments). Pure: no network, no state.

struct PlainNOTAM: Hashable, Identifiable {
    enum Severity: Int, Comparable {
        case caution = 1, outage, closure
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    /// Declaration order is the tie-break within a severity: earlier cases matter more.
    enum Kind: Int, CaseIterable {
        case airportClosed, runwayClosed, volcanicAsh, ils, runwayRestricted, reducedHours, navaid, lighting,
             taxiwayClosed, crane, wildlife, drones
    }

    var kind: Kind
    var text: String
    var severity: Severity
    /// UTC instants from B)/C) or an FAA "2512131800-2512140600" range; nil when the NOTAM doesn't say.
    var start: Date?
    var end: Date?
    /// C) PERM: in force until cancelled.
    var permanent = false
    /// The end time is an estimate (C) ... EST).
    var estimatedEnd = false

    var id: String { "\(kind.rawValue)|\(text)" }

    var systemImage: String {
        switch kind {
        case .airportClosed: return "xmark.octagon.fill"
        case .runwayClosed: return "minus.circle.fill"
        case .runwayRestricted: return "exclamationmark.triangle.fill"
        case .taxiwayClosed: return "arrow.triangle.turn.up.right.diamond.fill"
        case .ils: return "antenna.radiowaves.left.and.right.slash"
        case .navaid: return "antenna.radiowaves.left.and.right"
        case .lighting: return "lightbulb.slash"
        case .reducedHours: return "clock.badge.exclamationmark"
        case .crane: return "exclamationmark.triangle"
        case .wildlife: return "bird"
        case .drones: return "exclamationmark.triangle"
        case .volcanicAsh: return "smoke.fill"
        }
    }

    /// Whether the NOTAM is in force at some point of `window` (no start: already in force; no end: open-ended).
    func overlaps(_ window: DateInterval) -> Bool {
        (start ?? .distantPast) <= window.end && (end ?? .distantFuture) >= window.start
    }
}

enum NOTAMDecoder {
    /// The plain sentence for one NOTAM, or nil when it doesn't matter to a passenger.
    /// With `airport`, a NOTAM whose location (A) field or FAA "!XXX" header) names another place is dropped.
    static func decode(_ raw: String, airport: AirportRef? = nil) -> PlainNOTAM? {
        let p = split(raw)
        let t = tokens(p.body)
        guard !t.isEmpty, let found = classify(t) else { return nil }
        let kind = found.kind, text = found.text
        if let a = airport, !p.locations.isEmpty, kind != .volcanicAsh {
            var ids: Set<String> = [a.icao.uppercased(), a.iata.uppercased()]
            if a.icao.count == 4, a.icao.uppercased().hasPrefix("K") { ids.insert(String(a.icao.uppercased().dropFirst())) }
            ids.remove("")
            if ids.isDisjoint(with: p.locations) { return nil }
        }
        return PlainNOTAM(kind: kind, text: text, severity: severity(kind), start: p.start, end: p.end,
                          permanent: p.permanent, estimatedEnd: p.estimated)
    }

    /// The NOTAMs worth showing, most important first, without repeats, at most `limit`.
    /// With `during`, only those in force at some point of that window.
    static func relevant(_ raws: [String], airport: AirportRef? = nil, during: DateInterval? = nil, limit: Int = 5) -> [PlainNOTAM] {
        rank(raws.compactMap { decode($0, airport: airport) }, during: during, limit: limit)
    }

    /// Orders already decoded NOTAMs: severity, then kind, then the one starting soonest; drops repeated sentences.
    static func rank(_ items: [PlainNOTAM], during: DateInterval? = nil, limit: Int = 5) -> [PlainNOTAM] {
        let sorted = items.filter { n in during.map { n.overlaps($0) } ?? true }.sorted { a, b in
            if a.severity != b.severity { return a.severity > b.severity }
            if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
            let sa = a.start ?? .distantPast, sb = b.start ?? .distantPast
            if sa != sb { return sa < sb }
            return a.text < b.text
        }
        var seen = Set<String>()
        var out: [PlainNOTAM] = []
        for n in sorted where seen.insert(n.text).inserted {
            out.append(n)
            if out.count >= limit { break }
        }
        return out
    }

    static func severity(_ k: PlainNOTAM.Kind) -> PlainNOTAM.Severity {
        switch k {
        case .airportClosed, .runwayClosed: return .closure
        case .volcanicAsh, .ils, .navaid: return .outage
        default: return .caution
        }
    }

    // MARK: FAA NOTAM API

    /// Raw NOTAM texts from an FAA NOTAM API response (GeoJSON: items[].properties.coreNOTAMData.notam).
    /// The effective dates are appended FAA-style ("2512131800-2512140600") when the text doesn't carry them.
    /// Cancellation NOTAMs (type C) are skipped.
    static func texts(fromFAA data: Data) -> [String] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? JSONDict else { return [] }
        return root.arr("items").compactMap { item -> String? in
            guard let n = item.dict("properties")?.dict("coreNOTAMData")?.dict("notam"),
                  let text = n.str("text")?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            if n.str("type")?.uppercased() == "C" { return nil }
            let upper = text.uppercased()
            if upper.contains("B)") || firstMatch(rangePattern, in: upper) != nil { return text }
            let start = DateParse.parse(n.str("effectiveStart")).map(stamp)
            var endRaw = (n.str("effectiveEnd") ?? "").uppercased().trimmingCharacters(in: .whitespaces)
            let estimated = endRaw.hasSuffix("EST")
            if estimated { endRaw = String(endRaw.dropLast(3)).trimmingCharacters(in: .whitespaces) }
            let end: String? = endRaw == "PERM" ? "PERM" : DateParse.parse(endRaw).map(stamp)
            switch (start, end) {
            case let (s?, e?): return "\(text) \(s)-\(e)\(estimated ? "EST" : "")"
            case let (s?, nil): return "\(text) WEF \(s)"
            case let (nil, e?) where e != "PERM": return "\(text) TIL \(e)\(estimated ? "EST" : "")"
            default: return text
            }
        }
    }

    // MARK: Dates

    /// "2512131800" (yyMMddHHmm, UTC) → Date. Strict: rejects impossible dates.
    static func parseStamp(_ s: String) -> Date? {
        guard s.count == 10, s.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let d = s.compactMap(\.wholeNumberValue)
        let yy = d[0] * 10 + d[1], mo = d[2] * 10 + d[3], dd = d[4] * 10 + d[5], hh = d[6] * 10 + d[7], mi = d[8] * 10 + d[9]
        guard (1...12).contains(mo), (1...31).contains(dd), (0...24).contains(hh), (0...59).contains(mi), hh < 24 || mi == 0 else { return nil }
        var c = DateComponents()
        c.year = 2000 + yy; c.month = mo; c.day = dd; c.hour = 0; c.minute = mi
        guard let day = utc.date(from: c), utc.component(.day, from: day) == dd else { return nil }
        return day.addingTimeInterval(Double(hh) * 3600)
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyMMddHHmm"
        return f
    }()

    static func stamp(_ d: Date) -> String { stampFormatter.string(from: d) }

    // MARK: Splitting the raw text

    struct Parts {
        var body: String
        var locations: Set<String> = []
        var start: Date?
        var end: Date?
        var permanent = false
        var estimated = false
    }

    private static let rangePattern = #"(?<![0-9])([0-9]{10})-([0-9]{10}|PERM)(EST)?(?![0-9])"#

    /// Separates the operative text from the header and the validity dates.
    static func split(_ raw: String) -> Parts {
        let flat = raw.uppercased().replacingOccurrences(of: "\r", with: "\n")
        var p = Parts(body: flat)
        if let e = group(#"(?:^|\s)E\)\s*(.*?)\s*(?:\s[FG]\)|$)"#, in: flat) {
            // ICAO format: Q) A) B) C) D) E) F) G). D) is the schedule ("DLY 2200-0600"), read with E).
            p.body = e
            if let d = group(#"(?:^|\s)D\)\s*(.*?)\s*(?=\sE\)|$)"#, in: flat) { p.body = e + " " + d }
            if let a = group(#"(?:^|\s)A\)\s*(.*?)\s*(?=\s[B-G]\)|$)"#, in: flat) {
                p.locations = Set(a.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
            }
            if let b = group(#"(?:^|\s)B\)\s*([0-9]{10})"#, in: flat) { p.start = parseStamp(b) }
            if let c = firstMatch(#"(?:^|\s)C\)\s*([0-9]{10}|PERM)\s*(EST)?"#, in: flat) {
                if c[1] == "PERM" { p.permanent = true } else { p.end = c[1].flatMap(parseStamp) }
                p.estimated = c[2] != nil
            }
        } else {
            var body = flat
            // FAA domestic header: "!JFK 12/345 JFK ..." (accountability, number, location).
            if let h = firstMatch(#"^\s*!([A-Z0-9]{3,4})\s+\S+\s+([A-Z0-9]{3,4})\s"#, in: body) {
                p.locations = Set([h[1], h[2]].compactMap { $0 })
                body = String(body.dropFirst(h[0]?.count ?? 0))
            }
            if let r = firstMatch(rangePattern, in: body) {
                p.start = r[1].flatMap(parseStamp)
                if r[2] == "PERM" { p.permanent = true } else { p.end = r[2].flatMap(parseStamp) }
                p.estimated = r[3] != nil
                body = replacing(rangePattern, in: body)
            } else {
                if let w = firstMatch(#"\bWEF\s+([0-9]{10})\b"#, in: body) { p.start = w[1].flatMap(parseStamp) }
                if let t = firstMatch(#"\bTIL\s+([0-9]{10})(EST)?\b"#, in: body) {
                    p.end = t[1].flatMap(parseStamp)
                    p.estimated = t[2] != nil
                }
                body = replacing(#"\b(WEF|TIL)\s+[0-9]{10}(EST)?\b"#, in: body)
            }
            p.body = body
        }
        return p
    }

    // MARK: Words

    private static let phrases: [(String, String)] = [
        ("OUT OF SERVICE", "U/S"), ("NOT AVAILABLE", "U/S"), ("NOT AVBL", "U/S"),
        ("GLIDE PATH", "GP"), ("GLIDE SLOPE", "GS"),
        ("HOURS OF SERVICE", "HR SER"), ("HOURS OF OPERATION", "HR SER"), ("HR OF SER", "HR SER"),
        ("HRS OF SER", "HR SER"), ("OPERATING HOURS", "HR SER"), ("OPR HRS", "HR SER"), ("OPR HR", "HR SER"),
        ("OPS HRS", "HR SER"), ("OPS HR", "HR SER"),
        ("VOLCANIC ASH", "VOLCANIC"), ("ASH CLD", "VOLCANIC"), ("ASH CLOUD", "VOLCANIC"), ("VA CLD", "VOLCANIC")
    ]

    private static let words: [String: String] = [
        "CLOSED": "CLSD", "UNSERVICEABLE": "U/S", "OTS": "U/S", "UNAVBL": "U/S", "UNAVAILABLE": "U/S",
        "RUNWAY": "RWY", "RUNWAYS": "RWY", "TAXIWAY": "TWY", "TAXIWAYS": "TWY",
        "AERODROME": "AD", "AIRPORT": "AD", "AP": "AD",
        "LOCALIZER": "LOC", "LOCALISER": "LOC", "LLZ": "LOC", "GLIDEPATH": "GP", "GLIDESLOPE": "GS",
        "LGTS": "LGT", "LIGHT": "LGT", "LIGHTS": "LGT", "LIGHTING": "LGT",
        "BIRDS": "BIRD", "WILDLIFE": "BIRD", "DRONES": "DRONE", "UAV": "DRONE", "UAS": "DRONE", "RPAS": "DRONE",
        "UNMANNED": "DRONE", "CRANES": "CRANE", "HRS": "HR", "VOLCANO": "VOLCANIC"
    ]

    /// Upper-cased words with punctuation dropped and common spellings folded onto the ICAO abbreviation.
    static func tokens(_ body: String) -> [String] {
        var s = body.uppercased()
        for ch in [",", ".", ";", ":", "(", ")", "\n", "\t", "\""] { s = s.replacingOccurrences(of: ch, with: " ") }
        s = " " + s.split(separator: " ").joined(separator: " ") + " "
        for (from, to) in phrases { s = s.replacingOccurrences(of: " \(from) ", with: " \(to) ") }
        return s.split(separator: " ").map { words[String($0)] ?? String($0) }
    }

    private static let ilsWords: Set<String> = ["ILS", "LOC", "GP", "GS"]
    private static let navaidWords: Set<String> = ["VOR", "DVOR", "DME", "NDB", "VORTAC", "TACAN"]
    private static let lightWords: Set<String> = ["LGT", "PAPI", "VASI", "VASIS", "ALS", "ALSF", "ALSF1", "ALSF2",
                                                   "MALS", "MALSF", "MALSR", "SALS", "SSALR", "ODALS", "REIL"]
    private static let subjects: Set<String> = ["RWY", "TWY", "AD", "APRON", "APN", "STAND", "OBST", "NAV"]

    private static func parts(_ token: String) -> [String] { token.split(separator: "/").map(String.init) }

    static func isRunway(_ s: String) -> Bool {
        firstMatch(#"^(0?[1-9]|[12][0-9]|3[0-6])[LRC]?(/(0?[1-9]|[12][0-9]|3[0-6])[LRC]?)?$"#, in: s) != nil
    }

    /// Runway designators that follow an RWY, in order, without repeats. `before` limits the search to tokens before that index.
    static func runways(_ t: [String], before: Int? = nil) -> [String] {
        let end = before ?? t.count
        var out: [String] = []
        var i = 0
        while i < end {
            if t[i] == "RWY" {
                var j = i + 1
                while j < end, isRunway(t[j]) || t[j] == "AND" || t[j] == "&" {
                    if isRunway(t[j]), !out.contains(t[j]) { out.append(t[j]) }
                    j += 1
                }
                i = j
            } else { i += 1 }
        }
        return out
    }

    private static let twyStop: Set<String> = ["AND", "BTN", "CLSD", "FM", "TO", "EXC", "DUE", "WIP", "RWY", "TWY", "AD", "U/S", "FOR", "ALL", "ACFT", "THE"]

    static func taxiways(_ t: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < t.count {
            if t[i] == "TWY" {
                var j = i + 1
                while j < t.count, t[j] == "AND" || t[j] == "&" || isTaxiway(t[j]) {
                    if isTaxiway(t[j]), !out.contains(t[j]) { out.append(t[j]) }
                    j += 1
                }
                i = j
            } else { i += 1 }
        }
        return out
    }

    private static func isTaxiway(_ s: String) -> Bool {
        !twyStop.contains(s) && firstMatch(#"^[A-Z]{1,2}[0-9]{0,2}$"#, in: s) != nil
    }

    /// The first "HHMM-HHMM" in the text, as ("22:00", "06:00").
    static func dailyTimes(_ t: [String]) -> (from: String, to: String)? {
        for w in t {
            if let m = firstMatch(#"^([01][0-9]|2[0-3])([0-5][0-9])-([01][0-9]|2[0-4])([0-5][0-9])$"#, in: w),
               let h1 = m[1], let m1 = m[2], let h2 = m[3], let m2 = m[4] {
                return ("\(h1):\(m1)", "\(h2):\(m2)")
            }
        }
        return nil
    }

    private static func list(_ items: [String]) -> String { items.formatted(.list(type: .and)) }

    private static func has(_ t: [String], _ seq: String...) -> Bool {
        guard !seq.isEmpty, t.count >= seq.count else { return false }
        for i in 0...(t.count - seq.count) where Array(t[i..<(i + seq.count)]) == seq { return true }
        return false
    }

    // MARK: Classifying

    static func classify(_ t: [String]) -> (kind: PlainNOTAM.Kind, text: String)? {
        let subject = t.first { subjects.contains($0) }
        let set = Set(t)

        if set.contains("VOLCANIC") {
            return (.volcanicAsh, String(localized: "Volcanic ash is reported in the area, which can cause delays or cancellations"))
        }

        if let closed = t.firstIndex(of: "CLSD") {
            switch subject ?? "" {
            case "AD":
                let next = closed + 1 < t.count ? t[closed + 1] : ""
                let partial = (next == "TO" && !(closed + 2 < t.count && t[closed + 2] == "ALL"))
                    || has(t, "EXC", "SKED") || has(t, "EXC", "SCHEDULED")
                if partial { return nil }
                if let times = dailyTimes(t) {
                    return (.airportClosed, String(localized: "The airport is closed \(times.from)–\(times.to) UTC during this period"))
                }
                return (.airportClosed, String(localized: "The airport is closed"))
            case "RWY":
                let ids = runways(t, before: closed)
                let between = t[..<closed].drop(while: { $0 != "RWY" })
                if !set.isDisjoint(with: ["SHOULDER", "SHOULDERS", "STRIP", "RESA", "MARKINGS", "MARKING"]) { return nil }
                if let times = dailyTimes(t) {
                    if ids.count > 1 { return (.runwayClosed, String(localized: "Runways \(list(ids)) are closed \(times.from)–\(times.to) UTC during this period")) }
                    if let id = ids.first { return (.runwayClosed, String(localized: "Runway \(id) is closed \(times.from)–\(times.to) UTC during this period")) }
                    return (.runwayClosed, String(localized: "A runway is closed \(times.from)–\(times.to) UTC during this period"))
                }
                let partialWords: Set<String> = ["FIRST", "LAST", "PORTION", "PART", "BTN", "BETWEEN", "PARTIAL", "PARTLY"]
                let lengthBefore = between.contains { firstMatch(#"^[0-9]+(M|FT)$"#, in: $0) != nil }
                let next = closed + 1 < t.count ? t[closed + 1] : ""
                let restricted = !set.isDisjoint(with: partialWords) || lengthBefore || next == "TO" || next == "FOR"
                if restricted {
                    if let id = ids.first { return (.runwayRestricted, String(localized: "Runway \(id) is partly closed or restricted, which can slow departures and arrivals")) }
                    return (.runwayRestricted, String(localized: "A runway is partly closed or restricted, which can slow departures and arrivals"))
                }
                if ids.count > 1 { return (.runwayClosed, String(localized: "Runways \(list(ids)) are closed")) }
                if let id = ids.first {
                    if set.contains("WIP") { return (.runwayClosed, String(localized: "Runway \(id) is closed for works")) }
                    return (.runwayClosed, String(localized: "Runway \(id) is closed"))
                }
                return (.runwayClosed, String(localized: "A runway is closed"))
            case "TWY":
                // Most taxiway closures are routine; keep the ones that change how the runway is used.
                let affectsRunway = !set.isDisjoint(with: ["EXIT", "RET", "ENTRY", "BACKTRACK", "BACKTRACKING", "PARALLEL", "PARL"])
                    || has(t, "BACK", "TRACK")
                guard affectsRunway else { return nil }
                let ids = taxiways(t)
                if ids.count > 1 { return (.taxiwayClosed, String(localized: "Taxiways \(list(ids)) are closed, so planes may take longer to reach or leave the runway")) }
                if let id = ids.first { return (.taxiwayClosed, String(localized: "Taxiway \(id) is closed, so planes may take longer to reach or leave the runway")) }
                return (.taxiwayClosed, String(localized: "A taxiway is closed, so planes may take longer to reach or leave the runway"))
            default:
                return nil
            }
        }

        if set.contains("U/S") {
            let comps = Set(t.flatMap(parts))
            if !comps.isDisjoint(with: ilsWords) {
                // A downgraded category (CAT II/III not available) is not an outage.
                if set.contains("CAT") { return nil }
                let ids = runways(t)
                // The localizer (or the ILS as a whole) out means no ILS approach; a glide path, DME or marker out leaves part of it.
                let partOnly = !comps.isDisjoint(with: ["GP", "GS", "DME", "OM", "MM"])
                let whole = comps.contains("LOC") || !partOnly
                let rwy = ids.isEmpty ? nil : list(ids)
                switch (whole, rwy) {
                case (true, let r?): return (.ils, String(localized: "The landing guidance (ILS) for runway \(r) is out of service, so arrivals may be slower in bad weather"))
                case (true, nil): return (.ils, String(localized: "The landing guidance (ILS) is out of service, so arrivals may be slower in bad weather"))
                case (false, let r?): return (.ils, String(localized: "Part of the landing guidance (ILS) for runway \(r) is out of service, so arrivals may be slower in bad weather"))
                case (false, nil): return (.ils, String(localized: "Part of the landing guidance (ILS) is out of service, so arrivals may be slower in bad weather"))
                }
            }
            let lightSubjectOK = subject == nil || subject == "RWY" || subject == "AD" || subject == "NAV"
            if lightSubjectOK, !comps.isDisjoint(with: lightWords),
               set.isDisjoint(with: ["OBST", "TWY", "APRON", "APN", "STAND", "BCN", "WDI", "HEL", "HELIPORT"]),
               set.contains("RWY") || !comps.subtracting(["LGT"]).isDisjoint(with: lightWords) {
                if let id = runways(t).first { return (.lighting, String(localized: "Some lights for runway \(id) are out of service, which can slow arrivals at night or in poor visibility")) }
                return (.lighting, String(localized: "Some runway lights are out of service, which can slow arrivals at night or in poor visibility"))
            }
            if let name = t.first(where: { w in let ps = parts(w); return !ps.isEmpty && ps.allSatisfy({ navaidWords.contains($0) }) }) {
                return (.navaid, String(localized: "The \(name) navigation beacon is out of service, so some approaches may take longer"))
            }
            return nil
        }

        if has(t, "HR", "SER"), subject == "AD" || set.contains("AD") || set.contains("TWR") || set.contains("ATC") {
            if set.contains("H24") { return nil }
            if let times = dailyTimes(t) {
                return (.reducedHours, String(localized: "The airport is open only \(times.from)–\(times.to) UTC, so very early or late flights may be affected"))
            }
            return (.reducedHours, String(localized: "The airport has reduced opening hours, so very early or late flights may be affected"))
        }

        if set.contains("CRANE"), !set.isDisjoint(with: ["RWY", "THR", "APCH", "APPROACH", "FINAL"]) {
            if let id = runways(t).first { return (.crane, String(localized: "A tall crane stands near runway \(id), which can limit how that runway is used")) }
            return (.crane, String(localized: "A tall crane stands near a runway, which can limit how it is used"))
        }

        if set.contains("BIRD") {
            return (.wildlife, String(localized: "Bird activity is reported around the airport, which can briefly hold up takeoffs and landings"))
        }
        if set.contains("DRONE") {
            return (.drones, String(localized: "Drone activity is reported near the airport, which can briefly hold up takeoffs and landings"))
        }
        return nil
    }

    // MARK: Regex helpers

    /// Capture groups of the first match (index 0 is the whole match); nil when nothing matches.
    static func firstMatch(_ pattern: String, in s: String) -> [String?]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return nil }
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
    }

    /// One capture group of the first match.
    static func group(_ pattern: String, _ index: Int = 1, in s: String) -> String? {
        guard let m = firstMatch(pattern, in: s), index < m.count else { return nil }
        return m[index]
    }

    private static func replacing(_ pattern: String, in s: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: " ")
    }
}
