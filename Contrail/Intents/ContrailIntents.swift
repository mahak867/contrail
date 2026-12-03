import AppIntents
import Foundation

/// Siri, Shortcuts, Spotlight and the Action button. Everything reads the flights saved on this device.

struct NextFlightIntent: AppIntent {
    static var title: LocalizedStringResource = "Next flight"
    static var description = IntentDescription("Tells you about your next or current flight.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let flights = SharedStore.loadFlights()
        guard let f = SharedStore.featuredFlight(in: flights) else {
            return .result(value: "No upcoming flights", dialog: "You have no upcoming flights in Contrail.")
        }
        let line = "\(f.number) from \(f.departure.airport.city) to \(f.arrival.airport.city): \(f.statusLine())"
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

struct FlightStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Flight status"
    static var description = IntentDescription("Gives the status of one of your tracked flights.")

    @Parameter(title: "Flight number", requestValueDialog: "Which flight?")
    var number: String

    static var parameterSummary: some ParameterSummary { Summary("Status of \(\.$number)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let wanted = FlightNumber.compact(number)
        let now = Date()
        let matches = SharedStore.loadFlights().filter { FlightNumber.compact($0.number) == wanted }
        let f = matches.filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }.min { $0.departure.best < $1.departure.best }
            ?? matches.max { $0.departure.best < $1.departure.best }
        guard let f else {
            let msg = "\(number.uppercased()) isn't in your flights. Add it in Contrail first."
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }
        var line = "\(f.number), \(f.departure.airport.code) to \(f.arrival.airport.code): \(f.statusLine(now: now))."
        if let g = f.departure.gate, !FlightClock.phase(f, at: now).hasDeparted { line += " Gate \(g)." }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

struct WhenToLeaveIntent: AppIntent {
    static var title: LocalizedStringResource = "When should I leave for the airport"
    static var description = IntentDescription("Uses the leave time Contrail last worked out for your next flight.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let now = Date()
        let mine = SharedStore.loadFlights().filter { !$0.isFriend && !FlightClock.phase($0, at: now).hasDeparted && $0.departure.best > now }
        guard let f = mine.min(by: { $0.departure.best < $1.departure.best }) else {
            return .result(dialog: "You have no upcoming departures.")
        }
        let intl = FlightClock.isInternational(f)
        let buffer = intl ? 150 : 90
        let leave = f.departure.best.addingTimeInterval(-Double(buffer + 45) * 60)
        let msg = "For \(f.number) at \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)), aim to leave around \(Fmt.time(leave, tz: .current)). Open Contrail for a plan with live traffic."
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }
}

struct OpenContrailIntent: AppIntent {
    static var title: LocalizedStringResource = "Open my flights"
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult { .result() }
}

struct ContrailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextFlightIntent(), phrases: [
            "What's my next flight in \(.applicationName)",
            "Next flight in \(.applicationName)",
            "Is my flight on time in \(.applicationName)"
        ], shortTitle: "Next flight", systemImageName: "airplane")
        AppShortcut(intent: FlightStatusIntent(), phrases: [
            "Flight status in \(.applicationName)",
            "Check a flight in \(.applicationName)"
        ], shortTitle: "Flight status", systemImageName: "airplane.circle")
        AppShortcut(intent: WhenToLeaveIntent(), phrases: [
            "When should I leave for the airport in \(.applicationName)"
        ], shortTitle: "When to leave", systemImageName: "car")
        AppShortcut(intent: OpenContrailIntent(), phrases: [
            "Open my flights in \(.applicationName)"
        ], shortTitle: "My flights", systemImageName: "list.bullet")
    }
}
