import Foundation

/// Transparent delay forecast. Every minute it adds comes with a reason the traveller can read.
enum DelayPredictor {
    struct Inputs {
        var inbound: InboundLeg?
        var departureStats: AirportDelayStats?
        var arrivalStats: AirportDelayStats?
        var faa: [FAAProgram] = []
        var departureWeather: AirportWeather?
        var arrivalWeather: AirportWeather?
        /// Same flight number on earlier days.
        var history: [Flight] = []
    }

    static func minimumTurn(_ f: Flight) -> Double { f.aircraft?.isWidebody == true ? 60 : 35 }

    static func forecast(_ f: Flight, _ x: Inputs, now: Date = .now) -> DelayForecast {
        var reasons: [String] = []
        let airline = Double(max(0, f.departure.delayMinutes))
        if airline >= 5 { reasons.append(String(localized: "The airline already shows \(Int(airline)) min late.")) }

        // 1. Where's my plane: the aircraft can't leave before it has arrived and turned around.
        var inboundDelay = 0.0
        if let inb = x.inbound {
            let ready = inb.arrival.addingTimeInterval(minimumTurn(f) * 60)
            inboundDelay = max(0, ready.timeIntervalSince(f.departure.scheduled) / 60)
            if inboundDelay >= 5 {
                reasons.append(String(localized: "Your plane lands from \(inb.from.city.isEmpty ? inb.from.code : inb.from.city) at \(Fmt.time(inb.arrival, tz: f.departure.airport.timeZone)) and needs about \(Int(minimumTurn(f))) min to turn around."))
            } else if inb.arrivalDelayMinutes >= 15 {
                reasons.append(String(localized: "Your plane is running \(inb.arrivalDelayMinutes) min late, but the scheduled turnaround absorbs it."))
            }
        }
        let base = max(airline, inboundDelay)

        // 2. Air traffic control programs (US).
        var faaAdd = 0.0, cancelRisk = 0.01
        for p in x.faa {
            let atDep = p.airport == f.departure.airport.iata, atArr = p.airport == f.arrival.airport.iata
            guard atDep || atArr else { continue }
            switch p.kind {
            case "Ground stop":
                faaAdd = max(faaAdd, 50); cancelRisk += 0.08
                if let why = p.reason { reasons.append(String(localized: "Ground stop at \(p.airport) (\(why.lowercased())).")) }
                else { reasons.append(String(localized: "Ground stop at \(p.airport).")) }
            case "Ground delay program":
                let m = Double(p.averageMinutes ?? 45)
                faaAdd = max(faaAdd, m)
                reasons.append(String(localized: "FAA ground delay program for \(p.airport): flights held about \(Int(m)) min on average."))
            case "Airport closure":
                faaAdd = max(faaAdd, 90); cancelRisk += 0.2
                if let why = p.reason { reasons.append(String(localized: "\(p.airport) is closed: \(why.lowercased()).")) }
                else { reasons.append(String(localized: "\(p.airport) is closed.")) }
            default:
                let m = Double(p.averageMinutes ?? 20)
                faaAdd = max(faaAdd, m * 0.8)
                reasons.append(String(localized: "\(p.kindLabel) at \(p.airport)."))
            }
        }

        // 3. Weather at either end.
        var wxAdd = 0.0
        for (w, code) in [(x.departureWeather, f.departure.airport.code), (x.arrivalWeather, f.arrival.airport.code)] {
            guard let w, w.severity > 0 else { continue }
            wxAdd = max(wxAdd, w.severity * 45)
            cancelRisk += w.severity * 0.05
            reasons.append(String(localized: "\(code) weather: \(w.concerns.joined(separator: ", ").lowercased())."))
        }

        // 3b. The airports' official forecasts (TAF) around your departure and landing, when those are more than
        // 90 minutes away (closer in, the current weather above already says it).
        let ends: [(AirportWeather?, AirportRef, Date)] = [(x.departureWeather, f.departure.airport, f.departure.best),
                                                           (x.arrivalWeather, f.arrival.airport, FlightClock.landing(f))]
        for (w, airport, moment) in ends where moment.timeIntervalSince(now) > 90 * 60 {
            guard let raw = w?.taf, let fc = WeatherOutlook.parse(raw, reference: now),
                  let a = WeatherOutlook.around(fc, moment), a.impact >= .moderate else { continue }
            wxAdd = max(wxAdd, WeatherOutlook.expectedDelayMinutes(a))
            if a.impact == .severe && a.likelihood == .expected { cancelRisk += 0.03 }
            reasons.append(String(localized: "\(airport.code) forecast around \(Fmt.time(moment, tz: airport.timeZone)): \(a.phrase.lowercased())."))
        }

        // 4. How the airport is running right now.
        var airportAdd = 0.0
        if let s = x.departureStats, let med = s.departureMedianMin, med >= 10 {
            airportAdd = Double(med) * 0.5
            reasons.append(String(localized: "Departures at \(f.departure.airport.code) are running a median \(med) min late."))
            if let c = s.cancelledDepartures, let t = s.totalDepartures, t > 0 { cancelRisk += Double(c) / Double(t) }
        }

        // 5. This flight's own track record.
        var historyAdd = 0.0
        let past = x.history.map { Double(max(0, $0.departure.delayMinutes)) }.sorted()
        if past.count >= 3 {
            let median = past[past.count / 2]
            let late = past.filter { $0 >= 15 }.count
            if median >= 10 { historyAdd = median * 0.3 }
            reasons.append(String(localized: "Recent record: late on \(late) of the last \(past.count) days (median \(Int(median)) min)."))
        }

        let extras = faaAdd + wxAdd + airportAdd + historyAdd
        let expected = base + extras * (base > 0 ? 0.5 : 0.7)
        let hoursOut = max(0, f.departure.scheduled.timeIntervalSince(now) / 3600)
        let sd = 8 + 0.35 * expected + min(25, hoursOut * 1.5)

        func cdf(_ z: Double) -> Double { 0.5 * (1 + erf(z / sqrt(2))) }
        let p15 = cdf((15 - expected) / sd), p30 = cdf((30 - expected) / sd), p60 = cdf((60 - expected) / sd)
        cancelRisk = min(0.5, cancelRisk)
        var buckets = [p15, p30 - p15, p60 - p30, 1 - p60].map { $0 * (1 - cancelRisk) }
        buckets.append(cancelRisk)
        let total = buckets.reduce(0, +)
        buckets = buckets.map { $0 / total }

        if reasons.isEmpty { reasons.append(String(localized: "No warning signs: the inbound aircraft, airports and weather all look normal.")) }
        let confidence: DelayForecast.Confidence = x.inbound != nil && hoursOut < 4 ? .high : (x.inbound != nil || !x.faa.isEmpty || x.departureStats != nil ? .medium : .low)
        return DelayForecast(expectedMinutes: Int(expected.rounded()), buckets: buckets, reasons: reasons, confidence: confidence, computedAt: now)
    }
}

