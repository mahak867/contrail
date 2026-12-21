import Foundation

/// Pure rules for flight alerts: how loud each change is, what it says, and whether it was already said.
/// Nothing here touches UserNotifications, so every rule can be unit tested. `Notifier` turns a `Message` into a request.
enum NotificationPolicy {

    enum Level: Int, Comparable {
        case passive, active, timeSensitive
        static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    /// One category per kind of alert; each carries its own action set (see `Notifier.categories`).
    enum Category: String, CaseIterable {
        case gate = "contrail.alert.gate"
        case delay = "contrail.alert.delay"
        case boarding = "contrail.alert.boarding"
        case cancelled = "contrail.alert.cancelled"
        case diverted = "contrail.alert.diverted"
        case combined = "contrail.alert.combined"
        case general = "contrail.alert.general"
        /// Categories whose alert is about where to be, so "Show gate on map" makes sense.
        var offersGate: Bool { self == .gate || self == .delay || self == .boarding || self == .combined }
    }

    struct Message: Equatable {
        var title: String
        var body: String
        var level: Level
        var category: Category
        /// 0…1, the Notification Summary's ranking hint.
        var relevance: Double
        /// Cancellations and diversions still get through when the flight is muted.
        var critical: Bool
    }

    // MARK: Per-flight alert level

    /// How much one of your flights may say: every alert, only the urgent ones, or nothing but cancellations and diversions.
    enum FlightLevel: String, CaseIterable, Identifiable {
        case everything, important, muted
        var id: String { rawValue }

        var label: String {
            switch self {
            case .everything: return String(localized: "All alerts")
            case .important: return String(localized: "Urgent only")
            case .muted: return String(localized: "Muted")
            }
        }

        var detail: String {
            switch self {
            case .everything: return String(localized: "Every change and reminder you've switched on in Settings.")
            case .important: return String(localized: "Gate changes near departure, boarding, big delays, cancellations, diversions and when to leave.")
            case .muted: return String(localized: "Only cancellations and diversions.")
            }
        }

        var systemImage: String {
            switch self {
            case .everything: return "bell"
            case .important: return "bell.badge"
            case .muted: return "bell.slash"
            }
        }
    }

    /// Whether a flight's alert level lets this message through. Cancellations and diversions always do.
    static func allows(_ m: Message, level: FlightLevel) -> Bool {
        switch level {
        case .everything: return true
        case .important: return m.critical || m.level == .timeSensitive
        case .muted: return m.critical
        }
    }

    /// Scheduled reminders by key: "checkin", "leavesoon", "leave", "boarding", "bags", "brief".
    static func allowsReminder(_ key: String, level: FlightLevel) -> Bool {
        switch level {
        case .everything: return true
        case .important: return ["boarding", "leave", "leavesoon"].contains(key)
        case .muted: return false
        }
    }

    /// Seconds from `now` until a reminder at `date` should go off, or nil when that moment has passed. Reminders are
    /// scheduled by elapsed time so they keep their moment when the device changes time zone before they fire.
    static func reminderDelay(until date: Date, now: Date = .now) -> TimeInterval? {
        let delay = date.timeIntervalSince(now)
        return delay > 0 ? max(1, delay) : nil
    }

    /// The heads-up before "Time to leave": 20 minutes earlier, and only when that is still ahead and at least
    /// 10 minutes after the plan was made (no point warning twice within a few minutes).
    static func leaveSoonTime(leaveAt: Date, now: Date = .now) -> Date? {
        let t = leaveAt.addingTimeInterval(-20 * 60)
        return t > now.addingTimeInterval(10 * 60) ? t : nil
    }

    // MARK: Priority

    /// Gate and terminal changes within 2 h of departure, cancellations, diversions, boarding, and delays of 30 min or more
    /// within 6 h are time-sensitive. A friend's flight is never more than `.active`: it is not your plane to catch.
    static func level(for kind: FlightEvent.Kind, flight f: Flight, now: Date = .now) -> Level {
        let hours = f.departure.best.timeIntervalSince(now) / 3600
        let leaving = !FlightClock.phase(f, at: now).hasDeparted
        let raw: Level
        switch kind {
        case .cancelled, .diverted, .boarding:
            raw = .timeSensitive
        case .gateChange, .terminalChange:
            raw = leaving && hours <= 2 ? .timeSensitive : .active
        case .delay:
            raw = leaving && hours <= 6 && f.departure.delayMinutes >= 30 ? .timeSensitive : .active
        case .earlier:
            raw = leaving && hours <= 6 ? .active : .passive
        case .inboundLate, .aircraftChange, .baggageBelt, .checkInOpen, .landed, .arrived, .scheduleChange, .arrivalPattern:
            raw = .active
        case .tailAssigned, .departed, .takeoff, .added, .note, .morningBrief, .airportDisruption:
            raw = .passive
        }
        return f.isFriend ? min(raw, .active) : raw
    }

