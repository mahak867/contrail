import Foundation

/// Free ADS-B positions from the OpenSky Network (anonymous access, rate limited).
enum OpenSky {
    static func position(icao24: String) async -> LivePosition? {
        let hex = icao24.lowercased().urlCode
        guard hex.count == 6, let url = URL(string: "https://opensky-network.org/api/states/all?icao24=\(hex)"),
              // The inbound leg and the live position can ask for the same aircraft within one refresh.
              let j = try? await HTTP.json(url, ttl: 10) else { return nil }
        return parsePosition(j)
    }

    /// The first state vector of an answer as a position, or nil when it has no usable one. A state vector is a list
    /// read by place (4 last contact, 5 lon, 6 lat, 7 barometric height, 8 on ground, 9 speed, 10 track, 11 climb,
    /// 13 GPS height); a short or odd one gives nil for what it lacks instead of reading past its end.
    static func parsePosition(_ json: Any, now: Date = .now) -> LivePosition? {
        guard let j = json as? JSONDict, let states = j["states"] as? [[Any]], let s = states.first, s.count > 10 else { return nil }
        guard let lon = number(s, 5), let lat = number(s, 6) else { return nil }
        let reported = number(s, 4).map { Date(timeIntervalSince1970: $0) } ?? now
        return LivePosition(lat: lat, lon: lon,
                            altitudeFt: (number(s, 13) ?? number(s, 7)).map { $0 * 3.28084 },
                            groundSpeedKt: number(s, 9).map { $0 * 1.943844 },
                            trackDeg: number(s, 10),
                            verticalRateFpm: number(s, 11).map { $0 * 196.85 },
                            onGround: flag(s, 8), reportedAt: reported, source: "OpenSky ADS-B")
    }

    /// The number at `index` of a state vector, or nil when the list is shorter or the value isn't a number.
    static func number(_ state: [Any], _ index: Int) -> Double? {
        guard state.indices.contains(index) else { return nil }
        return (state[index] as? NSNumber)?.doubleValue
    }

    private static func text(_ state: [Any], _ index: Int) -> String? {
        guard state.indices.contains(index) else { return nil }
        return state[index] as? String
    }

    private static func flag(_ state: [Any], _ index: Int) -> Bool {
        guard state.indices.contains(index) else { return false }
        return (state[index] as? NSNumber)?.boolValue ?? false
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
              let j = try? await HTTP.json(url) else { return [] }
        return parseTraffic(j, limit: limit)
    }

    /// Every plane in an answer with a place, at most `limit`. Short or odd state vectors are read as far as they go.
    static func parseTraffic(_ json: Any, limit: Int = 150) -> [NearbyAircraft] {
        guard let j = json as? JSONDict, let states = j["states"] as? [[Any]] else { return [] }
        var out: [NearbyAircraft] = []
        for s in states where s.count > 10 {
            guard out.count < limit else { break }
            guard let hex = text(s, 0), let lon = number(s, 5), let lat = number(s, 6) else { continue }
            let call = text(s, 1)?.trimmingCharacters(in: .whitespaces) ?? ""
            out.append(NearbyAircraft(id: hex, callsign: call.isEmpty ? hex.uppercased() : call, coordinate: Coord(lat: lat, lon: lon),
                                      trackDeg: number(s, 10), altitudeFt: (number(s, 13) ?? number(s, 7)).map { $0 * 3.28084 },
                                      onGround: flag(s, 8)))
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
              let arr = try? await HTTP.json(url, ttl: 300) as? [JSONDict], let m = arr.first else { return nil }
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
           let t = try? await HTTP.json(tu, ttl: 1800) as? [JSONDict] {
            w.taf = t.first?.str("rawTAF")
        }
        return w
    }
}
