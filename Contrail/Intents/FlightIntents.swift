import AppIntents
import Foundation

// Siri and Shortcuts actions that hand flights to each other: get upcoming flights, get the flight that just landed,
// ask whether it has landed, track a new flight and mute one. Each works on the flights saved in Contrail; the words
// Siri says are built by the pure helpers at the bottom, which the tests check.

/// Something an intent couldn't do, said in plain words (Siri speaks it, Shortcuts shows it).
struct FlightIntentError: Error, CustomLocalizedStringResourceConvertible {
    var message: String
    init(_ message: String) { self.message = message }
    var localizedStringResource: LocalizedStringResource { LocalizedStringResource(stringLiteral: message) }
}

// MARK: - Get upcoming flights

struct GetUpcomingFlightsIntent: AppIntent {
    static var title: LocalizedStringResource = "Get upcoming flights"
    static var description = IntentDescription("Gets your flights that haven't landed yet, soonest first.")

    @Parameter(title: "Include friends' flights", default: false)
    var includeFriends: Bool

    @Parameter(title: "Up to", default: 5)
    var limit: Int

    static var parameterSummary: some ParameterSummary {
        Summary("Get up to \(\.$limit) upcoming flights") { \.$includeFriends }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<[FlightEntity]> {
        let store = await FlightIntentStore.load()
        let list = FlightLanding.upcoming(store.flights, now: store.now, includeFriends: includeFriends, limit: limit)
        return .result(value: store.entities(list), dialog: IntentDialog(stringLiteral: FlightAnswers.upcomingLine(list, now: store.now)))
    }
}

// MARK: - Get recently landed flight

/// Made for the "When Airplane Mode is turned off" automation: is there a flight that just landed, and where.
struct GetRecentlyLandedFlightIntent: AppIntent {
    static var title: LocalizedStringResource = "Get recently landed flight"
    static var description = IntentDescription("Gets the flight that landed most recently, if one landed in the last few hours. Pair it with the Airplane Mode automation to text someone when you land.")

    @Parameter(title: "Within hours", default: 3)
    var hours: Int

    @Parameter(title: "Include friends' flights", default: false)
    var includeFriends: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Get the flight that landed in the last \(\.$hours) hours") { \.$includeFriends }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<FlightEntity?> {
        let store = await FlightIntentStore.load()
        let f = FlightLanding.recentlyLanded(store.flights, now: store.now, withinHours: hours, includeFriends: includeFriends)
        let line = FlightAnswers.recentlyLandedLine(f, hours: hours, now: store.now)
        return .result(value: f.map(store.entity(for:)), dialog: IntentDialog(stringLiteral: line))
    }
}

// MARK: - Has my flight landed

struct HasMyFlightLandedIntent: AppIntent {
    static var title: LocalizedStringResource = "Has my flight landed"
    static var description = IntentDescription("Says whether your flight has landed, or when it should. Without a flight, Contrail picks the one in the air or the one that just landed (yours first, then friends').")

    @Parameter(title: "Flight")
    var flight: FlightEntity?

    static var parameterSummary: some ParameterSummary { Summary("Has \(\.$flight) landed") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<Bool> {
        let store = await FlightIntentStore.load()
        let answer = LandingAnswer.answer(flights: store.flights, now: store.now, chosen: flight?.id)
        let f = answer.flightID.flatMap { id in store.flights.first { $0.id == id } }
        return .result(value: answer.landed, dialog: IntentDialog(stringLiteral: answer.line),
                       view: FlightSnippetView(snippet: f.map { FlightSnippet.make($0, now: store.now, focus: .landing) }))
    }
}

// MARK: - Track a flight

struct TrackFlightIntent: AppIntent {
    static var title: LocalizedStringResource = "Track a flight"
    static var description = IntentDescription("Looks up a flight by its number and date and adds it to your flights in Contrail.")

    @Parameter(title: "Flight number", requestValueDialog: "Which flight number?")
    var number: String

    @Parameter(title: "Date", description: "The departure date on the ticket. Leave it empty for today or tomorrow.")
    var date: Date?

