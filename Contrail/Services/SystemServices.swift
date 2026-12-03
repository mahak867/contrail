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

    /// Fires now. Used for changes we detect on refresh (gate change, delay, landing, belt...).
    static func post(_ title: String, _ body: String, flight: Flight, timeSensitive: Bool = true) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        c.threadIdentifier = flight.id.uuidString
        c.userInfo = ["flightID": flight.id.uuidString]
        if timeSensitive { c.interruptionLevel = .timeSensitive }
        let r = UNNotificationRequest(identifier: "\(flight.id.uuidString)-\(UUID().uuidString)", content: c, trigger: nil)
        UNUserNotificationCenter.current().add(r)
    }

    /// Reminders that depend only on the schedule. Re-run after every change.
    static func scheduleReminders(for f: Flight, settings: AppSettings, leaveAt: Date?) {
        let center = UNUserNotificationCenter.current()
        let prefix = "sched-\(f.id.uuidString)-"
        center.removePendingNotificationRequests(withIdentifiers: ["checkin", "leave", "boarding", "bags"].map { prefix + $0 })
        guard !f.isFriend, f.phase != .cancelled else { return }
        func add(_ key: String, _ date: Date, _ title: String, _ body: String) {
            guard date > .now else { return }
            let c = UNMutableNotificationContent()
            c.title = title; c.body = body; c.sound = .default
            c.threadIdentifier = f.id.uuidString
            c.userInfo = ["flightID": f.id.uuidString]
            c.interruptionLevel = .timeSensitive
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            center.add(UNNotificationRequest(identifier: prefix + key, content: c, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
        let dTZ = f.departure.airport.timeZone
        if settings.alertCheckIn && !settings.crewMode {
            add("checkin", FlightClock.checkInOpens(f), "Check-in is open for \(f.number)", "\(f.departure.airport.code) → \(f.arrival.airport.code), departs \(Fmt.time(f.departure.best, tz: dTZ)).")
        }
        if settings.alertWhenToLeave, let leaveAt {
            add("leave", leaveAt, "Time to leave for \(f.departure.airport.code)", "Leave now to make \(f.number) with your usual buffer.")
        }
        if settings.alertBoarding {
            add("boarding", FlightClock.boardingStart(f), "Boarding soon: \(f.number)", "Gate \(f.departure.gate ?? "not yet assigned"). Departs \(Fmt.time(f.departure.best, tz: dTZ)).")
        }
    }

    static func cancelAll(for f: Flight) {
        let prefix = "sched-\(f.id.uuidString)-"
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["checkin", "leave", "boarding", "bags"].map { prefix + $0 })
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

    static func start(_ f: Flight) {
        guard enabled, activity(for: f) == nil else { return }
        let attrs = FlightActivityAttributes(flightID: f.id, number: f.number, fromCode: f.departure.airport.code, toCode: f.arrival.airport.code,
                                             fromCity: f.departure.airport.city, toCity: f.arrival.airport.city,
                                             fromTZ: f.departure.airport.tz, toTZ: f.arrival.airport.tz, seat: f.seat)
        let content = ActivityContent(state: FlightActivityAttributes.ContentState(flight: f), staleDate: f.arrival.best.addingTimeInterval(3600))
        _ = try? Activity.request(attributes: attrs, content: content, pushType: nil)
    }

    static func update(_ f: Flight) async {
        guard let a = activity(for: f) else { return }
        let ph = FlightClock.phase(f)
        let state = FlightActivityAttributes.ContentState(flight: f)
        if ph == .arrived && Date().timeIntervalSince(f.arrival.best) > 30 * 60 || ph == .cancelled {
            await a.end(ActivityContent(state: state, staleDate: nil), dismissalPolicy: .after(.now.addingTimeInterval(15 * 60)))
        } else {
            await a.update(ActivityContent(state: state, staleDate: f.arrival.best.addingTimeInterval(3600)))
        }
    }

    static func stop(_ f: Flight) async {
        guard let a = activity(for: f) else { return }
        await a.end(nil, dismissalPolicy: .immediate)
    }

    /// Start automatically from 4 hours before departure until arrival.
    static func autoManage(_ flights: [Flight], enabled auto: Bool) async {
        for f in flights where !f.isFriend {
            let ph = FlightClock.phase(f)
            let window = f.departure.best.timeIntervalSinceNow < 4 * 3600 && !ph.isFinished
            if auto && window { start(f) }
            await update(f)
        }
    }
    #else
    static func isRunning(_ f: Flight) -> Bool { false }
    static func start(_ f: Flight) {}
    static func update(_ f: Flight) async {}
    static func stop(_ f: Flight) async {}
    static func autoManage(_ flights: [Flight], enabled: Bool) async {}
    #endif
}

enum Widgets {
    static func reload() {
        #if canImport(WidgetKit)
        WidgetCenter.shared.reloadAllTimelines()
        #endif
    }
}

// MARK: - Calendar

enum CalendarSync {
    static let store = EKEventStore()

    static func add(_ f: Flight) async throws {
        guard try await store.requestWriteOnlyAccessToEvents() else { throw NSError(domain: "Contrail", code: 1, userInfo: [NSLocalizedDescriptionKey: "Calendar access was not allowed. You can turn it on in Settings › Privacy › Calendars."]) }
        let e = EKEvent(eventStore: store)
        e.title = "✈︎ \(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)"
        e.startDate = f.departure.best
        e.endDate = f.arrival.best
        e.timeZone = f.departure.airport.timeZone
        e.location = f.departure.airport.name
        e.notes = f.shareText()
        e.calendar = store.defaultCalendarForNewEvents
        e.addAlarm(EKAlarm(relativeOffset: -3 * 3600))
        try store.save(e, span: .thisEvent)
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
    var bufferMinutes: Int
    var computedAt: Date
}

enum WhenToLeave {
    /// Traffic-aware drive time to the departure airport, plus the user's buffer before departure.
    static func plan(for f: Flight, settings: AppSettings) async -> LeavePlan? {
        guard await LocationGate.shared.requestWhenInUse() else { return nil }
        let buffer = FlightClock.isInternational(f) ? settings.bufferInternational : settings.bufferDomestic
        let arriveBy = f.departure.best.addingTimeInterval(-Double(buffer) * 60)
        let req = MKDirections.Request()
        req.source = MKMapItem.forCurrentLocation()
        let dest = CLLocationCoordinate2D(latitude: f.departure.airport.lat, longitude: f.departure.airport.lon)
        req.destination = MKMapItem(placemark: MKPlacemark(coordinate: dest))
        req.transportType = settings.leaveByTransit ? .transit : .automobile
        req.arrivalDate = arriveBy
        guard let eta = try? await MKDirections(request: req).calculateETA() else { return nil }
        let drive = Int((eta.expectedTravelTime / 60).rounded())
        return LeavePlan(leaveAt: arriveBy.addingTimeInterval(-eta.expectedTravelTime), driveMinutes: drive, bufferMinutes: buffer, computedAt: .now)
    }
}

// MARK: - Spotlight

enum Spotlight {
    static func index(_ flights: [Flight]) {
        let items = flights.map { f -> CSSearchableItem in
            let a = CSSearchableItemAttributeSet(contentType: .content)
            a.title = "\(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)"
            a.contentDescription = "\(f.departure.airport.city) to \(f.arrival.airport.city), \(Fmt.day(f.departure.scheduled, tz: f.departure.airport.timeZone)). \(f.statusLine())"
            a.keywords = [f.number, f.flightNumberDigits, f.airlineName, f.departure.airport.city, f.arrival.airport.city, f.departure.airport.code, f.arrival.airport.code]
            a.startDate = f.departure.best
            a.endDate = f.arrival.best
            return CSSearchableItem(uniqueIdentifier: f.id.uuidString, domainIdentifier: "flights", attributeSet: a)
        }
        CSSearchableIndex.default().deleteSearchableItems(withDomainIdentifiers: ["flights"]) { _ in
            CSSearchableIndex.default().indexSearchableItems(items)
        }
    }
}
