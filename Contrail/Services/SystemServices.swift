import Foundation
import UserNotifications
import EventKit
import MapKit
import CoreLocation
import CoreSpotlight
import UniformTypeIdentifiers
#if canImport(ActivityKit)
import ActivityKit
#endif
#if canImport(WidgetKit)
import WidgetKit
#endif

// MARK: - Notifications

enum Notifier {
    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    // MARK: Actions, categories and per-flight state

    static let showGateAction = "contrail.action.showGate"
    static let muteAction = "contrail.action.mute"

    /// Registered once, lazily, so a background refresh that launches the app is covered without any app-delegate code.
    private static let categoriesRegistered: Void = {
        let show = UNNotificationAction(identifier: showGateAction, title: String(localized: "Show gate on map"), options: [.foreground])
        let mute = UNNotificationAction(identifier: muteAction, title: String(localized: "Mute this flight"), options: [])
        let set = Set(NotificationPolicy.Category.allCases.map {
            UNNotificationCategory(identifier: $0.rawValue, actions: $0.offersGate ? [show, mute] : [mute], intentIdentifiers: [], options: [])
        })
        UNUserNotificationCenter.current().setNotificationCategories(set)
    }()

    private static let mutedKey = "notify.mutedFlights"
    private static let lastSentKey = "notify.lastSent"

    static func isMuted(_ id: UUID) -> Bool { (SharedStore.defaults.stringArray(forKey: mutedKey) ?? []).contains(id.uuidString) }

    /// Muting also clears the flight's scheduled reminders; unmuting does not bring them back until the next refresh.
    static func setMuted(_ muted: Bool, id: UUID) {
        var ids = Set(SharedStore.defaults.stringArray(forKey: mutedKey) ?? [])
        if muted { ids.insert(id.uuidString) } else { ids.remove(id.uuidString) }
        SharedStore.defaults.set(Array(ids), forKey: mutedKey)
        if muted { cancelAll(id: id) }
    }

    private static let urgentOnlyKey = "notify.urgentOnlyFlights"

    /// Muted wins; otherwise urgent-only when chosen; everything by default.
    static func alertLevel(_ id: UUID) -> NotificationPolicy.FlightLevel {
        if isMuted(id) { return .muted }
        return (SharedStore.defaults.stringArray(forKey: urgentOnlyKey) ?? []).contains(id.uuidString) ? .important : .everything
    }

    static func setAlertLevel(_ level: NotificationPolicy.FlightLevel, id: UUID) {
        var ids = Set(SharedStore.defaults.stringArray(forKey: urgentOnlyKey) ?? [])
        if level == .important { ids.insert(id.uuidString) } else { ids.remove(id.uuidString) }
        SharedStore.defaults.set(Array(ids), forKey: urgentOnlyKey)
        setMuted(level == .muted, id: id)
    }

    static func lastSent() -> [String: String] { SharedStore.defaults.dictionary(forKey: lastSentKey) as? [String: String] ?? [:] }
    static func saveLastSent(_ d: [String: String]) { SharedStore.defaults.set(d, forKey: lastSentKey) }

    /// The notification delegate calls this first. True means the response was a mute and is fully handled.
    static func handle(actionIdentifier: String, userInfo: [AnyHashable: Any]) -> Bool {
        guard actionIdentifier == muteAction, let id = (userInfo["flightID"] as? String).flatMap(UUID.init(uuidString:)) else { return false }
        setMuted(true, id: id)
        return true
    }

    private static func content(_ title: String, _ body: String, thread: String, level: NotificationPolicy.Level, relevance: Double,
                                category: NotificationPolicy.Category, flightID: UUID?) -> UNMutableNotificationContent {
        _ = categoriesRegistered
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = level == .passive ? nil : .default
        c.threadIdentifier = thread
        c.categoryIdentifier = category.rawValue
        c.relevanceScore = relevance
        switch level {
        case .timeSensitive: c.interruptionLevel = .timeSensitive
        case .active: c.interruptionLevel = .active
        case .passive: c.interruptionLevel = .passive
        }
        if let flightID {
            c.userInfo = ["flightID": flightID.uuidString, "gateURL": "contrail://open?id=\(flightID.uuidString)&gate=1"]
        }
        return c
    }

