import Foundation

// Camera view of the sky: where a plane at a given direction and height above the horizon lands on the screen, for a
// phone held at a given attitude with a camera of a given field of view. Pure (no CoreMotion, camera or UI), so the
// maths is unit-tested. The reference frame is CoreMotion's xTrueNorthZVertical: x north, y west, z straight up.

/// A direction in the reference frame (or in the phone's own frame), unit length where it matters.
struct SkyVector: Hashable {
    var x: Double
    var y: Double
    var z: Double

    func dot(_ o: SkyVector) -> Double { x * o.x + y * o.y + z * o.z }
    var length: Double { dot(self).squareRoot() }
    var normalized: SkyVector {
        let l = length
        return l < 1e-12 ? self : SkyVector(x: x / l, y: y / l, z: z / l)
    }
    static prefix func - (v: SkyVector) -> SkyVector { SkyVector(x: -v.x, y: -v.y, z: -v.z) }
}

/// A 3×3 matrix written row by row, as CoreMotion's `CMRotationMatrix` (m11 … m33) gives it.
struct SkyMatrix: Hashable {
    var m11: Double, m12: Double, m13: Double
    var m21: Double, m22: Double, m23: Double
    var m31: Double, m32: Double, m33: Double

    static let identity = SkyMatrix(m11: 1, m12: 0, m13: 0, m21: 0, m22: 1, m23: 0, m31: 0, m32: 0, m33: 1)

    var rows: [SkyVector] {
        [SkyVector(x: m11, y: m12, z: m13), SkyVector(x: m21, y: m22, z: m23), SkyVector(x: m31, y: m32, z: m33)]
    }
    var columns: [SkyVector] {
        [SkyVector(x: m11, y: m21, z: m31), SkyVector(x: m12, y: m22, z: m32), SkyVector(x: m13, y: m23, z: m33)]
    }
}

/// The phone's own axes written in the reference frame: `x` towards the right edge of the screen and `y` towards the
/// top (both as held in portrait), `z` out of the screen towards you. The back camera looks along `-z`.
struct SkyDeviceAxes: Hashable {
    var x: SkyVector
    var y: SkyVector
    var z: SkyVector

    /// Lying flat, screen up, top of the phone to the north.
    static let flatNorth = SkyDeviceAxes(x: SkyVector(x: 0, y: -1, z: 0), y: SkyVector(x: 1, y: 0, z: 0),
                                         z: SkyVector(x: 0, y: 0, z: 1))
}

/// How the interface is turned on the phone (UIKit's interface orientation, without UIKit).
enum SkyScreenRotation: Hashable {
    /// Upright.
    case portrait
    case upsideDown
    /// Landscape with the top of the phone to the right.
    case landscapeLeft
    /// Landscape with the top of the phone to the left.
    case landscapeRight
}

/// Where a plane's label goes on the camera view.
struct SkyScreenPlacement: Hashable {
    /// The point, in view points from the top left. Off-screen planes sit on the edge of the inset frame.
    var x: Double
    var y: Double
    /// True when the plane itself is in view.
    var onScreen: Bool
    /// True when the plane is behind you (the camera can't see it at all).
    var behind: Bool
    /// The way to the plane from the middle of the view, in radians: 0 is to the right and the angle grows clockwise,
    /// as SwiftUI's `rotationEffect` turns.
    var angle: Double
}

enum SkyProjection {
    /// Fallback horizontal field of view (the camera's long side) when the camera doesn't say, in degrees.
    static let defaultFieldOfViewDeg = 65.0

    /// A unit direction in the reference frame for a compass bearing (clockwise from true north) and a height above
    /// the horizon, both in degrees.
    static func direction(bearingDeg: Double, elevationDeg: Double) -> SkyVector {
        let a = bearingDeg * .pi / 180, e = elevationDeg * .pi / 180
        return SkyVector(x: cos(e) * cos(a), y: -cos(e) * sin(a), z: sin(e))
    }

    /// CoreMotion's attitude matrix can be read with the phone's axes as its rows or as its columns. Measured gravity
    /// (in the phone's frame, pointing down) settles which: the reading whose "down" agrees with it. Nil while the
    /// two readings are too alike to tell apart (lying flat, where they differ only in the turn about the vertical).
    static func rowsAreAxes(_ m: SkyMatrix, gravity g: SkyVector) -> Bool? {
        // Rows as axes: a world vector v reads R·v in the phone's frame, so world down is minus the third column.
        let asRows = SkyVector(x: -m.m13, y: -m.m23, z: -m.m33).dot(g)
        // Columns as axes: v reads Rᵀ·v, so world down is minus the third row.
        let asColumns = SkyVector(x: -m.m31, y: -m.m32, z: -m.m33).dot(g)
        guard abs(asRows - asColumns) > 0.3 else { return nil }
        return asRows > asColumns
    }

