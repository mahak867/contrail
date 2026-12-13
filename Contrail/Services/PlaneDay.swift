import Foundation

/// The day so far of the aircraft that will fly your flight: its earlier legs and whether it is losing or making up time.
enum PlaneDay {
    enum Trend: Equatable {
        /// Every leg within 15 minutes of schedule.
        case onTime
        /// Each leg later than the one before, by 10 minutes or more overall.
        case slipping
        /// Started late and has made up 10 minutes or more since.
        case catchingUp
        /// Late on every leg by about the same.
        case steadyLate
        /// Too few legs, or no clear pattern.
        case mixed
    }

    /// Up to `limit` legs the aircraft flew before `inbound`, oldest first: different from the inbound leg, leaving at
    /// least 30 minutes before it and no more than 24 hours earlier. Duplicate listings of one leg are dropped.
    static func earlierLegs(_ legs: [Flight], before inbound: Flight, limit: Int = 4) -> [PlaneLeg] {
        let cutoff = inbound.departure.scheduled.addingTimeInterval(-30 * 60)
        var seen = Set<String>()
        let picked = legs
            .filter { $0.departure.scheduled <= cutoff && inbound.departure.scheduled.timeIntervalSince($0.departure.scheduled) <= 24 * 3600 }
            .sorted { $0.departure.scheduled < $1.departure.scheduled }
            .filter { seen.insert("\($0.departure.airport.code)|\(Int($0.departure.scheduled.timeIntervalSince1970 / 60))").inserted }
        return picked.suffix(limit).map {
            PlaneLeg(number: $0.number, from: $0.departure.airport, to: $0.arrival.airport,
                     departureScheduled: $0.departure.scheduled, departure: $0.departure.best,
                     arrivalScheduled: $0.arrival.scheduled, arrival: $0.arrival.best, phase: $0.phase)
        }
    }

    /// The earlier legs and the inbound one, oldest first.
    static func legs(_ inbound: InboundLeg, to destination: AirportRef) -> [PlaneLeg] {
        (inbound.earlier ?? []) + [PlaneLeg(number: inbound.number, from: inbound.from, to: destination,
                                            departureScheduled: inbound.departureScheduled, departure: inbound.departure,
                                            arrivalScheduled: inbound.arrivalScheduled, arrival: inbound.arrival, phase: inbound.phase)]
    }

    static func trend(_ legs: [PlaneLeg]) -> Trend {
        let delays = legs.map { max(0, $0.arrivalDelayMinutes) }
        guard delays.count >= 2, let first = delays.first, let last = delays.last else { return .mixed }
        if delays.allSatisfy({ $0 < 15 }) { return .onTime }
        let rising = zip(delays, delays.dropFirst()).allSatisfy { $1 >= $0 }
        let falling = zip(delays, delays.dropFirst()).allSatisfy { $1 <= $0 }
        if rising && last >= 15 && last - first >= 10 { return .slipping }
        if falling && first >= 15 && first - last >= 10 { return .catchingUp }
        if delays.allSatisfy({ $0 >= 15 }) { return .steadyLate }
        return .mixed
    }

    /// One sentence about the pattern, or nil when there's nothing useful to say.
    static func sentence(_ t: Trend, legs: Int) -> String? {
        switch t {
        case .onTime: return String(localized: "Your plane has been on time on its \(legs) flights so far.")
        case .slipping: return String(localized: "Your plane is getting later with each flight. Delays like this often carry on to yours.")
        case .catchingUp: return String(localized: "Your plane is making up time on each flight.")
        case .steadyLate: return String(localized: "Your plane has been running late all day.")
        case .mixed: return nil
        }
    }
}