    /// Fires now. Used for changes we detect on refresh (gate change, delay, landing, belt...). One per flight per refresh.
    static func post(_ m: NotificationPolicy.Message, flight: Flight) {
        // A Focus with "Quiet routine updates" turns All alerts into Urgent only.
        guard NotificationPolicy.allows(m, level: FocusFilterState.load().effectiveAlertLevel(alertLevel(flight.id))) else { return }
        let c = content(m.title, m.body, thread: flight.id.uuidString, level: m.level, relevance: m.relevance, category: m.category, flightID: flight.id)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(flight.id.uuidString)-\(UUID().uuidString)", content: c, trigger: nil))
    }

    /// Fires now for something that isn't tied to one flight (an airport going into a ground stop).
    static func postGeneral(_ title: String, _ body: String, thread: String) {
        let c = content(title, body, thread: thread, level: .active, relevance: 0.4, category: .general, flightID: nil)
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "\(thread)-\(UUID().uuidString)", content: c, trigger: nil))
    }

    private static let reminderKeys = ["checkin", "leavesoon", "leave", "boarding", "bags", "brief"]

    /// Reminders that depend only on the schedule. Re-run after every change.
    /// Crew (the global switch or this flight's travel reason) skips the passenger-only ones: check-in and boarding.
    static func scheduleReminders(for f: Flight, settings: AppSettings, leaveAt: Date?, plan: LeavePlan? = nil) {
        let center = UNUserNotificationCenter.current()
        let prefix = "sched-\(f.id.uuidString)-"
        center.removePendingNotificationRequests(withIdentifiers: reminderKeys.map { prefix + $0 })
        let flightLevel = FocusFilterState.load().effectiveAlertLevel(alertLevel(f.id))
        guard !f.isFriend, f.phase != .cancelled, flightLevel != .muted else { return }
        // Only boarding is time-sensitive; check-in, time to leave and the morning brief are quieter.
        func add(_ key: String, _ date: Date, _ title: String, _ body: String) {
            guard let delay = NotificationPolicy.reminderDelay(until: date), NotificationPolicy.allowsReminder(key, level: flightLevel) else { return }
            let level: NotificationPolicy.Level = key == "boarding" ? .timeSensitive : (key == "brief" ? .passive : .active)
            let c = content(title, body, thread: f.id.uuidString, level: level, relevance: NotificationPolicy.relevance(level: level, flight: f, now: date),
                            category: key == "boarding" ? .boarding : .general, flightID: f.id)
            // A time interval, not calendar date components: those name a wall-clock time with no time zone, so after
            // you fly somewhere else a reminder set at home would go off at the same clock time in the new zone.
            center.add(UNNotificationRequest(identifier: prefix + key, content: c, trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)))
        }
        let dTZ = f.departure.airport.timeZone
        let crew = settings.crewMode || f.travelReason == .crew
        if settings.alertCheckIn && !crew {
            let route = "\(f.departure.airport.code) → \(f.arrival.airport.code)"
            let depTime = Fmt.time(f.departure.best, tz: dTZ)
            add("checkin", FlightClock.checkInOpens(f), String(localized: "Check-in is open for \(f.number)"), String(localized: "\(route), departs \(depTime)."))
        }
        let leave = leaveAt ?? plan?.leaveAt
        if settings.alertWhenToLeave, let leave, let soon = NotificationPolicy.leaveSoonTime(leaveAt: leave) {
            add("leavesoon", soon, String(localized: "Leave in 20 min for \(f.departure.airport.code)"),
                String(localized: "Get ready to set off at \(Fmt.timeNamingZoneIfAway(leave, tz: dTZ, place: f.departure.airport.city)) for \(f.number)."))
        }
        if settings.alertWhenToLeave, let leave {
            add("leave", leave, String(localized: "Time to leave for \(f.departure.airport.code)"), String(localized: "Leave now to make \(f.number) with your usual buffer."))
        }
        if settings.alertBoarding && !crew {
            let gate = f.departure.gate ?? String(localized: "not yet assigned")
            let depTime = Fmt.time(f.departure.best, tz: dTZ)
            add("boarding", FlightClock.boardingStart(f), String(localized: "Boarding soon: \(f.number)"), String(localized: "Gate \(gate). Departs \(depTime)."))
        }
        // Not again once it went out when a Sleep Focus ended this morning.
        if settings.alertMorningBrief, !SleepBrief.deliveredToday(f), let when = morningBriefTime(f) {
            add("brief", when, morningBriefTitle(f), morningBriefBody(f, leaveAt: leave, holiday: plan?.holidayName))
        }
    }

    static func morningBriefTitle(_ f: Flight) -> String {
        let dest = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
        return String(localized: "Today: \(f.number) to \(dest)")
    }

    /// A Sleep Focus that holds the brief has ended: sends it now under the scheduled brief's identifier, so it takes the
    /// place of one that arrived during the night, and drops the one still waiting. False when nothing was sent.
    @discardableResult
    static func deliverBriefNow(for f: Flight, leaveAt: Date?, plan: LeavePlan?) -> Bool {
        let level = FocusFilterState.load().effectiveAlertLevel(alertLevel(f.id))
        guard !f.isFriend, f.phase != .cancelled, NotificationPolicy.allowsReminder("brief", level: level) else { return false }
        let id = "sched-\(f.id.uuidString)-brief"
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let c = content(morningBriefTitle(f), morningBriefBody(f, leaveAt: leaveAt ?? plan?.leaveAt, holiday: plan?.holidayName),
                        thread: f.id.uuidString, level: .active, relevance: NotificationPolicy.relevance(level: .active, flight: f),
                        category: .general, flightID: f.id)
        center.add(UNNotificationRequest(identifier: id, content: c, trigger: nil))
        return true
    }

    /// 07:00 local to the departure airport on departure day, or 3 hours before departure when that is earlier and still ahead.
    static func morningBriefTime(_ f: Flight, now: Date = .now) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        let dep = f.departure.best
        var when = cal.date(bySettingHour: 7, minute: 0, second: 0, of: dep) ?? dep.addingTimeInterval(-6 * 3600)
        let threeBefore = dep.addingTimeInterval(-3 * 3600)
        // An early departure (before 07:00) must not get a brief that arrives after the plane has left.
        if (threeBefore < when && threeBefore > now) || when >= dep { when = threeBefore }
        return when > now ? when : nil
    }

    static func morningBriefBody(_ f: Flight, leaveAt: Date?, holiday: String?) -> String {
        let dTZ = f.departure.airport.timeZone
        let from = f.departure.airport.code
        let depTime = Fmt.time(f.departure.best, tz: dTZ)
        var parts = [String(localized: "Departs \(from) at \(depTime).")]
        let place = [f.departure.terminal.map { String(localized: "Terminal \($0)") }, f.departure.gate.map { String(localized: "Gate \($0)") }].compactMap { $0 }.joined(separator: ", ")
        if !place.isEmpty { parts.append(place + ".") }
        if let fo = f.forecast, fo.expectedMinutes >= 10 { parts.append(String(localized: "Forecast delay about \(fo.expectedMinutes) min.")) }
        else if f.departure.delayMinutes >= 10 { parts.append(String(localized: "Running \(f.departure.delayMinutes) min late.")) }
        if let leaveAt { parts.append(String(localized: "Leave by \(Fmt.timeNamingZoneIfAway(leaveAt, tz: dTZ, place: f.departure.airport.city)).")) }
        if let holiday { parts.append(String(localized: "\(holiday) can mean busy roads and queues.")) }
        return parts.joined(separator: " ")
    }

    static func cancelAll(for f: Flight) { cancelAll(id: f.id) }

    static func cancelAll(id: UUID) {
        let prefix = "sched-\(id.uuidString)-"
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: reminderKeys.map { prefix + $0 })
    }
}

