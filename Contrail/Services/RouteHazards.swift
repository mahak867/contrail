import Foundation

/// Turbulence, icing, thunderstorm and ash hazards near a flight's planned route, from the Aviation Weather Center's
/// free Data API (aviationweather.gov, no key): SIGMETs (worldwide), G-AIRMETs (contiguous US) and pilot reports
/// (mainly the US and the North Atlantic).
///
/// Everything here but `HazardFeed` is pure: the route is sampled every 50 km along the great circle with a typical
/// climb, cruise and descent, each sample gets the time the plane should pass it, and a report counts when it is valid
/// then, covers that height (with a margin) and lies on or near the line. Nothing here ever says a flight will be smooth:
/// an empty answer only means nothing was reported.
enum RouteHazards {
    enum Kind: String, CaseIterable { case turbulence, icing, thunderstorms, ash }

    enum Severity: Int, Comparable, CaseIterable {
        case light = 1, moderate, severe
        static func < (a: Severity, b: Severity) -> Bool { a.rawValue < b.rawValue }
    }

    enum Source: String, CaseIterable { case sigmet, gairmet, pirep }

    /// One report as read from the Data API, before it is matched to a route.
    struct Report: Equatable, Identifiable {
        var id: String
        var source: Source
        var kind: Kind
        var severity: Severity?
        /// The outline of a SIGMET or G-AIRMET area (two points for a line), or the one point of a pilot report.
        var area: [Coord]
        /// Lowest and highest altitude it covers, in feet. Nil base is the surface; nil top is "up to any height".
        var baseFt: Double?
        var topFt: Double?
        var validFrom: Date
        var validTo: Date
        /// When a pilot report was made.
        var observed: Date?
        var aircraftType: String?
        var raw: String?
    }

    /// One sample of the planned route.
    struct RoutePoint: Equatable {
        var coord: Coord
        /// 0 at departure, 1 at arrival.
        var fraction: Double
        var altitudeFt: Double
        /// When the plane should be here.
        var time: Date
    }

    /// A report that touches the part of the route still to fly.
    struct Finding: Equatable, Identifiable {
        var report: Report
        /// Minutes after takeoff when the route first meets it.
        var startMinutes: Int
        /// About how long the route stays in or near it (0 for a pilot report).
        var durationMinutes: Int
        /// Where along the route it starts.
        var fraction: Double
        /// The route point where it starts, for naming a place.
        var coord: Coord
        /// Distance between the route and the report, km; 0 when the route goes through it.
        var distanceKm: Double
        /// Reports of the same kind merged into this one (several pilots, or a G-AIRMET's forecast hours).
        var count: Int = 1

        var id: String { report.id }
        var endMinutes: Int { startMinutes + durationMinutes }
    }

    /// Which feeds reach this route at all.
    struct Coverage: Equatable {
        var gairmet: Bool
        var pireps: Bool
    }

    static let stepKm = 50.0
    /// How close an area must come to the route.
    static let corridorKm = 40.0
    /// How close a pilot report must be to the route.
    static let pirepCorridorKm = 80.0
    /// Height margin around an area's band.
    static let levelMarginFt = 3_000.0
    /// Height margin around a pilot report's level.
    static let pirepLevelMarginFt = 4_000.0
    /// Pilot reports older than this are left out.
    static let pirepMaxAge: TimeInterval = 3 * 3600
    /// An area counts this long before and after its stated validity (forecasts are reissued; times are estimates).
    static let timeSlack: TimeInterval = 3600
    /// Forecasts reach a few hours ahead, so nothing is fetched earlier than this before takeoff.
    static let lookahead: TimeInterval = 12 * 3600
    /// Reports of one kind this close together along the route become one line.
    static let mergeMinutes = 30

    // MARK: Route profile

    /// A typical cruising height for the distance.
    static func cruiseFt(distanceKm d: Double) -> Double {
        d < 300 ? 18_000 : d < 800 ? 28_000 : d < 1_500 ? 34_000 : 37_000
    }

