import Foundation

/// Where the flight-detail panel rests over the map.
enum DetailDetent: Int, CaseIterable, Comparable {
    case collapsed, half, full

    static func < (a: DetailDetent, b: DetailDetent) -> Bool { a.rawValue < b.rawValue }

    /// The neighbouring detent, clamped at both ends.
    func stepped(_ delta: Int) -> DetailDetent {
        DetailDetent(rawValue: min(max(rawValue + delta, 0), Self.full.rawValue)) ?? self
    }

    var spokenName: String {
        switch self {
        case .collapsed: return String(localized: "Summary only")
        case .half: return String(localized: "Half open")
        case .full: return String(localized: "Fully open")
        }
    }
}

/// Every block the detail panel can show, declared in the order the old single-column screen used.
enum DetailCardKind: String, CaseIterable, Hashable {
    case header, rights, alternates, telemetry, incomingConnection, forecast, arrivalForecast, inbound, outgoingConnection
    case milestones, gate, airportGuide, conditions, outlook, hazards, leave, pickup, helpers, aircraft, windowSide, history, arrival, footprint, events, personal
}

/// Where the Contrail print goes, next to one of the cards.
enum PrintPlacement: Equatable {
    case before(DetailCardKind)
    case after(DetailCardKind)

    var host: DetailCardKind {
        switch self { case .before(let k), .after(let k): return k }
    }
}

/// Which cards appear, and in what order, for a flight right now. Pure, so it is easy to test.
enum DetailLayout {
    /// Map-first: out in the air the map matters most, otherwise the panel opens halfway.
    static func defaultDetent(for phase: FlightPhase) -> DetailDetent {
        phase == .enRoute || phase == .taxiOut ? .collapsed : .half
    }

    /// How far ahead of departure each of these cards has something real to say. Further out they could only show a
    /// "not yet" note, so they stay hidden until then.
    static let inboundReach: TimeInterval = 25 * 3600
    static let conditionsReach: TimeInterval = 24 * 3600
    /// The airport forecasts (TAF) reach about 30 hours ahead; the outlook card's own horizon.
    static let outlookReach: TimeInterval = 30 * 3600
    /// For an hour after reaching the gate, bags and the next flight matter more than the record.
    static let justArrivedWindow: TimeInterval = 3600

    /// True when any gate, terminal, desk or belt is known that the gates card would show.
    static func knowsGates(_ f: Flight, departed: Bool) -> Bool {
        var known: [String?] = [f.departure.terminal, f.departure.gate, f.arrival.terminal, f.arrival.gate, f.arrival.baggageBelt]
        if !departed { known.append(f.departure.checkInDesk) }
        return known.contains { ($0 ?? "").isEmpty == false }
    }

    /// True when the airline has named the plane: its model or its tail number.
    static func knowsAircraft(_ f: Flight) -> Bool {
        guard let a = f.aircraft else { return false }
        return (a.model ?? "").isEmpty == false || (a.registration ?? "").isEmpty == false
    }

