import Foundation

// How the sky view's live positions are doing, so the screen can say so plainly: still waiting, coming in, or
// stuck because adsb.fi can't be reached or has asked Contrail to slow down. Pure, for tests.

/// Why the sky view has no fresh answer about the planes around you.
enum SkyFeedProblem: Equatable {
    /// No answer at all: offline, timed out, or an error on the way.
    case unreachable
    /// adsb.fi asked Contrail to slow down (429) or is having trouble (5xx), so Contrail waits before asking again.
    case busy

    /// The problem an error from a request stands for.
    static func of(_ error: Error) -> SkyFeedProblem {
        guard let net = error as? NetError else { return .unreachable }
        switch net {
        case .rateLimited:
            return .busy
        case .http(let code, _):
            return code >= 500 ? .busy : .unreachable
        default:
            return .unreachable
        }
    }
}

/// One ask of adsb.fi for the planes around you.
enum SkyFetch: Equatable {
    /// An answer: the planes within range, maybe none.
    case planes([SkyPlane])
    /// No answer, and why.
    case failed(SkyFeedProblem)
}

enum SkyFeed {
    /// How long after the last good answer a run of failures is called out over the planes still on screen. A
    /// single missed answer is not worth a note: planes glide on for 30 s and stay up to a minute.
    static let noteAfter: TimeInterval = 15

    /// True when the screen should say that the planes shown are where they were last seen.
    static func showsStaleNote(problem: SkyFeedProblem?, lastAnswer: Date?, now: Date) -> Bool {
        guard problem != nil, let lastAnswer else { return false }
        return now.timeIntervalSince(lastAnswer) >= noteAfter
    }

    /// How long to wait for a first fix before saying that finding your position is taking a while.
    static let slowFixAfter: TimeInterval = 15

    /// True when no position has come since the screen opened `slowFixAfter` seconds ago.
    static func fixIsSlow(openedAt: Date, now: Date, hasFix: Bool) -> Bool {
        !hasFix && now.timeIntervalSince(openedAt) >= slowFixAfter
    }
}
