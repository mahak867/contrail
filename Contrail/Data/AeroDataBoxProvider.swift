import Foundation

/// Live flight data from AeroDataBox (via RapidAPI). Bring your own key: https://rapidapi.com/aedbx-aedbx/api/aerodatabox
/// Gives schedules, revised times, gates, terminals, baggage belts, aircraft, positions and airport delays.
struct AeroDataBoxProvider: FlightDataProvider {
    let apiKey: String
    var displayName: String { "AeroDataBox" }
    var isDemo: Bool { false }

    private let host = "aerodatabox.p.rapidapi.com"
    /// A flight looked up again within this many seconds (the detail view and a refresh-all, or a codeshare and its
    /// operating leg) is answered from memory instead of spending another request from the user's monthly quota.
    static let flightTTL: TimeInterval = 45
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
        let path = "/flights/number/\(FlightNumber.compact(number).urlCode)/\(Self.dayString(day))"
        let json = try await HTTP.json(url(path, ["withAircraftImage": "true", "withLocation": "true", "dateLocalRole": "Departure"]), headers: headers, ttl: Self.flightTTL)
        let items = (json as? [JSONDict]) ?? ((json as? JSONDict).map { [$0] } ?? [])
        let flights = items.compactMap(Self.parseFlight)
        if flights.isEmpty { throw NetError.notFound }
        return flights
    }

    func refresh(_ flight: Flight) async throws -> Flight {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = flight.departure.airport.timeZone
        let day = cal.dateComponents([.year, .month, .day], from: flight.departure.scheduled)
        // Track the operating flight when the number the user entered is a codeshare.
        let lookupNumber = flight.operatingNumber ?? flight.number
        let candidates: [Flight]
        do { candidates = try await flights(number: lookupNumber, day: day) }
        catch NetError.notFound where lookupNumber != flight.number { candidates = try await flights(number: flight.number, day: day) }
        guard let first = candidates.min(by: { score($0, flight) < score($1, flight) }) else { throw NetError.notFound }

        var data = first
        var operating: String?
        var verified: Bool?
        if FlightNumber.compact(first.number) != FlightNumber.compact(flight.number) {
            // We asked for the operating number directly.
            operating = first.number
            verified = true
        } else if first.isCodeshared == true {
            if let op = first.operatingNumber, FlightNumber.compact(op) != FlightNumber.compact(first.number),
               let legs = try? await flights(number: op, day: day), let leg = legs.min(by: { score($0, flight) < score($1, flight) }) {
                data = leg
                operating = leg.number
                verified = true
            } else {
                operating = first.operatingNumber
                verified = false
            }
        } else if first.isCodeshared == false {
            verified = true
        }
        let marketing = Set((flight.marketingNumbers ?? []) + (first.marketingNumbers ?? []) + (data.marketingNumbers ?? []))
        var m = data
        m.number = flight.number
        m.operatingNumber = operating.map(FlightNumber.display)
        m.isCodeshared = operating != nil ? true : first.isCodeshared
        m.operatingVerified = verified
        let others = marketing.subtracting([flight.number, operating ?? ""]).sorted()
        m.marketingNumbers = others.isEmpty ? nil : others
        return m
    }

    /// Prefers the same origin and destination, then the closest scheduled time. This picks the right leg of a multi-leg number.
    private func score(_ a: Flight, _ b: Flight) -> Double {
        var s = abs(a.departure.scheduled.timeIntervalSince(b.departure.scheduled))
        if a.departure.airport.code != b.departure.airport.code { s += 1e8 }
        if a.arrival.airport.code != b.arrival.airport.code && a.arrival.airport.code != b.divertedTo?.code { s += 1e6 }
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
            let path = "/flights/reg/\(reg.urlCode)/\(Self.dayString(day))"
            if let json = try? await HTTP.json(url(path, ["withAircraftImage": "false", "withLocation": "true"]), headers: headers, ttl: 300) {
                legs += ((json as? [JSONDict]) ?? []).compactMap(Self.parseFlight)
            }
            if legs.contains(where: { isInbound($0, to: flight) }) { break }
        }
        guard let prev = legs.filter({ isInbound($0, to: flight) }).max(by: { $0.arrival.scheduled < $1.arrival.scheduled }) else { return nil }
        var leg = InboundLeg(number: prev.number, from: prev.departure.airport, departure: prev.departure.best,
                             departureScheduled: prev.departure.scheduled, arrival: prev.arrival.best,
                             arrivalScheduled: prev.arrival.scheduled, phase: prev.phase, position: prev.position)
        // The plane's earlier flights come with the same lookup, so they cost nothing extra.
        leg.earlier = PlaneDay.earlierLegs(legs, before: prev)
        return leg
    }

    private func isInbound(_ leg: Flight, to f: Flight) -> Bool {
        leg.arrival.airport.code == f.departure.airport.code
            && leg.arrival.scheduled < f.departure.scheduled
            && f.departure.scheduled.timeIntervalSince(leg.arrival.scheduled) < 20 * 3600
            && FlightNumber.compact(leg.number) != FlightNumber.compact(f.number)
    }

    // MARK: Aircraft

    func aircraft(registration: String) async throws -> AircraftInfo? {
        let path = "/aircrafts/reg/\(registration.urlCode)"
        guard let j = try await HTTP.json(url(path, ["withImage": "true"]), headers: headers, ttl: 24 * 3600) as? JSONDict else { return nil }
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
        let icao = airport.icao.urlCode
        guard !icao.isEmpty else { return nil }
        let json = try await HTTP.json(url("/airports/icao/\(icao)/delays"), headers: headers, ttl: 600)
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
        let path = "/flights/airports/iata/\(airport.iata.urlCode)/\(DateParse.localMinute(from, tz: tz))/\(DateParse.localMinute(to, tz: tz))"
        let q = ["withLeg": "false", "direction": "Both", "withCancelled": "true", "withCodeshared": "false",
                 "withCargo": "false", "withPrivate": "false", "withLocation": "false"]
        guard let j = try await HTTP.json(url(path, q), headers: headers, ttl: 60) as? JSONDict else { return AirportBoard(departures: [], arrivals: []) }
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
            // Only a time in the past can be an actual; an estimate for later is never labelled actual.
            let actual = departed ? revised.flatMap { $0 <= Date().addingTimeInterval(120) ? $0 : nil } : nil
            return FlightEndpoint(airport: ap, scheduled: sched, revised: revised, actual: actual,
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
        parseCodeshare(j, into: &f)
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
        Provenance.stampProvided(&f, source: "AeroDataBox", at: .now)
        return f
    }

    /// Reads the codeshare status and, where the API exposes them, the operating and marketing numbers.
    static func parseCodeshare(_ j: JSONDict, into f: inout Flight) {
        switch (j.str("codeshareStatus") ?? "").lowercased() {
        case "iscodeshared": f.isCodeshared = true
        case "isoperator": f.isCodeshared = false
        default: break
        }
        func number(_ d: JSONDict) -> String? {
            guard let raw = d.str("flightNumber") ?? d.str("number") else { return nil }
            if raw.contains(where: \.isLetter) { return FlightNumber.display(raw) }
            guard let iata = d.dict("airline")?.str("iata") ?? d.str("airlineIata") ?? d.str("iata") else { return nil }
            return FlightNumber.display(iata + raw)
        }
        let own = FlightNumber.compact(f.number)
        for key in ["operatingFlight", "operatedBy", "operator", "codeshareOperator"] {
            if let d = j.dict(key), let n = number(d), FlightNumber.compact(n) != own { f.operatingNumber = n; break }
            if let s = j[key] as? String, FlightNumber.parse(s) != nil, FlightNumber.compact(s) != own { f.operatingNumber = FlightNumber.display(s); break }
        }
        var marketing: [String] = []
        for key in ["codeshared", "codeshares", "marketingFlights"] {
            if let list = j[key] as? [JSONDict] { marketing += list.compactMap(number) }
            else if let d = j.dict(key), let n = number(d) { marketing.append(n) }
        }
        marketing = marketing.filter { FlightNumber.compact($0) != own && $0 != f.operatingNumber }
        if !marketing.isEmpty { f.marketingNumbers = Array(Set(marketing)).sorted() }
    }

    static func parseBoardRow(_ j: JSONDict) -> BoardRow? {
        guard let m = j.dict("movement"), let sched = time(m, "scheduledTime") else { return nil }
        return BoardRow(number: FlightNumber.display(j.str("number") ?? "??"), airline: j.dict("airline")?.str("name") ?? "",
                        other: airport(m.dict("airport")), scheduled: sched, revised: time(m, "revisedTime"),
                        status: j.str("status") ?? "", terminal: m.str("terminal"), gate: m.str("gate"),
                        aircraft: j.dict("aircraft")?.str("model"))
    }
}
