import Foundation

// Every position adsb.fi has sent for each plane since Contrail opened, for the plane details: the path a plane on an
// unknown route has flown while you watched, and the height and speed sparklines. Kept only in memory, never saved,
// and thinned and capped so a long session stays small.

/// One position seen for a plane.
struct SkyLogPoint: Hashable {
    var coordinate: Coord
    var altitudeFt: Double?
    var speedKt: Double?
    var at: Date
}

/// The positions seen per plane. Pure, for tests; `SkySessionLog` keeps the app's one copy.
struct SkyPlaneLog: Equatable {
    /// Positions closer together than this are skipped.
    static let minSpacing: TimeInterval = 4
    /// Past this many positions a plane's oldest ones go (about half an hour at one every five seconds).
    static let maxPointsPerPlane = 360
    /// Past this many planes the one seen longest ago goes.
    static let maxPlanes = 300

    private(set) var points: [String: [SkyLogPoint]] = [:]

    init() {}

    /// Adds each airborne plane's position, unless it isn't newer than the last one kept or comes within
    /// `minSpacing` of it.
    mutating func record(_ planes: [SkyPlane]) {
        for p in planes where !p.onGround && p.coordinate.lat.isFinite && p.coordinate.lon.isFinite {
            var list = points[p.id] ?? []
            if let last = list.last, p.reportedAt.timeIntervalSince(last.at) < Self.minSpacing { continue }
            list.append(SkyLogPoint(coordinate: p.coordinate, altitudeFt: p.altitudeFt, speedKt: p.groundSpeedKt,
                                    at: p.reportedAt))
            if list.count > Self.maxPointsPerPlane { list.removeFirst(list.count - Self.maxPointsPerPlane) }
            points[p.id] = list
        }
        if points.count > Self.maxPlanes {
            let byLastSeen = points.sorted { ($0.value.last?.at ?? .distantPast) < ($1.value.last?.at ?? .distantPast) }
            for (id, _) in byLastSeen.prefix(points.count - Self.maxPlanes) { points[id] = nil }
        }
    }

    /// A plane's positions, oldest first.
    func history(for id: String) -> [SkyLogPoint] {
        points[id] ?? []
    }
}

/// The app's session log, fed by every sky view answer from adsb.fi. Thread-safe; nothing is written to disk.
final class SkySessionLog: @unchecked Sendable {
    static let shared = SkySessionLog()

    private var log = SkyPlaneLog()
    private let lock = NSLock()

    func record(_ planes: [SkyPlane]) {
        lock.lock(); defer { lock.unlock() }
        log.record(planes)
    }

    func history(for id: String) -> [SkyLogPoint] {
        lock.lock(); defer { lock.unlock() }
        return log.history(for: id)
    }
}
