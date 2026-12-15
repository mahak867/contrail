import Foundation

/// Everything a complication or the Always On page draws for one flight at one moment, worked out without SwiftUI
/// so each family shows the same facts and the rules are unit tested.
struct WatchFace: Equatable {
    /// What the ring and the gate chip are coloured by; every tone also has its own glyph.
    enum Tone: Equatable {
        /// Nothing to worry about.
        case calm
        /// Worth a look: the gate moved, a delay of 15 minutes or more, a tight connection.
        case attention
        /// Cancelled or diverted.
        case alert
        /// Landed or at the gate.
        case done
    }

    /// The short thing in the middle of the ring.
    enum Center: Equatable {
        /// Under an hour to go: a live mm:ss countdown to this moment.
        case countdown(Date)
        /// "42m", "3h", or a day further out.
        case text(String)
        /// In the air: the destination code under a plane.
        case destination(String)
        case check
        case cross
    }

    var flightID: UUID
    var number: String
    var from: String
    var to: String
    var stage: WatchStage
    /// 0...1: the three hours before departure fill the ring, then the flight itself.
    var progress: Double
    var tone: Tone
    var center: Center
    enum GateKind: Equatable { case departure, arrival, belt }

    /// The gate that matters now: departure gate before takeoff, arrival gate (or belt) after.
    var gateKind: GateKind?
    var gate: String?
    var departure: Date
    var gateChanged: Bool
    /// Not confirmed for an hour: drawn greyed out.
    var gateStale: Bool
    /// "Boards", "Departs", "Lands", "At gate": the next milestone, with its time.
    var nextLabel: String?
    var nextDate: Date?
    /// The span over which a self-advancing progress view can run on its own, when there is one.
    var timerRange: ClosedRange<Date>?
    var symbol: String

    /// The window before departure that fills the ring.
    static let lead: TimeInterval = 3 * 3600
    static let gateWindow: TimeInterval = 30 * 60

    static func make(_ f: Flight, info: WatchFlightInfo? = nil, localGateChange: Date? = nil, at now: Date) -> WatchFace {
        let ph = FlightClock.phase(f, at: now)
        let stage = WatchStage(ph)
        let changed = gateChanged(f, local: localGateChange, now: now)
        let delay = stage >= .departed ? f.arrival.delayMinutes : f.departure.delayMinutes
        let tone: Tone
        switch stage {
        case .cancelled, .diverted: tone = .alert
        case .landed: tone = .done
        default:
            let tight = info?.connection?.risk.needsAttention == true
            tone = changed || delay >= 15 || tight ? .attention : .calm
        }
        let next = nextMilestone(f, stage: stage, phase: ph, now: now)
        var gateKind: GateKind?, gate: String?
        if stage < .departed {
            gateKind = .departure; gate = f.departure.gate
        } else if let g = f.arrival.gate, stage != .cancelled {
            gateKind = .arrival; gate = g
        } else if let b = f.arrival.baggageBelt, stage != .cancelled {
            gateKind = .belt; gate = b
        }
        return WatchFace(flightID: f.id, number: f.number, from: f.departure.airport.code, to: f.arrival.airport.code,
                         stage: stage, progress: progress(f, phase: ph, now: now), tone: tone,
                         center: center(f, stage: stage, now: now), gateKind: gateKind, gate: gate, departure: f.departure.best,
                         gateChanged: changed && stage < .departed,
                         gateStale: stage < .departed && WatchFreshness.gateIsStale(f, now: now),
                         nextLabel: next?.label, nextDate: next?.date, timerRange: timerRange(f, phase: ph, now: now),
                         symbol: symbol(stage: stage, tone: tone))
    }

    static func gateChanged(_ f: Flight, local: Date?, now: Date) -> Bool {
        guard let d = [f.lastDepartureGateMove, local].compactMap({ $0 }).max() else { return false }
        return now.timeIntervalSince(d) < gateWindow && now >= d
    }

    static func progress(_ f: Flight, phase ph: FlightPhase, now: Date) -> Double {
        switch WatchStage(ph) {
        case .cancelled: return 0
        case .landed: return 1
        case .departed, .diverted: return min(1, max(0, FlightClock.gateProgress(f, at: now)))
        case .before, .boarding:
            let remaining = f.departure.best.timeIntervalSince(now)
            return 1 - min(1, max(0, remaining / lead))
        }
    }