    /// Height `s` km along a route of `d` km: a climb over the first 180 km, a descent over the last 220 km.
    static func altitudeFt(at s: Double, of d: Double) -> Double {
        let cruise = cruiseFt(distanceKm: d)
        return max(0, min(cruise, cruise * s / 180, cruise * (d - s) / 220))
    }

    static func profile(_ f: Flight, stepKm: Double = stepKm) -> [RoutePoint] {
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        let d = GeoMath.distanceKm(a, b)
        let n = max(1, Int((d / stepKm).rounded(.up)))
        let t0 = FlightClock.takeoff(f), t1 = FlightClock.landing(f)
        let span = max(60, t1.timeIntervalSince(t0))
        return (0...n).map { i -> RoutePoint in
            let fr = Double(i) / Double(n)
            return RoutePoint(coord: GeoMath.interpolate(a, b, fr), fraction: fr,
                              altitudeFt: altitudeFt(at: d * fr, of: d), time: t0.addingTimeInterval(span * fr))
        }
    }

    /// G-AIRMETs cover the contiguous US; pilot reports come mainly from North America and the North Atlantic.
    static func coverage(_ f: Flight) -> Coverage {
        let pts = profile(f, stepKm: 150).map(\.coord)
        let conus = pts.contains { $0.lat >= 24 && $0.lat <= 50 && $0.lon >= -126 && $0.lon <= -66 }
        let pireps = pts.contains { $0.lat >= 15 && $0.lat <= 72 && $0.lon >= -170 && $0.lon <= -10 }
        return Coverage(gairmet: conus, pireps: pireps)
    }

    /// The box to ask for pilot reports in (min lat, min lon, max lat, max lon), a little wider than the route.
    /// Nil when the route crosses the date line, where one box would cover the whole world.
    static func searchBox(_ f: Flight, marginDeg: Double = 1.5) -> (minLat: Double, minLon: Double, maxLat: Double, maxLon: Double)? {
        let pts = profile(f, stepKm: 100).map(\.coord)
        guard let first = pts.first else { return nil }
        var box = (minLat: first.lat, minLon: first.lon, maxLat: first.lat, maxLon: first.lon)
        for p in pts {
            box.minLat = min(box.minLat, p.lat); box.maxLat = max(box.maxLat, p.lat)
            box.minLon = min(box.minLon, p.lon); box.maxLon = max(box.maxLon, p.lon)
        }
        guard box.maxLon - box.minLon <= 180 else { return nil }
        return (max(-90, box.minLat - marginDeg), max(-180, box.minLon - marginDeg),
                min(90, box.maxLat + marginDeg), min(180, box.maxLon + marginDeg))
    }

    // MARK: Geometry

    /// `c` in km east and north of `origin`, with longitudes wrapped so areas over the date line work.
    static func local(_ c: Coord, around o: Coord) -> (x: Double, y: Double) {
        var dLon = (c.lon - o.lon).truncatingRemainder(dividingBy: 360)
        if dLon > 180 { dLon -= 360 } else if dLon < -180 { dLon += 360 }
        return (dLon * 111.32 * cos(GeoMath.rad(o.lat)), (c.lat - o.lat) * 110.57)
    }

