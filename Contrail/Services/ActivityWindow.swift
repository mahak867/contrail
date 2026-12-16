import Foundation

/// When a flight's Live Activity should be on the Lock Screen.
///
/// iOS ends a Live Activity 8 hours after it starts. Starting every activity 4 hours before departure meant any trip
/// longer than about 4 hours from that start to landing lost its card mid-air, so the landing countdown and arrival
/// gate never showed on a long flight. The plan starts a long flight later, at `landing - 7.5 h`, which keeps half an
/// hour spare for taxiing in. The part of the day before that start is covered by the "Next flight" widget.
struct ActivityWindowPlan: Equatable {
    /// When the activity should appear.
    var start: Date
    /// When it should be gone: 15 minutes after landing.
    var end: Date
    /// True when the usual 4 hour lead was shortened to fit the 8 hour limit.
    var trimmed: Bool
    /// True when the system can be asked now to start the activity by itself at `start` (iOS 26 scheduled start).
    var schedulesAhead: Bool

    /// Inside the window: the activity should be running now.
    func shouldBeRunning(at now: Date) -> Bool { now >= start && now < end }
}

enum ActivityWindow {
    /// How long before departure a short flight's activity starts.
    static let usualLead: TimeInterval = 4 * 3600
    /// The longest span we let an activity run: the system's 8 hours minus a 30 minute margin.
    static let longestRun: TimeInterval = 7.5 * 3600
    /// How far ahead a scheduled start is booked with the system. Further out, times still move too much.
    static let scheduleHorizon: TimeInterval = 24 * 3600

    /// `supportsScheduledStart` is true on iOS 26 and later, where `Activity.request(..., start:)` exists.
    static func plan(for f: Flight, now: Date, supportsScheduledStart: Bool) -> ActivityWindowPlan {
        let landing = FlightClock.landing(f)
        let usual = f.departure.best.addingTimeInterval(-usualLead)
        let latest = landing.addingTimeInterval(-longestRun)
        let start = max(usual, latest)
        let ahead = supportsScheduledStart && start > now && start.timeIntervalSince(now) <= scheduleHorizon
        return ActivityWindowPlan(start: start, end: landing.addingTimeInterval(15 * 60), trimmed: latest > usual, schedulesAhead: ahead)
    }
}

// MARK: - Alerts on Live Activity updates

/// Which global alert switches (Settings) apply to the Live Activity's own alerts.
struct ActivityAlertSwitches: Equatable {
    var gates = true
    var delays = true
    var boarding = true
    var landing = true

    init(gates: Bool = true, delays: Bool = true, boarding: Bool = true, landing: Bool = true) {
        self.gates = gates; self.delays = delays; self.boarding = boarding; self.landing = landing
    }

    init(settings: AppSettings) {
        self.init(gates: settings.alertGates, delays: settings.alertDelays, boarding: settings.alertBoarding, landing: settings.alertTakeoffLanding)
    }
}

/// An alert to attach to one Live Activity update: it lights the screen, expands the Dynamic Island and reaches a
/// paired Apple Watch, with no push server needed.
struct ActivityAlert: Equatable {
    enum Kind: String { case cancelled, diverted, gate, boarding, delay, landed }
    var kind: Kind
    /// Remembered per activity so the same fact never alerts twice (a gate that flips back and forth alerts once).
    var key: String
    var title: String
    var body: String
}

