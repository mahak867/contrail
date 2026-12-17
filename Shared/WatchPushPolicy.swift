import Foundation

/// Where a flight is, in the few steps the wrist cares about. Several phases fold into one step so a flip between
/// "scheduled" and "check-in open" never wakes the watch.
enum WatchStage: Int, Codable, Comparable, CaseIterable {
    case before, boarding, departed, landed, cancelled, diverted

    init(_ p: FlightPhase) {
        switch p {
        case .scheduled, .checkIn, .unknown: self = .before
        case .boarding, .gateClosed: self = .boarding
        case .taxiOut, .enRoute: self = .departed
        case .landed, .arrived: self = .landed
        case .cancelled: self = .cancelled
        case .diverted: self = .diverted
        }
    }

    static func < (a: WatchStage, b: WatchStage) -> Bool { a.rawValue < b.rawValue }

    /// Nothing more will happen on the way: landed, cancelled or diverted.
    var isFinal: Bool { self == .landed || self == .cancelled || self == .diverted }
}

/// What the watch shows about one flight, reduced to the facts worth waking it for. Times only enter through the
/// delay band, so a two-minute wobble in an estimate never spends a wake-up.
struct WatchPushSnapshot: Codable, Hashable {
    var flightID: UUID
    var isFriend: Bool
    var gate: String?
    var terminal: String?
    var arrivalGate: String?
    var belt: String?
    var stage: WatchStage
    /// See `WatchPushPolicy.delayBand`: departure delay before takeoff, arrival delay after.
    var delayBand: Int
    var departure: Date
    var landing: Date

    init(_ f: Flight, now: Date) {
        let stage = WatchStage(FlightClock.phase(f, at: now))
        flightID = f.id
        isFriend = f.isFriend
        gate = WatchPushPolicy.normalized(f.departure.gate)
        terminal = WatchPushPolicy.normalized(f.departure.terminal)
        arrivalGate = WatchPushPolicy.normalized(f.arrival.gate)
        belt = WatchPushPolicy.normalized(f.arrival.baggageBelt)
        self.stage = stage
        delayBand = WatchPushPolicy.delayBand(stage >= .departed ? f.arrival.delayMinutes : f.departure.delayMinutes)
        departure = f.departure.best
        landing = FlightClock.landing(f)
    }
}

/// One kind of change between two snapshots of the featured flight.
enum WatchChange: String, Codable, CaseIterable {
    case flight, gate, terminal, stage, delay, arrivalGate, belt
}

/// Decides when the iPhone spends one of the day's complication wake-ups (`transferCurrentComplicationUserInfo`,
/// about 50 a day) on the featured flight. Everything else rides the application context, which the watch reads
/// whenever it next runs. Pure, so every rule is unit tested.
enum WatchPushPolicy {
    /// Wake-ups kept back for travel day itself: outside the near window a push needs more than this many left.
    static let reserve = 10
    /// The near window: from 6 hours before departure until an hour after landing. Pushes here may use the reserve.
    static let nearLead: TimeInterval = 6 * 3600
    static let nearTail: TimeInterval = 3600
    /// The far window: from 24 hours before departure. Before that the application context is soon enough.
    static let farLead: TimeInterval = 24 * 3600

    /// Uppercased, trimmed, nil when empty, so "b12 " and "B12" are the same gate.
    static func normalized(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !t.isEmpty else { return nil }
        return t
    }

    /// 0 on time (under 15 min), 1 for 15-29, 2 for 30-59, 3 for 1-2 h, 4 beyond; -1 for 15 min or more early.
    static func delayBand(_ minutes: Int) -> Int {
        if minutes <= -15 { return -1 }
        if minutes < 15 { return 0 }
        if minutes < 30 { return 1 }
        if minutes < 60 { return 2 }
        if minutes < 120 { return 3 }
        return 4
    }

    /// What changed that the wrist should know about. A gate that disappears is not news (sources drop gates
    /// briefly); a gate that appears or moves is.
    static func changes(from old: WatchPushSnapshot?, to new: WatchPushSnapshot) -> Set<WatchChange> {
        guard let old, old.flightID == new.flightID else { return [.flight] }
        var out: Set<WatchChange> = []
        if let g = new.gate, g != old.gate { out.insert(.gate) }
        if let t = new.terminal, t != old.terminal { out.insert(.terminal) }
        if let g = new.arrivalGate, g != old.arrivalGate { out.insert(.arrivalGate) }
        if let b = new.belt, b != old.belt { out.insert(.belt) }
        if new.stage != old.stage { out.insert(.stage) }
        if new.delayBand != old.delayBand, new.stage == old.stage { out.insert(.delay) }
        return out
    }

    static func isNear(_ s: WatchPushSnapshot, now: Date) -> Bool {
        now >= s.departure.addingTimeInterval(-nearLead) && now <= s.landing.addingTimeInterval(nearTail)
    }

    static func isFar(_ s: WatchPushSnapshot, now: Date) -> Bool {
        now >= s.departure.addingTimeInterval(-farLead) && now <= s.landing.addingTimeInterval(nearTail)
    }

    /// True when the change from `old` to `new` is worth one of the `remaining` complication wake-ups at `now`.
    /// Never for a friend's flight, a flight long over, or a change the watch can't show.
    static func shouldPush(old: WatchPushSnapshot?, new: WatchPushSnapshot?, remaining: Int, now: Date) -> Bool {
        guard let new, !new.isFriend, remaining > 0 else { return false }
        let c = changes(from: old, to: new)
        guard !c.isEmpty else { return false }
        // Finished and staying finished (a late belt or arrival gate after a cancellation is noise).
        if let old, old.flightID == new.flightID, old.stage.isFinal, new.stage == old.stage, old.stage != .landed { return false }
        if isNear(new, now: now) { return true }
        // A different flight is featured: the context carries it unless it leaves soon.
        if c == [.flight] { return false }
        return isFar(new, now: now) && remaining > reserve
    }
}