    /// Point in polygon (even-odd rule), worked out around the point itself.
    static func contains(_ polygon: [Coord], _ p: Coord) -> Bool {
        guard polygon.count >= 3 else { return false }
        let pts = polygon.map { local($0, around: p) }
        var inside = false
        var j = pts.count - 1
        for i in 0..<pts.count {
            let a = pts[i], b = pts[j]
            if (a.y > 0) != (b.y > 0) {
                let x = a.x + (0 - a.y) * (b.x - a.x) / (b.y - a.y)
                if x > 0 { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Distance in km from the origin to the segment a–b (both in local km).
    static func segmentDistance(_ a: (x: Double, y: Double), _ b: (x: Double, y: Double)) -> Double {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        let t = len2 > 0 ? max(0, min(1, -(a.x * dx + a.y * dy) / len2)) : 0
        let x = a.x + t * dx, y = a.y + t * dy
        return (x * x + y * y).squareRoot()
    }

    /// Km from `p` to an area: 0 inside, else to the nearest edge. One point is a plain distance.
    static func distanceKm(from p: Coord, to area: [Coord]) -> Double {
        guard let first = area.first else { return .infinity }
        if area.count == 1 { return GeoMath.distanceKm(p, first) }
        if contains(area, p) { return 0 }
        let pts = area.map { local($0, around: p) }
        var best = Double.infinity
        let edges = area.count == 2 ? 1 : pts.count
        for i in 0..<edges {
            best = min(best, segmentDistance(pts[i], pts[(i + 1) % pts.count]))
        }
        return best
    }

    static func levelMatches(_ r: Report, altitudeFt: Double) -> Bool {
        let margin = r.source == .pirep ? pirepLevelMarginFt : levelMarginFt
        let base = r.baseFt ?? 0, top = r.topFt ?? 60_000
        return altitudeFt >= base - margin && altitudeFt <= top + margin
    }

    // MARK: Matching

    private static func minutes(_ t: TimeInterval) -> Int { max(0, Int((t / 60).rounded())) }

    /// The reports that touch the part of the route still to fly, earliest first; reports of the same kind close
    /// together along the route are merged into one line.
    static func findings(_ reports: [Report], for f: Flight, now: Date) -> [Finding] {
        let route = profile(f)
        guard route.count >= 2 else { return [] }
        let ahead = route.filter { $0.time >= now.addingTimeInterval(-10 * 60) }
        guard !ahead.isEmpty else { return [] }
        let takeoff = route[0].time
        let step = route[1].time.timeIntervalSince(route[0].time)
        var out: [Finding] = []
        for r in reports {
            if r.source == .pirep {
                guard let sev = r.severity, sev >= .moderate, let obs = r.observed, let pt = r.area.first else { continue }
                let age = now.timeIntervalSince(obs)
                guard age <= pirepMaxAge, age >= -10 * 60 else { continue }
                guard let near = ahead.min(by: { GeoMath.distanceKm($0.coord, pt) < GeoMath.distanceKm($1.coord, pt) }) else { continue }
                let dist = GeoMath.distanceKm(near.coord, pt)
                guard dist <= pirepCorridorKm, levelMatches(r, altitudeFt: near.altitudeFt) else { continue }
                out.append(Finding(report: r, startMinutes: minutes(near.time.timeIntervalSince(takeoff)), durationMinutes: 0,
                                   fraction: near.fraction, coord: near.coord, distanceKm: dist))
            } else {
                let lo = r.validFrom.addingTimeInterval(-timeSlack), hi = r.validTo.addingTimeInterval(timeSlack)
                var hits: [(point: RoutePoint, km: Double)] = []
                for p in ahead where p.time >= lo && p.time <= hi && levelMatches(r, altitudeFt: p.altitudeFt) {
                    let km = distanceKm(from: p.coord, to: r.area)
                    if km <= corridorKm { hits.append((p, km)) }
                }
                guard let first = hits.first, let last = hits.last else { continue }
                out.append(Finding(report: r, startMinutes: minutes(first.point.time.timeIntervalSince(takeoff)),
                                   durationMinutes: minutes(last.point.time.timeIntervalSince(first.point.time) + step),
                                   fraction: first.point.fraction, coord: first.point.coord,
                                   distanceKm: hits.map { $0.km }.min() ?? 0))
            }
        }
        return merged(out)
    }

    /// Same source, kind and severity within `mergeMinutes` of each other become one finding spanning both.
    static func merged(_ list: [Finding]) -> [Finding] {
        let sorted = list.sorted { ($0.startMinutes, $0.id) < ($1.startMinutes, $1.id) }
        var out: [Finding] = []
        for f in sorted {
            if let i = out.lastIndex(where: { $0.report.source == f.report.source && $0.report.kind == f.report.kind
                && $0.report.severity == f.report.severity && f.startMinutes <= $0.endMinutes + mergeMinutes }) {
                let end = max(out[i].endMinutes, f.endMinutes)
                out[i].durationMinutes = end - out[i].startMinutes
                out[i].distanceKm = min(out[i].distanceKm, f.distanceKm)
                out[i].count += f.count
                // Keep the newest pilot report as the one described.
                if let a = out[i].report.observed, let b = f.report.observed, b > a {
                    var newer = f.report
                    newer.id = out[i].report.id
                    out[i].report = newer
                }
            } else {
                out.append(f)
            }
        }
        return out.sorted { a, b in
            a.startMinutes != b.startMinutes ? a.startMinutes < b.startMinutes : (a.report.severity ?? .light) > (b.report.severity ?? .light)
        }
    }

    /// The strongest severity among the findings.
    static func worst(_ list: [Finding]) -> Severity? { list.compactMap(\.report.severity).max() }

    // MARK: Reading the Data API

    /// The first of `keys` that holds a value (JSON nulls skipped).
    static func value(_ d: JSONDict, _ keys: [String]) -> Any? {
        for k in keys { if let v = d[k], !(v is NSNull) { return v } }
        return nil
    }

    /// Feet from a number or text: "SFC" is 0, "FL350" and small numbers (600 or less) are hundreds of feet.
    static func feet(_ v: Any?) -> Double? {
        if let n = v as? NSNumber {
            let x = n.doubleValue
            return x <= 600 ? x * 100 : x
        }
        guard let s0 = v as? String else { return nil }
        let s = s0.uppercased().trimmingCharacters(in: .whitespaces)
        if s == "SFC" || s == "SURFACE" || s == "GND" { return 0 }
        if s.hasPrefix("FL"), let n = Double(s.dropFirst(2)) { return n * 100 }
        if let n = Double(s) { return n <= 600 ? n * 100 : n }
        return nil
    }

    /// A time from Unix seconds (or milliseconds) or ISO text.
    static func date(_ v: Any?) -> Date? {
        if let n = v as? NSNumber {
            let x = n.doubleValue
            return Date(timeIntervalSince1970: x > 100_000_000_000 ? x / 1000 : x)
        }
        guard let s = v as? String, !s.isEmpty else { return nil }
        if let x = Double(s) { return Date(timeIntervalSince1970: x > 100_000_000_000 ? x / 1000 : x) }
        return DateParse.parse(s)
    }

    private static func number(_ v: Any) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s) }
        return nil
    }

    /// An outline from `[{lat, lon}]`, a list of such lists (the first ring is used), or `[[a, b]]` pairs (a value
    /// over 90 marks the longitude).
    static func coords(_ v: Any?) -> [Coord] {
        if let arr = v as? [JSONDict] {
            return arr.compactMap { d -> Coord? in
                guard let la = d.num("lat"), let lo = d.num("lon") else { return nil }
                return Coord(lat: la, lon: lo)
            }
        }
        if let rings = v as? [[JSONDict]], let ring = rings.first { return coords(ring) }
        if let pairs = v as? [[Any]] {
            return pairs.compactMap { p -> Coord? in
                guard p.count >= 2, let a = number(p[0]), let b = number(p[1]) else { return nil }
                return abs(a) > 90 ? Coord(lat: b, lon: a) : Coord(lat: a, lon: b)
            }
        }
        return []
    }

    /// The strongest intensity word in a text: SEV or EXTRM, MOD, LGT. "NEG" and "SMTH" give nil.
    static func severity(fromText s: String) -> Severity? {
        let u = s.uppercased()
        if u.contains("SEV") || u.contains("EXTRM") || u.contains("EXTREME") { return .severe }
        if u.contains("MOD") { return .moderate }
        if u.contains("LGT") || u.contains("LIGHT") || u.contains("TRACE") || u.contains("TRC") { return .light }
        return nil
    }

    /// The hazard a SIGMET is for; nil for ones that don't touch a cruising airliner's ride (IFR, dust and so on).
    static func kind(sigmetHazard h: String) -> Kind? {
        let u = h.uppercased()
        if u.contains("TURB") || u == "MTW" { return .turbulence }
        if u.contains("ICE") || u.contains("ICING") { return .icing }
        if u.contains("CONV") || u.hasPrefix("TS") || u == "TC" { return .thunderstorms }
        if u == "VA" || u.contains("ASH") { return .ash }
        return nil
    }

    /// The part of a raw pilot report after "/TB " or "/IC ", up to the next slash.
    static func segment(_ raw: String, _ tag: String) -> String {
        guard let r = raw.range(of: "/\(tag) ") else { return "" }
        return String(raw[r.upperBound...].prefix { $0 != "/" })
    }

    private static func stableID(_ parts: [String]) -> String { parts.joined(separator: "|") }

    /// SIGMETs from `/api/data/isigmet` or `/api/data/airsigmet` (format=json). Outlooks are left out.
    static func parseSIGMETs(_ json: Any, now: Date) -> [Report] {
        guard let arr = json as? [JSONDict] else { return [] }
        return arr.compactMap { d -> Report? in
            guard let hz = d.str("hazard"), let k = kind(sigmetHazard: hz) else { return nil }
            let type = (d.str("airSigmetType") ?? "SIGMET").uppercased()
            if type.contains("OUTLOOK") { return nil }
            let area = coords(value(d, ["coords", "points"]))
            guard !area.isEmpty else { return nil }
            let raw = d.str("rawAirSigmet") ?? d.str("rawSigmet")
            let isAirmet = type.contains("AIRMET")
            let words = [d.str("severity"), d.str("qualifier")].compactMap { $0 }.joined(separator: " ")
            let fromRaw = severity(fromText: raw ?? "").flatMap { $0 == .light ? nil : $0 }
            let sev = severity(fromText: words) ?? fromRaw ?? (isAirmet ? .moderate : .severe)
            let from = date(value(d, ["validTimeFrom", "validFrom"])) ?? now
            let to = date(value(d, ["validTimeTo", "validTo"])) ?? from.addingTimeInterval(4 * 3600)
            let base = feet(value(d, ["altitudeLow1", "altitudeLow2", "base", "bottom"]))
            let top = feet(value(d, ["altitudeHi1", "altitudeHi2", "top"]))
            let key = d.str("isigmetId") ?? d.str("airSigmetId") ?? d.str("seriesId") ?? ""
            let id = stableID(["sigmet", d.str("icaoId") ?? d.str("firId") ?? "", key, hz, String(Int(from.timeIntervalSince1970)),
                               String(format: "%.2f,%.2f", area[0].lat, area[0].lon)])
            return Report(id: id, source: .sigmet, kind: k, severity: sev, area: area, baseFt: base, topFt: top,
                          validFrom: from, validTo: max(to, from), observed: nil, aircraftType: nil, raw: raw)
        }
    }

    /// G-AIRMETs from `/api/data/gairmet` (format=json): turbulence (high and low) and icing. Each is a snapshot at
    /// one forecast time, so it counts for 90 minutes either side.
    static func parseGAIRMETs(_ json: Any, now: Date) -> [Report] {
        guard let arr = json as? [JSONDict] else { return [] }
        return arr.compactMap { d -> Report? in
            guard let hz = d.str("hazard")?.uppercased() else { return nil }
            let kind: Kind
            if hz.hasPrefix("TURB") { kind = .turbulence } else if hz == "ICE" { kind = .icing } else { return nil }
            let area = coords(value(d, ["coords", "points"]))
            guard area.count >= 2 else { return nil }
            let at = date(value(d, ["validTime", "forecastTime"]))
                ?? date(value(d, ["issueTime", "receiptTime"])).map { $0.addingTimeInterval((d.num("forecastHour") ?? 0) * 3600) }
                ?? now
            let sev = severity(fromText: d.str("severity") ?? "") ?? .moderate
            let id = stableID(["gairmet", d.str("tag") ?? "", hz, String(Int(at.timeIntervalSince1970)),
                               String(format: "%.2f,%.2f", area[0].lat, area[0].lon)])
            return Report(id: id, source: .gairmet, kind: kind, severity: sev, area: area,
                          baseFt: feet(value(d, ["base", "bottom", "altitudeLow"])), topFt: feet(value(d, ["top", "altitudeHi"])),
                          validFrom: at.addingTimeInterval(-90 * 60), validTo: at.addingTimeInterval(90 * 60),
                          observed: nil, aircraftType: nil, raw: nil)
        }
    }

    /// Pilot reports from `/api/data/pirep` (format=json). One report can give both turbulence and icing; reports of
    /// smooth air ("NEG", "SMTH") give nothing.
    static func parsePIREPs(_ json: Any) -> [Report] {
        guard let arr = json as? [JSONDict] else { return [] }
        return arr.flatMap { d -> [Report] in
            guard let lat = d.num("lat"), let lon = d.num("lon") else { return [] }
            let raw = d.str("rawOb") ?? ""
            let obs = date(value(d, ["obsTime", "receiptTime"]))
            let level = feet(value(d, ["fltLvl", "fltlvl", "flightLevel"]))
            let ac = d.str("acType")
            let id = stableID(["pirep", String(format: "%.3f,%.3f", lat, lon), String(Int(obs?.timeIntervalSince1970 ?? 0)), ac ?? ""])
            var out: [Report] = []
            let tbWords = [d.str("tbInt1"), d.str("tbInt2")].compactMap { $0 }.joined(separator: " ")
            if let tb = severity(fromText: tbWords) ?? severity(fromText: segment(raw, "TB")) {
                out.append(Report(id: id + "|tb", source: .pirep, kind: .turbulence, severity: tb, area: [Coord(lat: lat, lon: lon)],
                                  baseFt: feet(value(d, ["tbBas1"])) ?? level, topFt: feet(value(d, ["tbTop1"])) ?? level,
                                  validFrom: obs ?? .distantPast, validTo: obs ?? .distantPast, observed: obs, aircraftType: ac, raw: raw))
            }
            let icWords = [d.str("icgInt1"), d.str("icgInt2"), d.str("icIntens1")].compactMap { $0 }.joined(separator: " ")
            if let ic = severity(fromText: icWords) ?? severity(fromText: segment(raw, "IC")) {
                out.append(Report(id: id + "|ic", source: .pirep, kind: .icing, severity: ic, area: [Coord(lat: lat, lon: lon)],
                                  baseFt: feet(value(d, ["icgBas1", "icBas1"])) ?? level, topFt: feet(value(d, ["icgTop1", "icTop1"])) ?? level,
                                  validFrom: obs ?? .distantPast, validTo: obs ?? .distantPast, observed: obs, aircraftType: ac, raw: raw))
            }
            return out
        }
    }

    // MARK: Sample data for screenshots

    /// Made-up hazards along a flight's route (a SIGMET, a G-AIRMET and a pilot report), for screenshot runs.
    static func demoReports(for f: Flight, now: Date) -> [Report] {
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        func box(_ fr: Double, _ km: Double) -> [Coord] {
            let c = GeoMath.interpolate(a, b, fr)
            return [45.0, 135, 225, 315].map { GeoMath.destination(from: c, bearingDeg: $0, distanceKm: km) }
        }
        let cruise = cruiseFt(distanceKm: f.distanceKm)
        let start = min(now, FlightClock.takeoff(f)).addingTimeInterval(-3600)
        let end = max(now, FlightClock.landing(f)).addingTimeInterval(3600)
        let seen = now.addingTimeInterval(-38 * 60)
        return [
            Report(id: "demo-sigmet", source: .sigmet, kind: .turbulence, severity: .severe, area: box(0.6, 220),
                   baseFt: 30_000, topFt: 39_000, validFrom: start, validTo: end, observed: nil, aircraftType: nil, raw: nil),
            Report(id: "demo-pirep", source: .pirep, kind: .turbulence, severity: .moderate, area: [GeoMath.interpolate(a, b, 0.74)],
                   baseFt: cruise - 2_000, topFt: cruise - 2_000, validFrom: seen, validTo: seen, observed: seen, aircraftType: "B738", raw: nil),
            Report(id: "demo-gairmet", source: .gairmet, kind: .icing, severity: .moderate, area: box(0.98, 150),
                   baseFt: 10_000, topFt: 24_000, validFrom: start, validTo: end, observed: nil, aircraftType: nil, raw: nil),
        ]
    }
}

// MARK: - Network

/// The thin network part: four or five GETs through `HTTP` (cached for 30 minutes, 15 for pilot reports, with its
/// backoff), well inside the Data API's limit of 100 requests a minute. The worldwide SIGMET lists are shared by every
/// flight, so a second card costs at most one request.
enum HazardFeed {
    struct Result: Equatable {
        var reports: [RouteHazards.Report]
        /// Feeds that were asked and didn't answer.
        var failed: Set<RouteHazards.Source>
        var coverage: RouteHazards.Coverage
    }