// MARK: - Live Activities

enum LiveActivities {
    #if canImport(ActivityKit)
    static var enabled: Bool { ActivityAuthorizationInfo().areActivitiesEnabled }

    static func activity(for f: Flight) -> Activity<FlightActivityAttributes>? {
        Activity<FlightActivityAttributes>.activities.first { $0.attributes.flightID == f.id }
    }

    static func isRunning(_ f: Flight) -> Bool { activity(for: f) != nil }

    /// iOS 26 can start an activity by itself at a chosen time, even if Contrail doesn't run then.
    static var supportsScheduledStart: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    private static func attributes(_ f: Flight) -> FlightActivityAttributes {
        FlightActivityAttributes(flightID: f.id, number: f.number, fromCode: f.departure.airport.code, toCode: f.arrival.airport.code,
                                 fromCity: f.departure.airport.city, toCity: f.arrival.airport.city,
                                 fromTZ: f.departure.airport.tz, toTZ: f.arrival.airport.tz, seat: f.seat)
    }

    /// The state to show, with your leave-by time from "When to leave" when one was worked out.
    private static func makeState(_ f: Flight, now: Date) async -> FlightActivityAttributes.ContentState {
        var s = FlightActivityAttributes.ContentState(flight: f, now: now)
        s.leaveBy = await MainActor.run { AppModel.shared.leavePlans[f.id]?.leaveAt }
        return s
    }

