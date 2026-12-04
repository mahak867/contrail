import Foundation

/// Free ADS-B positions from the OpenSky Network (anonymous access, rate limited).
enum OpenSky {
    static func position(icao24: String) async -> LivePosition? {
        let hex = icao24.lowercased().urlCode
        guard hex.count == 6, let url = URL(string: "https://opensky-network.org/api/states/all?icao24=\(hex)"),
              let j = try? await HTTP.json(url) as? JSONDict,
              let states = j["states"] as? [[Any]], let s = states.first, s.count > 10 else { return nil }
        func d(_ i: Int) -> Double? { (s[i] as? NSNumber)?.doubleValue }
        guard let lon = d(5), let lat = d(6) else { return nil }
        let onGround = (s[8] as? NSNumber)?.boolValue ?? false
        let reported = d(4).map { Date(timeIntervalSince1970: $0) } ?? .now
        return LivePosition(lat: lat, lon: lon,
                            altitudeFt: (d(13) ?? d(7)).map { $0 * 3.28084 },
                            groundSpeedKt: d(9).map { $0 * 1.943844 },
                            trackDeg: d(10),
                            verticalRateFpm: d(11).map { $0 * 196.85 },
                            onGround: onGround, reportedAt: reported, source: "OpenSky ADS-B")
    }
}

extension OpenSky {
    /// Applies a fix only if it is newer than the one we hold, and stamps it with the time the fix was taken.
    /// A missing fix never clears an existing position.
    static func apply(_ pos: LivePosition, to f: inout Flight) {
        if let cur = f.position, cur.reportedAt >= pos.reportedAt { return }
        f.position = pos
        f.setStamp(.position, source: pos.source, at: pos.reportedAt, changed: true)
    }
}

/// Another aircraft near the one you're following, from an OpenSky bounding-box query.
struct NearbyAircraft: Identifiable, Hashable {
    var id: String            // ICAO 24-bit address
    var callsign: String
    var coordinate: Coord
    var trackDeg: Double?
    var altitudeFt: Double?
    var onGround: Bool
}

extension OpenSky {
    /// All state vectors inside a box. Anonymous access is rate limited, so callers should poll no faster than every ~20 s.
    static func traffic(lamin: Double, lomin: Double, lamax: Double, lomax: Double, limit: Int = 150) async -> [NearbyAircraft] {
        let q = String(format: "lamin=%.3f&lomin=%.3f&lamax=%.3f&lomax=%.3f", lamin, lomin, lamax, lomax)
        guard let url = URL(string: "https://opensky-network.org/api/states/all?\(q)"),
              let j = try? await HTTP.json(url) as? JSONDict,
              let states = j["states"] as? [[Any]] else { return [] }
        var out: [NearbyAircraft] = []
        for s in states where s.count > 10 {
            func d(_ i: Int) -> Double? { (s[i] as? NSNumber)?.doubleValue }
            guard let hex = s[0] as? String, let lon = d(5), let lat = d(6) else { continue }
            let call = (s[1] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
            out.append(NearbyAircraft(id: hex, callsign: call.isEmpty ? hex.uppercased() : call, coordinate: Coord(lat: lat, lon: lon),
                                      trackDeg: d(10), altitudeFt: (d(13) ?? d(7)).map { $0 * 3.28084 },
                                      onGround: (s[8] as? NSNumber)?.boolValue ?? false))
            if out.count >= limit { break }
        }
        return out
    }
}

// MARK: - Weather (METAR / TAF from aviationweather.gov, no key)

struct AirportWeather: Hashable {
    var raw: String
    var category: String?      // VFR, MVFR, IFR, LIFR
    var tempC: Double?
    var windKt: Double?
    var gustKt: Double?
    var windDir: Double?
    var visibilitySM: Double?
    var weather: String?       // e.g. "+TSRA"
    var ceilingFt: Int?
    var observed: Date?
    var taf: String?

    /// Plain-language summary of what could slow flights down.
    var concerns: [String] {
        var c: [String] = []
        let wx = (weather ?? "").uppercased()
        if wx.contains("TS") { c.append(String(localized: "Thunderstorms")) }
        if wx.contains("SN") || wx.contains("FZ") { c.append(String(localized: "Snow or freezing precipitation (de-icing likely)")) }
        if wx.contains("FG") { c.append(String(localized: "Fog")) }
        if let g = gustKt, g >= 30 { c.append(String(localized: "Gusts to \(Int(g)) kt")) } else if let w = windKt, w >= 25 { c.append(String(localized: "Strong wind \(Int(w)) kt")) }
        if category == "IFR" || category == "LIFR" { c.append(String(localized: "Low clouds or visibility (\(category!))")) }
        return c
    }