    static let base = "https://aviationweather.gov/api/data/"
    static let ttl: TimeInterval = 30 * 60
    static let pirepTTL: TimeInterval = 15 * 60

    private enum Fetched {
        case ok(Any), empty, failed, skipped

        var failed: Bool { if case .failed = self { return true }; return false }
        var json: Any? { if case .ok(let j) = self { return j }; return nil }
    }

    private static func fetch(_ path: String, ttl: TimeInterval, enabled: Bool = true) async -> Fetched {
        guard enabled else { return .skipped }
        guard let url = URL(string: base + path) else { return .failed }
        do {
            return .ok(try await HTTP.json(url, ttl: ttl))
        } catch NetError.notFound {
            return .empty   // 204: a valid question with nothing to report
        } catch {
            return .failed
        }
    }

    static func load(for f: Flight, now: Date = .now) async -> Result {
        let cov = RouteHazards.coverage(f)
        let box = RouteHazards.searchBox(f)
        let pirepPath = box.map {
            "pirep?format=json&age=3&bbox=" + String(format: "%.1f,%.1f,%.1f,%.1f", $0.minLat, $0.minLon, $0.maxLat, $0.maxLon)
        } ?? ""
        async let intl = fetch("isigmet?format=json", ttl: ttl)
        async let domestic = fetch("airsigmet?format=json", ttl: ttl, enabled: cov.pireps)
        async let tango = fetch("gairmet?type=tango&format=json", ttl: ttl, enabled: cov.gairmet)
        async let zulu = fetch("gairmet?type=zulu&format=json", ttl: ttl, enabled: cov.gairmet)
        async let pireps = fetch(pirepPath, ttl: pirepTTL, enabled: cov.pireps && box != nil)
        let (i, d, t, z, p) = await (intl, domestic, tango, zulu, pireps)

        var reports: [RouteHazards.Report] = []
        var failed = Set<RouteHazards.Source>()
        for s in [i, d] { if let j = s.json { reports += RouteHazards.parseSIGMETs(j, now: now) } }
        if i.failed && (d.failed || !cov.pireps) { failed.insert(.sigmet) }
        for g in [t, z] { if let j = g.json { reports += RouteHazards.parseGAIRMETs(j, now: now) } }
        if t.failed || z.failed { failed.insert(.gairmet) }
        if let j = p.json { reports += RouteHazards.parsePIREPs(j) }
        if p.failed { failed.insert(.pirep) }
        // The same SIGMET can come from both lists.
        var seen = Set<String>()
        reports = reports.filter { seen.insert($0.id).inserted }
        return Result(reports: reports, failed: failed, coverage: cov)
    }

    /// The nearest sizeable place to a point on the route, for "near Denver". Nil far from any (over the ocean).
    static func nearestPlace(_ c: Coord, withinKm limit: Double = 250) -> String? {
        var best: (place: String, km: Double)?
        // The airport list puts large airports first, so the first part names the places people know.
        for a in AirportDatabase.shared.all.prefix(1500) {
            let km = GeoMath.distanceKm(c, a.coordinate)
            if km < (best?.km ?? limit) { best = (a.city.isEmpty ? a.code : a.city, km) }
        }
        return best?.place
    }
}