    /// Starts the activity now (a manual start, or the automatic one inside its window).
    static func start(_ f: Flight) {
        guard enabled, activity(for: f) == nil, !FlightClock.phase(f).isFinished else { return }
        Task { await request(f, at: nil) }
    }

    /// `at` nil starts now; a date asks iOS 26 to start it then by itself.
    private static func request(_ f: Flight, at start: Date?) async {
        guard enabled, activity(for: f) == nil else { return }
        let now = Date()
        let s = await makeState(f, now: now)
        let content = ActivityContent(state: s, staleDate: ActivityAlertPolicy.staleDate(s, now: start ?? now),
                                      relevanceScore: EfficiencyPolicy.activityRelevance(f, now: now))
        var made = false
        if let start {
            if #available(iOS 26.0, *) {
                let dest = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
                let alert = AlertConfiguration(title: LocalizedStringResource(stringLiteral: String(localized: "\(f.number) to \(dest) is on your Lock Screen")),
                                               body: LocalizedStringResource(stringLiteral: String(localized: "Gate, countdown and changes until you land.")),
                                               sound: .default)
                made = (try? Activity.request(attributes: attributes(f), content: content, pushType: nil, style: .standard,
                                              alertConfiguration: alert, start: start)) != nil
                if made { scheduled.set(f.id, start) }
            }
        } else {
            made = (try? Activity.request(attributes: attributes(f), content: content, pushType: nil)) != nil
        }
        guard made else { return }
        lastUpdate.set(f.id, now)
        ActivityAlertLedger.set(ActivityAlertPolicy.initialKeys(s, now: start ?? now), for: f.id)
        publishRunning()
    }

    /// When each activity last got new content from us, so an unchanged status line isn't pushed every refresh.
    private static let lastUpdate = LockedDates()
    /// Scheduled starts already booked with the system (iOS 26), so a refresh doesn't book a second one.
    private static let scheduled = LockedDates()

    /// Once the flight is over (arrived, cancelled, or diverted and on the ground) the activity ends with a final state
    /// that the system removes 15 minutes after landing (immediately if that time has passed). It never waits for
    /// the 8 hour system limit. A diverted flight still in the air keeps updating, since that is when it matters most.
    /// An activity can only be ended while the app runs, so this relies on the refresh calling it.
    ///
    /// A gate change, boarding, a delay of 15 minutes or more, landing, a cancellation or a diversion carries an alert
    /// (screen lights, Dynamic Island expands, the watch taps), within the flight's own alert level.
    static func update(_ f: Flight) async {
        guard let a = activity(for: f) else { return }
        let now = Date()
        let ph = FlightClock.phase(f, at: now)
        let state = await makeState(f, now: now)
        let (level, switches, sample) = await MainActor.run { () -> (NotificationPolicy.FlightLevel, ActivityAlertSwitches, Bool) in
            let m = AppModel.shared
            return (m.focusFilter.effectiveAlertLevel(Notifier.alertLevel(f.id)), ActivityAlertSwitches(settings: m.settings), m.isSample(f))
        }
        // The demo trip never alerts, as with its notifications.
        let alert = sample ? nil : ActivityAlertPolicy.alert(attributes: a.attributes, old: a.content.state, new: state, level: level,
                                                             switches: switches, sent: ActivityAlertLedger.keys(f.id), now: now)
        let config = alert.map {
            AlertConfiguration(title: LocalizedStringResource(stringLiteral: $0.title), body: LocalizedStringResource(stringLiteral: $0.body), sound: .default)
        }
        let over = ph == .arrived || ph == .cancelled || (ph == .diverted && (f.position?.onGround == true || now > FlightClock.landing(f).addingTimeInterval(3600)))
        if over {
            // Cancelled and diverted flights have no meaningful landing time, so they use now.
            let base = ph == .arrived ? FlightClock.landing(f) : now
            if let config {
                await a.update(ActivityContent(state: state, staleDate: nil), alertConfiguration: config)
            }
            await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(base.addingTimeInterval(15 * 60)))
            lastUpdate.set(f.id, nil)
            ActivityAlertLedger.set(nil, for: f.id)
            publishRunning()
        } else {
            // "Checked 9:42" alone is not worth a redraw every refresh; it is refreshed when it is 15 minutes old.
            var compare = state
            compare.checkedAt = a.content.state.checkedAt
            let checkMoved = abs((state.checkedAt ?? now).timeIntervalSince(a.content.state.checkedAt ?? .distantPast)) >= 15 * 60
            guard alert != nil || checkMoved
                || EfficiencyPolicy.activityNeedsUpdate(old: a.content.state, new: compare, lastUpdate: lastUpdate.get(f.id), now: now)
            else { return }
            await a.update(ActivityContent(state: state, staleDate: ActivityAlertPolicy.staleDate(state, now: now),
                                           relevanceScore: EfficiencyPolicy.activityRelevance(f, now: now)),
                           alertConfiguration: config)
            if let alert { ActivityAlertLedger.add(alert.key, for: f.id) }
            lastUpdate.set(f.id, now)
        }
    }

    static func stop(_ f: Flight) async {
        guard let a = activity(for: f) else { return }
        await a.end(nil, dismissalPolicy: .immediate)
        ActivityAlertLedger.set(nil, for: f.id)
        scheduled.set(f.id, nil)
        publishRunning()
    }

    /// Starts each of your flights' activity inside its window (`ActivityWindow`): from 4 hours before departure, or
    /// later for a long flight so the activity lasts until landing. On iOS 26 the start is also booked ahead with the
    /// system, up to a day before, so it appears on time even if Contrail isn't opened.
    /// `manualOnly`: flights (the demo trip) that never get one started automatically, only when you ask.
    static func autoManage(_ flights: [Flight], enabled auto: Bool, manualOnly: Set<UUID> = []) async {
        let now = Date()
        for f in flights where !f.isFriend {
            let ph = FlightClock.phase(f, at: now)
            let plan = ActivityWindow.plan(for: f, now: now, supportsScheduledStart: supportsScheduledStart)
            if auto && !manualOnly.contains(f.id) && !ph.isFinished && ph != .cancelled && activity(for: f) == nil {
                if plan.shouldBeRunning(at: now) {
                    await request(f, at: nil)
                } else if plan.schedulesAhead, scheduled.get(f.id).map({ abs($0.timeIntervalSince(plan.start)) > 15 * 60 }) ?? true {
                    await request(f, at: plan.start)
                }
            }
            await update(f)
        }
        // Sweep activities whose flight was deleted or is no longer tracked, so none lingers.
        let live = Set(flights.filter { !$0.isFriend }.map(\.id))
        for a in Activity<FlightActivityAttributes>.activities where !live.contains(a.attributes.flightID) {
            await a.end(nil, dismissalPolicy: .immediate)
            ActivityAlertLedger.set(nil, for: a.attributes.flightID)
        }
        publishRunning()
        // The wake-up alarm follows the same refresh: moved on a delay, cancelled with the flight.
        await WakeAlarms.sync(flights)
    }

    /// Flights with a running activity, in the App Group, for the Live Activity control in the widget extension.
    static func publishRunning() {
        let ids = Activity<FlightActivityAttributes>.activities
            .filter { $0.activityState == .active || $0.activityState == .stale }
            .map { $0.attributes.flightID.uuidString }
        let old = SharedStore.defaults.stringArray(forKey: LiveActivityControlState.runningKey) ?? []
        guard Set(old) != Set(ids) else { return }
        SharedStore.defaults.set(ids, forKey: LiveActivityControlState.runningKey)
        #if canImport(WidgetKit)
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
        #endif
    }
    #else
    static func isRunning(_ f: Flight) -> Bool { false }
    static func start(_ f: Flight) {}
    static func update(_ f: Flight) async {}
    static func stop(_ f: Flight) async {}
    static func autoManage(_ flights: [Flight], enabled: Bool, manualOnly: Set<UUID> = []) async {}
    static func publishRunning() {}
    #endif
}