    /// Higher for louder alerts and for flights that leave soon; friends rank below your own flights.
    static func relevance(level: Level, flight f: Flight, now: Date = .now) -> Double {
        let base: Double = level == .timeSensitive ? 0.9 : (level == .active ? 0.5 : 0.2)
        let hours = max(0, f.departure.best.timeIntervalSince(now) / 3600)
        let score = base + 0.09 * max(0, 1 - hours / 24)
        return f.isFriend ? score * 0.5 : score
    }

    static func category(for kind: FlightEvent.Kind) -> Category {
        switch kind {
        case .gateChange, .terminalChange: return .gate
        case .delay, .earlier: return .delay
        case .boarding: return .boarding
        case .cancelled: return .cancelled
        case .diverted: return .diverted
        default: return .general
        }
    }

    // MARK: Dedupe

    static func key(_ f: Flight, _ kind: FlightEvent.Kind) -> String { "\(f.id.uuidString)|\(kind.rawValue)" }

    /// The fact an event reports, read from the flight's state. Two events with the same value say the same thing.
    static func value(_ kind: FlightEvent.Kind, flight f: Flight) -> String {
        switch kind {
        case .gateChange: return GateNormalizer.normalize(gate: f.departure.gate, terminal: f.departure.terminal)
        case .terminalChange: return GateNormalizer.normalizeTerminal(f.departure.terminal)
        // The forecast bucket keeps "likely 30 min late" apart from the airline confirming the same time later.
        case .delay, .earlier: return "\(Int(f.departure.best.timeIntervalSince1970 / 60))|\((f.forecast?.expectedMinutes ?? 0) / 15)"
        case .diverted: return f.divertedTo?.code ?? "1"
        case .aircraftChange, .tailAssigned: return f.aircraft?.registration ?? ""
        case .baggageBelt: return f.arrival.baggageBelt ?? ""
        default: return "1"
        }
    }

    /// Drops events that repeat the last fact sent for the same flight and kind, and gate flip-backs, then records what is kept.
    static func apply(_ events: [FlightEvent], flight f: Flight, lastSent: inout [String: String]) -> [FlightEvent] {
        var out: [FlightEvent] = []
        for ev in events {
            if ev.kind == .gateChange, GateNormalizer.flipBack(f.gateLog, side: "dep") != nil { continue }
            if out.contains(where: { $0.kind == ev.kind }) { continue }
            // A schedule change or an arrival pattern carries its own fact in its short line (the new times, or what the
            // track showed), so the same change or the same kind of pattern is said once, however often it is seen again.
            let k = key(f, ev.kind)
            let v = ev.kind == .scheduleChange || ev.kind == .arrivalPattern ? (ev.short ?? ev.message) : value(ev.kind, flight: f)
            if lastSent[k] == v { continue }
            lastSent[k] = v
            out.append(ev)
        }
        // Old flights never come back; keep the store small.
        if lastSent.count > 400 { lastSent = lastSent.filter { $0.key.hasPrefix(f.id.uuidString) } }
        return out
    }

    // MARK: Copy

    /// "14:05", plus the zone name when the airport's offset differs from the device's.
    static func timeText(_ d: Date, tz: TimeZone, device: TimeZone = .current) -> String {
        let t = Fmt.time(d, tz: tz)
        return tz.secondsFromGMT(for: d) == device.secondsFromGMT(for: d) ? t : "\(t) \(Fmt.tzAbbrev(d, tz: tz))"
    }

    /// Title: flight and what changed. Body: the new fact, the old fact and what to do, in the departure airport's time.
    static func message(events: [FlightEvent], flight f: Flight, previous p: Flight, now: Date = .now, device: TimeZone = .current) -> Message? {
        let ordered = events.enumerated().sorted { (FlightReconciler.priority($0.element.kind), $0.offset) < (FlightReconciler.priority($1.element.kind), $1.offset) }.map(\.element)
        guard let top = ordered.first else { return nil }
        let lvl = ordered.map { level(for: $0.kind, flight: f, now: now) }.max() ?? .passive
        let critical = ordered.contains { $0.kind == .cancelled || $0.kind == .diverted }
        var title = headline(top, f, p)
        let body: String
        let category: Category
        if ordered.count == 1 {
            body = singleBody(top, f, p, now, device)
            category = Self.category(for: top.kind)
        } else {
            var b = FlightReconciler.combinedBody(ordered)
            if !critical, ordered.contains(where: { [.gateChange, .terminalChange, .delay, .earlier].contains($0.kind) }),
               let when = boardingPart(f, now, device) { b += " · " + when }
            body = b
            category = .combined
            title = String(localized: "\(title) (+\(ordered.count - 1))")
        }
        if let name = f.friendName { title = String(localized: "\(name): \(title)") }
        return Message(title: title, body: body, level: lvl, category: category,
                       relevance: relevance(level: lvl, flight: f, now: now), critical: critical)
    }

