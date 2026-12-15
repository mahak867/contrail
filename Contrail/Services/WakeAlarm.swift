import Foundation
import SwiftUI
import UIKit
import UserNotifications
#if canImport(AlarmKit)
import AlarmKit
#endif

/// Pure rules for the wake-up alarm on early flights: whether to offer one, when it should ring, and what to do when
/// the flight moves. Nothing here touches AlarmKit, so every rule is unit tested.
enum WakeAlarmPlan {
    /// A departure before this local hour at the departure airport counts as early.
    static let earlyDepartureHour = 9
    /// A leave-by before this local hour also counts as early (a mid-morning flight with a long drive).
    static let earlyLeaveHour = 7
    static let defaultGetReadyMinutes = 60
    /// Travel time assumed when "When to leave" hasn't worked one out.
    static let assumedTravelMinutes = 45
    /// A change smaller than this leaves the alarm where it is.
    static let moveThreshold: TimeInterval = 15 * 60
    /// Only flights this close are offered (times further out still move a lot).
    static let horizon: TimeInterval = 14 * 86400

    enum Action: Equatable {
        case none
        case schedule(Date)
        case move(to: Date)
        case cancel
    }

    /// When you need to leave: your worked-out leave-by time, or departure minus your airport buffer and a typical drive.
    static func leaveTime(_ f: Flight, leaveBy: Date?, bufferMinutes: Int) -> Date {
        leaveBy ?? f.departure.best.addingTimeInterval(-Double(bufferMinutes + assumedTravelMinutes) * 60)
    }

    /// When the alarm rings: leave time minus the minutes you need to get ready.
    static func wakeTime(_ f: Flight, leaveBy: Date?, getReadyMinutes: Int, bufferMinutes: Int) -> Date {
        leaveTime(f, leaveBy: leaveBy, bufferMinutes: bufferMinutes).addingTimeInterval(-Double(getReadyMinutes) * 60)
    }

    /// Early: leaves before 09:00 local, or you have to leave home before 07:00 local.
    static func isEarly(_ f: Flight, leaveBy: Date?, bufferMinutes: Int) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        if cal.component(.hour, from: f.departure.best) < earlyDepartureHour { return true }
        return cal.component(.hour, from: leaveTime(f, leaveBy: leaveBy, bufferMinutes: bufferMinutes)) < earlyLeaveHour
    }

    /// Whether to offer the alarm, and when it would ring. Only your own early flights within two weeks, not
    /// cancelled, with the ring time still ahead.
    static func make(_ f: Flight, leaveBy: Date?, getReadyMinutes: Int, bufferMinutes: Int, now: Date) -> Date? {
        guard !f.isFriend else { return nil }
        let ph = FlightClock.phase(f, at: now)
        guard ph != .cancelled, !ph.hasDeparted, !ph.isFinished else { return nil }
        guard f.departure.best > now, f.departure.best.timeIntervalSince(now) <= horizon else { return nil }
        guard isEarly(f, leaveBy: leaveBy, bufferMinutes: bufferMinutes) else { return nil }
        let wake = wakeTime(f, leaveBy: leaveBy, getReadyMinutes: getReadyMinutes, bufferMinutes: bufferMinutes)
        return wake > now ? wake : nil
    }

    /// What to do with a flight's alarm on a refresh. `current` is when it is set to ring now (nil: no alarm).
    /// - A cancelled, departed or friend's flight cancels it.
    /// - An alarm that has already rung is left alone.
    /// - It moves only when the ring time changes by 15 minutes or more, and never to a time in the past: a flight
    ///   that moved much earlier rings in a minute instead.
    static func action(_ f: Flight, current: Date?, wake: Date, now: Date) -> Action {
        let ph = FlightClock.phase(f, at: now)
        if f.isFriend || ph == .cancelled || ph.hasDeparted || ph.isFinished || f.departure.best <= now {
            return current == nil ? .none : .cancel
        }
        guard let current else { return wake > now ? .schedule(wake) : .none }
        if current <= now { return .none }
        let target = max(wake, now.addingTimeInterval(60))
        return abs(target.timeIntervalSince(current)) >= moveThreshold ? .move(to: target) : .none
    }
}

/// Wake-up alarms that ring through Silent and Focus (AlarmKit, iOS 26.1), one per flight, using the flight's id as
/// the alarm id so moving one is cancel + schedule with the same id.
enum WakeAlarms {
    private static let scheduledKey = "wakeAlarm.scheduled"
    private static let getReadyKey = "wakeAlarm.getReadyMinutes"
    private static let automaticKey = "wakeAlarm.automatic"

    static var isSupported: Bool {
        if #available(iOS 26.1, *) { return true }
        return false
    }

    static var getReadyMinutes: Int {
        get { (SharedStore.defaults.object(forKey: getReadyKey) as? Int) ?? WakeAlarmPlan.defaultGetReadyMinutes }
        set { SharedStore.defaults.set(newValue, forKey: getReadyKey) }
    }

    /// Set an alarm for every early flight without asking each time.
    static var automatic: Bool {
        get { SharedStore.defaults.bool(forKey: automaticKey) }
        set { SharedStore.defaults.set(newValue, forKey: automaticKey) }
    }

