import Foundation

/// Reads an airport's official forecast (TAF) into plain time windows and what they mean for flights:
/// fog, low cloud, thunderstorms, snow and strong wind, each as expected, at times, or possible.
/// Pure: the caller passes the reference date, so every rule can be unit tested.
enum WeatherOutlook {

    // MARK: Types

    enum Impact: Int, Comparable {
        case clear, minor, moderate, severe
        static func < (a: Impact, b: Impact) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .clear: return String(localized: "No weather delays expected")
            case .minor: return String(localized: "Minor weather impact")
            case .moderate: return String(localized: "Weather delays likely")
            case .severe: return String(localized: "Major weather delays likely")
            }
        }
    }

    enum Hazard: String, CaseIterable {
        case thunderstorms, snowIce, denseFog, lowVisibility, lowCloud, haze, strongWind, heavyRain, dust

        var label: String {
            switch self {
            case .thunderstorms: return String(localized: "Thunderstorms")
            case .snowIce: return String(localized: "Snow or ice (de-icing)")
            case .denseFog: return String(localized: "Dense fog")
            case .lowVisibility: return String(localized: "Low visibility")
            case .lowCloud: return String(localized: "Low cloud")
            case .haze: return String(localized: "Haze or mist")
            case .strongWind: return String(localized: "Strong wind")
            case .heavyRain: return String(localized: "Heavy rain")
            case .dust: return String(localized: "Dust or sand")
            }
        }

        var systemImage: String {
            switch self {
            case .thunderstorms: return "cloud.bolt.rain"
            case .snowIce: return "snowflake"
            case .denseFog, .lowVisibility, .haze: return "cloud.fog"
            case .lowCloud: return "smoke"
            case .strongWind: return "wind"
            case .heavyRain: return "cloud.heavyrain"
            case .dust: return "sun.dust"
            }
        }
    }

    /// How sure the forecast is: the prevailing conditions, a TEMPO group, or a PROB30/40 group.
    enum Likelihood: Int, Comparable {
        case possible, atTimes, expected
        static func < (a: Likelihood, b: Likelihood) -> Bool { a.rawValue < b.rawValue }
    }

    struct Conditions: Equatable {
        var visibilityM: Int?
        var ceilingFt: Int?
        var weather: [String] = []
        var windKt: Int?
        var gustKt: Int?
        /// NSW or CAVOK: the weather of earlier groups ends.
        var clearsWeather = false
        /// NSC, SKC, NCD, CLR or CAVOK: no cloud ceiling.
        var clearsCloud = false
        /// The group lists its cloud layers, so they replace the earlier ones (a SCT layer alone means no ceiling).
        var statesCloud = false
    }

    struct Period: Equatable {
        enum Kind: Equatable { case base, from, becoming, temporary, probability(Int), probabilityTemporary(Int) }
        var kind: Kind
        var start: Date
        var end: Date
        var conditions = Conditions()

        var isOverlay: Bool {
            switch kind {
            case .temporary, .probability, .probabilityTemporary: return true
            case .base, .from, .becoming: return false
            }
        }
    }

    struct Forecast: Equatable {
        var validFrom: Date
        var validTo: Date
        var periods: [Period]

        func covers(_ d: Date) -> Bool { d >= validFrom && d < validTo }
    }

    struct Assessment: Equatable {
        var impact: Impact
        var hazard: Hazard?
        var likelihood: Likelihood
        /// PROB30 or PROB40, when the forecast gives one.
        var probability: Int?

        static let calm = Assessment(impact: .clear, hazard: nil, likelihood: .expected, probability: nil)

        /// "Dense fog", "Thunderstorms, at times", "Thunderstorms, 30% chance".
        var phrase: String {
            guard let hazard else { return impact.label }
            switch likelihood {
            case .expected: return hazard.label
            case .atTimes: return String(localized: "\(hazard.label), at times")
            case .possible:
                if let p = probability { return String(localized: "\(hazard.label), \(p)% chance") }
                return String(localized: "\(hazard.label), possible")
            }
        }
    }

    struct Window: Equatable, Identifiable {
        var id: Date { start }
        var start: Date
        var end: Date
        var assessment: Assessment
    }

    // MARK: Parsing

    /// Parses a raw TAF. Day-and-hour groups are resolved to the month that puts them nearest `reference`.
    static func parse(_ raw: String, reference: Date) -> Forecast? {
        let tokens = raw.uppercased().replacingOccurrences(of: "=", with: " ")
            .split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }).map(String.init)
        guard !tokens.contains("NIL"),
              let vi = tokens.firstIndex(where: isPeriodToken),
              let valid = period(tokens[vi], reference: reference) else { return nil }

        var periods: [Period] = []
        var current = Period(kind: .base, start: valid.start, end: valid.end)
        var i = vi + 1
        while i < tokens.count {
            let t = tokens[i]
            if t.hasPrefix("FM"), t.count == 8, let start = fromTime(t, reference: reference) {
                periods.append(current)
                current = Period(kind: .from, start: start, end: valid.end)
                i += 1
                continue
            }
            if t == "BECMG" || t == "TEMPO" || (t.hasPrefix("PROB") && Int(t.dropFirst(4)) != nil) {
                var kind: Period.Kind = t == "BECMG" ? .becoming : .temporary
                var j = i
                if t.hasPrefix("PROB"), let p = Int(t.dropFirst(4)) {
                    if j + 1 < tokens.count, tokens[j + 1] == "TEMPO" { kind = .probabilityTemporary(p); j += 1 } else { kind = .probability(p) }
                }
                guard j + 1 < tokens.count, let w = period(tokens[j + 1], reference: reference) else { i = j + 1; continue }
                periods.append(current)
                current = Period(kind: kind, start: w.start, end: w.end)
                i = j + 2
                continue
            }
            // "1 1/2SM" is written as two tokens.
            if t.count == 1, let whole = Double(t), i + 1 < tokens.count, tokens[i + 1].hasSuffix("SM"), tokens[i + 1].contains("/"),
               let frac = statuteMiles(tokens[i + 1]) {
                current.conditions.visibilityM = Int(((whole + frac) * 1609.34).rounded())
                i += 2
                continue
            }
            apply(t, to: &current.conditions)
            i += 1
        }
        periods.append(current)

        // A prevailing group lasts until the next FM group starts.
        let fromStarts = periods.filter { $0.kind == .from }.map(\.start).sorted()
        for k in periods.indices where periods[k].kind == .base || periods[k].kind == .from {
            if let next = fromStarts.first(where: { $0 > periods[k].start }) { periods[k].end = next }
        }
        return Forecast(validFrom: valid.start, validTo: valid.end, periods: periods)
    }

    /// Reads one weather token into the group's conditions; anything it doesn't know is ignored.
    static func apply(_ t: String, to c: inout Conditions) {
        switch t {
        case "CAVOK":
            c.visibilityM = 10_000; c.clearsWeather = true; c.clearsCloud = true; c.weather = []; c.ceilingFt = nil
            return
        case "NSW":
            c.clearsWeather = true; c.weather = []
            return
        case "NSC", "SKC", "NCD", "CLR":
            c.clearsCloud = true; c.ceilingFt = nil
            return
        default: break
        }
        if let w = wind(t) { c.windKt = w.speed; c.gustKt = w.gust; return }
        if t.count == 4, t.allSatisfy(\.isNumber), let m = Int(t) { c.visibilityM = m >= 9999 ? 10_000 : m; return }
        if t.hasSuffix("SM"), let miles = statuteMiles(t) {
            c.visibilityM = t.hasPrefix("P") ? 10_000 : Int((miles * 1609.34).rounded())
            return
        }
        if let base = cloudCeiling(t) {
            c.ceilingFt = min(c.ceilingFt ?? .max, base)
            c.statesCloud = true
            return
        }
        if isCloudLayer(t) { c.statesCloud = true; return }
        if isWeather(t) { c.weather.append(t) }
    }

    static func isPeriodToken(_ t: String) -> Bool {
        let p = t.split(separator: "/")
        return p.count == 2 && p.allSatisfy { $0.count == 4 && $0.allSatisfy(\.isNumber) }
    }

    /// "1306/1412" → 13th 06:00 UTC to 14th 12:00 UTC.
    static func period(_ t: String, reference: Date) -> (start: Date, end: Date)? {
        guard isPeriodToken(t) else { return nil }
        let p = t.split(separator: "/").map(String.init)
        guard let d1 = Int(p[0].prefix(2)), let h1 = Int(p[0].suffix(2)), let d2 = Int(p[1].prefix(2)), let h2 = Int(p[1].suffix(2)),
              let s = resolve(day: d1, hour: h1, reference: reference),
              var e = resolve(day: d2, hour: h2, reference: s) else { return nil }
        if e <= s {
            // Only when the end falls in the next month after a start at the very end of one.
            guard let later = resolve(day: d2, hour: h2, reference: s.addingTimeInterval(15 * 86_400)), later > s else { return nil }
            e = later
        }
        guard e.timeIntervalSince(s) <= 36 * 3600 else { return nil }
        return (s, e)
    }

    /// "FM140830" → 14th 08:30 UTC.
    static func fromTime(_ t: String, reference: Date) -> Date? {
        let digits = t.dropFirst(2)
        guard digits.count == 6, digits.allSatisfy(\.isNumber),
              let d = Int(digits.prefix(2)), let h = Int(digits.dropFirst(2).prefix(2)), let m = Int(digits.suffix(2)) else { return nil }
        return resolve(day: d, hour: h, minute: m, reference: reference)
    }

    /// A day of the month and a UTC time, placed in the month (this, last or next) nearest to `reference`.
    static func resolve(day: Int, hour: Int, minute: Int = 0, reference: Date) -> Date? {
        guard (1...31).contains(day), (0...24).contains(hour), (0...59).contains(minute) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? .current
        let ref = cal.dateComponents([.year, .month], from: reference)
        guard let thisMonth = cal.date(from: DateComponents(year: ref.year, month: ref.month, day: 1)) else { return nil }
        var best: Date?
        for offset in [-1, 0, 1] {
            guard let m = cal.date(byAdding: .month, value: offset, to: thisMonth),
                  let days = cal.range(of: .day, in: .month, for: m), days.contains(day),
                  let dayStart = cal.date(byAdding: .day, value: day - 1, to: m) else { continue }
            let d = dayStart.addingTimeInterval(Double(hour) * 3600 + Double(minute) * 60)
            if let b = best, abs(b.timeIntervalSince(reference)) <= abs(d.timeIntervalSince(reference)) { continue }
            best = d
        }
        return best
    }

    /// "24015G28KT", "VRB03KT", "05008MPS" → speed and gust in knots.
    static func wind(_ t: String) -> (speed: Int, gust: Int?)? {
        let units: [(String, Double)] = [("KT", 1), ("MPS", 1.944), ("KMH", 0.54)]
        guard let unit = units.first(where: { t.hasSuffix($0.0) }) else { return nil }
        let body = t.dropLast(unit.0.count)
        guard body.count >= 5 else { return nil }
        let dir = body.prefix(3)
        guard dir == "VRB" || dir.allSatisfy(\.isNumber) else { return nil }
        let rest = body.dropFirst(3)
        let parts = rest.split(separator: "G", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let speed = Double(parts[0]), (2...3).contains(parts[0].count) else { return nil }
        var gust: Int?
        if parts.count == 2 {
            guard let g = Double(parts[1]), (2...3).contains(parts[1].count) else { return nil }
            gust = Int((g * unit.1).rounded())
        }
        return (Int((speed * unit.1).rounded()), gust)
    }

    /// "P6SM", "3SM", "1/2SM", "M1/4SM" → miles.
    static func statuteMiles(_ t: String) -> Double? {
        guard t.hasSuffix("SM") else { return nil }
        var s = String(t.dropLast(2))
        if s.hasPrefix("P") || s.hasPrefix("M") { s.removeFirst() }
        guard !s.isEmpty else { return nil }
        if s.contains("/") {
            let p = s.split(separator: "/").map(String.init)
            guard p.count == 2, let n = Double(p[0]), let d = Double(p[1]), d > 0 else { return nil }
            // "11/2SM" is one and a half miles written without the space.
            if p[0].count == 2, let whole = Double(String(p[0].prefix(1))), let num = Double(String(p[0].suffix(1))) { return whole + num / d }
            return n / d
        }
        return Double(s)
    }

    /// Height in feet of a broken or overcast layer, or vertical visibility ("BKN008", "OVC003CB", "VV002").
    static func cloudCeiling(_ t: String) -> Int? {
        for cover in ["BKN", "OVC", "VV"] where t.hasPrefix(cover) {
            let digits = t.dropFirst(cover.count).prefix(3)
            guard digits.count == 3, digits.allSatisfy(\.isNumber), let h = Int(digits) else { return nil }
            return h * 100
        }
        return nil
    }

    /// Any cloud group, ceiling or not ("FEW030", "SCT008", "BKN025CB").
    static func isCloudLayer(_ t: String) -> Bool {
        ["FEW", "SCT", "BKN", "OVC"].contains { cover in
            t.hasPrefix(cover) && t.dropFirst(3).prefix(3).count == 3 && t.dropFirst(3).prefix(3).allSatisfy(\.isNumber)
        }
    }

    private static let descriptors: Set<String> = ["MI", "PR", "BC", "DR", "BL", "SH", "TS", "FZ"]
    private static let phenomena: Set<String> = ["DZ", "RA", "SN", "SG", "IC", "PL", "GR", "GS", "UP", "BR", "FG", "FU", "VA",
                                                 "DU", "SA", "HZ", "PY", "PO", "SQ", "FC", "SS", "DS"]

    /// Present-weather codes such as "-RA", "+TSRA", "VCSH", "FG", "FZDZ".
    static func isWeather(_ t: String) -> Bool {
        var s = Substring(t)
        if s.hasPrefix("+") || s.hasPrefix("-") { s = s.dropFirst() }
        if s.hasPrefix("VC") { s = s.dropFirst(2) }
        guard !s.isEmpty, s.count % 2 == 0, s.count <= 8 else { return false }
        let chunks = chunked(s)
        guard chunks.allSatisfy({ descriptors.contains($0) || phenomena.contains($0) }) else { return false }
        return chunks.contains { phenomena.contains($0) } || chunks == ["TS"] || chunks == ["SH"]
    }

    private static func chunked(_ s: Substring) -> [String] {
        var out: [String] = []
        var i = s.startIndex
        while i < s.endIndex {
            let j = s.index(i, offsetBy: 2, limitedBy: s.endIndex) ?? s.endIndex
            out.append(String(s[i..<j]))
            i = j
        }
        return out
    }

    // MARK: Assessment

    /// What conditions like these usually mean for flights, and the main reason.
    static func assess(_ c: Conditions) -> (impact: Impact, hazard: Hazard?) {
        var best: (impact: Impact, hazard: Hazard?) = (.clear, nil)
        func consider(_ i: Impact, _ h: Hazard) { if i > best.impact { best = (i, h) } }

        var foggy = false
        for w in c.weather {
            let heavy = w.hasPrefix("+")
            var core = Substring(w)
            if core.hasPrefix("+") || core.hasPrefix("-") { core = core.dropFirst() }
            let nearby = core.hasPrefix("VC")
            if nearby { core = core.dropFirst(2) }
            let parts = Set(chunked(core))
            if parts.contains("TS") { consider(nearby ? .moderate : .severe, .thunderstorms) }
            if parts.contains("FZ") && (parts.contains("RA") || parts.contains("DZ")) { consider(.severe, .snowIce) }
            if parts.contains("SN") { consider(heavy ? .severe : .moderate, .snowIce) }
            if !parts.isDisjoint(with: Set(["PL", "GR", "GS", "IC", "SG"])) { consider(.moderate, .snowIce) }
            if parts.contains("SQ") || parts.contains("FC") { consider(.moderate, .strongWind) }
            if parts.contains("DS") || parts.contains("SS") { consider(heavy ? .severe : .moderate, .dust) }
            if parts.contains("FG") || parts.contains("BR") { foggy = !nearby || foggy }
            if parts.contains("RA") && heavy { consider(.minor, .heavyRain) }
            if (parts.contains("DU") || parts.contains("SA")) && !nearby { consider(.minor, .dust) }
        }
        if let v = c.visibilityM {
            if v < 550 { consider(.severe, foggy ? .denseFog : .lowVisibility) }
            else if v < 1500 { consider(.moderate, .lowVisibility) }
            else if v < 5000 { consider(.minor, .haze) }
        }
        if let h = c.ceilingFt {
            if h < 200 { consider(.severe, .lowCloud) }
            else if h < 500 { consider(.moderate, .lowCloud) }
            else if h < 1000 { consider(.minor, .lowCloud) }
        }
        let wind = c.windKt ?? 0, gust = c.gustKt ?? 0
        if gust >= 40 || wind >= 30 { consider(.moderate, .strongWind) }
        else if gust >= 30 || wind >= 25 { consider(.minor, .strongWind) }
        return best
    }

    /// Lays a change group over the conditions before it: only what the group states changes.
    static func merge(_ base: Conditions, _ change: Conditions) -> Conditions {
        var c = base
        if change.clearsWeather { c.weather = [] }
        if change.clearsCloud { c.ceilingFt = nil }
        if let v = change.visibilityM { c.visibilityM = v }
        if change.statesCloud { c.ceilingFt = change.ceilingFt }
        if !change.weather.isEmpty { c.weather = change.weather }
        if let w = change.windKt { c.windKt = w; c.gustKt = change.gustKt }
        c.clearsWeather = false
        c.clearsCloud = false
        c.statesCloud = false
        return c
    }

    /// The prevailing conditions at a time: the base group, then each FM (a full restatement) and BECMG (a change) up to then.
    static func prevailing(_ f: Forecast, at d: Date) -> Conditions {
        var c = f.periods.first { $0.kind == .base }?.conditions ?? Conditions()
        for p in f.periods.filter({ $0.kind == .from || $0.kind == .becoming }).sorted(by: { $0.start < $1.start }) where p.start <= d {
            c = p.kind == .from ? merge(Conditions(), p.conditions) : merge(c, p.conditions)
        }
        return c
    }

    /// The worst the forecast says for one moment, counting TEMPO and PROB groups.
    static func assessment(_ f: Forecast, at d: Date) -> Assessment {
        guard f.covers(d) else { return .calm }
        let base = prevailing(f, at: d)
        let a = assess(base)
        var best = Assessment(impact: a.impact, hazard: a.hazard, likelihood: .expected, probability: nil)
        for p in f.periods where p.isOverlay && p.start <= d && d < p.end {
            let o = assess(merge(base, p.conditions))
            let likelihood: Likelihood
            var probability: Int?
            switch p.kind {
            case .temporary: likelihood = .atTimes
            case .probability(let n), .probabilityTemporary(let n): likelihood = .possible; probability = n
            default: likelihood = .expected
            }
            if o.impact > best.impact || (o.impact == best.impact && o.impact > .clear && likelihood > best.likelihood) {
                best = Assessment(impact: o.impact, hazard: o.hazard, likelihood: likelihood, probability: probability)
            }
        }
        return best
    }

    /// Consecutive stretches with the same assessment, from `from` to `to`, clipped to the forecast's validity.
    static func windows(_ f: Forecast, from: Date, to: Date, step: TimeInterval = 1800) -> [Window] {
        let start = max(from, f.validFrom), end = min(to, f.validTo)
        guard end > start, step > 0 else { return [] }
        var out: [Window] = []
        var t = start
        while t < end {
            let next = min(end, t.addingTimeInterval(step))
            let a = assessment(f, at: t)
            if var last = out.last, last.assessment == a {
                last.end = next
                out[out.count - 1] = last
            } else {
                out.append(Window(start: t, end: next, assessment: a))
            }
            t = next
        }
        return out
    }

    /// Only the stretches that could slow flights down.
    static func concerns(_ f: Forecast, from: Date, to: Date) -> [Window] {
        windows(f, from: from, to: to).filter { $0.assessment.impact >= .minor }
    }

    /// The worst assessment within `margin` either side of a moment (a flight's departure or landing), or nil when the
    /// forecast doesn't reach that far.
    static func around(_ f: Forecast, _ d: Date, margin: TimeInterval = 3600) -> Assessment? {
        guard f.covers(d) else { return nil }
        var best = Assessment.calm
        var t = d.addingTimeInterval(-margin)
        while t <= d.addingTimeInterval(margin) {
            let a = assessment(f, at: t)
            if a.impact > best.impact || (a.impact == best.impact && a.impact > .clear && a.likelihood > best.likelihood) { best = a }
            t = t.addingTimeInterval(900)
        }
        return best
    }

    /// Minutes a forecast like this tends to add to a departure, scaled by how sure it is. Used by the delay forecast.
    static func expectedDelayMinutes(_ a: Assessment) -> Double {
        let base: Double
        switch a.impact {
        case .clear: return 0
        case .minor: base = 8
        case .moderate: base = 25
        case .severe: base = 50
        }
        switch a.likelihood {
        case .expected: return base
        case .atTimes: return base * 0.6
        case .possible: return base * Double(a.probability ?? 30) / 100
        }
    }
}
