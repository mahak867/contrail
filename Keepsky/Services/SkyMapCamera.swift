import CoreGraphics
import Foundation

/// Where things in the air land on the screen, for a map camera looking at a point on the ground. Kilometres east, up
/// and north of `origin`. MapKit can only place things on the ground, so the sky view works the rest out from its camera.
struct SkyMapCamera: Equatable {
    struct Point: Equatable { var east: Double, up: Double, north: Double }

    var origin: Coord
    var center: Coord
    /// Kilometres from the camera to the point it looks at.
    var distance: Double
    /// Degrees from north, and degrees away from looking straight down.
    var heading: Double
    var pitch: Double
    /// Points on the screen for one kilometre across, one kilometre away.
    var focal: Double
    var size: CGSize

    static func place(_ c: Coord, up: Double = 0, from origin: Coord) -> Point {
        let km = GeoMath.distanceKm(origin, c), b = GeoMath.bearing(origin, c) * .pi / 180
        return Point(east: km < 0.001 ? 0 : km * sin(b), up: up, north: km < 0.001 ? 0 : km * cos(b))
    }

    /// The camera's place, and the three ways it faces: right, up its picture, and into it.
    var frame: (eye: Point, right: Point, above: Point, into: Point) {
        let h = heading * .pi / 180, p = pitch * .pi / 180, c = Self.place(center, from: origin)
        let into = Point(east: sin(p) * sin(h), up: -cos(p), north: sin(p) * cos(h))
        let above = Point(east: cos(p) * sin(h), up: sin(p), north: cos(p) * cos(h))
        let right = Point(east: cos(h), up: 0, north: -sin(h))
        return (Point(east: c.east - into.east * distance, up: -into.up * distance, north: c.north - into.north * distance), right, above, into)
    }

    /// Nil for something behind the camera. `depth` is how far away it is, in kilometres.
    func project(_ p: Point) -> (at: CGPoint, depth: Double)? {
        let f = frame, d = Point(east: p.east - f.eye.east, up: p.up - f.eye.up, north: p.north - f.eye.north)
        func dot(_ a: Point) -> Double { a.east * d.east + a.up * d.up + a.north * d.north }
        let z = dot(f.into)
        guard z > 0.05 else { return nil }
        return (CGPoint(x: size.width / 2 + dot(f.right) / z * focal, y: size.height / 2 - dot(f.above) / z * focal), z)
    }
}