    /// When each flight's alarm is set to ring.
    static func scheduled() -> [UUID: Date] {
        let raw = SharedStore.defaults.dictionary(forKey: scheduledKey) as? [String: Double] ?? [:]
        var out: [UUID: Date] = [:]
        for (k, v) in raw { if let id = UUID(uuidString: k) { out[id] = Date(timeIntervalSince1970: v) } }
        return out
    }

    static func scheduledTime(_ id: UUID) -> Date? { scheduled()[id] }

    private static func record(_ id: UUID, _ date: Date?) {
        var raw = SharedStore.defaults.dictionary(forKey: scheduledKey) as? [String: Double] ?? [:]
        raw[id.uuidString] = date?.timeIntervalSince1970
        SharedStore.defaults.set(raw, forKey: scheduledKey)
    }

    /// What the plan needs from the app: your leave-by time and airport buffer for this flight.
    @MainActor static func inputs(_ f: Flight) -> (leaveBy: Date?, buffer: Int) {
        let m = AppModel.shared
        let s = m.settings
        let buffer = s.useRoutine ? s.routine.total : (FlightClock.isInternational(f) ? s.bufferInternational : s.bufferDomestic)
        return (m.leavePlans[f.id]?.leaveAt, buffer)
    }

    /// The ring time for a flight if it is offered, from the app's current settings.
    @MainActor static func offer(_ f: Flight, now: Date = .now) -> Date? {
        let i = inputs(f)
        return WakeAlarmPlan.make(f, leaveBy: i.leaveBy, getReadyMinutes: getReadyMinutes, bufferMinutes: i.buffer, now: now)
    }

    /// Turns the alarm on for one flight, asking for permission the first time. False when it couldn't be set.
    @MainActor static func turnOn(_ f: Flight) async -> Bool {
        guard let wake = offer(f) else { return false }
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *) {
            guard await authorize() else { return false }
            do {
                try await schedule(f, at: wake)
                record(f.id, wake)
                return true
            } catch {
                return false
            }
        }
        #endif
        return false
    }

    static func turnOff(_ id: UUID) {
        #if canImport(AlarmKit)
        if #available(iOS 26.1, *) { try? AlarmManager.shared.cancel(id: id) }
        #endif
        record(id, nil)
    }

    /// Run on every refresh: moves alarms when a flight's time changed by 15 minutes or more (with a quiet note),
    /// cancels them for cancelled or departed flights, forgets deleted flights, and with "automatic" on sets one for
    /// each newly offered early flight. Never asks for permission here.
    static func sync(_ flights: [Flight], now: Date = .now) async {
        #if canImport(AlarmKit)
        guard #available(iOS 26.1, *) else { return }
        let current = scheduled()
        let auto = automatic
        guard !current.isEmpty || auto else { return }
        guard AlarmManager.shared.authorizationState == .authorized else { return }
        let byID = Dictionary(flights.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for id in current.keys where byID[id] == nil { turnOff(id) }
        let ready = getReadyMinutes
        for f in flights where !f.isFriend {
            let i = await MainActor.run { inputs(f) }
            let wake = WakeAlarmPlan.wakeTime(f, leaveBy: i.leaveBy, getReadyMinutes: ready, bufferMinutes: i.buffer)
            let had = current[f.id]
            if had == nil {
                guard auto, WakeAlarmPlan.make(f, leaveBy: i.leaveBy, getReadyMinutes: ready, bufferMinutes: i.buffer, now: now) != nil else { continue }
            }
            switch WakeAlarmPlan.action(f, current: had, wake: wake, now: now) {
            case .none: break
            case .cancel: turnOff(f.id)
            case .schedule(let d):
                if (try? await schedule(f, at: d)) != nil { record(f.id, d) }
            case .move(let d):
                if (try? await schedule(f, at: d)) != nil {
                    record(f.id, d)
                    if let had { noteMoved(f, from: had, to: d) }
                }
            }
        }
        #endif
    }

    /// A quiet notification (no sound, no banner over Focus) that the alarm moved.
    private static func noteMoved(_ f: Flight, from old: Date, to new: Date) {
        let c = UNMutableNotificationContent()
        let time = Fmt.time(new, tz: .current)
        c.title = String(localized: "Wake-up moved to \(time)")
        c.body = new > old ? String(localized: "Because \(f.number) is delayed.") : String(localized: "Because \(f.number) now leaves earlier.")
        c.interruptionLevel = .passive
        c.threadIdentifier = f.id.uuidString
        c.userInfo = ["flightID": f.id.uuidString]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "wake-\(f.id.uuidString)-\(UUID().uuidString)", content: c, trigger: nil))
    }

    #if canImport(AlarmKit)
    @available(iOS 26.1, *)
    static var authorizationState: AlarmManager.AuthorizationState { AlarmManager.shared.authorizationState }

    @available(iOS 26.1, *)
    static func authorize() async -> Bool {
        switch AlarmManager.shared.authorizationState {
        case .authorized: return true
        case .denied: return false
        default:
            return (try? await AlarmManager.shared.requestAuthorization()) == .authorized
        }
    }

    /// Fixed-date alarm in Contrail's colour: "Flight BA 117 today", with Snooze 10 (a 10 minute countdown that the
    /// widget extension draws on the Lock Screen and in the Dynamic Island).
    @available(iOS 26.1, *)
    private static func schedule(_ f: Flight, at date: Date) async throws {
        let manager = AlarmManager.shared
        try? manager.cancel(id: f.id)
        let alert = AlarmPresentation.Alert(
            title: LocalizedStringResource(stringLiteral: String(localized: "Flight \(f.number) today")),
            secondaryButton: AlarmButton(text: "Snooze 10", textColor: .white, systemImageName: "zzz"),
            secondaryButtonBehavior: .countdown)
        let countdown = AlarmPresentation.Countdown(title: LocalizedStringResource(stringLiteral: String(localized: "Snoozing: \(f.number)")))
        let meta = WakeAlarmMetadata(flightID: f.id, number: f.number, fromCode: f.departure.airport.code,
                                     departure: f.departure.best, fromTZ: f.departure.airport.tz)
        let attributes = AlarmAttributes<WakeAlarmMetadata>(presentation: AlarmPresentation(alert: alert, countdown: countdown),
                                                            metadata: meta, tintColor: Theme.route)
        let config = AlarmManager.AlarmConfiguration<WakeAlarmMetadata>(
            countdownDuration: Alarm.CountdownDuration(preAlert: nil, postAlert: 10 * 60),
            schedule: .fixed(date), attributes: attributes)
        _ = try await manager.schedule(id: f.id, configuration: config)
    }
    #endif
}