    var severity: Double {
        var s = 0.0
        let wx = (weather ?? "").uppercased()
        if wx.contains("TS") { s += 0.5 }
        if wx.contains("SN") || wx.contains("FZ") { s += 0.4 }
        if category == "LIFR" { s += 0.35 } else if category == "IFR" { s += 0.2 }
        if (gustKt ?? 0) >= 35 { s += 0.25 }
        return min(1, s)
    }
}

enum AviationWeather {
    static func weather(for a: AirportRef) async -> AirportWeather? {
        let icao = a.icao.urlCode
        guard !icao.isEmpty,
              let url = URL(string: "https://aviationweather.gov/api/data/metar?ids=\(icao)&format=json&taf=true"),
              let arr = try? await HTTP.json(url) as? [JSONDict], let m = arr.first else { return nil }
        var w = AirportWeather(raw: m.str("rawOb") ?? "")
        w.category = m.str("fltCat")
        w.tempC = m.num("temp")
        w.windKt = m.num("wspd")
        w.gustKt = m.num("wgst")
        w.windDir = m.num("wdir")
        w.visibilitySM = m.num("visib")
        w.weather = m.str("wxString")
        w.ceilingFt = m.arr("clouds").filter { ["BKN", "OVC", "OVX"].contains($0.str("cover") ?? "") }.compactMap { $0.num("base") }.map { Int($0) }.min()
        w.observed = m.num("obsTime").map { Date(timeIntervalSince1970: $0) }
        w.taf = m.str("rawTaf")
        if w.taf == nil, let tu = URL(string: "https://aviationweather.gov/api/data/taf?ids=\(icao)&format=json"),
           let t = try? await HTTP.json(tu) as? [JSONDict] {
            w.taf = t.first?.str("rawTAF")
        }
        return w
    }
}

// MARK: - FAA National Airspace System status (US airports, no key)

struct FAAProgram: Hashable, Identifiable {
    var id: String { kind + airport + (reason ?? "") }
    var kind: String          // Ground Stop, Ground Delay Program, Arrival/Departure delay, Closure
    var airport: String       // FAA code (matches IATA for most large airports)
    var reason: String?
    var detail: String?
    var averageMinutes: Int?

    /// `kind` is a stable English identifier (it is compared in several places); this is the text to show.
    var kindLabel: String {
        switch kind {
        case "Ground stop": return String(localized: "Ground stop")
        case "Ground delay program": return String(localized: "Ground delay program")
        case "Airport closure": return String(localized: "Airport closure")
        case "Arrival delays": return String(localized: "Arrival delays")
        case "Departure delays": return String(localized: "Departure delays")
        case "Arrival/departure delays": return String(localized: "Arrival/departure delays")
        default: return kind
        }
    }

    var plain: String {
        var s = kindLabel
        if let a = averageMinutes { s += ", " + String(localized: "averaging \(Fmt.duration(Double(a) * 60))") }
        if let r = reason { s += ". " + String(localized: "Reason: \(r.lowercased())") }
        return s
    }
}

final class FAAStatus: NSObject, XMLParserDelegate {
    static func current() async -> [FAAProgram] {
        guard let url = URL(string: "https://nasstatus.faa.gov/api/airport-status-information"),
              let data = try? await HTTP.get(url, headers: ["Accept": "application/xml"]) else { return [] }
        let p = FAAStatus()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.programs
    }

    private var programs: [FAAProgram] = []
    private var typeName = ""
    private var inName = false
    private var record: [String: String]?
    private var text = ""
    private var adType: String?
    private let recordElements: Set<String> = ["Program", "Ground_Delay", "Delay", "Airport"]

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
        text = ""
        if el == "Name" && record == nil { inName = true }
        if recordElements.contains(el) && record == nil { record = [:] }
        if el == "Arrival_Departure" { adType = attributes["Type"] }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inName && el == "Name" { typeName = t; inName = false }
        if record != nil && !t.isEmpty && !recordElements.contains(el) { record?[el] = t }
        if recordElements.contains(el), let r = record, let arpt = r["ARPT"] {
            let kind: String
            switch typeName.lowercased() {
            case let n where n.contains("ground stop"): kind = "Ground stop"
            case let n where n.contains("ground delay"): kind = "Ground delay program"
            case let n where n.contains("closure"): kind = "Airport closure"
            default: kind = "\(adType ?? "Arrival/departure") delays"
            }
            let avg = DateParse.minutes(fromPhrase: r["Avg"]) ?? DateParse.minutes(fromPhrase: r["Max"])
            let detail = [r["Min"].map { "min \($0)" }, r["Max"].map { "max \($0)" }, r["End_Time"].map { "until \($0)" }, r["Trend"]]
                .compactMap { $0 }.joined(separator: ", ")
            programs.append(FAAProgram(kind: kind, airport: arpt, reason: r["Reason"], detail: detail.isEmpty ? nil : detail, averageMinutes: avg))
            record = nil
        }
        text = ""
    }
}