    @Parameter(title: "From airport", description: "The airport code, when the number flies more than one leg that day.",
               requestValueDialog: "Which airport are you leaving from?")
    var from: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Track \(\.$number) on \(\.$date)") { \.$from }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetView & ReturnsValue<FlightEntity> {
        let now = Date()
        let request: TrackFlightRequest
        switch TrackFlightRequest.make(number: number, date: date, from: from, now: now) {
        case .success(let r): request = r
        case .failure(.badNumber): throw $number.needsValueError(IntentDialog(stringLiteral: TrackFlightRequest.Problem.badNumber.message))
        case .failure(.badAirport): throw $from.needsValueError(IntentDialog(stringLiteral: TrackFlightRequest.Problem.badAirport.message))
        case .failure(let p): throw FlightIntentError(p.message)
        }

        // Already in Contrail: hand it back instead of looking it up again.
        let before = await FlightIntentStore.load()
        if let existing = request.existing(in: before.flights, now: now) {
            return .result(value: before.entity(for: existing), dialog: IntentDialog(stringLiteral: TrackFlightRequest.alreadyTrackingLine(existing)),
                           view: FlightSnippetView(snippet: FlightSnippet.make(existing, now: now, focus: .status)))
        }

        var legs: [Flight] = []
        for day in request.days {
            do {
                let found = try await FlightIntentStore.lookup(number: request.number, day: day, origin: request.origin)
                legs = request.dateGiven ? found : found.filter { $0.arrival.best > now }
            } catch NetError.notFound {
                legs = []
            } catch {
                throw FlightIntentError(error.localizedDescription)
            }
            if !legs.isEmpty { break }
        }
        guard !legs.isEmpty else { throw FlightIntentError(request.notFoundLine(now: now)) }

        let leg: Flight
        switch request.pickLeg(legs) {
        case .one(let f): leg = f
        case .ask(let line): throw $from.needsValueError(IntentDialog(stringLiteral: line))
        }

        let savedID = await MainActor.run { () -> UUID? in
            let model = AppModel.shared
            model.add(leg)
            return FlightAnswers.savedCopy(of: leg, in: model.flights)?.id
        }
        let after = await FlightIntentStore.load()
        guard let added = savedID.flatMap(after.entity(id:)) else { throw FlightIntentError(request.notFoundLine(now: now)) }
        let demo = await FlightIntentStore.isDemo
        return .result(value: added, dialog: IntentDialog(stringLiteral: FlightAnswers.trackedLine(leg, demo: demo)),
                       view: FlightSnippetView(snippet: FlightSnippet.make(leg, now: now, focus: .status)))
    }
}

// MARK: - Mute alerts

struct MuteFlightAlertsIntent: AppIntent {
    static var title: LocalizedStringResource = "Mute alerts for a flight"
    static var description = IntentDescription("Mutes a flight's alerts, keeps only the urgent ones, or turns them all back on. Without a flight, it uses your next one. Cancellations and diversions always get through.")

    @Parameter(title: "Flight")
    var flight: FlightEntity?

    @Parameter(title: "Alerts", default: .muted)
    var alerts: FlightAlertsAppEnum

    static var parameterSummary: some ParameterSummary { Summary("Set alerts for \(\.$flight) to \(\.$alerts)") }

    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<FlightEntity> {
        let chosen = flight?.id, level = alerts.level
        let target = await MainActor.run { () -> Flight? in
            let model = AppModel.shared
            guard let f = FlightAnswers.alertTarget(flights: model.flights, now: .now, chosen: chosen) else { return nil }
            Notifier.setAlertLevel(level, id: f.id)
            // Muting clears the reminders already scheduled; unmuting puts them back now rather than at the next refresh.
            model.rescheduleReminders(for: f.id)
            return f
        }
        guard let target else { throw FlightIntentError(String(localized: "You have no upcoming flights in Contrail.")) }
        let store = await FlightIntentStore.load()
        return .result(value: store.entity(for: target), dialog: IntentDialog(stringLiteral: FlightAnswers.alertsLine(level, number: target.number)))
    }
}

// MARK: - Pure answers

/// What "Has my flight landed" says, and whether the answer is yes.
struct LandingAnswer: Equatable {
    var landed: Bool
    var flightID: UUID?
    var line: String

