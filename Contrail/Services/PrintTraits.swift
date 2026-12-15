import Foundation

/// A badge a print earns from something that really happened on the flight. Nothing random, nothing bought.
/// `allCases` runs from the rarest to the most common: a print shows the first three it earned.
enum PrintTrait: String, CaseIterable, Hashable, Identifiable {
    case polar, dateLine, equator, sunrise, sunset, redEye, chasingSun, diverted, ultraLongHaul, newCountry, holding, early, longHaul, newAirport

    var id: String { rawValue }

    var title: String {
        switch self {
        case .polar: return String(localized: "Polar")
        case .dateLine: return String(localized: "Date line")
        case .equator: return String(localized: "Equator")
        case .sunrise: return String(localized: "Sunrise flight")
        case .sunset: return String(localized: "Sunset flight")
        case .redEye: return String(localized: "Red-eye")
        case .chasingSun: return String(localized: "Chasing the sun")
        case .diverted: return String(localized: "Diverted")
        case .ultraLongHaul: return String(localized: "Ultra long haul")
        case .newCountry: return String(localized: "New country")
        case .holding: return String(localized: "Holding pattern")
        case .early: return String(localized: "Ahead of schedule")
        case .longHaul: return String(localized: "Long haul")
        case .newAirport: return String(localized: "New airport")
        }
    }

    /// What earned it, in one sentence (VoiceOver and the print's detail).
    var explanation: String {
        switch self {
        case .polar: return String(localized: "Flew above the Arctic or Antarctic Circle.")
        case .dateLine: return String(localized: "Crossed the international date line.")
        case .equator: return String(localized: "Crossed the equator.")
        case .sunrise: return String(localized: "The sun rose during the flight.")
        case .sunset: return String(localized: "The sun set during the flight.")
        case .redEye: return String(localized: "Left late at night and flew more than 4 hours.")
        case .chasingSun: return String(localized: "Flew west with the sun at nearly the same height most of the way.")
        case .diverted: return String(localized: "Landed somewhere other than planned.")
        case .ultraLongHaul: return String(localized: "Over 12,000 km.")
        case .newCountry: return String(localized: "First time in this country in your Passport.")
        case .holding: return String(localized: "Left an hour or more late.")
        case .early: return String(localized: "Arrived 10 minutes or more early.")
        case .longHaul: return String(localized: "Over 6,000 km.")
        case .newAirport: return String(localized: "First time at this airport in your Passport.")
        }
    }

    var symbol: String {
        switch self {
        case .polar: return "snowflake"
        case .dateLine: return "calendar.badge.clock"
        case .equator: return "globe.americas"
        case .sunrise: return "sunrise"
        case .sunset: return "sunset"
        case .redEye: return "moon.zzz"
        case .chasingSun: return "sun.max"
        case .diverted: return "arrow.triangle.branch"
        case .ultraLongHaul: return "globe"
        case .newCountry: return "flag"
        case .holding: return "arrow.triangle.2.circlepath"
        case .early: return "hare"
        case .longHaul: return "airplane"
        case .newAirport: return "mappin.and.ellipse"
        }
    }
}

/// Decides which traits a flight earned. Pure, so each rule is unit-tested.
enum PrintTraits {
    static let maxShown = 3
    /// Sunrise and sunset: the sun's upper edge on the horizon, with refraction.
    static let horizon = -0.833
    static let longHaulKm = 6000.0
    static let ultraLongHaulKm = 12_000.0