#if canImport(ActivityKit) && os(iOS)
/// Pure rules for when a Live Activity update carries an alert. One alert per update at most, the most urgent first.
enum ActivityAlertPolicy {
    /// - Parameters:
    ///   - old: what the activity showed before; nil for a brand-new activity (which never alerts).
    ///   - level: the flight's own alert level. Muted never alerts here: the regular notification still covers a
    ///     cancellation or diversion. Urgent only keeps cancellations, diversions, gate changes within 2 hours of
    ///     departure, boarding and delays of 30 minutes or more.
    ///   - sent: keys already alerted for this activity.
    static func alert(attributes a: FlightActivityAttributes, old: FlightActivityAttributes.ContentState?,
                      new s: FlightActivityAttributes.ContentState, level: NotificationPolicy.FlightLevel,
                      switches: ActivityAlertSwitches, sent: Set<String>, now: Date) -> ActivityAlert? {
        guard let old, level != .muted else { return nil }
        let urgentOnly = level == .important
        func fresh(_ key: String) -> Bool { !sent.contains(key) }

        if s.phase == .cancelled, old.phase != .cancelled, fresh("cancelled") {
            return ActivityAlert(kind: .cancelled, key: "cancelled",
                                 title: String(localized: "\(a.number) is cancelled"),
                                 body: String(localized: "Open Contrail to see your options."))
        }
        if s.phase == .diverted, old.phase != .diverted, fresh("diverted") {
            let body = s.divertedTo.map { String(localized: "Now heading to \($0).") } ?? String(localized: "Open Contrail for the latest.")
            return ActivityAlert(kind: .diverted, key: "diverted", title: String(localized: "\(a.number) is diverting"), body: body)
        }
        if s.phase == .cancelled || s.phase == .diverted { return nil }

        let group = s.group(at: now)
        if switches.gates, let g = s.gate, now < s.departure, gateKey(g) != old.gate.map(gateKey), fresh("gate|" + gateKey(g)) {
            let soon = s.departure.timeIntervalSince(now) <= 2 * 3600
            if !urgentOnly || soon {
                let body = old.gate.map { String(localized: "\(a.number) moved from gate \($0) to gate \(g).") }
                    ?? String(localized: "\(a.number) leaves from gate \(g).")
                return ActivityAlert(kind: .gate, key: "gate|" + gateKey(g), title: String(localized: "Gate \(g)"), body: body)
            }
        }
        if switches.boarding, group == .boarding, fresh("boarding") {
            let body = s.gate.map { String(localized: "Head to gate \($0).") } ?? String(localized: "Check the airport screens for your gate.")
            return ActivityAlert(kind: .boarding, key: "boarding", title: String(localized: "Boarding: \(a.number)"), body: body)
        }
        if switches.delays, group != .landed {
            let band = max(0, s.delayMinutes) / 15
            let oldBand = max(0, old.delayMinutes) / 15
            if band >= 1, band > oldBand, fresh("delay|\(band)"), !urgentOnly || s.delayMinutes >= 30 {
                let departed = s.phase.hasDeparted
                let tz = TimeZone(identifier: departed ? a.toTZ : a.fromTZ) ?? .current
                let time = Fmt.time(departed ? s.arrival : s.departure, tz: tz)
                return ActivityAlert(kind: .delay, key: "delay|\(band)",
                                     title: String(localized: "\(a.number) is \(s.delayMinutes) min late"),
                                     body: departed ? String(localized: "Now arrives at \(time).") : String(localized: "Now departs at \(time)."))
            }
        }
        if switches.landing, !urgentOnly, group == .landed, fresh("landed") {
            let city = a.toCity.isEmpty ? a.toCode : a.toCity
            let body = s.baggageBelt.map { String(localized: "Bags on belt \($0).") }
                ?? s.arrivalGate.map { String(localized: "Arriving at gate \($0).") } ?? String(localized: "\(a.number) is on the ground.")
            return ActivityAlert(kind: .landed, key: "landed", title: String(localized: "Welcome to \(city)"), body: body)
        }
        return nil
    }

    /// Gates compared without case or spaces, so "b 32" and "B32" are the same gate.
    static func gateKey(_ g: String) -> String { g.uppercased().filter { !$0.isWhitespace } }

    /// Keys to treat as already said when an activity starts: the gate it opens with is no news.
    static func initialKeys(_ s: FlightActivityAttributes.ContentState, now: Date) -> Set<String> {
        var keys: Set<String> = []
        if let g = s.gate { keys.insert("gate|" + gateKey(g)) }
        let band = max(0, s.delayMinutes) / 15
        if band >= 1 { for b in 1...band { keys.insert("delay|\(b)") } }
        switch s.group(at: now) {
        case .boarding: keys.insert("boarding")
        case .airborne: keys.insert("boarding")
        case .landed: keys.formUnion(["boarding", "landed"])
        default: break
        }
        return keys
    }

    /// When the card should next be redrawn by the system: the next phase boundary. A stale date makes iOS draw
    /// the activity again, so the layout moves on to boarding, the air and the arrival without an update.
    static func staleDate(_ s: FlightActivityAttributes.ContentState, now: Date) -> Date {
        s.nextBoundary(after: now) ?? s.landing.addingTimeInterval(15 * 60)
    }
}
#endif

/// Alert keys already sent for each flight's activity, kept in the App Group so a relaunch doesn't repeat them.
enum ActivityAlertLedger {
    private static let key = "activity.alertKeys"

    static func keys(_ id: UUID) -> Set<String> {
        let all = SharedStore.defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        return Set(all[id.uuidString] ?? [])
    }

    static func set(_ keys: Set<String>?, for id: UUID) {
        var all = SharedStore.defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        all[id.uuidString] = keys.map { Array($0).sorted() }
        SharedStore.defaults.set(all, forKey: key)
    }

    static func add(_ k: String, for id: UUID) {
        var s = keys(id)
        s.insert(k)
        set(s, for: id)
    }
}
