import Foundation

/// The kinds of place the airport guide looks for near your gate, from OpenStreetMap.
enum GuidePlaceKind: String, Codable, CaseIterable, Identifiable {
    case lounge, food, pharmacy, charging, quiet

    var id: String { rawValue }

    /// Plural heading, for the filter chips on the guide page.
    var label: String {
        switch self {
        case .lounge: return String(localized: "Lounges")
        case .food: return String(localized: "Food and drink")
        case .pharmacy: return String(localized: "Pharmacies")
        case .charging: return String(localized: "Charging")
        case .quiet: return String(localized: "Quiet rooms")
        }
    }

    /// One place of this kind, used when OpenStreetMap gives it no name.
    var singular: String {
        switch self {
        case .lounge: return String(localized: "Lounge")
        case .food: return String(localized: "Food and drink")
        case .pharmacy: return String(localized: "Pharmacy")
        case .charging: return String(localized: "Phone charging")
        case .quiet: return String(localized: "Prayer or quiet room")
        }
    }

    var systemImage: String {
        switch self {
        case .lounge: return "sofa"
        case .food: return "fork.knife"
        case .pharmacy: return "cross.case"
        case .charging: return "bolt.fill"
        case .quiet: return "moon.zzz"
        }
    }
}

/// One place from OpenStreetMap near the gates of an airport.
struct GuidePlace: Codable, Hashable, Identifiable {
    /// "node/123", "way/456": the OSM element, so the same place is never listed twice.
    var id: String
    var kind: GuidePlaceKind
    var name: String?
    var lat: Double
    var lon: Double
    /// Raw `terminal` tag when mapped.
    var terminal: String?
    /// Raw `level` tag when mapped, e.g. "2".
    var level: String?
    /// True after security, false before it, nil when OSM doesn't say (`airside=yes/no`).
    var airside: Bool?
    var openingHours: String?

    var coordinate: Coord { Coord(lat: lat, lon: lon) }
    var displayName: String { name ?? kind.singular }
}

/// A terminal building from OpenStreetMap (`aeroway=terminal`), as its centre point.
struct GuideTerminal: Codable, Hashable {
    var name: String?
    var ref: String?
    var lat: Double
    var lon: Double

    var coordinate: Coord { Coord(lat: lat, lon: lon) }
}

/// What one Overpass request gives for an airport.
struct GuideData: Codable, Equatable {
    var places: [GuidePlace]
    var terminals: [GuideTerminal]
}

/// The airport guide's pure parts: which airports a flight touches, the Overpass query and its parsing, where your
/// gate and security are, the walk to your gate, and which places near it come first. No network, no views, so it is
/// easy to unit test. The network side is `AirportPlaces`; the views are in AirportGuideViews.swift.
enum AirportGuide {
    // MARK: Airports on the trip

    enum Role: String, Hashable { case departure, connection, arrival }

    /// One airport of the flight and what you do there.
    struct Stop: Hashable, Identifiable {
        var role: Role
        var airport: AirportRef
        /// The terminal you need at this airport: for a connection, the next flight's.
        var terminal: String?
        /// Your gate here: the departure gate, the next flight's gate on a connection, or the arrival gate.
        var gate: String?
        /// On a connection, the gate you arrive at.
        var fromGate: String? = nil
        var fromTerminal: String? = nil

        var id: String { role.rawValue + "-" + airport.code }
    }

    /// The departure airport (or the connection you arrive at it from), then the arrival airport (or the connection
    /// you leave it from). A connection to another airport in the same city is a plain arrival: the walk would be a ride.
    static func stops(for f: Flight, before: ConnectionPlan?, after: ConnectionPlan?) -> [Stop] {
        var out: [Stop] = []
        let dep = f.departure, arr = f.arrival
        if let b = before, !b.differentAirport, b.first.arrival.airport.code == dep.airport.code {
            out.append(Stop(role: .connection, airport: dep.airport, terminal: dep.terminal, gate: dep.gate,
                            fromGate: b.first.arrival.gate, fromTerminal: b.first.arrival.terminal))
        } else {
            out.append(Stop(role: .departure, airport: dep.airport, terminal: dep.terminal, gate: dep.gate))
        }
        if let a = after, !a.differentAirport, a.next.departure.airport.code == arr.airport.code {
            out.append(Stop(role: .connection, airport: arr.airport, terminal: a.next.departure.terminal, gate: a.next.departure.gate,
                            fromGate: arr.gate, fromTerminal: arr.terminal))
        } else {
            out.append(Stop(role: .arrival, airport: arr.airport, terminal: arr.terminal, gate: arr.gate))
        }
        // An airport without a position can't be looked up.
        return out.filter { $0.airport.lat != 0 || $0.airport.lon != 0 }
    }

