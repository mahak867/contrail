import AppIntents
import Foundation

/// Siri, Shortcuts, Spotlight and the Action button. Everything reads the flights saved on this device.

struct NextFlightIntent: AppIntent {
    static var title: LocalizedStringResource = "Next flight"
    static var description = IntentDescription("Tells you about your next or current flight, and hands it to the next action.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<FlightEntity?> {
        let store = await FlightIntentStore.load()
        let featured = SharedStore.featuredFlight(in: store.flights, now: store.now)
        let dialog = Self.reply(flights: store.flights, now: store.now).dialog
        return .result(value: featured.map(store.entity(for:)), dialog: IntentDialog(stringLiteral: dialog),
                       view: FlightSnippetView(snippet: featured.map { FlightSnippet.make($0, now: store.now, focus: .status) }))
    }

    /// What Siri says (`dialog`) and the same line as text (`value`). Pure, so it is unit-tested.
    static func reply(flights: [Flight], now: Date) -> (value: String, dialog: String) {
        guard let f = SharedStore.featuredFlight(in: flights, now: now) else {
            return (String(localized: "No upcoming flights"), String(localized: "You have no upcoming flights in Contrail."))
        }
        let from = f.departure.airport.city, to = f.arrival.airport.city, status = f.statusLine(now: now)
        let line = String(localized: "\(f.number) from \(from) to \(to): \(status)")
        return (line, line)
    }
}

struct FlightStatusIntent: AppIntent {
    static var title: LocalizedStringResource = "Flight status"
    static var description = IntentDescription("Gives the status of one of your tracked flights, and hands it to the next action.")

    @Parameter(title: "Flight number", requestValueDialog: "Which flight?")
    var number: String

    static var parameterSummary: some ParameterSummary { Summary("Status of \(\.$number)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<FlightEntity?> {
        let store = await FlightIntentStore.load()
        let found = Self.match(number: number, flights: store.flights, now: store.now)
        let line = Self.answer(number: number, flights: store.flights, now: store.now)
        return .result(value: found.map(store.entity(for:)), dialog: IntentDialog(stringLiteral: line),
                       view: FlightSnippetView(snippet: found.map { FlightSnippet.make($0, now: store.now, focus: .status) }))
    }

    /// The flight with this number: the next one still to land, else the latest one. Pure.
    static func match(number: String, flights: [Flight], now: Date) -> Flight? {
        let wanted = FlightNumber.compact(number)
        let matches = flights.filter { FlightNumber.compact($0.number) == wanted || $0.matches(number: number) }
        return matches.filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }.min { $0.departure.best < $1.departure.best }
            ?? matches.max { $0.departure.best < $1.departure.best }
    }

    /// The status of the flight `match` picks. Pure.
    static func answer(number: String, flights: [Flight], now: Date) -> String {
        guard let f = match(number: number, flights: flights, now: now) else {
            return String(localized: "\(number.uppercased()) isn't in your flights. Add it in Contrail first.")
        }
        let status = f.statusLine(now: now)
        var line = String(localized: "\(f.number), \(f.departure.airport.code) to \(f.arrival.airport.code): \(status).")
        let ph = FlightClock.phase(f, at: now)
        // A cancelled flight's gate would send someone to a gate with no plane.
        if let g = f.departure.gate, !ph.hasDeparted, ph != .cancelled { line += " " + String(localized: "Gate \(g).") }
        return line
    }
}

struct WhenToLeaveIntent: AppIntent {
    static var title: LocalizedStringResource = "When should I leave for the airport"
    static var description = IntentDescription("Uses the leave time Contrail last worked out for your next flight.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let domestic = await MainActor.run { AppModel.shared.settings.bufferDomestic }
        let international = await MainActor.run { AppModel.shared.settings.bufferInternational }
        let plans = await MainActor.run { AppModel.shared.leavePlans.mapValues(\.leaveAt) }
        let msg = Self.answer(flights: SharedStore.loadFlights(), now: .now, bufferDomestic: domestic,
                              bufferInternational: international, plannedLeave: plans)
        return .result(dialog: IntentDialog(stringLiteral: msg))
    }

    /// The next departure of yours (not cancelled), with the leave time worked out in the app when there is one, else
    /// your own airport buffer plus a 45-minute trip. Pure.
    /// The leave time on the departure airport's clock, like the departure time beside it; the zone is named only
    /// when it differs from the phone's.
    static func leaveTime(_ d: Date, _ f: Flight) -> String {
        Fmt.timeNamingZoneIfAway(d, tz: f.departure.airport.timeZone, place: f.departure.airport.city)
    }

