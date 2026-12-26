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
        let x: Double = Double(centre.x) + radius * cos(a)
        let y: Double = Double(centre.y) + radius * flat * sin(a)
        return CGPoint(x: x, y: y)
    }

    private static func isFront(_ degrees: Double) -> Bool { sin(degrees * Double.pi / 180) >= 0 }

    private static func isHidden(_ degrees: Double, _ radius: Double) -> Bool {
        let p = point(degrees, radius)
        return !isFront(degrees) && Double(hypot(p.x - centre.x, p.y - centre.y)) < earth + 14
    }

    /// Both trails start side by side, turned so neither plane ends behind the Earth.
    static func make(laps real: [Double]) -> [Trail] {
        let longest: Double = max(1, real.max() ?? 1)
        let squeeze: Double = min(1, mostTurns / longest)
        let turns: [Double] = real.map { max(0, $0) * squeeze }
        let most: Double = max(1, turns.max() ?? 1)
        let gap: Double = min(46, (outer - inner) / (most + 0.5))

        func radius(_ who: Int, _ degrees: Double) -> Double {
            let from: Double = inner + Double(who) * gap / 2
            return from + gap * degrees / turn
        }
        func planesShow(from start: Double) -> Bool {
            for (who, n) in turns.enumerated() where isHidden(start + n * turn, radius(who, n * turn)) { return false }
            return true
        }
        let starts: [Double] = (0..<36).map { 150 + Double($0) * 10 }
        let start: Double = starts.first(where: planesShow) ?? 150
        return turns.enumerated().map { who, n in
            trail(degrees: max(4, n * turn), from: start, thick: min(5, gap * 0.34)) { radius(who, $0) }
        }
    }

    private static func trail(degrees whole: Double, from start: Double, thick: Double, radius: (Double) -> Double) -> Trail {
        var bits: [Bit] = []
        for a in stride(from: 0.0, to: whole, by: step) {
            let b: Double = min(whole, a + step)
            let grown: Double = pow(b / whole, 0.7)
            bits.append(Bit(from: point(start + a, radius(a)), to: point(start + b, radius(b)),
                            width: 0.8 + (thick - 0.8) * grown, isFront: isFront(start + (a + b) / 2)))
        }
        let end = point(start + whole, radius(whole))
        let before = point(start + whole - 3, radius(whole - 3))
        let heading: Double = atan2(Double(end.y - before.y), Double(end.x - before.x)) * 180 / Double.pi
        return Trail(bits: bits, end: end, heading: heading, endsInFront: isFront(start + whole))
    }
}
