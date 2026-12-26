import Foundation

/// Simulated data so every screen works without an API key. Flights follow the real clock.
/// Everything it makes is marked "Demo" in the interface.
struct DemoProvider: FlightDataProvider {
    var displayName: String { "Demo data" }
    var isDemo: Bool { true }

    private static let routes: [(String, String)] = [
        ("SFO", "ORD"), ("JFK", "LHR"), ("LHR", "JFK"), ("DXB", "BOM"), ("SIN", "SYD"), ("BLR", "DEL"), ("DEL", "DXB"),
        ("CDG", "FRA"), ("LAX", "HND"), ("SEA", "SFO"), ("ORD", "FRA"), ("BOS", "MIA"), ("AMS", "BCN"), ("ICN", "SIN"),
        ("YYZ", "YVR"), ("DOH", "LHR"), ("HKG", "NRT"), ("MAD", "MEX"), ("ATL", "DFW"), ("BOM", "BLR")
    ]

    private static func hash(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }

    private static let db = AirportDatabase.shared

    static func make(number: String, airlineName: String, from: String, to: String, departLocal day: DateComponents,
                     hour: Int, minute: Int, delay: Int, seed: UInt64) -> Flight? {
        guard let a = db.airport(from), let b = db.airport(to) else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = a.timeZone
        var comps = day
        comps.hour = hour; comps.minute = minute
        guard let dep = cal.date(from: comps) else { return nil }
        return make(number: number, airlineName: airlineName, from: a, to: b, departure: dep, delay: delay, seed: seed)
    }

    static func make(number: String, airlineName: String, from a: AirportRef, to b: AirportRef, departure dep: Date, delay: Int, seed: UInt64) -> Flight {
        let km = GeoMath.distanceKm(a.coordinate, b.coordinate)
        let block = Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60
        let wide = km > 4500
        let gateLetter = ["A", "B", "C", "D", "E", "F", "G"][Int(seed % 7)]
        var depEnd = FlightEndpoint(airport: a, scheduled: dep, revised: delay > 0 ? dep.addingTimeInterval(Double(delay) * 60) : nil,
                                    terminal: "\(1 + Int(seed % 3))", gate: "\(gateLetter)\(2 + Int(seed % 40))")
        var arrEnd = FlightEndpoint(airport: b, scheduled: dep.addingTimeInterval(block),
                                    revised: dep.addingTimeInterval(block + Double(max(0, delay - 8)) * 60),
                                    terminal: "\(1 + Int((seed >> 3) % 4))", gate: "\(["B", "C", "D", "M", "Z"][Int((seed >> 5) % 5)])\(3 + Int((seed >> 7) % 50))",
                                    baggageBelt: "\(1 + Int((seed >> 9) % 14))")
        let now = Date()
        if now > depEnd.best { depEnd.actual = depEnd.best; depEnd.runway = depEnd.best.addingTimeInterval(14 * 60) }
        if now > arrEnd.best { arrEnd.actual = arrEnd.best; arrEnd.runway = arrEnd.best.addingTimeInterval(-7 * 60) }
        let airline = FlightNumber.parse(number)?.airline ?? "CT"
        var f = Flight(number: FlightNumber.display(number), airlineName: airlineName, airlineIATA: airline, departure: depEnd, arrival: arrEnd)
        f.source = .demo
        f.lastUpdated = now
        let regNum = 100 + Int(seed % 899)
        f.aircraft = AircraftInfo(registration: "N\(regNum)\(["CT", "DM", "QX"][Int(seed % 3)])", icao24: nil,
                                  model: wide ? ["Boeing 787-9", "Airbus A350-900", "Boeing 777-300ER"][Int(seed % 3)] : ["Airbus A321neo", "Boeing 737 MAX 8", "Airbus A320neo"][Int(seed % 3)],
                                  typeCode: wide ? ["B789", "A359", "B77W"][Int(seed % 3)] : ["A21N", "B38M", "A20N"][Int(seed % 3)], ageYears: Double(1 + seed % 18) + 0.4,
                                  firstFlight: Calendar.current.date(byAdding: .year, value: -Int(2 + seed % 18), to: now),
                                  deliveryDate: nil, seats: wide ? 296 : 190, engines: "2 × jet", operatorName: airlineName, photoURL: nil, photoCredit: nil)
        f.callsign = "\(airline)\(f.flightNumberDigits)"
        Provenance.stampProvided(&f, source: "Demo", at: now)
        return f
    }