    /// Every trait the flight earned, rarest first. `history` is the logbook (for "new airport" and "new country");
    /// leave it nil when it isn't known.
    static func evaluate(flight f: Flight, samples: [PrintSample], path: [Coord]? = nil, history: [Flight]? = nil) -> [PrintTrait] {
        let route = path ?? samples.map(\.coord)
        let km = ContrailPrint.length(of: route)
        var out: Set<PrintTrait> = []
        if isPolar(samples) { out.insert(.polar) }
        if crossesDateLine(route) { out.insert(.dateLine) }
        if crossesEquator(route) { out.insert(.equator) }
        if sunRises(samples) { out.insert(.sunrise) }
        if sunSets(samples) { out.insert(.sunset) }
        if isRedEye(f) { out.insert(.redEye) }
        if isChasingSun(route, samples: samples) { out.insert(.chasingSun) }
        if f.phase == .diverted && f.divertedTo != nil { out.insert(.diverted) }
        if km > ultraLongHaulKm { out.insert(.ultraLongHaul) } else if km > longHaulKm { out.insert(.longHaul) }
        if f.arrival.delayMinutes <= -10 { out.insert(.early) }
        if f.departure.delayMinutes >= 60 { out.insert(.holding) }
        if let history {
            let n = novelty(f, history: history)
            if n.airport { out.insert(.newAirport) }
            if n.country { out.insert(.newCountry) }
        }
        return PrintTrait.allCases.filter(out.contains)
    }

    // MARK: Rules

    static func sunRises(_ s: [PrintSample]) -> Bool {
        zip(s, s.dropFirst()).contains { $0.sunElevation < horizon && $1.sunElevation >= horizon }
    }

    static func sunSets(_ s: [PrintSample]) -> Bool {
        zip(s, s.dropFirst()).contains { $0.sunElevation > horizon && $1.sunElevation <= horizon }
    }

    /// Left between 21:00 and 03:00 local time and spent more than 4 hours in the air.
    static func isRedEye(_ f: Flight) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        let hour = cal.component(.hour, from: f.departure.best)
        let airborne = FlightClock.landing(f).timeIntervalSince(FlightClock.takeoff(f))
        return (hour >= 21 || hour < 3) && airborne > 4 * 3600
    }

    /// Westbound with the sun up (or just setting) at takeoff, and staying within 10° of that height for more than 60% of the flight.
    static func isChasingSun(_ route: [Coord], samples s: [PrintSample]) -> Bool {
        guard let a = route.first, let b = route.last, let e0 = s.first?.sunElevation, e0 > -6, !s.isEmpty else { return false }
        let dLon = (b.lon - a.lon + 540).truncatingRemainder(dividingBy: 360) - 180
        guard dLon < 0 else { return false }
        let steady = s.filter { abs($0.sunElevation - e0) <= 10 }.count
        return Double(steady) / Double(s.count) > 0.6
    }

    /// Longitude jumps across ±180° between two neighbouring points.
    static func crossesDateLine(_ path: [Coord]) -> Bool {
        zip(path, path.dropFirst()).contains { abs($1.lon - $0.lon) > 180 }
    }

    static func crossesEquator(_ path: [Coord]) -> Bool {
        zip(path, path.dropFirst()).contains { ($0.lat > 0 && $1.lat <= 0) || ($0.lat < 0 && $1.lat >= 0) }
    }

    /// Any sample above 66.5° north or south.
    static func isPolar(_ s: [PrintSample]) -> Bool {
        s.contains { abs($0.coord.lat) > 66.5 }
    }

    /// First time at either airport, or in either country, among your earlier flights.
    static func novelty(_ f: Flight, history: [Flight]) -> (airport: Bool, country: Bool) {
        let earlier = history.filter { o in
            !o.isFriend && o.phase != .cancelled && o.id != f.id && o.departure.scheduled < f.departure.scheduled
        }
        let end = (f.phase == .diverted ? f.divertedTo : nil) ?? f.arrival.airport
        let mine = [f.departure.airport, end]
        let seenCodes = Set(earlier.flatMap { [$0.departure.airport.code, (($0.phase == .diverted ? $0.divertedTo : nil) ?? $0.arrival.airport).code] })
        let seenCountries = Set(earlier.flatMap { [$0.departure.airport.country, $0.arrival.airport.country] })
        let airport = mine.contains { !seenCodes.contains($0.code) }
        let country = mine.contains { !$0.country.isEmpty && !seenCountries.contains($0.country) }
        return (airport, country)
    }
}
