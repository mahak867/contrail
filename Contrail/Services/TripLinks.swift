import Foundation

/// Links that hand a trip off to other apps: rides to and from the airport, chat apps, check-in and DigiYatra.
/// Pure, so it is easy to test. Nothing here opens a link; the views do, and only when you tap.
enum TripLinks {
    enum RideService: String, CaseIterable, Identifiable {
        case uber, ola, rapido
        var id: String { rawValue }
        var name: String {
            switch self {
            case .uber: return "Uber"
            case .ola: return "Ola"
            case .rapido: return "Rapido"
            }
        }
    }

    /// A ride either to the departure airport (before you fly) or from the arrival airport (after you land).
    struct Ride: Equatable {
        var service: RideService
        var url: URL
        /// True when the ride ends at the airport; false when it starts there.
        var toAirport: Bool
    }

    /// Which ride apps make sense at this airport. Ola and Rapido only run in India.
    static func services(at airport: AirportRef) -> [RideService] {
        isIndia(airport) ? [.uber, .ola, .rapido] : [.uber]
    }

    static func isIndia(_ a: AirportRef) -> Bool {
        let c = a.country.lowercased()
        return c == "india" || c == "in"
    }

    /// Rides that fit the flight right now: to the departure airport until it leaves, from the arrival airport after.
    static func rides(for f: Flight, departed: Bool) -> [Ride] {
        let airport = departed ? f.arrival.airport : f.departure.airport
        guard airport.lat != 0 || airport.lon != 0 else { return [] }
        return services(at: airport).compactMap { s in
            ride(s, airport: airport, toAirport: !departed).map { Ride(service: s, url: $0, toAirport: !departed) }
        }
    }

    /// The link for one ride app. The pickup is your current location when going to the airport.
    static func ride(_ s: RideService, airport a: AirportRef, toAirport: Bool) -> URL? {
        let lat = coord(a.lat), lon = coord(a.lon)
        switch s {
        case .uber:
            var c = URLComponents(string: "https://m.uber.com/ul/")!
            if toAirport {
                c.queryItems = [.init(name: "action", value: "setPickup"), .init(name: "pickup", value: "my_location"),
                                .init(name: "dropoff[latitude]", value: lat), .init(name: "dropoff[longitude]", value: lon),
                                .init(name: "dropoff[nickname]", value: a.name)]
            } else {
                c.queryItems = [.init(name: "action", value: "setPickup"),
                                .init(name: "pickup[latitude]", value: lat), .init(name: "pickup[longitude]", value: lon),
                                .init(name: "pickup[nickname]", value: a.name)]
            }
            return c.url
        case .ola:
            // Ola's documented universal link: it opens the app when it is installed, and Ola's site when it is not.
            var c = URLComponents(string: "https://olawebcdn.com/assets/ola-universal-link.html")!
            let place: [URLQueryItem] = toAirport
                ? [.init(name: "drop_lat", value: lat), .init(name: "drop_lng", value: lon), .init(name: "drop_address", value: a.name)]
                : [.init(name: "lat", value: lat), .init(name: "lng", value: lon), .init(name: "address", value: a.name)]
            c.queryItems = place + [.init(name: "landing_page", value: "bk")]
            return c.url
        case .rapido:
            // Rapido has no public link that fills in a place, so this only opens it.
            return URL(string: "https://www.rapido.bike/")
        }
    }

    private static func coord(_ v: Double) -> String { String(format: "%.5f", v) }

    // MARK: Chat apps

    static func whatsApp(text: String) -> URL? {
        var c = URLComponents(string: "https://wa.me/")!
        c.queryItems = [.init(name: "text", value: text)]
        return c.url
    }

    static func telegram(text: String, link: URL?) -> URL? {
        var c = URLComponents(string: "https://t.me/share/url")!
        c.queryItems = [.init(name: "url", value: link?.absoluteString ?? ""), .init(name: "text", value: text)]
        return c.url
    }

    // MARK: Check-in

    /// A web search for the airline's own check-in page. Contrail keeps no list of airline sites, so it never guesses an address.
    static func checkIn(for f: Flight) -> URL? {
        let airline = f.airlineName.isEmpty ? f.airlineIATA : f.airlineName
        guard !airline.isEmpty else { return nil }
        var c = URLComponents(string: "https://www.google.com/search")!
        c.queryItems = [.init(name: "q", value: "\(airline) web check-in \(f.number)")]
        return c.url
    }

    /// Check-in usually opens 48 hours before and closes about 45 minutes before departure.
    static func checkInOpen(for f: Flight, now: Date) -> Bool {
        let left = f.departure.best.timeIntervalSince(now)
        return left > 45 * 60 && left < 48 * 3600
    }

    /// DigiYatra is for flights that leave from an Indian airport.
    static func digiYatraApplies(to f: Flight) -> Bool { isIndia(f.departure.airport) }

    static let digiYatraAppStore = URL(string: "https://apps.apple.com/app/id6479873321")!
}