// MARK: - Settings

/// Settings > Wake-up alarm: get-ready time, automatic mode and a switch per early flight.
@available(iOS 26.1, *)
struct WakeAlarmSettingsView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var getReady = WakeAlarms.getReadyMinutes
    @State private var automatic = WakeAlarms.automatic
    @State private var scheduled = WakeAlarms.scheduled()
    @State private var denied = false
    @State private var failed: UUID?

    private var early: [Flight] {
        model.flights.filter { !$0.isFriend && (WakeAlarms.offer($0) != nil || scheduled[$0.id] != nil) }
            .sorted { $0.departure.best < $1.departure.best }
    }

    var body: some View {
        Form {
            if denied {
                Section {
                    Label("Alarms are off for Contrail", systemImage: "alarm.waves.left.and.right")
                        .foregroundStyle(Theme.warn)
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                }
            }
            Section {
                Stepper("Time to get ready: \(getReady) min", value: $getReady, in: 15...180, step: 15)
                    .onChange(of: getReady) { _, v in
                        WakeAlarms.getReadyMinutes = v
                        Task { await WakeAlarms.sync(model.flights); scheduled = WakeAlarms.scheduled() }
                    }
                Toggle("Set for every early flight", isOn: $automatic)
                    .onChange(of: automatic) { _, on in
                        WakeAlarms.automatic = on
                        guard on else { return }
                        Task {
                            denied = !(await WakeAlarms.authorize())
                            await WakeAlarms.sync(model.flights)
                            scheduled = WakeAlarms.scheduled()
                        }
                    }
            } footer: {
                Text("For flights that leave before 9:00, or when you need to leave home before 7:00. The alarm rings at your leave time minus the time to get ready, through Silent mode and Focus, and on your Apple Watch. It moves when the flight is delayed by 15 minutes or more and is removed if the flight is cancelled.")
            }
            Section {
                if early.isEmpty {
                    Text("No early departures in the next two weeks.").foregroundStyle(Theme.muted)
                }
                ForEach(early) { f in
                    row(f)
                }
            } header: { Text("Early flights").accessibilityAddTraits(.isHeader) }
        }
        .navigationTitle("Wake-up alarm")
        .task { denied = WakeAlarms.authorizationState == .denied }
    }

    private func row(_ f: Flight) -> some View {
        let on = scheduled[f.id] != nil
        let ring = scheduled[f.id] ?? WakeAlarms.offer(f)
        return Toggle(isOn: Binding(get: { on }, set: { want in
            Task {
                if want {
                    let ok = await WakeAlarms.turnOn(f)
                    failed = ok ? nil : f.id
                    denied = WakeAlarms.authorizationState == .denied
                } else {
                    WakeAlarms.turnOff(f.id)
                }
                scheduled = WakeAlarms.scheduled()
            }
        })) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(f.number) · \(f.departure.airport.code) → \(f.arrival.airport.code)").font(.subheadline.weight(.semibold))
                Text("Departs \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)) local")
                    .font(.caption).foregroundStyle(Theme.muted)
                if let ring {
                    Label(Fmt.time(ring, tz: .current), systemImage: on ? "alarm.fill" : "alarm")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(on ? Theme.route : Theme.muted)
                        .contentTransition(.numericText())
                }
                if failed == f.id {
                    Text("Couldn't set the alarm.").font(.caption).foregroundStyle(Theme.warn)
                }
            }
        }
        .tint(Theme.route)
        .accessibilityHint(Text("Rings at your leave time minus the time to get ready"))
    }
}
