import Foundation

/// Made-up flights for the widget gallery and the placeholder a widget shows while it loads, so someone choosing a
/// widget sees what it will look like instead of "No upcoming flights". They use the demo trip's airline (Halcyon),
/// are marked as demo data and are never saved. Pure, so it is unit-tested.
enum WidgetSample {
    private static func airport(_ iata: String, _ city: String, _ name: String, _ country: String,
                                _ lat: Double, _ lon: Double, _ tz: String) -> AirportRef {
        AirportRef(iata: iata, icao: "", name: name, city: city, country: country, lat: lat, lon: lon, tz: tz)
    }

    static let sfo = airport("SFO", "San Francisco", "San Francisco International", "US", 37.6189, -122.375, "America/Los_Angeles")
    static let ord = airport("ORD", "Chicago", "O'Hare International", "US", 41.9786, -87.9048, "America/Chicago")
    static let fra = airport("FRA", "Frankfurt", "Frankfurt Airport", "DE", 50.0333, 8.5706, "Europe/Berlin")
    static let hnd = airport("HND", "Tokyo", "Haneda", "JP", 35.5523, 139.7798, "Asia/Tokyo")

    private static func flight(_ number: String, _ from: AirportRef, _ to: AirportRef, departs: Date, minutes: Double,
                               gate: String?, terminal: String?) -> Flight {
        var dep = FlightEndpoint(airport: from, scheduled: departs)
        dep.gate = gate
        dep.terminal = terminal
        let arr = FlightEndpoint(airport: to, scheduled: departs.addingTimeInterval(minutes * 60))
        var f = Flight(number: number, airlineName: "Halcyon", airlineIATA: "HY", departure: dep, arrival: arr)
        f.source = .demo
        return f
    }

    /// A trip leaving soon today: San Francisco to Chicago, then on to Frankfurt after a connection.
    static func today(now: Date) -> [Flight] {
        let first = flight("HY 431", sfo, ord, departs: now.addingTimeInterval(105 * 60), minutes: 255, gate: "B12", terminal: "2")
        let second = flight("HY 88", ord, fra, departs: first.arrival.scheduled.addingTimeInterval(95 * 60), minutes: 520,
                            gate: "C18", terminal: "5")
        return [first, second]
    }

    /// A trip twelve days out, so the countdown shows a number of days.
    static func later(now: Date) -> [Flight] {
        [flight("HY 7", sfo, hnd, departs: now.addingTimeInterval(12 * 24 * 3600), minutes: 660, gate: nil, terminal: "I")]
    }

    /// A flight that landed yesterday, for the latest print.
    static func landed(now: Date) -> [Flight] {
        [flight("HY 88", ord, fra, departs: now.addingTimeInterval(-36 * 3600), minutes: 520, gate: "C18", terminal: "5")]
    }
}
