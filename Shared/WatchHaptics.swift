import Foundation

/// The kinds of news the wrist gets its own tap for.
enum WatchAlertKind: String, Codable, CaseIterable {
    case gateChange, boarding, delayWorse, delayBetter, departed, landed, belt, cancelled, diverted

    /// Higher first, when one update brings several.
    var priority: Int {
        switch self {
        case .cancelled: return 9
        case .diverted: return 8
        case .gateChange: return 7
        case .boarding: return 6
        case .delayWorse: return 5
        case .landed: return 4
        case .departed: return 3
        case .delayBetter: return 2
        case .belt: return 1
        }
    }

    /// Spoken with the tap for VoiceOver and shown on the page for a moment.
    var title: String {
        switch self {
        case .gateChange: return String(localized: "Gate changed")
        case .boarding: return String(localized: "Boarding now")
        case .delayWorse: return String(localized: "Delayed further")
        case .delayBetter: return String(localized: "Delay shorter")
        case .departed: return String(localized: "On the way")
        case .landed: return String(localized: "Landed")
        case .belt: return String(localized: "Bags belt assigned")
        case .cancelled: return String(localized: "Cancelled")
        case .diverted: return String(localized: "Diverted")
        }
    }

    var symbol: String {
        switch self {
        case .gateChange: return "arrow.left.arrow.right"
        case .boarding: return "figure.walk"
        case .delayWorse: return "clock.badge.exclamationmark"
        case .delayBetter: return "clock.arrow.circlepath"
        case .departed: return "airplane.departure"
        case .landed: return "airplane.arrival"
        case .belt: return "suitcase.fill"
        case .cancelled: return "xmark.octagon.fill"
        case .diverted: return "arrow.triangle.branch"
        }
    }
}

/// The watch's built-in taps (`WKHapticType`), named here so the mapping is testable on the iPhone too.
enum WatchHapticTap: String, Codable, CaseIterable {
    case notification, directionUp, directionDown, success, failure, retry, start, stop, click
}

/// One tap and how long to wait after the previous one.
struct WatchHapticStep: Hashable {
    var tap: WatchHapticTap
    var delay: TimeInterval
}

/// Short haptic "words", distinct enough to tell apart without looking: a gate change goes up then down (you're
/// moving), boarding is a start, a worse delay is a failure and a better one a success, landing is two successes.
/// They play only while Contrail is in front (the app or its long-look notification); the system's own
/// notification tap can't be replaced.
enum WatchHaptics {
    /// Gap between taps: long enough to feel as two, short enough to feel like one word.
    static let gap: TimeInterval = 0.45

    static func pattern(for kind: WatchAlertKind) -> [WatchHapticStep] {
        let taps: [WatchHapticTap]
        switch kind {
        case .gateChange: taps = [.directionUp, .directionDown]
        case .boarding: taps = [.start]
        case .delayWorse: taps = [.failure]
        case .delayBetter: taps = [.success]
        case .departed: taps = [.directionUp]
        case .landed: taps = [.success, .success]
        case .belt: taps = [.click, .click]
        case .cancelled: taps = [.failure, .stop]
        case .diverted: taps = [.retry, .failure]
        }
        return taps.enumerated().map { WatchHapticStep(tap: $0.element, delay: $0.offset == 0 ? 0 : gap) }
    }

    /// Seconds from the first tap to the last.
    static func duration(of kind: WatchAlertKind) -> TimeInterval { pattern(for: kind).reduce(0) { $0 + $1.delay } }

    /// The one alert an update of the same flight deserves, or nil when nothing the wrist cares about changed.
    /// A different flight becoming the featured one is not an alert.
    static func alert(from old: WatchPushSnapshot?, to new: WatchPushSnapshot) -> WatchAlertKind? {
        guard let old, old.flightID == new.flightID, !new.isFriend else { return nil }
        var found: [WatchAlertKind] = []
        if new.stage != old.stage {
            switch new.stage {
            case .cancelled: found.append(.cancelled)
            case .diverted: found.append(.diverted)
            case .landed where old.stage < .landed: found.append(.landed)
            case .departed where old.stage < .departed: found.append(.departed)
            case .boarding where old.stage < .boarding: found.append(.boarding)
            default: break
            }
        }
        let c = WatchPushPolicy.changes(from: old, to: new)
        if new.stage < .departed, c.contains(.gate) || c.contains(.terminal) { found.append(.gateChange) }
        if c.contains(.delay) { found.append(new.delayBand > old.delayBand ? .delayWorse : .delayBetter) }
        if c.contains(.belt) { found.append(.belt) }
        return found.max { $0.priority < $1.priority }
    }

    /// The strongest alert across a whole update of the flight list, with the flight it is about.
    static func strongest(old: [UUID: WatchPushSnapshot], new: [WatchPushSnapshot]) -> (flightID: UUID, kind: WatchAlertKind)? {
        new.compactMap { s in alert(from: old[s.flightID], to: s).map { (s.flightID, $0) } }
            .max { $0.1.priority < $1.1.priority }
            .map { (flightID: $0.0, kind: $0.1) }
    }
}
