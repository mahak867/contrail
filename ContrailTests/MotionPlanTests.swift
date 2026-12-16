import XCTest
import CoreGraphics
@testable import Contrail

final class MotionPlanTests: XCTestCase {
    private let size = CGSize(width: 300, height: 24)

    // MARK: Tokens by phase

    func testTouchdownBounces() {
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .enRoute, to: .landed), .bouncy)
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .enRoute, to: .arrived), .bouncy)
    }

    func testBadNewsNeverBounces() {
        for from in FlightPhase.allCases {
            XCTAssertNotEqual(MotionPlan.token(forPhaseChange: from, to: .cancelled), .bouncy)
            XCTAssertNotEqual(MotionPlan.token(forPhaseChange: from, to: .diverted), .bouncy)
        }
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .boarding, to: .cancelled), .snappy)
    }

    func testDepartureGlides() {
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .gateClosed, to: .taxiOut), .smooth)
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .taxiOut, to: .enRoute), .smooth)
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .landed, to: .arrived), .smooth)
    }

    func testGroundChangesAndFirstShowAreSnappy() {
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .checkIn, to: .boarding), .snappy)
        XCTAssertEqual(MotionPlan.token(forPhaseChange: nil, to: .landed), .snappy)
        XCTAssertEqual(MotionPlan.token(forPhaseChange: .enRoute, to: .enRoute), .snappy)
    }

    // MARK: Reduce Motion

    func testReduceMotionFallsBackToFadeForEveryToken() {
        for t in MotionPlan.Token.allCases {
            XCTAssertEqual(MotionPlan.resolve(t, reduceMotion: true), .reduced)
            XCTAssertEqual(MotionPlan.resolve(t, reduceMotion: false), t)
        }
    }

    func testReduceMotionStopsLoopsLiftsAndBounces() {
        XCTAssertFalse(MotionPlan.loops(active: true, reduceMotion: true))
        XCTAssertFalse(MotionPlan.loops(active: false, reduceMotion: false))
        XCTAssertTrue(MotionPlan.loops(active: true, reduceMotion: false))
        XCTAssertEqual(MotionPlan.appearLift(reduceMotion: true), 0)
        XCTAssertGreaterThan(MotionPlan.appearLift(reduceMotion: false), 0)
        XCTAssertNil(MotionPlan.phaseEffectKey(.boarding, reduceMotion: true))
        XCTAssertEqual(MotionPlan.phaseEffectKey(.boarding, reduceMotion: false), .boarding)
        for step in MotionPlan.Celebration.allCases {
            XCTAssertEqual(step.scale(reduceMotion: true), 1)
        }
    }

    // MARK: Celebration

    func testCelebratesOnlyALiveTouchdown() {
        XCTAssertTrue(MotionPlan.celebrates(from: .enRoute, to: .landed))
        XCTAssertTrue(MotionPlan.celebrates(from: .taxiOut, to: .arrived))
        XCTAssertFalse(MotionPlan.celebrates(from: nil, to: .landed))
        XCTAssertFalse(MotionPlan.celebrates(from: .landed, to: .arrived))
        XCTAssertFalse(MotionPlan.celebrates(from: .enRoute, to: .diverted))
        XCTAssertFalse(MotionPlan.celebrates(from: .scheduled, to: .arrived))
    }

    func testCelebrationStartsAndEndsInvisible() {
        XCTAssertEqual(MotionPlan.Celebration.allCases.first, .rest)
        XCTAssertEqual(MotionPlan.Celebration.rest.opacity, 0)
        XCTAssertEqual(MotionPlan.Celebration.spread.opacity, 0)
        XCTAssertGreaterThan(MotionPlan.Celebration.glow.opacity, 0)
    }

    // MARK: Stagger

    func testStaggerDelayIsCapped() {
        XCTAssertEqual(MotionPlan.staggerDelay(0), 0)
        XCTAssertEqual(MotionPlan.staggerDelay(-3), 0)
        XCTAssertEqual(MotionPlan.staggerDelay(2), 0.08, accuracy: 1e-9)
        XCTAssertEqual(MotionPlan.staggerDelay(8), MotionPlan.staggerDelay(40), accuracy: 1e-9)
        XCTAssertLessThan(MotionPlan.staggerDelay(100), MotionPlan.introWindow)
    }

    // MARK: Arc geometry

    func testArcEndsOnTheBaselineAndPeaksAtTheTop() {
        let a = MotionPlan.arcPoint(0, in: size), b = MotionPlan.arcPoint(1, in: size), mid = MotionPlan.arcPoint(0.5, in: size)
        XCTAssertEqual(a.x, 0, accuracy: 1e-9); XCTAssertEqual(a.y, 24, accuracy: 1e-9)
        XCTAssertEqual(b.x, 300, accuracy: 1e-9); XCTAssertEqual(b.y, 24, accuracy: 1e-9)
        XCTAssertEqual(mid.x, 150, accuracy: 1e-9); XCTAssertEqual(mid.y, 0, accuracy: 1e-9)
    }

    func testArcClampsBadProgress() {
        XCTAssertEqual(MotionPlan.clamp(.nan), 0)
        XCTAssertEqual(MotionPlan.clamp(-0.5), 0)
        XCTAssertEqual(MotionPlan.clamp(1.7), 1)
        XCTAssertEqual(MotionPlan.clamp(.infinity), 1)
        XCTAssertEqual(MotionPlan.arcPoint(2, in: size), MotionPlan.arcPoint(1, in: size))
    }

    func testPlaneClimbsThenLevelsThenDescends() {
        XCTAssertLessThan(MotionPlan.arcAngle(0, in: size), 0)            // nose up (screen y grows downwards)
        XCTAssertEqual(MotionPlan.arcAngle(0.5, in: size), 0, accuracy: 1e-9)
        XCTAssertGreaterThan(MotionPlan.arcAngle(1, in: size), 0)         // nose down
        XCTAssertEqual(MotionPlan.arcAngle(0.2, in: size), -MotionPlan.arcAngle(0.8, in: size), accuracy: 1e-9)
        XCTAssertEqual(MotionPlan.arcAngle(0.3, in: .zero), 0)
    }

    func testArcLengthIsLongerThanTheChord() {
        let total = MotionPlan.arcLength(to: 1, in: size)
        XCTAssertGreaterThan(total, 300)
        XCTAssertLessThan(total, 300 + 2 * 24)
        XCTAssertEqual(MotionPlan.arcLength(to: 0, in: size), 0)
    }

    func testPlaneSitsAtTheTipOfTheFlownLine() {
        XCTAssertEqual(MotionPlan.arcParameter(forFraction: 0, in: size), 0)
        XCTAssertEqual(MotionPlan.arcParameter(forFraction: 1, in: size), 1)
        XCTAssertEqual(MotionPlan.arcParameter(forFraction: 0.5, in: size), 0.5, accuracy: 1e-3)   // symmetric arc
        let total = MotionPlan.arcLength(to: 1, in: size)
        for f in [0.1, 0.25, 0.6, 0.9] {
            let t = MotionPlan.arcParameter(forFraction: f, in: size)
            XCTAssertEqual(MotionPlan.arcLength(to: t, in: size) / total, f, accuracy: 0.01)
        }
        // Monotonic: more progress never moves the plane backwards.
        var last = -1.0
        for i in 0...20 {
            let t = MotionPlan.arcParameter(forFraction: Double(i) / 20, in: size)
            XCTAssertGreaterThanOrEqual(t, last)
            last = t
        }
    }
}
