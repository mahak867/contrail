import CoreGraphics
import Foundation

/// Two people's distance as contrails wound around one Earth: a full turn is once around the equator. The same drawing
/// as the web app's (web/src/friends/Orbits.tsx), on a 640 by 330 canvas with the Earth in the middle.
enum CompareTrails {
    struct Bit: Equatable {
        var from: CGPoint
        var to: CGPoint
        var width: Double
        /// In front of the Earth, not behind it.
        var isFront: Bool
    }

    struct Trail: Equatable {
        var bits: [Bit]
        var end: CGPoint
        /// Which way the plane at the end points, in degrees, 0 to the right.
        var heading: Double
        var endsInFront: Bool
    }

    static let size = CGSize(width: 640, height: 330)
    static let centre = CGPoint(x: 320, y: 165)
    static let earth = 88.0
    /// The whole drawing leans, the Earth inside it doesn't.
    static let tilt = -11.0
    private static let inner = 128.0, outer = 292.0, flat = 0.4, step = 3.0, turn = 360.0
    /// More turns than this run into each other, so both trails are drawn shorter by the same share.
    static let mostTurns = 24.0

    static func point(_ degrees: Double, _ radius: Double) -> CGPoint {
        let a = degrees * .pi / 180
        return CGPoint(x: centre.x + radius * cos(a), y: centre.y + radius * flat * sin(a))
    }

    private static func isFront(_ degrees: Double) -> Bool { sin(degrees * .pi / 180) >= 0 }

    private static func isHidden(_ degrees: Double, _ radius: Double) -> Bool {
        let p = point(degrees, radius)
        return !isFront(degrees) && hypot(p.x - centre.x, p.y - centre.y) < earth + 14
    }

    /// Both trails start side by side, turned so neither plane ends behind the Earth.
    static func make(laps raw: [Double]) -> [Trail] {
        let squeeze = min(1, mostTurns / max(1, raw.max() ?? 1)), laps = raw.map { max(0, $0) * squeeze }
        let gap = min(46, (outer - inner) / (max(1, laps.max() ?? 1) + 0.5)), thick = min(5, gap * 0.34)
        func radius(_ who: Int, _ degrees: Double) -> Double { inner + Double(who) * gap / 2 + gap * degrees / turn }
        let start = (0..<36).map { 150 + Double($0) * 10 }.first { s in
            laps.enumerated().allSatisfy { !isHidden(s + $1 * turn, radius($0, $1 * turn)) }
        } ?? 150
        return laps.enumerated().map { who, n in
            let whole = max(4, n * turn)
            let bits = stride(from: 0, to: whole, by: step).map { a -> Bit in
                let b = min(whole, a + step)
                return Bit(from: point(start + a, radius(who, a)), to: point(start + b, radius(who, b)),
                           width: 0.8 + (thick - 0.8) * pow(b / whole, 0.7), isFront: isFront(start + (a + b) / 2))
            }
            let end = point(start + whole, radius(who, whole)), before = point(start + whole - 3, radius(who, whole - 3))
            return Trail(bits: bits, end: end, heading: atan2(end.y - before.y, end.x - before.x) * 180 / .pi, endsInFront: isFront(start + whole))
        }
    }
}
