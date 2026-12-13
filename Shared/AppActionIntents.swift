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