    /// The phone's axes from CoreMotion's attitude matrix.
    static func axes(_ m: SkyMatrix, rowsAreAxes: Bool) -> SkyDeviceAxes {
        let v = rowsAreAxes ? m.rows : m.columns
        return SkyDeviceAxes(x: v[0], y: v[1], z: v[2])
    }

    /// Eases from `a` towards `b` (t from 0 to 1), to steady labels against sensor jitter.
    static func blend(_ a: SkyDeviceAxes, _ b: SkyDeviceAxes, t: Double) -> SkyDeviceAxes {
        let k = min(1, max(0, t))
        func mix(_ p: SkyVector, _ q: SkyVector) -> SkyVector {
            SkyVector(x: p.x + (q.x - p.x) * k, y: p.y + (q.y - p.y) * k, z: p.z + (q.z - p.z) * k).normalized
        }
        return SkyDeviceAxes(x: mix(a.x, b.x), y: mix(a.y, b.y), z: mix(a.z, b.z))
    }

    /// The screen's right and up directions in the reference frame, for how the interface is turned.
    static func screenAxes(_ d: SkyDeviceAxes, rotation: SkyScreenRotation) -> (right: SkyVector, up: SkyVector) {
        switch rotation {
        case .portrait: return (d.x, d.y)
        case .upsideDown: return (-d.x, -d.y)
        case .landscapeLeft: return (d.y, -d.x)
        case .landscapeRight: return (-d.y, d.x)
        }
    }

    /// Tangents of half the view's horizontal and vertical angles of view, for a camera preview that fills a
    /// `width` × `height` view (aspect fill, so the longer way may be cropped). `longSideFieldOfViewDeg` is the
    /// camera's angle across its long side and `sensorAspect` its long side over its short side.
    static func viewTangents(longSideFieldOfViewDeg: Double, sensorAspect: Double, width: Double, height: Double)
        -> (horizontal: Double, vertical: Double) {
        let fov = min(170, max(1, longSideFieldOfViewDeg))
        let tLong = tan(fov * .pi / 360)
        let tShort = tLong / max(1, sensorAspect)
        let long = max(1, max(width, height)), short = max(1, min(width, height))
        // The view's long side lines up with the camera's long side; fill the view without showing past the image.
        let viewLong = min(tLong, tShort * long / short)
        let viewShort = viewLong * short / long
        return width >= height ? (viewLong, viewShort) : (viewShort, viewLong)
    }

    /// Where a plane `bearingDeg` round from north and `elevationDeg` up goes on a `width` × `height` camera view.
    /// Planes out of view are pinned to the edge of the frame `inset` points in, along the way to turn.
    static func place(bearingDeg: Double, elevationDeg: Double, axes: SkyDeviceAxes, rotation: SkyScreenRotation,
                      tangents: (horizontal: Double, vertical: Double), width: Double, height: Double,
                      inset: Double = 28) -> SkyScreenPlacement {
        let d = direction(bearingDeg: bearingDeg, elevationDeg: elevationDeg)
        let s = screenAxes(axes, rotation: rotation)
        let right = d.dot(s.right), up = d.dot(s.up)
        let forward = -d.dot(axes.z)
        let cx = width / 2, cy = height / 2
        if forward > 1e-6 {
            let nx = right / forward / max(1e-6, tangents.horizontal)
            let ny = up / forward / max(1e-6, tangents.vertical)
            let px = cx + nx * cx, py = cy - ny * cy
            let dx = px - cx, dy = py - cy
            if px >= inset, px <= width - inset, py >= inset, py <= height - inset {
                return SkyScreenPlacement(x: px, y: py, onScreen: true, behind: false, angle: atan2(dy, dx))
            }
            return edge(dx: dx, dy: dy, width: width, height: height, inset: inset, behind: false)
        }
        // Beside or behind you: point the way to turn. Straight behind, turn to the right.
        var dx = right, dy = -up
        if hypot(dx, dy) < 1e-9 { dx = 1; dy = 0 }
        return edge(dx: dx, dy: dy, width: width, height: height, inset: inset, behind: forward < 0)
    }

    /// The point where a ray from the middle of the view along (dx, dy) leaves the inset frame.
    static func edge(dx: Double, dy: Double, width: Double, height: Double, inset: Double, behind: Bool) -> SkyScreenPlacement {
        let cx = width / 2, cy = height / 2
        let hw = max(1, cx - inset), hh = max(1, cy - inset)
        let k = min(abs(dx) < 1e-12 ? .infinity : hw / abs(dx), abs(dy) < 1e-12 ? .infinity : hh / abs(dy))
        let scale = k.isFinite ? k : 0
        return SkyScreenPlacement(x: cx + dx * scale, y: cy + dy * scale, onScreen: false, behind: behind,
                                  angle: atan2(dy, dx))
    }
}