    /// Places are looked up only in the week before the flight, so a trip booked months ahead sends no request yet.
    static let lookAheadDays = 7.0

    static func shouldLoad(_ f: Flight, now: Date) -> Bool {
        now >= f.departure.best.addingTimeInterval(-lookAheadDays * 24 * 3600)
    }

    // MARK: Overpass

    /// How far from a gate or terminal building a place may be and still count as in the airport.
    static let nearGateMeters = 250

    /// One request per airport: the gates and terminal buildings within 4 km, then every place of a guide kind within
    /// 250 m of them (so hotels and restaurants outside the airport stay out), then the terminals themselves.
    static func overpassQuery(near c: Coord, radiusMeters: Int = 4000) -> String {
        let at = "\(radiusMeters),\(String(format: "%.5f", c.lat)),\(String(format: "%.5f", c.lon))"
        let near = "(around.anchors:\(nearGateMeters))"
        let food = "restaurant|cafe|fast_food|bar|pub|food_court|pharmacy|lounge|device_charging_station|place_of_worship"
        let parts: [String] = [
            "[out:json][timeout:25];",
            "(nwr[\"aeroway\"=\"gate\"](around:\(at));nwr[\"aeroway\"=\"terminal\"](around:\(at));)->.anchors;",
            "(nwr[\"amenity\"~\"^(\(food))$\"]\(near);",
            "nwr[\"aeroway\"=\"lounge\"]\(near);",
            "nwr[\"healthcare\"=\"pharmacy\"]\(near);",
            "nwr[\"shop\"~\"^(chemist|pharmacy)$\"]\(near);",
            "nwr[\"room\"~\"^(prayer|quiet|multifaith|meditation)$\"]\(near);)->.places;",
            ".places out center tags;",
            "nwr.anchors[\"aeroway\"=\"terminal\"];out center tags;",
        ]
        return parts.joined()
    }

    /// Which guide kind an OSM element is, or nil for anything else.
    static func kind(for tags: [String: String]) -> GuidePlaceKind? {
        let amenity = tags["amenity"] ?? ""
        if amenity == "lounge" || tags["aeroway"] == "lounge" { return .lounge }
        if amenity == "pharmacy" || tags["healthcare"] == "pharmacy" || tags["shop"] == "chemist" || tags["shop"] == "pharmacy" { return .pharmacy }
        if amenity == "device_charging_station" { return .charging }
        if amenity == "place_of_worship" { return .quiet }
        if let room = tags["room"], ["prayer", "quiet", "multifaith", "meditation"].contains(room) { return .quiet }
        if ["restaurant", "cafe", "fast_food", "bar", "pub", "food_court"].contains(amenity) { return .food }
        return nil
    }