/// A small lock-guarded map of dates, safe to use from any task.
final class LockedDates: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: Date] = [:]
    func get(_ id: UUID) -> Date? { lock.lock(); defer { lock.unlock() }; return values[id] }
    func set(_ id: UUID, _ d: Date?) { lock.lock(); defer { lock.unlock() }; values[id] = d }
}

enum Widgets {
    static func reload() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
        #endif
    }
}

// MARK: - Calendar

enum CalendarSync {
    static let store = EKEventStore()

    static func add(_ f: Flight) async throws {
        guard try await store.requestWriteOnlyAccessToEvents() else { throw NSError(domain: "Contrail", code: 1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Calendar access was not allowed. You can turn it on in Settings › Privacy › Calendars.")]) }
        let (spec, trip) = await MainActor.run { () -> (CalendarEvents.Spec, [Flight]) in
            let i = WakeAlarms.inputs(f)
            let m = AppModel.shared
            let legs = m.settings.calendarTripEvent ? CalendarEvents.tripLegs(around: f, in: m.flights) : []
            return (CalendarEvents.flight(f, leaveBy: i.leaveBy, bufferMinutes: i.buffer), legs)
        }
        let e = EKEvent(eventStore: store)
        apply(spec, to: e)
        e.calendar = store.defaultCalendarForNewEvents
        try store.save(e, span: .thisEvent)
        if let id = e.eventIdentifier { eventIDs[f.id.uuidString] = id }
        addTrip(trip)
    }

    /// Copies the event's fields onto a calendar event: the airport as a place on the map (Calendar can then offer its
    /// own time-to-leave alert), a link back to the flight, and the alert at your leave-by time.
    static func apply(_ spec: CalendarEvents.Spec, to e: EKEvent) {
        e.title = spec.title
        e.isAllDay = spec.isAllDay
        e.startDate = spec.start
        e.endDate = spec.end
        e.timeZone = spec.timeZone
        e.location = spec.location
        if let c = spec.coordinate {
            let place = EKStructuredLocation(title: spec.location)
            place.geoLocation = CLLocation(latitude: c.lat, longitude: c.lon)
            e.structuredLocation = place
        } else {
            e.structuredLocation = nil
        }
        e.url = spec.url
        e.notes = spec.notes
        e.alarms = spec.alarmOffset.map { [EKAlarm(relativeOffset: $0)] }
    }

    /// The all-day "Trip to ..." event (a setting, off by default), added once per trip. An app can only read its events
    /// back with full calendar access, so without it a trip that already has an event isn't added again or changed.
    static func addTrip(_ legs: [Flight]) {
        guard let spec = CalendarEvents.trip(legs) else { return }
        var ids = tripEventIDs
        if let known = legs.lazy.compactMap({ ids[$0.id.uuidString] }).first {
            guard hasFullAccess else { return }
            if let e = store.event(withIdentifier: known) {
                apply(spec, to: e)
                try? store.save(e, span: .thisEvent)
                for leg in legs { ids[leg.id.uuidString] = known }
                tripEventIDs = ids
                return
            }
        }
        let e = EKEvent(eventStore: store)
        apply(spec, to: e)
        e.calendar = store.defaultCalendarForNewEvents
        guard (try? store.save(e, span: .thisEvent)) != nil, let id = e.eventIdentifier else { return }
        for leg in legs { ids[leg.id.uuidString] = id }
        tripEventIDs = ids
    }

    static var hasFullAccess: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }

    /// Asks iOS for full calendar access, which Contrail needs to move the events it added.
    static func requestFullAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// Calendar events Contrail made, by flight, so their times can follow delays.
    static var eventIDs: [String: String] {
        get { SharedStore.defaults.dictionary(forKey: "calendarEventIDs") as? [String: String] ?? [:] }
        set { SharedStore.defaults.set(newValue, forKey: "calendarEventIDs") }
    }

    /// The all-day trip events Contrail made, by each leg of the trip.
    static var tripEventIDs: [String: String] {
        get { SharedStore.defaults.dictionary(forKey: "calendarTripEventIDs") as? [String: String] ?? [:] }
        set { SharedStore.defaults.set(newValue, forKey: "calendarTripEventIDs") }
    }

    /// True when an event's times are more than a minute away from the flight's best-known times.
    static func needsUpdate(start: Date, end: Date, flight f: Flight) -> Bool {
        abs(start.timeIntervalSince(f.departure.best)) > 60 || abs(end.timeIntervalSince(f.arrival.best)) > 60
    }

    /// Moves the events Contrail added when a flight's times change. iOS lets an app read back its events only with full
    /// calendar access, so this does nothing until you allow that (the calendar scan asks for it). An event you deleted is
    /// forgotten. With a Google account in iOS Calendar, the change reaches Google Calendar too.
    /// The alert follows your leave-by time too.
    @MainActor static func keepCurrent(_ flights: [Flight]) {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return }
        var ids = eventIDs
        let trips = tripEventIDs
        guard !ids.isEmpty || !trips.isEmpty else { return }
        var changed = false
        for f in flights {
            guard let id = ids[f.id.uuidString] else { continue }
            guard let e = store.event(withIdentifier: id) else { ids[f.id.uuidString] = nil; continue }
            let i = WakeAlarms.inputs(f)
            let spec = CalendarEvents.flight(f, leaveBy: i.leaveBy, bufferMinutes: i.buffer)
            guard CalendarEvents.needsUpdate(start: e.startDate, end: e.endDate, alarmOffset: e.alarms?.first?.relativeOffset, spec: spec) else { continue }
            e.startDate = spec.start
            e.endDate = spec.end
            e.notes = spec.notes
            e.alarms = spec.alarmOffset.map { [EKAlarm(relativeOffset: $0)] }
            if (try? store.save(e, span: .thisEvent, commit: false)) != nil { changed = true }
        }
        let known = Set(flights.map { $0.id.uuidString })
        ids = ids.filter { known.contains($0.key) }
        eventIDs = ids
        if keepTripsCurrent(flights, trips: trips) { changed = true }
        if changed { try? store.commit() }
    }