    func flights(number: String, day: DateComponents) async throws -> [Flight] {
        guard let p = FlightNumber.parse(number) else { throw NetError.notFound }
        let h = Self.hash(p.airline + p.number)
        // The delay changes from day to day, so the on-time record has something to show.
        let dh = Self.hash(p.airline + p.number + "\(day.year ?? 0)-\(day.month ?? 0)-\(day.day ?? 0)")
        let delay = dh % 3 == 0 ? Int(15 + dh % 50) : Int(dh % 9)
        // A sample trip's number keeps its route and clock time on other days.
        if let sample = Self.sampleFlights().first(where: { FlightNumber.compact($0.number) == p.airline + p.number }) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = sample.departure.airport.timeZone
            let hm = cal.dateComponents([.hour, .minute], from: sample.departure.scheduled)
            guard var f = Self.make(number: sample.number, airlineName: sample.airlineName, from: sample.departure.airport.code,
                                    to: sample.arrival.airport.code, departLocal: day, hour: hm.hour ?? 9, minute: hm.minute ?? 0,
                                    delay: delay, seed: h) else { throw NetError.notFound }
            if dh % 13 == 0 { f.phase = .cancelled; f.phaseIsReported = true }
            return [f]
        }
        let r = Self.routes[Int(h % UInt64(Self.routes.count))]
        guard let f = Self.make(number: "\(p.airline) \(p.number)", airlineName: "Demo Air", from: r.0, to: r.1, departLocal: day,
                                hour: 6 + Int(h % 16), minute: [0, 10, 25, 40, 55][Int(h % 5)], delay: delay, seed: h) else { throw NetError.notFound }
        return [f]
    }

    func refresh(_ flight: Flight) async throws -> Flight {
        // Keep demo flights as created; only move actual times forward with the clock.
        var f = flight
        let now = Date()
        guard f.phase != .cancelled else { f.lastUpdated = now; return f }
        if now > f.departure.best, f.departure.actual == nil { f.departure.actual = f.departure.best; f.departure.runway = f.departure.best.addingTimeInterval(14 * 60) }
        if now > f.arrival.best, f.arrival.actual == nil { f.arrival.actual = f.arrival.best; f.arrival.runway = f.arrival.best.addingTimeInterval(-7 * 60) }
        f.lastUpdated = now
        if f.source == .demo { Provenance.stampProvided(&f, source: "Demo", at: now) }
        return f
    }

    func inbound(for flight: Flight) async throws -> InboundLeg? {
        let h = Self.hash(flight.number + "in")
        let candidates = ["SEA", "DEN", "BOS", "CDG", "AMS", "BKK", "MUC", "DOH", "HYD", "MAA"]
        guard let from = Self.db.airport(candidates[Int(h % UInt64(candidates.count))]), from.code != flight.departure.airport.code else { return nil }
        let turn: Double = flight.aircraft?.isWidebody == true ? 110 : 70
        let arrSched = flight.departure.scheduled.addingTimeInterval(-turn * 60)
        let lateBy = Double(flight.departure.delayMinutes > 0 ? flight.departure.delayMinutes + 25 : Int(h % 20)) * 60
        let km = GeoMath.distanceKm(from.coordinate, flight.departure.airport.coordinate)
        let depSched = arrSched.addingTimeInterval(-Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60)
        var leg = InboundLeg(number: "\(flight.airlineIATA) \(1000 + Int(h % 8000))", from: from,
                             departure: depSched.addingTimeInterval(lateBy), departureScheduled: depSched,
                             arrival: arrSched.addingTimeInterval(lateBy), arrivalScheduled: arrSched, phase: .scheduled, position: nil)
        // Two earlier flights that ran a little less late each time, so "the plane's day" has a story to tell.
        var earlier: [PlaneLeg] = []
        var to = from
        var nextDeparture = depSched
        var used: Set<String> = [from.code, flight.departure.airport.code]
        for k in 0..<2 {
            let first = Int((h >> UInt64(8 + k * 4)) % UInt64(candidates.count))
            guard let origin = (0..<candidates.count).map({ candidates[(first + $0) % candidates.count] })
                .filter({ !used.contains($0) }).lazy.compactMap({ Self.db.airport($0) }).first else { break }
            used.insert(origin.code)
            let legKm = GeoMath.distanceKm(origin.coordinate, to.coordinate)
            let arr = nextDeparture.addingTimeInterval(-turn * 60)
            let dep = arr.addingTimeInterval(-Double(GeoMath.typicalBlockMinutes(distanceKm: legKm)) * 60)
            let late = max(0, lateBy - Double(k + 1) * 12 * 60)
            earlier.insert(PlaneLeg(number: "\(flight.airlineIATA) \(1000 + Int((h >> UInt64(4 + k)) % 8000))", from: origin, to: to,
                                    departureScheduled: dep, departure: dep.addingTimeInterval(late),
                                    arrivalScheduled: arr, arrival: arr.addingTimeInterval(late),
                                    phase: arr.addingTimeInterval(late) < Date() ? .arrived : (dep.addingTimeInterval(late) < Date() ? .enRoute : .scheduled)), at: 0)
            to = origin
            nextDeparture = dep
        }
        leg.earlier = earlier
        return leg
    }

    func aircraft(registration: String) async throws -> AircraftInfo? { nil }

    func airportDelays(_ airport: AirportRef) async throws -> AirportDelayStats? {
        let h = Self.hash(airport.code + DateParse.localDay(.now, tz: .current))
        return AirportDelayStats(departureMedianMin: Int(h % 25), arrivalMedianMin: Int((h >> 4) % 20),
                                 departureIndex: Double(h % 30) / 10, arrivalIndex: Double((h >> 3) % 25) / 10,
                                 cancelledDepartures: Int(h % 4), totalDepartures: 180 + Int(h % 300))
    }

    func board(_ airport: AirportRef, from: Date, hours: Int) async throws -> AirportBoard {
        let others = ["LHR", "JFK", "DXB", "SIN", "FRA", "CDG", "ORD", "HND", "SYD", "BOM", "DEL", "AMS", "LAX"]
            .compactMap { Self.db.airport($0) }.filter { $0.code != airport.code }
        var deps: [BoardRow] = [], arrs: [BoardRow] = []
        // A few airlines, some flights running late and the odd cancellation, so "Board at a glance" has a story.
        let carriers = [("DM", "Demo Air"), ("DM", "Demo Air"), ("SK", "Skyline"), ("MN", "Monsoon Air")]
        let count = max(14, hours * 6)
        for i in 0..<count {
            let h = Self.hash(airport.code + "\(i)")
            let t = from.addingTimeInterval(Double(i) * Double(hours) * 3600 / Double(count))
            let late = h % 3 == 0 ? Double(15 + h % 50) * 60 : Double(h % 9) * 60
            let cancelled = h % 23 == 0
            let carrier = carriers[Int((h >> 5) % UInt64(carriers.count))]
            let row = BoardRow(number: "\(carrier.0) \(100 + Int(h % 900))", airline: carrier.1, other: others[Int(h % UInt64(others.count))],
                               scheduled: t, revised: late > 0 && !cancelled ? t.addingTimeInterval(late) : nil,
                               status: cancelled ? "Canceled" : (late >= 15 * 60 ? "Delayed" : "Expected"),
                               terminal: "\(1 + Int(h % 3))", gate: "\(["A", "B", "C"][Int(h % 3)])\(Int(h % 40))", aircraft: nil)
            if i % 2 == 0 { deps.append(row) } else { arrs.append(row) }
        }
        // Departures to where the sample trips go, so "Other nonstop flights" has something to show in demo mode.
        // The middle one is on the trip's own airline.
        var routes: [String: Flight] = [:]
        for f in Self.sampleFlights(now: from) where f.departure.airport.code == airport.code { routes[f.arrival.airport.code] = f }
        for code in routes.keys.sorted() {
            guard let trip = routes[code], let dest = Self.db.airport(code) else { continue }
            for (i, mins) in [95.0, 190, 330].enumerated() {
                let h = Self.hash(airport.code + code + "\(i)")
                let own = i == 1
                deps.append(BoardRow(number: own ? "\(AlternateFlights.airline(of: trip.number)) \(600 + Int(h % 300))" : "DM \(100 + Int(h % 900))",
                                     airline: own ? trip.airlineName : "Demo Air", other: dest,
                                     scheduled: from.addingTimeInterval(mins * 60), revised: nil, status: "Expected",
                                     terminal: "\(1 + Int(h % 3))", gate: "\(["A", "B", "C"][Int(h % 3)])\(Int(h % 40))", aircraft: nil))
            }
        }
        deps.sort { $0.scheduled < $1.scheduled }
        return AirportBoard(departures: deps, arrivals: arrs)
    }

    // MARK: Sample trips shown on first launch

    static func sampleFlights(now: Date = .now) -> [Flight] {
        let base = Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 300).rounded() * 300)
        let H = 3600.0, M = 60.0
        var out: [Flight] = []
        func add(_ number: String, _ airline: String, _ a: String, _ b: String, _ dep: Date, delay: Int = 0, seat: String? = nil) -> Flight? {
            guard let x = db.airport(a), let y = db.airport(b) else { return nil }
            var f = make(number: number, airlineName: airline, from: x, to: y, departure: dep, delay: delay, seed: hash(number))
            f.seat = seat
            f.cabin = "Economy"
            return f
        }
        // In the air right now.
        if var f = add("VL 12", "Vela Airlines", "LHR", "JFK", base.addingTimeInterval(-3 * H - 10 * M), delay: 18, seat: "31K") {
            f.events = [FlightEvent(date: f.departure.scheduled.addingTimeInterval(-2 * H), kind: .delay, message: "Departure moved 18 min later")]
            out.append(f)
        }
        // Boarding soon, with a tight connection after it.
        if var leg1 = add("HY 431", "Halcyon", "SFO", "ORD", base.addingTimeInterval(55 * M), delay: 25, seat: "14A") {
            leg1.events = [FlightEvent(date: base.addingTimeInterval(-40 * M), kind: .inboundLate, message: "Your aircraft is arriving 45 min late from Seattle")]
            out.append(leg1)
            if var leg2 = add("HY 88", "Halcyon", "ORD", "FRA", leg1.arrival.scheduled.addingTimeInterval(95 * M), seat: "22C") {
                leg2.departure.terminal = "5"; leg2.departure.gate = "M11"
                leg1.arrival.terminal = "1"; leg1.arrival.gate = "C18"
                out[out.count - 1] = leg1
                out.append(leg2)
            }
        }
        // Cancelled at short notice on a domestic Indian route (shows the Your rights card).
        if var f = add("CB 515", "Cobalt Air", "BLR", "DEL", base.addingTimeInterval(5 * H), seat: "12C") {
            f.phase = .cancelled
            f.phaseIsReported = true
            f.departure.revised = nil
            f.arrival.revised = nil
            f.events = [FlightEvent(date: base.addingTimeInterval(-20 * M), kind: .cancelled, message: "Flight cancelled by the airline")]
            out.append(f)
        }
        // Long delay inside Europe.
        if var f = add("HY 702", "Halcyon", "AMS", "BCN", base.addingTimeInterval(2 * H), delay: 205, seat: "8F") {
            f.events = [FlightEvent(date: base.addingTimeInterval(-30 * M), kind: .delay, message: "Departure moved 3 h 25 min later")]
            out.append(f)
        }
        // Landed a couple of hours ago.
        if let f = add("CB 907", "Cobalt Air", "SIN", "SYD", base.addingTimeInterval(-10 * H), seat: "41D") { out.append(f) }
        // Tomorrow.
        if let f = add("VL 3", "Vela Airlines", "JFK", "HND", base.addingTimeInterval(26 * H), seat: "54A") { out.append(f) }
        // History for Passport.
        let past: [(String, String, String, String, Double)] = [
            ("CT 211", "Keepsky Demo", "BLR", "DXB", -18), ("CT 4", "Keepsky Demo", "DXB", "LHR", -17.7), ("CT 77", "Keepsky Demo", "DEL", "BOM", -40),
            ("CT 610", "Keepsky Demo", "BOM", "SIN", -75), ("CT 19", "Keepsky Demo", "LHR", "SFO", -120), ("CT 905", "Keepsky Demo", "SFO", "HNL", -200),
            ("CT 300", "Keepsky Demo", "CDG", "FCO", -260), ("CT 52", "Keepsky Demo", "HKG", "NRT", -330)
        ]
        for p in past {
            if let f = add(p.0, p.1, p.2, p.3, base.addingTimeInterval(p.4 * 24 * H)) { out.append(f) }
        }
        return out
    }
}
