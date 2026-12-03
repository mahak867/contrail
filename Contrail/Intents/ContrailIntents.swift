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

/// The flight Siri should talk about: one not yet departed first, otherwise whatever the widgets feature.
private func flightForQuestion(now: Date = .now) -> Flight? {
    let flights = SharedStore.loadFlights()
    let mine = flights.filter { !$0.isFriend && FlightClock.phase($0, at: now) != .cancelled }
    if let next = mine.filter({ !FlightClock.phase($0, at: now).hasDeparted && $0.departure.best > now.addingTimeInterval(-3600) })
        .min(by: { $0.departure.best < $1.departure.best }) { return next }
    return SharedStore.featuredFlight(in: flights, now: now)
}

struct NextGateIntent: AppIntent {
    static var title: LocalizedStringResource = "What's my gate"
    static var description = IntentDescription("Tells you the terminal and gate of your next flight.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let now = Date()
        guard let f = flightForQuestion(now: now) else {
            let msg = "You have no upcoming flights in Contrail."
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }
        var line: String
        if FlightClock.phase(f, at: now).hasDeparted {
            line = "\(f.number) has already left \(f.departure.airport.code)."
            if let g = f.arrival.gate { line += " It arrives at \(f.arrival.terminal.map { "terminal \($0), " } ?? "")gate \(g)." }
        } else if let g = f.departure.gate {
            line = "\(f.number) leaves from \(f.departure.terminal.map { "terminal \($0), " } ?? "")gate \(g) at \(f.departure.airport.code)."
        } else {
            line = "The gate for \(f.number) at \(f.departure.airport.code) hasn't been announced yet."
            if let t = f.departure.terminal { line += " It is in terminal \(t)." }
            let history = await MainActor.run { AppModel.shared.histories[f.id] ?? [] }
            let past = SharedStore.loadFlights().filter { !$0.isFriend && $0.id != f.id && FlightNumber.compact($0.number) == FlightNumber.compact(f.number) }
            if let p = GatePredictor.likelyGate(f, history: history + past) { line += " It's usually gate \(p.gate)." }
        }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

struct IsMyFlightDelayedIntent: AppIntent {
    static var title: LocalizedStringResource = "Is my flight delayed"
    static var description = IntentDescription("Says whether the airline shows a delay, and what Contrail's forecast expects.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let now = Date()
        guard let f = flightForQuestion(now: now) else {
            let msg = "You have no upcoming flights in Contrail."
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }
        let ph = FlightClock.phase(f, at: now)
        var line: String
        if ph == .cancelled {
            line = "\(f.number) is cancelled."
        } else {
            let tz = f.departure.airport.timeZone
            let d = f.departure.delayMinutes
            line = d >= 5
                ? "\(f.number) is \(Fmt.duration(Double(d) * 60)) late, now leaving \(f.departure.airport.code) at \(Fmt.time(f.departure.best, tz: tz))."
                : "\(f.number) shows no delay from the airline, leaving \(f.departure.airport.code) at \(Fmt.time(f.departure.best, tz: tz))."
            if !ph.hasDeparted, let fo = f.forecast {
                line += fo.expectedMinutes >= 10
                    ? " Contrail's forecast expects about \(fo.expectedMinutes) minutes of delay."
                    : " Contrail's forecast expects it to leave on time."
            }
            if ph.hasDeparted, f.arrival.delayMinutes >= 5 { line += " It is due \(Fmt.delay(f.arrival.delayMinutes)) at \(f.arrival.airport.code)." }
        }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

struct WheresMyPlaneIntent: AppIntent {
    static var title: LocalizedStringResource = "Where's my plane"
    static var description = IntentDescription("Tells you where the aircraft for your next flight is coming from.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let now = Date()
        guard let f = flightForQuestion(now: now) else {
            let msg = "You have no upcoming flights in Contrail."
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }
        let line: String
        if let inb = f.inbound, !FlightClock.phase(f, at: now).hasDeparted {
            let from = inb.from.city.isEmpty ? inb.from.code : inb.from.city
            let arrives = Fmt.time(inb.arrival, tz: f.departure.airport.timeZone)
            var text: String
            switch inb.phase {
            case .arrived, .landed: text = "The plane for \(f.number) has landed at \(f.departure.airport.code) from \(from)."
            case .enRoute: text = "The plane for \(f.number) is in the air from \(from) and lands at \(arrives)."
            case .cancelled: text = "The earlier flight \(inb.number) that brings your plane is cancelled."
            default: text = "The plane for \(f.number) is due in from \(from) on \(inb.number), landing around \(arrives)."
            }
            if inb.arrivalDelayMinutes >= 10 { text += " It is running \(inb.arrivalDelayMinutes) minutes late." }
            else if inb.phase != .cancelled { text += " It is on time." }
            line = text
        } else if FlightClock.phase(f, at: now).hasDeparted {
            line = "\(f.number) is already on its way."
        } else {
            line = "Contrail doesn't know where the plane for \(f.number) is coming from yet. It looks about a day ahead."
        }
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }
}

/// Lets a Shortcut hand over text from Mail's share sheet (a confirmation email, an itinerary) without any server.
struct ImportFlightsFromTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Import flights from text"
    static var description = IntentDescription("Finds flights in text such as a booking confirmation and adds them to Contrail.")

    @Parameter(title: "Text", requestValueDialog: "What text should I read for flights?")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Import flights from \(\.$text)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let candidates = ImportParser.parseText(text, source: "Shortcut")
        let model = await MainActor.run { AppModel.shared }
        var added: [String] = []
        for c in candidates {
            guard let f = await model.resolve(c) else { continue }
            await MainActor.run { model.add(f) }
            added.append("\(f.number) \(f.departure.airport.code) to \(f.arrival.airport.code)")
        }
        let msg = added.isEmpty
            ? "I couldn't find any flights with airports and a date in that text."
            : "Added \(added.count) flight\(added.count == 1 ? "" : "s") to Contrail: \(added.joined(separator: ", "))."
        return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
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
        AppShortcut(intent: NextGateIntent(), phrases: [
            "What's my gate in \(.applicationName)",
            "Which gate in \(.applicationName)"
        ], shortTitle: "My gate", systemImageName: "door.right.hand.open")
        AppShortcut(intent: IsMyFlightDelayedIntent(), phrases: [
            "Is my flight delayed in \(.applicationName)"
        ], shortTitle: "Delayed?", systemImageName: "clock.badge.exclamationmark")
        AppShortcut(intent: WheresMyPlaneIntent(), phrases: [
            "Where's my plane in \(.applicationName)"
        ], shortTitle: "Where's my plane", systemImageName: "airplane.arrival")
        AppShortcut(intent: ImportFlightsFromTextIntent(), phrases: [
            "Import flights into \(.applicationName)"
        ], shortTitle: "Import flights", systemImageName: "square.and.arrow.down")
        AppShortcut(intent: OpenContrailIntent(), phrases: [
            "Open my flights in \(.applicationName)"
        ], shortTitle: "My flights", systemImageName: "list.bullet")
    }
}