    /// Moves the all-day trip events when a leg's day changes. True when one was saved (not yet committed).
    private static func keepTripsCurrent(_ flights: [Flight], trips: [String: String]) -> Bool {
        guard !trips.isEmpty else { return false }
        var changed = false
        var kept: [String: String] = [:]
        var done = Set<String>(), gone = Set<String>()
        for f in flights {
            guard let id = trips[f.id.uuidString] else { continue }
            kept[f.id.uuidString] = id
            guard !done.contains(id) else { continue }
            done.insert(id)
            guard let e = store.event(withIdentifier: id) else { gone.insert(id); continue }
            let legs = CalendarEvents.tripLegs(around: f, in: flights).filter { trips[$0.id.uuidString] == id }
            guard let spec = CalendarEvents.trip(legs) else { continue }
            guard abs(e.startDate.timeIntervalSince(spec.start)) > 60 || abs(e.endDate.timeIntervalSince(spec.end)) > 60 else { continue }
            e.startDate = spec.start
            e.endDate = spec.end
            e.notes = spec.notes
            if (try? store.save(e, span: .thisEvent, commit: false)) != nil { changed = true }
        }
        tripEventIDs = kept.filter { !gone.contains($0.value) }
        return changed
    }

    /// Flight numbers found in upcoming calendar events (travel agency invites, airline emails added to Calendar...).
    static func scan(days: Int = 365) async throws -> [ImportCandidate] {
        guard try await store.requestFullAccessToEvents() else { return [] }
        let start = Date().addingTimeInterval(-2 * 86400), end = Date().addingTimeInterval(Double(days) * 86400)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
        var out: [ImportCandidate] = []
        var seen = Set<String>()
        for e in events {
            let text = [e.title, e.location, e.notes].compactMap { $0 }.joined(separator: "\n")
            for var c in ImportParser.parseText(text, source: "Calendar") {
                c.departureTime = c.departureTime ?? e.startDate
                c.date = c.date ?? e.startDate
                let key = c.number + (c.date.map { DateParse.localDay($0, tz: .current) } ?? "")
                if seen.insert(key).inserted { out.append(c) }
            }
        }
        return out
    }
}

