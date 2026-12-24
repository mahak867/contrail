import Foundation

/// The hazard layer on the flight map: SIGMET and G-AIRMET areas near the planned route and recent pilot reports beside
/// it, from the same Aviation Weather Center reports as the hazards card (`RouteHazards`). Pure, so the choice of what
/// to draw, how each outline looks and what the legend and VoiceOver say are unit-tested. Severity is always carried by
/// the outline's dash pattern, its width, a bar mark and words, never by colour alone.
enum HazardMapLayer {
    enum Shape: Equatable { case area, line, point }

    /// One thing to draw.
    struct Overlay: Identifiable, Equatable {
        var report: RouteHazards.Report
        var shape: Shape
        /// The outline, closed (first point repeated last) for an area; two points for a line; one for a pilot report.
        var outline: [Coord]
        /// Where the badge goes: the middle of an area or line, or the report's own point.
        var anchor: Coord
        /// True when the card counts it too: the planned route passes through or right by it at that height and time.
        var onRoute: Bool
        /// Minutes since a pilot report was made.
        var ageMinutes: Int?

        var id: String { report.id }
        var severity: RouteHazards.Severity { report.severity ?? .moderate }
    }

    /// One line of the legend.
    enum LegendItem: Hashable {
        case forecastArea, pilotReport
        case severity(RouteHazards.Severity)
    }

    /// The layer is offered from this long before takeoff until landing.
    static let showWithin: TimeInterval = 30 * 3600
    /// Areas this close to the route are drawn (wider than the card's corridor, so nearby weather shows in context).
    static let areaCorridorKm = 300.0
    /// Pilot reports this close to the route are drawn.
    static let pirepCorridorKm = 150.0
    /// Pilot reports older than this are left off.
    static let pirepMaxAge: TimeInterval = 3 * 3600
    static let maxAreas = 30
    static let maxPireps = 25

    /// Whether the map offers the layer: in the air, or from 30 hours before takeoff, and never once the flight has landed.
    static func isAvailable(_ f: Flight, now: Date) -> Bool {
        let ph = FlightClock.phase(f, at: now)
        if ph.isFinished || ph == .landed { return false }
        if ph == .enRoute || ph == .taxiOut { return true }
        return FlightClock.takeoff(f).timeIntervalSince(now) <= showWithin
    }

    /// The middle of a set of points, worked out around the first so areas across the date line stay in one piece.
    static func centroid(_ pts: [Coord]) -> Coord? {
        guard let o = pts.first else { return nil }
        if pts.count == 1 { return o }
        var x = 0.0, y = 0.0
        for p in pts {
            let l = RouteHazards.local(p, around: o)
            x += l.x; y += l.y
        }
        x /= Double(pts.count); y /= Double(pts.count)
        let lat = o.lat + y / 110.57
        let k = 111.32 * cos(GeoMath.rad(o.lat))
        var lon = o.lon + (k > 1e-6 ? x / k : 0)
        if lon > 180 { lon -= 360 } else if lon < -180 { lon += 360 }
        return Coord(lat: max(-90, min(90, lat)), lon: lon)
    }

    /// Reports to draw for this flight: areas whose time overlaps the flight and that come within 300 km of the route,
    /// and pilot reports from the last three hours within 150 km. Ones the route crosses come first, then the strongest;
    /// at most 30 areas and 25 pilot reports.
    static func overlays(_ reports: [RouteHazards.Report], for f: Flight, now: Date) -> [Overlay] {
        let route = RouteHazards.profile(f, stepKm: 100).map(\.coord)
        guard !route.isEmpty else { return [] }
        let start = min(now, FlightClock.takeoff(f)).addingTimeInterval(-RouteHazards.timeSlack)
        let end = FlightClock.landing(f).addingTimeInterval(RouteHazards.timeSlack)
        let matched = Set(RouteHazards.findings(reports, for: f, now: now).map(\.report.id))
        // A merged finding keeps one report's id; any report of the same kind and source that the card's rules accept
        // on its own counts as on the route too.
        func onRoute(_ r: RouteHazards.Report) -> Bool {
            matched.contains(r.id) || !RouteHazards.findings([r], for: f, now: now).isEmpty
        }
        var areas: [Overlay] = [], pireps: [Overlay] = []
        for r in reports {
            if r.source == .pirep {
                guard r.severity != nil, let p = r.area.first, let obs = r.observed else { continue }
                let age = now.timeIntervalSince(obs)
                guard age <= pirepMaxAge, age >= -10 * 60 else { continue }
                guard let near = route.map({ GeoMath.distanceKm($0, p) }).min(), near <= pirepCorridorKm else { continue }
                pireps.append(Overlay(report: r, shape: .point, outline: [p], anchor: p, onRoute: onRoute(r),
                                      ageMinutes: max(0, Int((age / 60).rounded()))))
            } else {
                guard r.area.count >= 2, r.validTo.addingTimeInterval(RouteHazards.timeSlack) >= start,
                      r.validFrom.addingTimeInterval(-RouteHazards.timeSlack) <= end else { continue }
                guard let near = route.map({ RouteHazards.distanceKm(from: $0, to: r.area) }).min(), near <= areaCorridorKm else { continue }
                let shape: Shape = r.area.count == 2 ? .line : .area
                var outline = r.area
                if shape == .area, let first = outline.first, outline.last != first { outline.append(first) }
                let anchor = centroid(shape == .area && outline.count > 1 ? Array(outline.dropLast()) : outline) ?? r.area[0]
                areas.append(Overlay(report: r, shape: shape, outline: outline, anchor: anchor, onRoute: onRoute(r), ageMinutes: nil))
            }
        }
        func order(_ a: Overlay, _ b: Overlay) -> Bool {
            if a.onRoute != b.onRoute { return a.onRoute }
            if a.severity != b.severity { return a.severity > b.severity }
            return a.id < b.id
        }
        return Array(areas.sorted(by: order).prefix(maxAreas)) + Array(pireps.sorted(by: order).prefix(maxPireps))
    }

