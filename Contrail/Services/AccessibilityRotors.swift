import Foundation

/// The stops behind each VoiceOver rotor: the flight panel's cards, its flight-day steps and its alerts, and the
/// delayed flights in the list. With the rotor the person jumps straight to one instead of swiping through every
/// line. Pure, so it is easy to test; the views mark where each stop is.
enum AccessibilityRotors {
    struct Entry: Identifiable, Equatable {
        var id: String
        var label: String
    }

    /// The name VoiceOver gives each card in the Cards rotor: the card's own heading where it has a fixed one.
    static func cardTitle(_ kind: DetailCardKind) -> String {
        switch kind {
        case .header: return String(localized: "Flight summary")
        case .rights: return String(localized: "Your rights")
        case .alternates: return String(localized: "Other nonstop flights")
        case .telemetry: return String(localized: "Live position")
        case .incomingConnection: return String(localized: "Incoming connection")
        case .forecast: return String(localized: "Delay forecast")
        case .arrivalForecast: return String(localized: "Arrival forecast")
        case .inbound: return String(localized: "Where's my plane")
        case .outgoingConnection: return String(localized: "Onward connection")
        case .milestones: return String(localized: "Flight day")
        case .gate: return String(localized: "Gates and bags")
        case .airportGuide: return String(localized: "Airport guide")
        case .conditions: return String(localized: "Airport conditions")
        case .outlook: return String(localized: "Weather outlook")
        case .hazards: return String(localized: "Turbulence and hazards")
        case .leave: return String(localized: "When to leave")
        case .pickup: return String(localized: "Picking them up")
        case .helpers: return String(localized: "Trip helpers")
        case .aircraft: return String(localized: "Aircraft")
        case .windowSide: return String(localized: "Window side")
        case .history: return String(localized: "On-time record")
        case .arrival: return String(localized: "On arrival")
        case .footprint: return String(localized: "Distance and footprint")
        case .events: return String(localized: "Alert history")
        case .personal: return String(localized: "Your booking")
        }
    }

    /// One stop per card, in the order the panel shows them.
    static func cards(_ kinds: [DetailCardKind]) -> [Entry] {
        kinds.map { Entry(id: cardID($0), label: cardTitle($0)) }
    }

    static func cardID(_ kind: DetailCardKind) -> String { "card." + kind.rawValue }

    /// "Boarding, 10:40 AM": one stop per flight-day step, in time order, with the time on that airport's clock.
    static func milestones(_ steps: [(title: String, time: Date, tz: TimeZone)]) -> [Entry] {
        steps.map { Entry(id: milestoneID($0.title), label: "\($0.title), \(Fmt.time($0.time, tz: $0.tz))") }
    }

    static func milestoneID(_ title: String) -> String { "milestone." + title }

    /// Newest alert first, as the Alert history card lists them.
    static func alerts(_ events: [FlightEvent]) -> [Entry] {
        events.sorted { $0.date > $1.date }.map { Entry(id: alertID($0), label: $0.message) }
    }

    static func alertID(_ e: FlightEvent) -> String { "alert." + e.id.uuidString }

    /// Flights in the list that are 15 minutes or more late, cancelled or diverted, in list order.
    static func delayed(_ flights: [Flight], now: Date) -> [Flight] {
        flights.filter { f in
            let ph = FlightClock.phase(f, at: now)
            if ph == .cancelled || ph == .diverted { return true }
            if ph.isFinished { return false }
            let d = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
            return d >= 15
        }
    }
}