// MARK: - Connections

struct ConnectionPlan: Identifiable {
    struct Step: Identifiable {
        var id = UUID(); var title: String; var minutes: Int; var icon: String
        /// The step that gets from the arrival gate to the departure gate, which `GateWalk` can time more exactly.
        var isGateWalk = false
    }
    enum Rating: String {
        case relaxed = "Relaxed", normal = "Normal", tight = "Tight", risky = "Risky"

        var label: String {
            switch self {
            case .relaxed: return String(localized: "Relaxed")
            case .normal: return String(localized: "Normal")
            case .tight: return String(localized: "Tight")
            case .risky: return String(localized: "Risky")
            }
        }

        /// "Tight connection": the rating as a phrase, so languages can order noun and adjective themselves.
        var connectionLabel: String {
            switch self {
            case .relaxed: return String(localized: "Relaxed connection")
            case .normal: return String(localized: "Normal connection")
            case .tight: return String(localized: "Tight connection")
            case .risky: return String(localized: "Risky connection")
            }
        }
    }

    var id: UUID { next.id }
    var first: Flight
    var next: Flight
    var layoverMinutes: Int
    var minimumConnection: Int
    var steps: [Step]
    var neededMinutes: Int
    var marginMinutes: Int
    var rating: Rating
    var differentAirport: Bool
    /// Set when the walking step was timed from the gates' map positions.
    var gateWalk: GateWalk.Estimate? = nil
}

enum ConnectionAnalyzer {
    static func plans(for flights: [Flight], citizenship: String) -> [ConnectionPlan] {
        let mine = flights.filter { !$0.isFriend && $0.phase != .cancelled }.sorted { $0.departure.scheduled < $1.departure.scheduled }
        var out: [ConnectionPlan] = []
        var used = Set<UUID>()
        // The next flight out of the airport (or city) you land in, within a day. Other trips can sit in between
        // in the list, so this looks past the neighbouring flight instead of only pairing neighbours.
        for (i, a) in mine.enumerated() {
            let b = mine[(i + 1)...].first { b in
                guard !used.contains(b.id) else { return false }
                let gap = b.departure.best.timeIntervalSince(a.arrival.best)
                let sameCity = a.arrival.airport.city == b.departure.airport.city && !a.arrival.airport.city.isEmpty
                return gap > -3600 && gap < 24 * 3600 && (a.arrival.airport.code == b.departure.airport.code || sameCity)
            }
            guard let b else { continue }
            used.insert(b.id)
            out.append(plan(a, b, citizenship: citizenship))
        }
        return out
    }