    /// Which cards have something to show for this flight now. Cards that would only say "not yet" or "not available"
    /// stay hidden until they have something.
    static func eligible(phase ph: FlightPhase, flight f: Flight, hasIncomingConnection: Bool, hasOutgoingConnection: Bool,
                         predictedGate: Bool = false, now: Date = .now) -> Set<DetailCardKind> {
        var s: Set<DetailCardKind> = [.header, .arrivalForecast, .milestones, .gate, .aircraft, .history, .arrival, .footprint, .events, .inbound, .conditions,
                                      .telemetry, .incomingConnection, .forecast, .outgoingConnection, .leave, .pickup, .helpers, .personal,
                                      .outlook, .hazards, .windowSide, .airportGuide]
        if !(ph == .enRoute || ph == .taxiOut) { s.remove(.telemetry) }
        if !hasIncomingConnection { s.remove(.incomingConnection) }
        if ph.hasDeparted || ph.isFinished || f.forecast == nil { s.remove(.forecast) }
        if ph.isFinished { s.remove(.arrivalForecast) }
        if ph.hasDeparted || ph.isFinished { s.remove(.inbound) }
        if !hasOutgoingConnection { s.remove(.outgoingConnection) }
        if ph.isFinished { s.remove(.conditions) }
        if ph.hasDeparted || ph.isFinished || f.isFriend { s.remove(.leave) }
        if !f.isFriend || ph.isFinished { s.remove(.pickup) }
        if f.isFriend { s.remove(.personal) }
        if ph.isFinished { s.remove(.helpers) }
        if ph.isFinished || ph == .landed { s.remove(.outlook) }
        if ph.isFinished || ph == .landed { s.remove(.hazards) }
        if ph.isFinished || ph == .landed || f.isFriend { s.remove(.windowSide) }
        // Your own airports only, until you're done with them.
        if ph.isFinished || f.isFriend { s.remove(.airportGuide) }

        // Too early: these would only say when they start to fill in.
        let untilDeparture = f.departure.best.timeIntervalSince(now)
        if f.inbound == nil && f.departure.scheduled.timeIntervalSince(now) > inboundReach { s.remove(.inbound) }
        if untilDeparture > conditionsReach { s.remove(.conditions) }
        if untilDeparture > outlookReach { s.remove(.outlook) }
        if FlightClock.takeoff(f).timeIntervalSince(now) > RouteHazards.lookahead { s.remove(.hazards) }
        // Nothing known yet: the strip at the top already says the gate isn't published.
        if !predictedGate && !knowsGates(f, departed: ph.hasDeparted) { s.remove(.gate) }
        if !knowsAircraft(f) { s.remove(.aircraft) }
        if f.events.isEmpty { s.remove(.events) }
        // A cancelled flight has no flight day, gate, landing or footprint to plan around.
        if ph == .cancelled { s.subtract([.milestones, .gate, .aircraft, .arrival, .footprint]) }

        if !PassengerRights.assess(f).isEmpty { s.insert(.rights) }
        if AlternateFlights.applies(to: f, phase: ph) { s.insert(.alternates) }
        return s
    }

    /// What matters first at each stage of the trip; every other card follows in its usual order.
    static func priority(for ph: FlightPhase, justArrived: Bool = false) -> [DetailCardKind] {
        switch ph {
        case .scheduled:
            // Days before: the times, the odds of a delay, the connection, then planning the seat and the trip.
            return [.rights, .alternates, .forecast, .incomingConnection, .outgoingConnection, .header, .personal, .outlook, .windowSide, .milestones]
        case .checkIn, .unknown:
            return [.leave, .rights, .alternates, .forecast, .inbound, .gate, .airportGuide, .hazards, .header, .incomingConnection]
        case .boarding, .gateClosed:
            return [.gate, .milestones, .airportGuide, .rights, .alternates, .hazards, .header, .incomingConnection]
        case .taxiOut, .enRoute:
            return [.telemetry, .arrivalForecast, .outgoingConnection, .hazards, .rights, .header, .arrival, .gate]
        case .landed:
            return [.arrival, .gate, .outgoingConnection, .airportGuide, .rights, .pickup, .helpers, .header, .milestones]
        case .arrived:
            if justArrived { return [.rights, .gate, .outgoingConnection, .header, .history, .footprint] }
            return [.rights, .history, .footprint, .header]
        case .cancelled, .diverted:
            return [.header, .rights, .alternates, .events, .outgoingConnection, .history]
        }
    }

    /// Where the Contrail print sits: beside an existing card rather than as a card kind of its own, so the detail
    /// screen's card list stays unchanged. Right after the arrival card while just landed; first after any rights once
    /// at the gate (or down at a diversion airport). Nil until the print is ready (15 minutes after landing).
    static func printPlacement(for ph: FlightPhase, flight f: Flight, now: Date = .now) -> PrintPlacement? {
        guard ContrailPrint.isEligible(f, now: now) else { return nil }
        switch ph {
        case .landed: return .after(.arrival)
        case .arrived, .diverted: return .before(.history)
        default: return nil
        }
    }

    static func cards(for phase: FlightPhase, flight: Flight, hasIncomingConnection: Bool = false, hasOutgoingConnection: Bool = false,
                      predictedGate: Bool = false, now: Date = .now) -> [DetailCardKind] {
        let keep = eligible(phase: phase, flight: flight, hasIncomingConnection: hasIncomingConnection, hasOutgoingConnection: hasOutgoingConnection,
                            predictedGate: predictedGate, now: now)
        let justArrived = phase == .arrived && now.timeIntervalSince(flight.arrival.best) < justArrivedWindow
        let first = priority(for: phase, justArrived: justArrived)
        let order = first + DetailCardKind.allCases.filter { !first.contains($0) }
        return order.filter(keep.contains)
    }
}