    /// Reads an Overpass `out center tags` response. Nil when it isn't an Overpass answer or Overpass reports an error
    /// (a timeout comes back as 200 with a remark and no elements, which must not read as "nothing mapped").
    static func parse(_ data: Data) -> GuideData? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return nil }
        if let remark = root["remark"] as? String, remark.lowercased().contains("error") { return nil }
        var places: [GuidePlace] = []
        var terminals: [GuideTerminal] = []
        var seen = Set<String>()
        for e in elements {
            guard let raw = e["tags"] as? [String: Any] else { continue }
            let tags = raw.compactMapValues { $0 as? String }
            let center = e["center"] as? [String: Any]
            guard let lat = (e["lat"] as? Double) ?? (center?["lat"] as? Double),
                  let lon = (e["lon"] as? Double) ?? (center?["lon"] as? Double) else { continue }
            let type = (e["type"] as? String) ?? "node"
            let number = (e["id"] as? NSNumber)?.stringValue ?? "\(lat),\(lon)"
            let id = "\(type)/\(number)"
            guard seen.insert(id).inserted else { continue }
            if tags["aeroway"] == "terminal" {
                terminals.append(GuideTerminal(name: tags["name"], ref: tags["ref"], lat: lat, lon: lon))
                continue
            }
            guard let kind = kind(for: tags) else { continue }
            // A lounge is often mapped by who runs it; a food place's operator is the concession company, not its name.
            let name = [tags["name"], tags["brand"], kind == .lounge ? tags["operator"] : nil].compactMap { $0 }
                .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
            let airside: Bool? = tags["airside"] == "yes" ? true : (tags["airside"] == "no" ? false : nil)
            places.append(GuidePlace(id: id, kind: kind, name: name, lat: lat, lon: lon, terminal: tags["terminal"],
                                     level: tags["level"], airside: airside, openingHours: tags["opening_hours"]))
        }
        return GuideData(places: places, terminals: terminals)
    }

    // MARK: Where things are

    /// Where security lets out, as well as the map can say: the terminal building's centre when OSM maps it (matched
    /// by its ref or name), else the middle of the gates OSM puts in that terminal. With no terminal known, the only
    /// terminal building when there is just one. OSM rarely maps checkpoints themselves.
    static func securityPoint(terminal: String?, terminals: [GuideTerminal], gates: [GateRecord]) -> Coord? {
        if let t = terminal, !t.trimmingCharacters(in: .whitespaces).isEmpty {
            if let b = terminals.first(where: { TerminalName.same($0.ref, t) || TerminalName.same($0.name, t) }) { return b.coordinate }
            return AirportDirections.terminalCoordinate(terminal: t, gates: gates)
        }
        return terminals.count == 1 ? terminals[0].coordinate : nil
    }

    static func terminalsDiffer(_ a: String?, _ b: String?) -> Bool {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return false }
        return GateWalk.terminalKey(a) != GateWalk.terminalKey(b)
    }

    /// The walk to your gate: from the gate you land at on a connection, from security on departure. None on arrival.
    static func walk(_ stop: Stop, gate: Coord?, fromGate: Coord?, security: Coord?) -> GateWalk.Estimate? {
        guard let gate else { return nil }
        switch stop.role {
        case .connection:
            guard let fromGate else { return nil }
            return GateWalk.estimate(from: fromGate, to: gate, terminalChange: terminalsDiffer(stop.fromTerminal, stop.terminal))
        case .departure:
            guard let security else { return nil }
            return GateWalk.estimate(from: security, to: gate, terminalChange: false)
        case .arrival:
            return nil
        }
    }

    // MARK: Ranking

    struct RankedPlace: Hashable, Identifiable {
        var place: GuidePlace
        var walkMeters: Int
        var minutes: Int
        /// OSM marks it before security, and you are flying out of here (you'd have to clear security again).
        var beforeSecurity: Bool
        /// OSM puts it in another terminal than yours.
        var otherTerminal: Bool

        var id: String { place.id }
    }

    /// Extra metres a place counts as, so places you can't easily reach sink below nearby ones without vanishing.
    static let otherTerminalPenalty = 2_000.0
    static let beforeSecurityPenalty = 1_500.0
    /// Two places of one kind with the same name this close together are one place mapped twice (a node and a way).
    static let duplicateMeters = 40.0

    /// Places nearest your gate first, by the walk to them. Ones in another terminal, or before security when you are
    /// flying out, go after the reachable ones. Duplicates of one place are dropped.
    static func rank(_ places: [GuidePlace], from anchor: Coord, terminal: String?, flyingOut: Bool,
                     kinds: Set<GuidePlaceKind>? = nil) -> [RankedPlace] {
        let scored: [(RankedPlace, Double)] = places.compactMap { (p: GuidePlace) -> (RankedPlace, Double)? in
            if let kinds, !kinds.contains(p.kind) { return nil }
            let e = GateWalk.estimate(from: anchor, to: p.coordinate, terminalChange: false)
            let other = terminal != nil && p.terminal != nil && !TerminalName.same(p.terminal, terminal)
            let before = flyingOut && p.airside == false
            let score = Double(e.walkMeters) + (other ? otherTerminalPenalty : 0) + (before ? beforeSecurityPenalty : 0)
            return (RankedPlace(place: p, walkMeters: e.walkMeters, minutes: e.minutes, beforeSecurity: before, otherTerminal: other), score)
        }
        let sorted = scored.sorted { a, b in
            a.1 != b.1 ? a.1 < b.1 : a.0.place.displayName.localizedStandardCompare(b.0.place.displayName) == .orderedAscending
        }.map { $0.0 }
        var kept: [RankedPlace] = []
        for r in sorted {
            let dup = kept.contains { k in
                k.place.kind == r.place.kind && k.place.name != nil
                    && k.place.name?.lowercased() == r.place.name?.lowercased()
                    && GeoMath.distanceKm(k.place.coordinate, r.place.coordinate) * 1000 < duplicateMeters
            }
            if !dup { kept.append(r) }
        }
        return kept
    }

    /// For the card: the nearest place of each kind, nearest first, at most `limit`.
    static func picks(_ ranked: [RankedPlace], limit: Int = 3) -> [RankedPlace] {
        var best: [GuidePlaceKind: RankedPlace] = [:]
        for r in ranked where best[r.place.kind] == nil { best[r.place.kind] = r }
        let order = GuidePlaceKind.allCases
        let list = best.values.sorted { a, b in
            let reachA = !(a.otherTerminal || a.beforeSecurity), reachB = !(b.otherTerminal || b.beforeSecurity)
            if reachA != reachB { return reachA }
            if a.minutes != b.minutes { return a.minutes < b.minutes }
            return (order.firstIndex(of: a.place.kind) ?? 0) < (order.firstIndex(of: b.place.kind) ?? 0)
        }
        return Array(list.prefix(limit))
    }

    /// How many places of each kind there are, for the filter chips.
    static func counts(_ ranked: [RankedPlace]) -> [GuidePlaceKind: Int] {
        ranked.reduce(into: [:]) { $0[$1.place.kind, default: 0] += 1 }
    }

    // MARK: Putting it together

    struct Resolved: Equatable, Identifiable {
        var stop: Stop
        var gate: Coord?
        var fromGate: Coord?
        /// Where security most likely lets out: the middle of your terminal (see `securityPoint`).
        var security: Coord?
        var walk: GateWalk.Estimate?
        /// The point places are measured from: your gate, else security, else the airport.
        var anchor: Coord
        var anchorIsGate: Bool
        var places: [RankedPlace]
        /// True once OSM answered for this airport (places may still be empty).
        var hasData: Bool

        var id: String { stop.id }
    }

    /// Gate positions come from `GateLocator` (the same lookup the connection card uses), places and terminal
    /// buildings from the guide's own request. `data` is nil until that request has answered.
    static func resolve(_ stop: Stop, gates: [GateRecord], data: GuideData?) -> Resolved {
        let gate = stop.gate.flatMap { GateMatcher.match(gate: $0, terminal: stop.terminal, in: gates)?.coordinate }
        let fromGate = stop.fromGate.flatMap { GateMatcher.match(gate: $0, terminal: stop.fromTerminal, in: gates)?.coordinate }
        let security = securityPoint(terminal: stop.terminal, terminals: data?.terminals ?? [], gates: gates)
        let estimate = Self.walk(stop, gate: gate, fromGate: fromGate, security: security)
        let anchor = gate ?? security ?? stop.airport.coordinate
        let ranked = rank(data?.places ?? [], from: anchor, terminal: stop.terminal, flyingOut: stop.role != .arrival)
        return Resolved(stop: stop, gate: gate, fromGate: fromGate, security: security,
                        walk: estimate, anchor: anchor, anchorIsGate: gate != nil, places: ranked, hasData: data != nil)
    }

    /// The middle and size (metres) of a map that shows every point, with some room around it.
    static func frame(_ points: [Coord], minimumMeters: Double = 500) -> (center: Coord, meters: Double)? {
        guard let first = points.first else { return nil }
        var minLat = first.lat, maxLat = first.lat, minLon = first.lon, maxLon = first.lon
        for p in points.dropFirst() {
            minLat = min(minLat, p.lat); maxLat = max(maxLat, p.lat)
            minLon = min(minLon, p.lon); maxLon = max(maxLon, p.lon)
        }
        let center = Coord(lat: (minLat + maxLat) / 2, lon: (minLon + maxLon) / 2)
        let tall = GeoMath.distanceKm(Coord(lat: minLat, lon: center.lon), Coord(lat: maxLat, lon: center.lon)) * 1000
        let wide = GeoMath.distanceKm(Coord(lat: center.lat, lon: minLon), Coord(lat: center.lat, lon: maxLon)) * 1000
        return (center, max(minimumMeters, max(tall, wide) * 1.3))
    }

    // MARK: Words

    static func roleTitle(_ s: Stop) -> String {
        let code = s.airport.code
        switch s.role {
        case .departure: return String(localized: "Leaving from \(code)")
        case .connection: return String(localized: "Connecting at \(code)")
        case .arrival: return String(localized: "Arriving at \(code)")
        }
    }

    /// One word for the stop, beside its code where the code is already shown large: "Departure", "Connection".
    static func roleWord(_ s: Stop) -> String {
        switch s.role {
        case .departure: return String(localized: "Departure")
        case .connection: return String(localized: "Connection")
        case .arrival: return String(localized: "Arrival")
        }
    }

    /// "Terminal 1 · Gate D14", "Gate D14", "Terminal 1 · Gate not published yet".
    static func whereLine(_ s: Stop) -> String {
        let gate = s.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not published yet")
        guard let t = s.terminal, !t.isEmpty else { return gate }
        return String(localized: "Terminal \(TerminalName.bare(t))") + " · " + gate
    }

    static func walkLine(_ w: GateWalk.Estimate, stop: Stop) -> String {
        let to = stop.gate ?? ""
        let m = w.minutes
        switch stop.role {
        case .connection:
            let from = stop.fromGate ?? ""
            if w.likelyTrain { return String(localized: "About \(m) min from gate \(from) to gate \(to), likely by train or walkway") }
            if w.terminalChange { return String(localized: "About \(m) min from gate \(from) to gate \(to), changing terminals") }
            return String(localized: "About \(m) min walk from gate \(from) to gate \(to)")
        case .departure, .arrival:
            if w.likelyTrain { return String(localized: "About \(m) min from security to gate \(to), likely by train or walkway") }
            return String(localized: "About \(m) min walk from security to gate \(to)")
        }
    }

    /// The small line under a place: its kind, level, hours, and why it is lower down the list.
    static func detailLine(_ r: RankedPlace) -> String {
        var parts: [String] = []
        if r.place.name != nil { parts.append(r.place.kind.singular) }
        if let l = r.place.level, !l.isEmpty, l.count <= 4 { parts.append(String(localized: "Level \(l)")) }
        if r.otherTerminal, let t = r.place.terminal { parts.append(String(localized: "In Terminal \(TerminalName.bare(t))")) }
        if r.beforeSecurity { parts.append(String(localized: "Before security")) }
        if let h = r.place.openingHours, !h.isEmpty, h.count <= 40 { parts.append(hoursText(h)) }
        return parts.joined(separator: " · ")
    }

    /// OpenStreetMap's opening hours on the app's clock: "05:00-23:30" reads "5:00 AM–11:30 PM" where the phone uses
    /// 12-hour time, and "24/7" reads "Open 24 hours". Anything else in the text (days, notes) is kept as it is.
    static func hoursText(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed == "24/7" { return String(localized: "Open 24 hours") }
        guard let regex = try? NSRegularExpression(pattern: "\\b([01]?\\d|2[0-4]):([0-5]\\d)\\b") else { return trimmed }
        let ns = trimmed as NSString
        var out = ""
        var last = 0
        for m in regex.matches(in: trimmed, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let h = Int(ns.substring(with: m.range(at: 1))) ?? 0
            let min = Int(ns.substring(with: m.range(at: 2))) ?? 0
            out += clockTime(hour: h % 24, minute: min)
            last = m.range.location + m.range.length
        }
        out += ns.substring(from: last)
        // A range between two times reads with an en dash, not a hyphen.
        return out.replacingOccurrences(of: "-", with: "\u{2013}")
    }

    /// A wall-clock time in the phone's format, with no zone (OSM hours are already the airport's local time).
    static func clockTime(hour: Int, minute: Int) -> String {
        let utc = TimeZone(identifier: "UTC") ?? .current
        var c = Calendar(identifier: .gregorian)
        c.timeZone = utc
        let d = c.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: minute)) ?? Date(timeIntervalSince1970: 0)
        return Fmt.time(d, tz: utc)
    }

    /// What to say when the airport has nothing to list, or nil when it has.
    static func emptyLine(_ r: Resolved) -> String? {
        guard r.hasData, r.places.isEmpty else { return nil }
        return String(localized: "OpenStreetMap has no lounges, food or other places mapped near the gates at \(r.stop.airport.code) yet.")
    }

    /// Said when your gate is known but OSM doesn't map it, so walks are measured from elsewhere.
    static func unmappedGateLine(_ r: Resolved) -> String? {
        guard let g = r.stop.gate, r.gate == nil, r.hasData else { return nil }
        return r.security != nil
            ? String(localized: "Gate \(g) isn't on OpenStreetMap, so walks are measured from the middle of the terminal.")
            : String(localized: "Gate \(g) isn't on OpenStreetMap, so walks are measured from the middle of the airport.")
    }
}