    static func rate(layover: Int, minimum: Int, margin: Int) -> ConnectionPlan.Rating {
        layover < minimum || margin < 0 ? .risky : (margin < 15 ? .tight : (margin < 45 ? .normal : .relaxed))
    }

    static func plan(_ a: Flight, _ b: Flight, citizenship: String) -> ConnectionPlan {
        let hub = a.arrival.airport
        let arrivingIntl = a.departure.airport.country != hub.country
        let leavingIntl = b.arrival.airport.country != hub.country
        let citizen = !citizenship.isEmpty && citizenship.caseInsensitiveCompare(hub.country) == .orderedSame
        let differentAirport = a.arrival.airport.code != b.departure.airport.code
        var steps: [ConnectionPlan.Step] = []
        steps.append(.init(title: String(localized: "Leave the aircraft"), minutes: a.aircraft?.isWidebody == true ? 15 : 10, icon: "figure.walk.departure"))
        let usStyle = ["United States", "Canada"].contains(hub.country)
        if arrivingIntl && (usStyle || !leavingIntl) {
            steps.append(.init(title: citizen ? String(localized: "Passport control (citizen lanes / e-gates)") : String(localized: "Passport control"), minutes: citizen ? 12 : 30, icon: "person.text.rectangle"))
            if usStyle {
                steps.append(.init(title: String(localized: "Collect bags, customs, and recheck"), minutes: 25, icon: "suitcase.rolling"))
            } else {
                steps.append(.init(title: String(localized: "Customs"), minutes: 5, icon: "checkmark.shield"))
            }
            steps.append(.init(title: String(localized: "Transfer security screening"), minutes: 15, icon: "lock.shield"))
        } else if arrivingIntl && leavingIntl {
            steps.append(.init(title: String(localized: "Transfer security screening"), minutes: hub.country == "United Kingdom" ? 20 : 12, icon: "lock.shield"))
        }
        if differentAirport {
            let km = GeoMath.distanceKm(a.arrival.airport.coordinate, b.departure.airport.coordinate)
            steps.append(.init(title: String(localized: "Travel to \(b.departure.airport.code) (\(Fmt.distance(km, miles: SharedStore.usesMiles))) and check in again"), minutes: Int(km * 2.2) + 60, icon: "car"))
        } else if let t1 = a.arrival.terminal, let t2 = b.departure.terminal, t1 != t2 {
            steps.append(.init(title: String(localized: "Change from Terminal \(t1) to Terminal \(t2)"), minutes: 20, icon: "tram", isGateWalk: true))
        } else {
            steps.append(.init(title: String(localized: "Walk to gate \(b.departure.gate ?? "")"), minutes: 10, icon: "figure.walk", isGateWalk: true))
        }
        steps.append(.init(title: String(localized: "Boarding closes"), minutes: 15, icon: "door.left.hand.closed"))

        let layover = Int(b.departure.best.timeIntervalSince(a.arrival.best) / 60)
        let needed = steps.reduce(0) { $0 + $1.minutes }
        let mct = AirportDatabase.shared.minimumConnection(at: hub, international: arrivingIntl || leavingIntl)
        let margin = layover - needed
        let rating = rate(layover: layover, minimum: mct, margin: margin)
        return ConnectionPlan(first: a, next: b, layoverMinutes: layover, minimumConnection: mct, steps: steps, neededMinutes: needed,
                              marginMinutes: margin, rating: rating, differentAirport: differentAirport)
    }
}

// MARK: - Gate prediction from history

enum GatePredictor {
    /// The gate this flight used most often recently, e.g. ("B38", 4, 6).
    static func likelyGate(_ f: Flight, history: [Flight]) -> (gate: String, count: Int, of: Int)? {
        let gates = history.filter { $0.departure.airport.code == f.departure.airport.code }.compactMap { $0.departure.gate }
        guard gates.count >= 2 else { return nil }
        let counts = Dictionary(grouping: gates, by: { $0 }).mapValues(\.count)
        guard let best = counts.max(by: { $0.value < $1.value }), best.value >= 2 else { return nil }
        return (best.key, best.value, gates.count)
    }
}