    static func answer(flights: [Flight], now: Date, bufferDomestic: Int = 90, bufferInternational: Int = 150,
                       plannedLeave: [UUID: Date] = [:]) -> String {
        let mine = flights.filter { f in
            let ph = FlightClock.phase(f, at: now)
            return !f.isFriend && !ph.hasDeparted && ph != .cancelled && ph != .diverted && f.departure.best > now
        }
        guard let f = mine.min(by: { $0.departure.best < $1.departure.best }) else {
            return String(localized: "You have no upcoming departures.")
        }
        let depT = Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)
        if let planned = plannedLeave[f.id] {
            let leaveT = leaveTime(planned, f)
            return String(localized: "For \(f.number) at \(depT), leave at \(leaveT). That includes the traffic and your time at the airport.")
        }
        let buffer = FlightClock.isInternational(f) ? bufferInternational : bufferDomestic
        let leave = f.departure.best.addingTimeInterval(-Double(buffer + 45) * 60)
        let leaveT = leaveTime(leave, f)
        return String(localized: "For \(f.number) at \(depT), aim to leave around \(leaveT). Open Contrail for a plan with live traffic.")
    }
}

/// The flight Siri should talk about: one not yet departed first, otherwise whatever the widgets feature.
/// A cancelled flight counts only when `includeCancelled` (asked whether it is delayed, the answer is that it's
/// cancelled; asked for the gate, the next flight that still goes is more useful).
func flightForQuestion(_ flights: [Flight], now: Date, includeCancelled: Bool = false) -> Flight? {
    let mine = flights.filter { !$0.isFriend && (includeCancelled || FlightClock.phase($0, at: now) != .cancelled) }
    if let next = mine.filter({ !FlightClock.phase($0, at: now).hasDeparted && $0.departure.best > now.addingTimeInterval(-3600) })
        .min(by: { $0.departure.best < $1.departure.best }) { return next }
    return SharedStore.featuredFlight(in: flights, now: now)
}

struct NextGateIntent: AppIntent {
    static var title: LocalizedStringResource = "What's my gate"
    static var description = IntentDescription("Tells you the terminal and gate of your next flight.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<String> {
        let now = Date()
        let flights = SharedStore.loadFlights()
        var history: [Flight] = []
        let f = flightForQuestion(flights, now: now)
        if let f {
            history = await MainActor.run { AppModel.shared.histories[f.id] ?? [] }
        }
        let line = Self.answer(flights: flights, now: now, history: history)
        return .result(value: line, dialog: IntentDialog(stringLiteral: line),
                       view: FlightSnippetView(snippet: f.map { FlightSnippet.make($0, now: now, focus: .gate) }))
    }

    /// The gate of the flight `flightForQuestion` picks; `history` is the on-time history loaded for it in the app. Pure.
    static func answer(flights: [Flight], now: Date, history: [Flight] = []) -> String {
        guard let f = flightForQuestion(flights, now: now) else {
            return String(localized: "You have no upcoming flights in Contrail.")
        }
        var line: String
        if FlightClock.phase(f, at: now).hasDeparted {
            line = String(localized: "\(f.number) has already left \(f.departure.airport.code).")
            if let g = f.arrival.gate {
                line += " " + (f.arrival.terminal.map { String(localized: "It arrives at terminal \($0), gate \(g).") } ?? String(localized: "It arrives at gate \(g)."))
            }
        } else if let g = f.departure.gate {
            let code = f.departure.airport.code
            line = f.departure.terminal.map { String(localized: "\(f.number) leaves from terminal \($0), gate \(g) at \(code).") }
                ?? String(localized: "\(f.number) leaves from gate \(g) at \(code).")
        } else {
            line = String(localized: "The gate for \(f.number) at \(f.departure.airport.code) hasn't been announced yet.")
            if let t = f.departure.terminal { line += " " + String(localized: "It is in terminal \(t).") }
            let past = flights.filter { !$0.isFriend && $0.id != f.id && $0.sharesNumber(with: f) }
            if let p = GatePredictor.likelyGate(f, history: history + past) { line += " " + String(localized: "It's usually gate \(p.gate).") }
        }
        return line
    }
}

struct IsMyFlightDelayedIntent: AppIntent {
    static var title: LocalizedStringResource = "Is my flight delayed"
    static var description = IntentDescription("Says whether the airline shows a delay, and what Contrail's forecast expects.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<String> {
        let now = Date()
        // The forecast is left out of the answer while the plan doesn't include it.
        let saved = SharedStore.loadFlights()
        let flights = await MainActor.run { saved.map { PlanStore.shared.visible($0) } }
        let line = Self.answer(flights: flights, now: now)
        let f = flightForQuestion(flights, now: now, includeCancelled: true)
        return .result(value: line, dialog: IntentDialog(stringLiteral: line),
                       view: FlightSnippetView(snippet: f.map { FlightSnippet.make($0, now: now, focus: .delay) }))
    }

