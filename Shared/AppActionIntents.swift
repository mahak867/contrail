#if os(iOS)
import AppIntents
import Foundation

// Intents that widgets and controls trigger but the app carries out. Each is declared here, in a folder both the app
// and the widget extension compile, so a widget button or a Control Center control can name it; each target adds
// its own `perform()` (the app's does the work, the extension's is never called because the system runs these in
// the app's process).

/// Checks every tracked flight for new times, gates and delays. Being a `LiveActivityIntent` makes the system run it
/// in the app's process even when it is tapped in a widget, so it can use the app's data sources and then reload
/// the widgets and Live Activities with what it found.
struct RefreshFlightsIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Refresh flights"
    static var description = IntentDescription("Checks your flights for new times, gates and delays.")

    init() {}
}

/// Opens Contrail on the current or next flight (Control Center, the Lock Screen and the Action button).
struct OpenNextFlightIntent: AppIntent {
    static var title: LocalizedStringResource = "Open next flight"
    static var description = IntentDescription("Opens Contrail on your current or next flight.")
    static var openAppWhenRun: Bool = true

    init() {}
}

/// Starts or ends the Live Activity for your current or next flight: the Live Activity control in Control Center, on
/// the Lock Screen and on the Action button. Being a `LiveActivityIntent` makes it run in the app's process, which is
/// the only place a Live Activity can be started.
@available(iOS 18.0, *)
struct ToggleFlightLiveActivityIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Live Activity for next flight"
    static var description = IntentDescription("Puts your current or next flight on the Lock Screen and in the Dynamic Island, or takes it off.")

    @Parameter(title: "Show on Lock Screen")
    var value: Bool

    init() {}
}

/// What the Live Activity control reads: which flights have a running Live Activity (written by the app) and the
/// flight the control acts on.
enum LiveActivityControlState {
    static let runningKey = "liveActivity.runningFlights"

    static func isOn(flights: [Flight], running: [String], now: Date) -> Bool {
        guard let f = SharedStore.featuredFlight(in: flights, now: now) else { return false }
        return running.contains(f.id.uuidString)
    }

    static func current(now: Date = .now) -> Bool {
        isOn(flights: SharedStore.loadFlights(), running: SharedStore.defaults.stringArray(forKey: runningKey) ?? [], now: now)
    }
}

/// What the Refresh control shows: when your flights were last checked ("Checked 9:42").
struct RefreshControlValue: Hashable, Sendable {
    var title: String
    var checkedAt: Date?

    static func current(foreground: Date?, background: Date?) -> RefreshControlValue {
        let last = [foreground, background].compactMap { $0 }.max()
        guard let last else { return RefreshControlValue(title: String(localized: "Refresh flights"), checkedAt: nil) }
        return RefreshControlValue(title: String(localized: "Checked \(Fmt.time(last, tz: .current))"), checkedAt: last)
    }

    static func stored() -> RefreshControlValue {
        current(foreground: SharedStore.defaults.object(forKey: "lastForegroundRefresh") as? Date,
                background: SharedStore.defaults.object(forKey: "lastBackgroundRefresh") as? Date)
    }
}

/// What the "Next flight" control shows: the featured flight and the one thing worth a glance (gate, time or phase).
struct NextFlightControlValue: Hashable, Sendable {
    var title: String
    var symbol: String

    static func current(flights: [Flight], now: Date) -> NextFlightControlValue {
        guard let f = SharedStore.featuredFlight(in: flights, now: now) else {
            return NextFlightControlValue(title: String(localized: "No upcoming flights"), symbol: "airplane")
        }
        let ph = FlightClock.phase(f, at: now)
        if ph.isFinished { return NextFlightControlValue(title: "\(f.number) · \(ph.label)", symbol: "airplane.arrival") }
        if ph.hasDeparted { return NextFlightControlValue(title: "\(f.number) → \(f.arrival.airport.code)", symbol: "airplane") }
        if let g = f.departure.gate {
            return NextFlightControlValue(title: "\(f.number) · " + String(localized: "Gate \(g)"), symbol: "airplane.departure")
        }
        let time = Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)
        return NextFlightControlValue(title: "\(f.number) · \(time)", symbol: "airplane.departure")
    }
}
#endif