    /// The flight to talk about: the chosen one, else yours in the air, yours that landed in the last 6 hours, a
    /// friend's in the air, a friend's that just landed, and finally your next flight.
    static func pick(_ flights: [Flight], now: Date, chosen: UUID? = nil) -> Flight? {
        if let chosen { return flights.first { $0.id == chosen } }
        func airborne(_ f: Flight) -> Bool {
            let ph = FlightClock.phase(f, at: now)
            return ph.hasDeparted && !ph.isFinished && ph != .landed
        }
        for group in [flights.filter { !$0.isFriend }, flights.filter(\.isFriend)] {
            if let f = group.filter(airborne).min(by: { FlightClock.landing($0) < FlightClock.landing($1) }) { return f }
            if let f = FlightLanding.recentlyLanded(group, now: now, withinHours: 6, includeFriends: true) { return f }
        }
        return FlightLanding.upcoming(flights, now: now, includeFriends: false, limit: 1).first
    }

    /// "It arrives at terminal 4, gate B22." (or "It's at …" once landed) when the arrival gate is known.
    static func arrivalGate(_ f: Flight, landed: Bool = false) -> String? {
        guard f.divertedTo == nil, let g = f.arrival.gate else { return nil }
        if landed {
            return f.arrival.terminal.map { String(localized: "It's at terminal \($0), gate \(g).") } ?? String(localized: "It's at gate \(g).")
        }
        return f.arrival.terminal.map { String(localized: "It arrives at terminal \($0), gate \(g).") } ?? String(localized: "It arrives at gate \(g).")
    }

    static func answer(flights: [Flight], now: Date, chosen: UUID? = nil) -> LandingAnswer {
        answer(for: pick(flights, now: now, chosen: chosen), now: now)
    }

    static func answer(for f: Flight?, now: Date) -> LandingAnswer {
        guard let f else {
            return LandingAnswer(landed: false, flightID: nil, line: String(localized: "You have no flights in the air or on the way in Contrail."))
        }
        let who = FlightAnswers.who(f)
        let ph = FlightClock.phase(f, at: now)
        if ph == .cancelled {
            return LandingAnswer(landed: false, flightID: f.id, line: String(localized: "\(f.number) is cancelled."))
        }
        let dest = f.divertedTo ?? f.arrival.airport
        let city = FlightSpeech.place(dest)
        if let landed = FlightLanding.landedAt(f, now: now) {
            let ago = Fmt.spokenRelative(landed, now: now)
            if ph == .diverted {
                return LandingAnswer(landed: true, flightID: f.id, line: String(localized: "\(who) was diverted and landed in \(city) \(ago)."))
            }
            let time = Fmt.time(landed, tz: dest.timeZone)
            var line = String(localized: "Yes. \(who) landed in \(city) \(ago), at \(time) local time.")
            line += " " + String(localized: "It got in \(Fmt.spokenDelay(f.arrival.delayMinutes)).")
            if let gate = arrivalGate(f, landed: true) { line += " " + gate }
            if let belt = f.arrival.baggageBelt { line += " " + String(localized: "Bags come out on belt \(belt).") }
            return LandingAnswer(landed: true, flightID: f.id, line: line)
        }
        if ph == .diverted {
            return LandingAnswer(landed: false, flightID: f.id, line: f.divertedTo != nil
                ? String(localized: "\(who) has been diverted to \(city).")
                : String(localized: "\(who) has been diverted to another airport."))
        }
        let landing = FlightClock.landing(f)
        let time = Fmt.time(landing, tz: f.arrival.airport.timeZone)
        if ph.hasDeparted {
            let when = Fmt.spokenRelative(landing, now: now)
            var line = String(localized: "Not yet. \(who) is on its way to \(city) and should land \(when), around \(time) local time.")
            // The plane's own speed and distance, when they say something different from the airline.
            if let d = ADSBMilestones.disagreement(f, now: now) {
                let adsb = Fmt.time(d.adsbLanding, tz: f.arrival.airport.timeZone)
                line += " " + String(localized: "Its live position points to about \(adsb).", comment: "Siri: a landing time worked out from the plane's position, e.g. about 4:22 PM")
            }
            if let gate = arrivalGate(f) { line += " " + gate }
            return LandingAnswer(landed: false, flightID: f.id, line: line)
        }
        let from = FlightSpeech.place(f.departure.airport)
        return LandingAnswer(landed: false, flightID: f.id,
                             line: String(localized: "Not yet. \(who) hasn't left \(from). It's due in \(city) at \(time) local time."))
    }
}