    /// Delay of the next flight, a cancelled one included (then the answer is that it's cancelled). Pure.
    static func answer(flights: [Flight], now: Date) -> String {
        guard let f = flightForQuestion(flights, now: now, includeCancelled: true) else {
            return String(localized: "You have no upcoming flights in Contrail.")
        }
        let ph = FlightClock.phase(f, at: now)
        var line: String
        if ph == .cancelled {
            line = String(localized: "\(f.number) is cancelled.")
        } else if ph.hasDeparted {
            // Once it has left, the question is about the arrival.
            let dest = f.divertedTo ?? f.arrival.airport
            let arrT = Fmt.time(f.arrival.best, tz: dest.timeZone)
            let state = Fmt.spokenDelay(f.arrival.delayMinutes)
            if ph == .diverted {
                line = f.divertedTo != nil ? String(localized: "\(f.number) has been diverted to \(FlightSpeech.place(dest)).")
                                           : String(localized: "\(f.number) has been diverted to another airport.")
            } else if FlightLanding.landedAt(f, now: now) != nil {
                line = String(localized: "\(f.number) has landed at \(dest.code), \(state).", comment: "e.g. BA 117 has landed at JFK, 20 minutes late.")
            } else {
                line = String(localized: "\(f.number) is in the air, due at \(dest.code) at \(arrT), \(state).",
                              comment: "e.g. BA 117 is in the air, due at JFK at 12:58 PM, 20 minutes late.")
            }
        } else {
            let tz = f.departure.airport.timeZone
            let d = f.departure.delayMinutes
            let depT = Fmt.time(f.departure.best, tz: tz), code = f.departure.airport.code
            if d >= 5 {
                let late = Fmt.duration(Double(d) * 60)
                line = String(localized: "\(f.number) is \(late) late, now leaving \(code) at \(depT).")
            } else {
                line = String(localized: "\(f.number) shows no delay from the airline, leaving \(code) at \(depT).")
            }
            if let fo = f.forecast {
                line += " " + (fo.expectedMinutes >= 10
                    ? String(localized: "Contrail's forecast expects about \(fo.expectedMinutes) minutes of delay.")
                    : String(localized: "Contrail's forecast expects it to leave on time."))
            }
        }
        return line
    }
}

struct WheresMyPlaneIntent: AppIntent {
    static var title: LocalizedStringResource = "Where's my plane"
    static var description = IntentDescription("Tells you where the aircraft for your next flight is coming from.")

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let line = Self.answer(flights: SharedStore.loadFlights(), now: .now)
        return .result(value: line, dialog: IntentDialog(stringLiteral: line))
    }

    /// Where the inbound aircraft of the next flight is. Pure.
    static func answer(flights: [Flight], now: Date) -> String {
        guard let f = flightForQuestion(flights, now: now) else {
            return String(localized: "You have no upcoming flights in Contrail.")
        }
        let line: String
        if let inb = f.inbound, !FlightClock.phase(f, at: now).hasDeparted {
            let from = inb.from.city.isEmpty ? inb.from.code : inb.from.city
            let arrives = Fmt.time(inb.arrival, tz: f.departure.airport.timeZone)
            var text: String
            switch inb.phase {
            case .arrived, .landed: text = String(localized: "The plane for \(f.number) has landed at \(f.departure.airport.code) from \(from).")
            case .enRoute: text = String(localized: "The plane for \(f.number) is in the air from \(from) and lands at \(arrives).")
            case .cancelled: text = String(localized: "The earlier flight \(inb.number) that brings your plane is cancelled.")
            default: text = String(localized: "The plane for \(f.number) is due in from \(from) on \(inb.number), landing around \(arrives).")
            }
            if inb.arrivalDelayMinutes >= 10 { text += " " + String(localized: "It is running \(inb.arrivalDelayMinutes) minutes late.") }
            else if inb.phase != .cancelled { text += " " + String(localized: "It is on time.") }
            line = text
        } else if FlightClock.phase(f, at: now).hasDeparted {
            line = String(localized: "\(f.number) is already on its way.")
        } else {
            line = String(localized: "Contrail doesn't know where the plane for \(f.number) is coming from yet. It looks about a day ahead.")
        }
        return line
    }
}

/// Lets a Shortcut hand over text from Mail's share sheet (a confirmation email, an itinerary) without any server.
struct ImportFlightsFromTextIntent: AppIntent {
    static var title: LocalizedStringResource = "Import flights from text"
    static var description = IntentDescription("Finds flights in text such as a booking confirmation and adds them to Contrail.")

