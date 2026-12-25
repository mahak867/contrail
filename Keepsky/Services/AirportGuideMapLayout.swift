import Foundation

/// Keeps the airport guide's small map readable. Places near your gate often sit within a few metres of each other
/// and of the gate itself, so on the map they would draw as one pile. On the map's current area and size, this works
/// out which places to group into one pin with a count (five or more within one pin's width), and how far to nudge
/// the rest so none sits on another, on a gate or on a gate's name, using the sky map's `SkyMapDeclutter`. Gates and
/// security never move. Pure, so it is easy to unit test; the views are in AirportGuideViews.swift.
enum AirportGuideMapLayout {
    /// Half a place pin's drawn size, in points.
    static let placeRadius = 14.0
    /// Half a gate or security pin's drawn size, in points.
    static let fixedRadius = 16.0
    /// Half a group pin's drawn size, in points.
    static let clusterRadius = 17.0
    /// This many places or more within one pin's width of each other become one group pin.
    static let clusterMinimum = 5
    /// How close, in points, places must be to the first of them to join its group: one pin's width.
    static let clusterReach = placeRadius * 2
    /// When the map shows less than this many metres top to bottom, places are never grouped: zoomed this far in,
    /// nudging alone keeps them apart, even places mapped at the very same spot.
    static let noClustersBelowMeters = 180.0
    /// Tapping a group zooms in to at least this many metres, under `noClustersBelowMeters` so the group opens up.
    static let zoomMinimumMeters = 120.0
    /// Extra room round the first view, on top of `AirportGuide.frame`'s, so pins and gate names at the edge fit.
    static let framePadding = 1.25
    /// How many of the nearest places the first view frames, and how far they may be walked, so one far-off café
    /// doesn't zoom it out.
    static let framePlaces = 12
    static let frameWalkMeters = 600

    /// A place on the map, in points.
    struct Pin: Hashable {
        var id: String
        var anchor: SkyPoint
    }

    /// A pin that never moves, such as your gate, in points. `titled` when its name is written under it.
    struct Fixed: Hashable {
        var anchor: SkyPoint
        var titled: Bool
    }

    /// Places drawn as one pin with their count, at the middle of them.
    struct Cluster: Hashable, Identifiable {
        var id: String
        var memberIDs: [String]
        var anchor: SkyPoint
    }

    struct Layout: Equatable {
        var clusters: [Cluster]
        /// Places drawn on their own, in the order given.
        var singles: [String]
        /// How far to move each pin from where it really is, by place or group id. Pins that stay put are left out.
        var nudges: [String: SkyPoint]
    }

    /// Groups of `minimum` or more places within `reach` points of the first of them, in the order given (put the
    /// nearest place first). A place joins one group at most.
    static func clusters(_ pins: [Pin], reach: Double = AirportGuideMapLayout.clusterReach,
                         minimum: Int = AirportGuideMapLayout.clusterMinimum) -> [Cluster] {
        var taken: Set<String> = []
        var out: [Cluster] = []
        for seed in pins where !taken.contains(seed.id) {
            let near: [Pin] = pins.filter { p in
                !taken.contains(p.id) && hypot(p.anchor.x - seed.anchor.x, p.anchor.y - seed.anchor.y) <= reach
            }
            guard near.count >= minimum else { continue }
            var sx = 0.0
            var sy = 0.0
            for p in near {
                sx += p.anchor.x
                sy += p.anchor.y
                taken.insert(p.id)
            }
            let n = Double(near.count)
            out.append(Cluster(id: "cluster-" + seed.id, memberIDs: near.map(\.id), anchor: SkyPoint(x: sx / n, y: sy / n)))
        }
        return out
    }

