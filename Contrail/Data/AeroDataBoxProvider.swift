import Foundation

/// Live flight data from AeroDataBox (via RapidAPI). Bring your own key: https://rapidapi.com/aedbx-aedbx/api/aerodatabox
/// Gives schedules, revised times, gates, terminals, baggage belts, aircraft, positions and airport delays.
struct AeroDataBoxProvider: FlightDataProvider {
    let apiKey: String
    var displayName: String { "AeroDataBox" }
    var isDemo: Bool { false }

    private let host = "aerodatabox.p.rapidapi.com"
    private var headers: [String: String] { ["X-RapidAPI-Key": apiKey, "X-RapidAPI-Host": host] }

    private func url(_ path: String, _ query: [String: String] = [:]) -> URL {
        var c = URLComponents()
        c.scheme = "https"
        c.host = host
        c.path = path
        if !query.isEmpty { c.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }.sorted { $0.name < $1.name } }
        return c.url!
    }

    private static func dayString(_ d: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", d.year ?? 2000, d.month ?? 1, d.day ?? 1)
    }

    // MARK: Flights

    func flights(number: String, day: DateComponents) async throws -> [Flight] {
        let path = "/flights/number/\(FlightNumber.compact(number))/\(Self.dayString(day))"
        let json = try await HTTP.json(url(path, ["withAircraftImage": "true", "withLocation": "true", "dateLocalRole": "Departure"]), headers: headers)
        let items = (json as? [JSONDict]) ?? ((json as? JSONDict).map { [$0] } ?? [])
        let flights = items.compactMap(Self.parseFlight)
        if flights.isEmpty { throw NetError.notFound }
        return flights
    }

    func refresh(_ flight: Flight) async throws -> Flight {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = flight.departure.airport.timeZone
        let day = cal.dateComponents([.year, .month, .day], from: flight.departure.scheduled)
        let candidates = try await flights(number: flight.number, day: day)
        guard let match = candidates.min(by: {
            score($0, flight) < score($1, flight)
        }) else { throw NetError.notFound }
        return match
    }

    private func score(_ a: Flight, _ b: Flight) -> Double {
        var s = abs(a.departure.scheduled.timeIntervalSince(b.departure.scheduled))
        if a.departure.airport.code != b.departure.airport.code { s += 1e7 }
        return s
    }

    func inbound(for flight: Flight) async throws -> InboundLeg? {
        guard let reg = flight.aircraft?.registration, !reg.isEmpty else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = flight.departure.airport.timeZone
        var legs: [Flight] = []
        for offset in [0, -1] {
            guard let d = cal.date(byAdding: .day, value: offset, to: flight.departure.scheduled) else { continue }
            let day = cal.dateComponents([.year, .month, .day], from: d)
            let path = "/flights/reg/\(reg.replacingOccurrences(of: " ", with: ""))/\(Self.dayString(day))"
            if let json = try? await HTTP.json(url(path, ["withAircraftImage": "false", "withLocation": "true"]), headers: headers) {
                legs += ((json as? [JSONDict]) ?? []).compactMap(Self.parseFlight)
            }
            if legs.contains(where: { isInbound($0, to: flight) }) { break }
        }
        guard let prev = legs.filter({ isInbound($0, to: flight) }).max(by: { $0.arrival.scheduled < $1.arrival.scheduled }) else { return nil }
        return InboundLeg(number: prev.number, from: prev.departure.airport, departure: prev.departure.best,
                          departureScheduled: prev.departure.scheduled, arrival: prev.arrival.best,
                          arrivalScheduled: prev.arrival.scheduled, phase: prev.phase, position: prev.position)
    }

    private func isInbound(_ leg: Flight, to f: Flight) -> Bool {
        leg.arrival.airport.code == f.departure.airport.code
            && leg.arrival.scheduled < f.departure.scheduled
            && f.departure.scheduled.timeIntervalSince(leg.arrival.scheduled) < 20 * 3600
            && FlightNumber.compact(leg.number) != FlightNumber.compact(f.number)
    }

    // MARK: Aircraft

    func aircraft(registration: String) async throws -> AircraftInfo? {
        let path = "/aircrafts/reg/\(registration.replacingOccurrences(of: " ", with: ""))"
        guard let j = try await HTTP.json(url(path, ["withImage": "true"]), headers: headers) as? JSONDict else { return nil }
        var a = AircraftInfo()
        a.registration = j.str("reg")
        a.icao24 = j.str("hexIcao")?.lowercased()
        a.model = j.str("typeName") ?? j.str("model")
        a.typeCode = j.str("modelCode") ?? j.str("icaoCode")
        a.ageYears = j.num("ageYears")
        a.firstFlight = DateParse.parse(j.str("firstFlightDate").map { $0 + "T00:00:00Z" })
        a.deliveryDate = DateParse.parse(j.str("deliveryDate").map { $0 + "T00:00:00Z" })
        a.seats = j.num("numSeats").map { Int($0) }
        if let n = j.num("numEngines"), let t = j.str("engineType") { a.engines = "\(Int(n)) × \(t.lowercased())" }
        a.operatorName = j.str("airlineName")
        if let img = j.dict("image") {
            a.photoURL = img.str("url").flatMap(URL.init(string:))
            a.photoCredit = img.str("author")
        }
        return a
    }

    // MARK: Airports

    func airportDelays(_ airport: AirportRef) async throws -> AirportDelayStats? {
        guard !airport.icao.isEmpty else { return nil }
        let json = try await HTTP.json(url("/airports/icao/\(airport.icao)/delays"), headers: headers)
        let j: JSONDict? = (json as? JSONDict) ?? (json as? [JSONDict])?.last
        guard let j else { return nil }
        let dep = j.dict("departuresDelayInformation"), arr = j.dict("arrivalsDelayInformation")
        return AirportDelayStats(
            departureMedianMin: dep?.str("medianDelay").flatMap(DateParse.parseHHMMSS),
            arrivalMedianMin: arr?.str("medianDelay").flatMap(DateParse.parseHHMMSS),
            departureIndex: dep?.num("delayIndex"), arrivalIndex: arr?.num("delayIndex"),
            cancelledDepartures: dep?.num("numCancelled").map { Int($0) }, totalDepartures: dep?.num("numTotal").map { Int($0) })
    }

    func board(_ airport: AirportRef, from: Date, hours: Int) async throws -> AirportBoard {
        let tz = airport.timeZone
        let to = from.addingTimeInterval(Double(min(hours, 12)) * 3600 - 60)
        let path = "/flights/airports/iata/\(airport.iata)/\(DateParse.localMinute(from, tz: tz))/\(DateParse.localMinute(to, tz: tz))"
        let q = ["withLeg": "false", "direction": "Both", "withCancelled": "true", "withCodeshared": "false",
                 "withCargo": "false", "withPrivate": "false", "withLocation": "false"]
        guard let j = try await HTTP.json(url(path, q), headers: headers) as? JSONDict else { return AirportBoard(departures: [], arrivals: []) }
        return AirportBoard(departures: j.arr("departures").compactMap(Self.parseBoardRow),
                            arrivals: j.arr("arrivals").compactMap(Self.parseBoardRow))
    }

    // MARK: Parsing

    static func time(_ e: JSONDict, _ key: String) -> Date? {
        if let d = e.dict(key) { return DateParse.parse(d.str("utc")) ?? DateParse.parse(d.str("local")) }
        return DateParse.parse(e.str(key + "Utc")) ?? DateParse.parse(e.str(key + "Local"))
    }

    static func airport(_ a: JSONDict?) -> AirportRef {
        guard let a else { return .unknown }
        return AirportDatabase.shared.resolve(iata: a.str("iata"), icao: a.str("icao"), name: a.str("name"),
                                              city: a.str("municipalityName") ?? a.str("shortName"), countryCode: a.str("countryCode"),
                                              lat: a.dict("location")?.num("lat"), lon: a.dict("location")?.num("lon"), tz: a.str("timeZone"))
    }

    static func phase(_ status: String?) -> FlightPhase {
        switch (status ?? "").lowercased() {
        case "expected", "delayed", "unknown", "": return .scheduled
        case "checkin": return .checkIn
        case "boarding": return .boarding
        case "gateclosed": return .gateClosed
        case "departed": return .taxiOut
        case "enroute", "approaching": return .enRoute
        case "arrived": return .arrived
        case "canceled", "cancelled", "canceleduncertain": return .cancelled
        case "diverted": return .diverted
        default: return .scheduled
        }
    }

    static func parseFlight(_ j: JSONDict) -> Flight? {
        guard let d = j.dict("departure"), let a = j.dict("arrival") else { return nil }
        let depAirport = airport(d.dict("airport")), arrAirport = airport(a.dict("airport"))
        guard let depSched = time(d, "scheduledTime") ?? time(d, "revisedTime") else { return nil }
        let km = j.dict("greatCircleDistance")?.num("km") ?? GeoMath.distanceKm(depAirport.coordinate, arrAirport.coordinate)
        let arrSched = time(a, "scheduledTime") ?? depSched.addingTimeInterval(Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60)
        let ph = phase(j.str("status"))

        func endpoint(_ e: JSONDict, _ ap: AirportRef, _ sched: Date, departed: Bool) -> FlightEndpoint {
            let revised = time(e, "revisedTime") ?? time(e, "predictedTime")
            return FlightEndpoint(airport: ap, scheduled: sched, revised: revised, actual: departed ? revised : nil,
                                  runway: time(e, "runwayTime"), terminal: e.str("terminal"), gate: e.str("gate"),
                                  baggageBelt: e.str("baggageBelt"), checkInDesk: e.str("checkInDesk"), runwayName: e.str("runway"))
        }

        var f = Flight(number: FlightNumber.display(j.str("number") ?? "??"),
                       airlineName: j.dict("airline")?.str("name") ?? "",
                       airlineIATA: j.dict("airline")?.str("iata") ?? FlightNumber.parse(j.str("number") ?? "")?.airline ?? "",
                       departure: endpoint(d, depAirport, depSched, departed: ph.hasDeparted),
                       arrival: endpoint(a, arrAirport, arrSched, departed: ph == .arrived))
        f.callsign = j.str("callSign")
        f.phase = ph
        f.phaseIsReported = true
        f.source = .live
        f.lastUpdated = .now
        if let ac = j.dict("aircraft") {
            var info = AircraftInfo()
            info.registration = ac.str("reg")
            info.icao24 = ac.str("modeS")?.lowercased()
            info.model = ac.str("model")
            if let img = ac.dict("image") {
                info.photoURL = img.str("url").flatMap(URL.init(string:))
                info.photoCredit = img.str("author")
            }
            f.aircraft = info
        }
        if let loc = j.dict("location"), let lat = loc.num("lat"), let lon = loc.num("lon") {
            f.position = LivePosition(lat: lat, lon: lon, altitudeFt: loc.dict("altitude")?.num("feet"),
                                      groundSpeedKt: loc.dict("groundSpeed")?.num("kt"), trackDeg: loc.dict("trueTrack")?.num("deg"),
                                      verticalRateFpm: nil, onGround: false,
                                      reportedAt: DateParse.parse(loc.str("reportedAtUtc")) ?? .now, source: "AeroDataBox")
        }
        return f
    }

    static func parseBoardRow(_ j: JSONDict) -> BoardRow? {
        guard let m = j.dict("movement"), let sched = time(m, "scheduledTime") else { return nil }
        return BoardRow(number: FlightNumber.display(j.str("number") ?? "??"), airline: j.dict("airline")?.str("name") ?? "",
                        other: airport(m.dict("airport")), scheduled: sched, revised: time(m, "revisedTime"),
                        status: j.str("status") ?? "", terminal: m.str("terminal"), gate: m.str("gate"),
                        aircraft: j.dict("aircraft")?.str("model"))
    }
}