    @Parameter(title: "Text", requestValueDialog: "What text should I read for flights?")
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Import flights from \(\.$text)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<[FlightEntity]> {
        // Shortcut input is untrusted and each flight can trigger network lookups, so bound both.
        let candidates = Array(ImportParser.parseText(String(text.prefix(100_000)), source: "Shortcut").prefix(10))
        let model = await MainActor.run { AppModel.shared }
        var added: [String] = []
        var ids: [UUID] = []
        for c in candidates {
            guard let f = await model.resolve(c) else { continue }
            let id = await MainActor.run { () -> UUID? in
                model.add(f)
                // `add` keeps the id of a flight already saved for the same number and day.
                return FlightAnswers.savedCopy(of: f, in: model.flights)?.id
            }
            if let id, !ids.contains(id) { ids.append(id) }
            added.append(String(localized: "\(f.number) \(f.departure.airport.code) to \(f.arrival.airport.code)"))
        }
        let list = added.joined(separator: ", ")
        let msg = added.isEmpty
            ? String(localized: "I couldn't find any flights with airports and a date in that text.")
            : String(localized: "Added \(added.count) flights to Contrail: \(list).")
        let store = await FlightIntentStore.load()
        return .result(value: ids.compactMap { store.entity(id: $0) }, dialog: IntentDialog(stringLiteral: msg))
    }
}

struct OpenContrailIntent: AppIntent {
    static var title: LocalizedStringResource = "Open my flights"
    static var openAppWhenRun = true
    func perform() async throws -> some IntentResult { .result() }
}

/// Ten App Shortcuts, the most iOS allows. "Open my flights" was folded into "Next flight" to make room for "Has my
/// flight landed" and "Track a flight"; the other actions (get upcoming flights, get recently landed flight, mute
/// alerts, open my flights) are still in the Shortcuts app.
struct ContrailShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NextFlightIntent(), phrases: [
            "What's my next flight in \(.applicationName)",
            "Next flight in \(.applicationName)",
            "When's my flight in \(.applicationName)"
        ], shortTitle: "Next flight", systemImageName: "airplane")
        AppShortcut(intent: HasMyFlightLandedIntent(), phrases: [
            "Has my flight landed in \(.applicationName)",
            "Did my flight land in \(.applicationName)",
            "When do I land in \(.applicationName)",
            "When does my flight land in \(.applicationName)",
            "When will my flight land in \(.applicationName)"
        ], shortTitle: "Has it landed?", systemImageName: "airplane.arrival")
        AppShortcut(intent: FlightStatusIntent(), phrases: [
            "Flight status in \(.applicationName)",
            "Check a flight in \(.applicationName)"
        ], shortTitle: "Flight status", systemImageName: "airplane.circle")
        AppShortcut(intent: NextGateIntent(), phrases: [
            "What's my gate in \(.applicationName)",
            "Which gate in \(.applicationName)",
            "What's my terminal in \(.applicationName)",
            "What gate is my flight in \(.applicationName)"
        ], shortTitle: "My gate", systemImageName: "door.right.hand.open")
        AppShortcut(intent: WhenToLeaveIntent(), phrases: [
            "When should I leave for the airport in \(.applicationName)"
        ], shortTitle: "When to leave", systemImageName: "car")
        AppShortcut(intent: IsMyFlightDelayedIntent(), phrases: [
            "Is my flight delayed in \(.applicationName)",
            "Is my flight on time in \(.applicationName)",
            "Is my flight late in \(.applicationName)"
        ], shortTitle: "Delayed?", systemImageName: "clock.badge.exclamationmark")
        AppShortcut(intent: WheresMyPlaneIntent(), phrases: [
            "Where's my plane in \(.applicationName)"
        ], shortTitle: "Where's my plane", systemImageName: "airplane.departure")
        AppShortcut(intent: TrackFlightIntent(), phrases: [
            "Track a flight in \(.applicationName)",
            "Track flight in \(.applicationName)",
            "Follow a flight in \(.applicationName)",
            "Add a flight to \(.applicationName)"
        ], shortTitle: "Track a flight", systemImageName: "plus.circle")
        AppShortcut(intent: RefreshFlightsIntent(), phrases: [
            "Refresh my flights in \(.applicationName)",
            "Check for flight updates in \(.applicationName)"
        ], shortTitle: "Refresh flights", systemImageName: "arrow.clockwise")
        AppShortcut(intent: ImportFlightsFromTextIntent(), phrases: [
            "Import flights into \(.applicationName)"
        ], shortTitle: "Import flights", systemImageName: "square.and.arrow.down")
    }
}