    static func center(_ f: Flight, stage: WatchStage, now: Date) -> Center {
        switch stage {
        case .cancelled: return .cross
        case .landed: return .check
        case .departed, .diverted: return .destination((f.divertedTo ?? f.arrival.airport).code)
        case .before, .boarding:
            let left = f.departure.best.timeIntervalSince(now)
            if left <= 0 { return .text(String(localized: "now", comment: "Relative time: right now")) }
            if left < 3600 { return .countdown(f.departure.best) }
            return .text(shortCountdown(left))
        }
    }

    /// "42m" under an hour, "5h" under a day, then the weekday ("Tue").
    static func shortCountdown(_ seconds: TimeInterval) -> String {
        let m = max(0, Int(seconds / 60))
        if m < 60 { return String(localized: "\(m)m", comment: "Short duration in minutes, e.g. 45m") }
        if m < 24 * 60 { return String(localized: "\(m / 60)h", comment: "Short duration in whole hours, e.g. 5h") }
        return String(localized: "\(m / (24 * 60))d", comment: "Short duration in whole days, e.g. 3d")
    }

    static func nextMilestone(_ f: Flight, stage: WatchStage, phase ph: FlightPhase, now: Date) -> (label: String, date: Date)? {
        if stage == .cancelled || stage == .diverted || ph == .arrived { return nil }
        let steps: [(String, Date)] = [
            (String(localized: "Boards"), FlightClock.boardingStart(f)),
            (String(localized: "Doors close"), FlightClock.doorsClose(f)),
            (String(localized: "Departs"), f.departure.best),
            (String(localized: "Lands"), FlightClock.landing(f)),
            (String(localized: "At gate"), f.arrival.best),
        ]
        guard let s = steps.first(where: { $0.1 > now }) else { return nil }
        return (s.0, s.1)
    }

    static func timerRange(_ f: Flight, phase ph: FlightPhase, now: Date) -> ClosedRange<Date>? {
        let r: ClosedRange<Date>
        switch WatchStage(ph) {
        case .departed:
            let a = FlightClock.takeoff(f), b = FlightClock.landing(f)
            guard a < b else { return nil }
            r = a...b
        case .before, .boarding:
            let a = f.departure.best.addingTimeInterval(-lead), b = f.departure.best
            r = a...b
        default: return nil
        }
        return r.contains(now) ? r : nil
    }

    static func symbol(stage: WatchStage, tone: Tone) -> String {
        switch stage {
        case .cancelled: return "xmark.octagon.fill"
        case .diverted: return "arrow.triangle.branch"
        case .landed: return "airplane.arrival"
        case .departed: return "airplane"
        case .boarding: return "figure.walk"
        case .before: return tone == .attention ? "exclamationmark.triangle.fill" : "airplane.departure"
        }
    }

    /// "GATE", "ARR GATE" or "BELT", for the tile's caption.
    var gateLabel: String? {
        switch gateKind {
        case .departure: return String(localized: "GATE")
        case .arrival: return String(localized: "ARR GATE")
        case .belt: return String(localized: "BELT")
        case nil: return nil
        }
    }

    /// One short line for the inline complication: "BA 117 · Gate B12 · 42m", "BA 117 · Lands 14:05".
    func inlineText(now: Date, tz: TimeZone) -> String {
        var parts = [number]
        switch stage {
        case .cancelled: parts.append(String(localized: "Cancelled"))
        case .diverted: parts.append(String(localized: "Diverted"))
        case .landed:
            if let g = gate { parts.append(gateKind == .belt ? String(localized: "Belt \(g)") : String(localized: "Gate \(g)")) }
            else { parts.append(String(localized: "Landed")) }
        case .departed:
            if let d = nextDate { parts.append(String(localized: "Lands \(Fmt.time(d, tz: tz))", comment: "Inline complication: landing time")) }
        case .before, .boarding:
            if let g = gate { parts.append(String(localized: "Gate \(g)")) }
            let left = departure.timeIntervalSince(now)
            if stage == .boarding { parts.append(String(localized: "Boarding")) }
            else if left > 0 { parts.append(WatchFace.shortCountdown(left)) }
        }
        return parts.joined(separator: " · ")
    }
}