    // MARK: How each one looks

    /// Dash pattern of an outline: dotted for light, dashed for moderate, long dashes for severe.
    static func dash(_ s: RouteHazards.Severity) -> [Double] {
        switch s {
        case .light: return [2, 5]
        case .moderate: return [7, 5]
        case .severe: return [14, 4]
        }
    }

    static func lineWidth(_ s: RouteHazards.Severity) -> Double {
        switch s {
        case .light: return 1.5
        case .moderate: return 2.5
        case .severe: return 3.5
        }
    }

    /// Fill strength of an area at full layer opacity: stronger for stronger hazards, and lighter off the route.
    static func fillOpacity(_ o: Overlay, layer: Double) -> Double {
        let base: Double
        switch o.severity {
        case .light: base = 0.08
        case .moderate: base = 0.14
        case .severe: base = 0.22
        }
        return base * (o.onRoute ? 1 : 0.6) * min(1, max(0, layer))
    }

    /// The layer's opacity setting, kept in range: never so faint the layer vanishes, never more than full.
    static func clampedOpacity(_ v: Double) -> Double { min(1, max(0.25, v)) }

    /// What the legend lists: only the shapes and severities that are on the map, strongest first.
    static func legend(_ list: [Overlay]) -> [LegendItem] {
        var out: [LegendItem] = []
        if list.contains(where: { $0.shape != .point }) { out.append(.forecastArea) }
        if list.contains(where: { $0.shape == .point }) { out.append(.pilotReport) }
        for s in RouteHazards.Severity.allCases.reversed() where list.contains(where: { $0.severity == s }) {
            out.append(.severity(s))
        }
        return out
    }

    // MARK: Words

    /// Short label for a badge: "Pilot warning", "Pilot forecast", or "Pilot report, 38m ago".
    static func sourceLabel(_ o: Overlay) -> String {
        switch o.report.source {
        case .sigmet, .gairmet: return HazardText.sourceName(o.report.source)
        case .pirep:
            guard let m = o.ageMinutes else { return String(localized: "Pilot report") }
            return String(localized: "Pilot report, \(Fmt.duration(Double(m) * 60)) ago", comment: "Map badge, e.g. Pilot report, 38m ago")
        }
    }

    /// "Severe turbulence · Pilot warning" for the badge's title and for VoiceOver.
    static func title(_ o: Overlay) -> String {
        "\(HazardText.title(o.report.kind, o.report.severity)) · \(sourceLabel(o))"
    }

    static func severityWord(_ s: RouteHazards.Severity) -> String {
        switch s {
        case .light: return String(localized: "Light")
        case .moderate: return String(localized: "Moderate")
        case .severe: return String(localized: "Severe")
        }
    }

    /// The map's spoken summary when the layer is on.
    static func spokenSummary(_ list: [Overlay]) -> String {
        let areas = list.filter { $0.shape != .point }.count
        let reports = list.count - areas
        let crossing = list.filter(\.onRoute).count
        if list.isEmpty { return String(localized: "Hazard layer on. Nothing reported near your route.") }
        var s = String(localized: "Hazard layer on. Forecast areas: \(areas). Pilot reports: \(reports).",
                       comment: "VoiceOver, counts of hazard areas and pilot reports near the route on the map")
        if crossing > 0 {
            s += " " + String(localized: "On your route: \(crossing).", comment: "VoiceOver, how many hazards the planned route crosses")
        }
        return s
    }
}