enum FlightAnswers {
    /// "BA 117", or "Sam's flight BA 117" for a friend's flight.
    static func who(_ f: Flight) -> String {
        guard let name = f.friendName else { return f.number }
        return String(localized: "\(name)'s flight \(f.number)", comment: "A friend's flight, e.g. Sam's flight BA 117")
    }

    /// "in the air now" or "leaving LHR Tue 16 Dec at 9:40 AM".
    static func when(_ f: Flight, now: Date) -> String {
        if FlightClock.phase(f, at: now).hasDeparted { return String(localized: "in the air now") }
        let tz = f.departure.airport.timeZone
        let day = Fmt.day(f.departure.best, tz: tz), time = Fmt.time(f.departure.best, tz: tz)
        return String(localized: "leaving \(f.departure.airport.code) \(day) at \(time)", comment: "e.g. leaving LHR Tue 16 Dec at 9:40 AM")
    }

    static func upcomingLine(_ list: [Flight], now: Date) -> String {
        guard let f = list.first else { return String(localized: "You have no upcoming flights in Contrail.") }
        let who = who(f), city = FlightSpeech.place(f.arrival.airport), when = when(f, now: now)
        if list.count == 1 { return String(localized: "Your next flight is \(who) to \(city), \(when).") }
        return String(localized: "You have \(list.count) upcoming flights. The next is \(who) to \(city), \(when).")
    }

    static func recentlyLandedLine(_ f: Flight?, hours: Int, now: Date) -> String {
        guard let f, let landed = FlightLanding.landedAt(f, now: now) else {
            return String(localized: "None of your flights landed in the last \(max(1, min(hours, 48))) hours.")
        }
        let city = FlightSpeech.place(f.divertedTo ?? f.arrival.airport)
        return String(localized: "\(who(f)) landed in \(city) \(Fmt.spokenRelative(landed, now: now)).")
    }

    static func trackedLine(_ f: Flight, demo: Bool) -> String {
        let tz = f.departure.airport.timeZone
        let from = FlightSpeech.place(f.departure.airport), to = FlightSpeech.place(f.arrival.airport)
        let day = Fmt.day(f.departure.scheduled, tz: tz), time = Fmt.time(f.departure.best, tz: tz)
        var line = String(localized: "Now tracking \(f.number) from \(from) to \(to), leaving \(day) at \(time).")
        if demo { line += " " + String(localized: "Contrail is in demo mode, so this is a simulated flight.") }
        return line
    }

    /// The saved flight `AppModel.add` put this one in: the same id, or the one it was merged into (same number,
    /// origin and departure within 12 hours, as `add` matches them).
    static func savedCopy(of f: Flight, in flights: [Flight]) -> Flight? {
        flights.first { $0.id == f.id }
            ?? flights.first { !$0.isFriend && $0.sharesNumber(with: f) && $0.departure.airport.code == f.departure.airport.code
                && abs($0.departure.scheduled.timeIntervalSince(f.departure.scheduled)) < 12 * 3600 }
    }

    /// The flight whose alerts change: the chosen one, else the one Siri would talk about (your next or current flight).
    static func alertTarget(flights: [Flight], now: Date, chosen: UUID?) -> Flight? {
        if let chosen { return flights.first { $0.id == chosen } }
        return flightForQuestion(flights, now: now)
    }

    static func alertsLine(_ level: NotificationPolicy.FlightLevel, number: String) -> String {
        switch level {
        case .muted: return String(localized: "Alerts for \(number) are muted. Contrail will still tell you if it's cancelled or diverted.")
        case .important: return String(localized: "\(number) will only alert you about urgent changes.")
        case .everything: return String(localized: "All alerts are back on for \(number).")
        }
    }
}

/// A "Track a flight" request, checked before anything is looked up.
struct TrackFlightRequest: Equatable {
    enum Problem: Error, Equatable {
        case badNumber, badAirport, tooFarBack, tooFarAhead