    /// Circles that keep places off a fixed pin and, when it has one, the name written under it.
    static func obstacles(_ f: Fixed) -> [(center: SkyPoint, radius: Double)] {
        var out: [(center: SkyPoint, radius: Double)] = [(center: f.anchor, radius: fixedRadius)]
        guard f.titled else { return out }
        // The name sits just under the pin: about 54 points wide and 16 tall, as three small circles side by side.
        let y = f.anchor.y + fixedRadius + 9
        for dx in [-18.0, 0, 18] {
            out.append((center: SkyPoint(x: f.anchor.x + dx, y: y), radius: 8))
        }
        return out
    }

    /// The whole layout: groups first (only when `clustering`), then each pin nudged clear of the groups, the pins
    /// before it, and the fixed pins. `bounds` keeps a moved pin on the map.
    static func layout(_ pins: [Pin], fixed: [Fixed], bounds: SkyBox? = nil, clustering: Bool = true) -> Layout {
        let groups: [Cluster] = clustering ? clusters(pins) : []
        var grouped: Set<String> = []
        for g in groups { grouped.formUnion(g.memberIDs) }
        let singles: [Pin] = pins.filter { !grouped.contains($0.id) }
        var markers: [SkyMapDeclutter.Marker] = groups.map {
            SkyMapDeclutter.Marker(id: $0.id, anchor: $0.anchor, radius: clusterRadius)
        }
        markers += singles.map { SkyMapDeclutter.Marker(id: $0.id, anchor: $0.anchor, radius: placeRadius) }
        let walls: [(center: SkyPoint, radius: Double)] = fixed.flatMap { obstacles($0) }
        let nudges = SkyMapDeclutter.offsets(markers, bounds: bounds, obstacles: walls)
        return Layout(clusters: groups, singles: singles.map(\.id), nudges: nudges)
    }

    /// Whether places may be grouped on a map showing `latSpan` degrees top to bottom.
    static func clusteringOn(latSpan: Double) -> Bool {
        latSpan * 111_320 >= noClustersBelowMeters
    }

    /// The longitude span a map `width` by `height` points shows when asked for `latSpan` degrees top to bottom at
    /// `lat`: wider than tall maps show more east to west. Used until the map reports what it really shows.
    static func lonSpan(latSpan: Double, lat: Double, width: Double, height: Double) -> Double {
        let c = max(0.01, cos(lat * .pi / 180))
        guard height > 0 else { return latSpan / c }
        return latSpan * (width / height) / c
    }

    // MARK: First view

    /// What the first view frames: you, your gate, where you walk from, and the nearest places a short walk away.
    /// When none is that close, the nearest three, so the map still shows some.
    static func framePoints(_ r: AirportGuide.Resolved, places: [AirportGuide.RankedPlace]) -> [Coord] {
        var pts: [Coord] = [r.anchor]
        if let g = r.gate { pts.append(g) }
        if let f = r.fromGate { pts.append(f) }
        if r.stop.role == .departure, let s = r.security { pts.append(s) }
        let reachable: [AirportGuide.RankedPlace] = places.filter { !$0.otherTerminal && !$0.beforeSecurity }
        let near: [AirportGuide.RankedPlace] = reachable.filter { $0.walkMeters <= frameWalkMeters }
        let chosen: [AirportGuide.RankedPlace] = near.isEmpty ? Array(reachable.prefix(3)) : Array(near.prefix(framePlaces))
        pts += chosen.map(\.place.coordinate)
        return pts
    }

    /// The middle and size (metres) of the first view, with room for pins and names at the edges.
    static func firstView(_ r: AirportGuide.Resolved, places: [AirportGuide.RankedPlace]) -> (center: Coord, meters: Double) {
        guard let f = AirportGuide.frame(framePoints(r, places: places)) else { return (center: r.anchor, meters: 800) }
        return (center: f.center, meters: f.meters * framePadding)
    }

    /// Where tapping a group zooms to: all its places, close enough that they no longer group.
    static func zoom(to coords: [Coord]) -> (center: Coord, meters: Double)? {
        guard let f = AirportGuide.frame(coords, minimumMeters: zoomMinimumMeters) else { return nil }
        return (center: f.center, meters: f.meters * framePadding)
    }
}