    /// At most six words, flight number included.
    static func headline(_ ev: FlightEvent, _ f: Flight, _ p: Flight) -> String {
        let n = f.number
        switch ev.kind {
        case .gateChange: return f.departure.gate.map { String(localized: "\(n) gate now \($0)") } ?? String(localized: "\(n) gate changed")
        case .terminalChange: return f.departure.terminal.map { String(localized: "\(n) terminal now \($0)") } ?? String(localized: "\(n) terminal changed")
        case .delay:
            return f.departure.delayMinutes >= 10 ? String(localized: "\(n) delayed \(f.departure.delayMinutes) min") : String(localized: "\(n) may be delayed")
        case .earlier: return String(localized: "\(n) leaving \(max(1, Int(p.departure.best.timeIntervalSince(f.departure.best) / 60))) min earlier")
        case .cancelled: return String(localized: "\(n) cancelled")
        case .diverted: return f.divertedTo.map { String(localized: "\(n) diverted to \($0.code)") } ?? String(localized: "\(n) diverted")
        case .aircraftChange: return String(localized: "\(n) aircraft swapped")
        case .tailAssigned: return String(localized: "\(n) aircraft assigned")
        case .baggageBelt: return f.arrival.baggageBelt.map { String(localized: "\(n) bags on belt \($0)") } ?? String(localized: "\(n) bags arriving")
        case .departed: return String(localized: "\(n) left the gate")
        case .takeoff: return String(localized: "\(n) took off")
        case .landed: return String(localized: "\(n) landed")
        case .arrived: return String(localized: "\(n) at the gate")
        case .inboundLate: return String(localized: "\(n) plane running late")
        case .checkInOpen: return String(localized: "\(n) check-in is open")
        case .boarding: return String(localized: "\(n) boarding now")
        case .scheduleChange: return String(localized: "\(n) schedule changed")
        case .arrivalPattern: return ev.short.map { "\(n) \($0)" } ?? String(localized: "\(n) update")
        default: return String(localized: "\(n) update")
        }
    }

    private static func boardingPart(_ f: Flight, _ now: Date, _ device: TimeZone) -> String? {
        let tz = f.departure.airport.timeZone
        let board = FlightClock.boardingStart(f)
        if board > now { return String(localized: "boarding \(timeText(board, tz: tz, device: device))") }
        if !FlightClock.phase(f, at: now).hasDeparted { return String(localized: "departs \(timeText(f.departure.best, tz: tz, device: device))") }
        return nil
    }

    private static func singleBody(_ ev: FlightEvent, _ f: Flight, _ p: Flight, _ now: Date, _ device: TimeZone) -> String {
        let tz = f.departure.airport.timeZone
        func t(_ d: Date) -> String { timeText(d, tz: tz, device: device) }
        var parts: [String] = []
        switch ev.kind {
        case .gateChange:
            let g = f.departure.gate ?? "", og = p.departure.gate ?? ""
            let hadOld = !GateNormalizer.normalize(gate: og, terminal: p.departure.terminal).isEmpty
            parts.append(hadOld ? String(localized: "Gate \(og) → \(g)") : String(localized: "Gate \(g) assigned"))
            if let b = boardingPart(f, now, device) { parts.append(b) }
        case .terminalChange:
            let nt = f.departure.terminal ?? ""
            parts.append(p.departure.terminal.map { String(localized: "Terminal \($0) → \(nt)") } ?? String(localized: "Terminal \(nt)"))
            if let g = f.departure.gate { parts.append(String(localized: "gate \(g)")) }
        case .delay where f.departure.delayMinutes >= 10:
            parts.append(String(localized: "Now \(t(f.departure.best)), was \(t(p.departure.best))"))
            if let g = f.departure.gate { parts.append(String(localized: "gate \(g)")) }
            if let b = boardingPart(f, now, device), FlightClock.boardingStart(f) > now { parts.append(b) }
        case .delay:
            parts.append(String(localized: "The airline has not said so yet"))
            if let fo = f.forecast { parts.append(String(localized: "expect about \(fo.expectedMinutes) min")) }
            parts.append(String(localized: "departs \(t(f.departure.best))"))
        case .earlier:
            parts.append(String(localized: "Now \(t(f.departure.best)), was \(t(p.departure.best))"))
            if let b = boardingPart(f, now, device) { parts.append(b) }
        case .cancelled:
            parts.append(String(localized: "Was \(t(p.departure.best)) to \(f.arrival.airport.code)"))
            parts.append(String(localized: "contact the airline to rebook"))
        case .diverted:
            parts.append(f.divertedTo.map { String(localized: "Heading to \($0.code), not \(f.arrival.airport.code)") } ?? String(localized: "Not going to \(f.arrival.airport.code)"))
            parts.append(String(localized: "ask the airline about next steps"))
        case .boarding:
            parts.append(f.departure.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not yet assigned"))
            parts.append(String(localized: "departs \(t(f.departure.best))"))
        default:
            return ev.message
        }
        return parts.joined(separator: " · ")
    }
}