        var message: String {
            switch self {
            case .badNumber: return String(localized: "That doesn't look like a flight number. Say the airline code and number, like BA 117.")
            case .badAirport: return String(localized: "Contrail doesn't know that airport. Use its three-letter code, like LHR.")
            case .tooFarBack: return String(localized: "That date is more than a year ago. Contrail can look up flights up to a year either side of today.")
            case .tooFarAhead: return String(localized: "That date is more than a year away. Contrail can look up flights up to a year either side of today.")
            }
        }
    }

    enum Pick: Equatable {
        case one(Flight)
        case ask(String)
    }

    /// Display form, "BA 117".
    var number: String
    /// Days to look on, in order: the given date, or today then tomorrow.
    var days: [DateComponents]
    var dateGiven: Bool
    var origin: AirportRef?

    static func make(number raw: String, date: Date?, from: String?, now: Date, calendar: Calendar = .current,
                     airport: (String) -> AirportRef? = { AirportDatabase.shared.airport($0) }) -> Result<TrackFlightRequest, Problem> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 12, FlightNumber.parse(trimmed) != nil else { return .failure(.badNumber) }
        var origin: AirportRef?
        if let code = from?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(), !code.isEmpty {
            guard (3...4).contains(code.count), code.allSatisfy({ $0.isLetter || $0.isNumber }), let a = airport(code) else { return .failure(.badAirport) }
            origin = a
        }
        let wanted: Set<Calendar.Component> = [.year, .month, .day]
        let days: [DateComponents]
        if let date {
            let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
            if offset > 365 { return .failure(.tooFarAhead) }
            if offset < -365 { return .failure(.tooFarBack) }
            days = [calendar.dateComponents(wanted, from: date)]
        } else {
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            days = [calendar.dateComponents(wanted, from: now), calendar.dateComponents(wanted, from: tomorrow)]
        }
        return .success(TrackFlightRequest(number: FlightNumber.display(trimmed), days: days, dateGiven: date != nil, origin: origin))
    }

    /// One of your saved flights with this number on one of the days (and from the origin, when given). Without a
    /// date, only one that hasn't landed yet counts.
    func existing(in flights: [Flight], now: Date) -> Flight? {
        flights.first { f in
            guard !f.isFriend, f.matches(number: number) else { return false }
            if let origin, f.departure.airport.code != origin.code { return false }
            if !dateGiven, f.arrival.best <= now { return false }
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = f.departure.airport.timeZone
            let d = cal.dateComponents([.year, .month, .day], from: f.departure.scheduled)
            return days.contains { $0.year == d.year && $0.month == d.month && $0.day == d.day }
        }
    }

    /// The leg to add, or a question when the number flies several legs that day and no origin picks one.
    func pickLeg(_ legs: [Flight]) -> Pick {
        let list = legs.map { "\($0.departure.airport.code) → \($0.arrival.airport.code)" }.joined(separator: ", ")
        if let origin {
            if let f = legs.first(where: { $0.departure.airport.code == origin.code }) { return .one(f) }
            return .ask(String(localized: "\(number) doesn't leave from \(origin.code) that day. It flies \(list). Which airport are you leaving from?"))
        }
        if legs.count == 1, let f = legs.first { return .one(f) }
        return .ask(String(localized: "\(number) flies more than one leg that day: \(list). Which airport are you leaving from?"))
    }

    func notFoundLine(now: Date) -> String {
        guard dateGiven, let d = days.first, let date = Calendar.current.date(from: d) else {
            return String(localized: "I couldn't find \(number) today or tomorrow. Add the date from your ticket.")
        }
        let day = Fmt.day(date, tz: .current)
        return String(localized: "I couldn't find \(number) on \(day). Check the number and the date on your ticket.")
    }

    static func alreadyTrackingLine(_ f: Flight) -> String {
        let tz = f.departure.airport.timeZone
        let day = Fmt.day(f.departure.best, tz: tz), time = Fmt.time(f.departure.best, tz: tz)
        return String(localized: "You're already tracking \(f.number), leaving \(day) at \(time).")
    }
}