// MARK: - When to Leave

@MainActor
final class LocationGate: NSObject, CLLocationManagerDelegate {
    static let shared = LocationGate()
    private let m = CLLocationManager()
    private var cont: CheckedContinuation<Bool, Never>?

    func requestWhenInUse() async -> Bool {
        let s = m.authorizationStatus
        if s == .authorizedWhenInUse || s == .authorizedAlways { return true }
        if s == .denied || s == .restricted { return false }
        m.delegate = self
        cont?.resume(returning: false)
        return await withCheckedContinuation { c in
            cont = c
            m.requestWhenInUseAuthorization()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        guard s != .notDetermined else { return }
        Task { @MainActor in
            self.cont?.resume(returning: s == .authorizedWhenInUse || s == .authorizedAlways)
            self.cont = nil
        }
    }
}

struct LeavePlan: Hashable {
    var leaveAt: Date
    var driveMinutes: Int
    /// Minutes at the airport before departure, including any holiday allowance.
    var bufferMinutes: Int
    var computedAt: Date
    /// Set when the departure day or the day before is a public holiday and a warning applies.
    var holidayName: String? = nil
    /// Extra minutes added for the holiday (0 when none).
    var holidayExtraMinutes: Int = 0
    /// The routine used instead of the flat buffer, when "My airport routine" is on.
    var routine: AirportRoutine? = nil
}

enum WhenToLeave {
    /// Traffic-aware drive time to the departure airport, plus the user's buffer (or routine) before departure.
    static func plan(for f: Flight, settings: AppSettings) async -> LeavePlan? {
        guard await LocationGate.shared.requestWhenInUse() else { return nil }
        var buffer = settings.useRoutine ? settings.routine.total : (FlightClock.isInternational(f) ? settings.bufferInternational : settings.bufferDomestic)
        var holiday: String?
        var extra = 0
        if settings.holidayWarnings, let h = await Holidays.holiday(for: f) {
            holiday = h
            extra = 20
            buffer += extra
        }
        let arriveBy = f.departure.best.addingTimeInterval(-Double(buffer) * 60)
        let req = MKDirections.Request()
        req.source = MKMapItem.forCurrentLocation()
        let dest = CLLocationCoordinate2D(latitude: f.departure.airport.lat, longitude: f.departure.airport.lon)
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: dest))
        req.transportType = settings.leaveByTransit ? .transit : .automobile
        req.arrivalDate = arriveBy
        guard let eta = try? await MKDirections(request: req).calculateETA() else { return nil }
        let drive = Int((eta.expectedTravelTime / 60).rounded())
        return LeavePlan(leaveAt: arriveBy.addingTimeInterval(-eta.expectedTravelTime), driveMinutes: drive, bufferMinutes: buffer, computedAt: .now,
                         holidayName: holiday, holidayExtraMinutes: extra, routine: settings.useRoutine ? settings.routine : nil)
    }
}

