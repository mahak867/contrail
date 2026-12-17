import AppIntents
import Foundation

/// What the active Focus asks Contrail to do. Saved so a background refresh (which may start without the Focus
/// intent running in the same launch) still honours it.
struct FocusFilterState: Codable, Equatable {
    var hideFriends = false
    var muteFriendAlerts = false
    /// Travel: My Flights lists only flights that touch today; past flights stay out of sight.
    var onlyToday = false
    /// Travel: the next flight's Live Activity starts on its own, even with automatic Live Activities off.
    var startLiveActivity = false
    /// Travel: every flight acts as "Urgent only" (gate changes near departure, boarding, big delays, cancellations).
    var quietRoutine = false
    /// Sleep: the morning-of brief comes once this Focus ends, instead of while you sleep.
    var briefAfterFocus = false

    private static let key = "focus.filter"

    static func load(_ defaults: UserDefaults = SharedStore.defaults) -> FocusFilterState {
        guard let d = defaults.data(forKey: key), let s = try? JSONDecoder().decode(FocusFilterState.self, from: d) else { return FocusFilterState() }
        return s
    }

    func save(_ defaults: UserDefaults = SharedStore.defaults) {
        if let d = try? JSONEncoder().encode(self) { defaults.set(d, forKey: Self.key) }
    }

    /// Whether an alert about a friend's flight may go out under this Focus.
    func allowsFriendAlert() -> Bool { !muteFriendAlerts }

    /// Friends' flights to show under this Focus.
    func visibleFriendFlights(_ flights: [Flight]) -> [Flight] { hideFriends ? [] : flights }

    // MARK: Travel

    /// Your flights to list under this Focus: with "Only today's flights", those in the air now or departing or landing
    /// today (by this device's calendar). Order is kept.
    func visibleOwnFlights(_ flights: [Flight], now: Date = .now, calendar: Calendar = .current) -> [Flight] {
        guard onlyToday else { return flights }
        let start = calendar.startOfDay(for: now)
        guard let end = calendar.date(byAdding: .day, value: 1, to: start) else { return flights }
        return flights.filter { $0.departure.best < end && $0.arrival.best >= start }
    }

    /// Whether the list of past flights shows under this Focus.
    var showsPastFlights: Bool { !onlyToday }

    /// The alert level a flight really gets under this Focus: "Quiet routine updates" turns "All alerts" into
    /// "Urgent only". A quieter level the person chose for the flight is kept.
    func effectiveAlertLevel(_ level: NotificationPolicy.FlightLevel) -> NotificationPolicy.FlightLevel {
        quietRoutine && level == .everything ? .important : level
    }

    /// The flight whose Live Activity "Start Live Activity for my next flight" starts: your next flight that is in
    /// progress or leaves within 6 hours, not cancelled and not one of the made-up sample flights.
    func liveActivityFlight(in flights: [Flight], now: Date = .now, excluding skip: Set<UUID> = []) -> Flight? {
        guard startLiveActivity else { return nil }
        return flights
            .filter { f in
                let ph = FlightClock.phase(f, at: now)
                return !f.isFriend && !skip.contains(f.id) && !ph.isFinished && ph != .cancelled
                    && f.departure.best.timeIntervalSince(now) <= 6 * 3600
            }
            .min { $0.departure.best < $1.departure.best }
    }

    // MARK: Sleep

    /// True when a Focus that held back the morning brief has just ended (iOS runs the filter again with every option
    /// off, or with another Focus's options).
    func endsBriefHold(from old: FocusFilterState) -> Bool { old.briefAfterFocus && !briefAfterFocus }
}

extension FocusFilterState {
    /// Reads what older versions saved too, where the newer options are missing.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        hideFriends = try c.decodeIfPresent(Bool.self, forKey: .hideFriends) ?? false
        muteFriendAlerts = try c.decodeIfPresent(Bool.self, forKey: .muteFriendAlerts) ?? false
        onlyToday = try c.decodeIfPresent(Bool.self, forKey: .onlyToday) ?? false
        startLiveActivity = try c.decodeIfPresent(Bool.self, forKey: .startLiveActivity) ?? false
        quietRoutine = try c.decodeIfPresent(Bool.self, forKey: .quietRoutine) ?? false
        briefAfterFocus = try c.decodeIfPresent(Bool.self, forKey: .briefAfterFocus) ?? false
    }
}

/// When the morning brief goes out after a Sleep Focus ends. Pure apart from the small per-flight record.
enum SleepBrief {
    /// The brief goes out on waking only on departure day (in the departure airport's time), from 03:00, and while the
    /// flight is still at least 45 minutes away; closer than that, the boarding and leave alerts say more.
    static func deliversOnWake(departure: Date, departureTZ: TimeZone, now: Date) -> Bool {
        guard departure.timeIntervalSince(now) >= 45 * 60 else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = departureTZ
        guard cal.isDate(departure, inSameDayAs: now) else { return false }
        return cal.component(.hour, from: now) >= 3
    }

    /// The day a brief was delivered on waking is kept per flight, so the usual scheduled brief doesn't come again
    /// later that morning.
    static func key(_ id: UUID) -> String { "brief.onWake.\(id.uuidString)" }

    static func markDelivered(_ f: Flight, now: Date = .now, defaults: UserDefaults = SharedStore.defaults) {
        defaults.set(DateParse.localDay(now, tz: f.departure.airport.timeZone), forKey: key(f.id))
    }

    static func deliveredToday(_ f: Flight, now: Date = .now, defaults: UserDefaults = SharedStore.defaults) -> Bool {
        defaults.string(forKey: key(f.id)) == DateParse.localDay(now, tz: f.departure.airport.timeZone)
    }
}

/// Settings › Focus › (a Focus) › Focus filters › Contrail. When the Focus ends, iOS runs the filter again with the
/// default values (all off), which puts everything back.
struct ContrailFocusFilter: SetFocusFilterIntent {
    static var title: LocalizedStringResource = "Set Contrail filter"
    static var description = IntentDescription("Choose what Contrail shows and how much it says while this Focus is on.")

    @Parameter(title: "Hide friends' flights", default: false)
    var hideFriends: Bool

    @Parameter(title: "Silence friends' alerts", default: false)
    var muteFriendAlerts: Bool

    @Parameter(title: "Only today's flights", default: false)
    var onlyToday: Bool

    @Parameter(title: "Start Live Activity for my next flight", default: false)
    var startLiveActivity: Bool

    @Parameter(title: "Quiet routine updates", default: false)
    var quietRoutine: Bool

    @Parameter(title: "Morning brief after this Focus ends", default: false)
    var briefAfterFocus: Bool

    var displayRepresentation: DisplayRepresentation {
        let title: LocalizedStringResource = onlyToday ? "Today's flights only" : (hideFriends ? "Friends' flights hidden" : "Friends' flights shown")
        let subtitle: LocalizedStringResource = quietRoutine ? "Urgent alerts only" : (muteFriendAlerts ? "Friends' alerts silenced" : "Friends' alerts on")
        return DisplayRepresentation(title: title, subtitle: subtitle)
    }

    func perform() async throws -> some IntentResult {
        let state = FocusFilterState(hideFriends: hideFriends, muteFriendAlerts: muteFriendAlerts, onlyToday: onlyToday,
                                     startLiveActivity: startLiveActivity, quietRoutine: quietRoutine, briefAfterFocus: briefAfterFocus)
        let old = FocusFilterState.load()
        state.save()
        await MainActor.run {
            AppModel.shared.focusFilter = state
            AppModel.shared.focusFilterChanged(from: old)
        }
        return .result()
    }
}