// MARK: - Spotlight

enum Spotlight {
    /// What was last handed to the index, per flight, so a save only re-indexes flights whose card would change.
    /// Starts empty each launch, so the first save after launch indexes everything once.
    @MainActor private static var indexed: [UUID: Int] = [:]

    /// Indexes new and changed flights and removes deleted ones. Every save used to re-index every flight, which for
    /// a long Passport meant hundreds of items handed to Spotlight on each refresh.
    @MainActor static func sync(_ flights: [Flight], now: Date = .now) {
        let change = EfficiencyPolicy.spotlightChanges(flights, indexed: indexed, now: now)
        indexed = change.digests
        if !change.index.isEmpty { index(change.index, now: now) }
        if !change.remove.isEmpty {
            CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: change.remove.map(\.uuidString)) { _ in }
        }
    }

    static func index(_ flights: [Flight], now: Date = .now) {
        let items = flights.map { f -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: .content)
            a.title = "\(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)"
            let day = Fmt.day(f.departure.scheduled, tz: f.departure.airport.timeZone)
            let status = EfficiencyPolicy.spotlightStatus(f, now: now)
            a.contentDescription = String(localized: "\(f.departure.airport.city) to \(f.arrival.airport.city), \(day). \(status)")
            a.keywords = [f.number, f.flightNumberDigits, f.airlineName, f.departure.airport.city, f.arrival.airport.city, f.departure.airport.code, f.arrival.airport.code]
            a.startDate = f.departure.best
            a.endDate = f.arrival.best
            return CSSearchableItem(uniqueIdentifier: f.id.uuidString, domainIdentifier: "flights", attributeSet: a)
        }
        // Indexing again replaces items with the same identifier; deleting the whole domain first raced with the next save.
        CSSearchableIndex.default().indexSearchableItems(items)
    }

    static func remove(_ id: UUID) {
        CSSearchableIndex.default().deleteSearchableItems(withIdentifiers: [id.uuidString]) { _ in }
    }
}
