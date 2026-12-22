import Foundation

/// Made-up places for the airport guide's screenshots and UI tests, at the two airports of the demo connection
/// (HY 431 San Francisco to Chicago O'Hare, then HY 88 from gate M11). The names are invented and the positions only
/// roughly where such places might be, so the guide has something to show without a network request.
enum AirportGuideSamples {
    static func seed() async {
        // HY 431 leaves from gate D14 in terminal 1 (DemoProvider). O'Hare's gates are seeded by ScreenshotScenario.
        // No terminal tag on purpose: with one, the When to leave card would place its Look Around preview at these
        // made-up gates, and an interactive street scene in the flight details swallows the UI tests' scrolling.
        // The guide still finds terminal 1 from the sample terminal building below.
        await GateLocator.shared.seed(airportCode: "SFO", gates: [
            GateRecord(ref: "D14", terminal: nil, lat: 37.6170, lon: -122.3832),
            GateRecord(ref: "D12", terminal: nil, lat: 37.6173, lon: -122.3839),
        ])
        await AirportPlaces.shared.seed(airportCode: "SFO", data: sfo)
        await AirportPlaces.shared.seed(airportCode: "ORD", data: ord)
    }

    private static func place(_ id: String, _ kind: GuidePlaceKind, _ name: String?, _ lat: Double, _ lon: Double,
                              terminal: String? = nil, level: String? = nil, airside: Bool? = true, hours: String? = nil) -> GuidePlace {
        GuidePlace(id: "node/\(id)", kind: kind, name: name, lat: lat, lon: lon, terminal: terminal, level: level, airside: airside, openingHours: hours)
    }

    static let sfo = GuideData(places: [
        place("1", .lounge, "Halcyon Club", 37.6167, -122.3837, level: "3", hours: "05:00-23:30"),
        place("2", .food, "Bayside Noodle Bar", 37.6166, -122.3843),
        place("3", .food, "Fog Line Coffee", 37.6172, -122.3828, hours: "04:30-22:00"),
        place("4", .food, "Gate D Sandwich Co.", 37.6175, -122.3835),
        place("5", .pharmacy, "Terminal 1 Pharmacy", 37.6161, -122.3851),
        place("6", .charging, nil, 37.6169, -122.3834),
        place("7", .quiet, "Interfaith Meditation Room", 37.6158, -122.3857, level: "2"),
        place("8", .food, "Arrivals Café", 37.6151, -122.3868, airside: false),
    ], terminals: [
        GuideTerminal(name: "Terminal 1", ref: "1", lat: 37.6155, lon: -122.3863),
    ])

    static let ord = GuideData(places: [
        place("11", .lounge, "Halcyon Club", 41.9744, -87.8931, terminal: "5", level: "2"),
        place("12", .food, "Lakefront Grill", 41.9738, -87.8921, terminal: "5"),
        place("13", .food, "Prairie Coffee Roasters", 41.9744, -87.8918, terminal: "5", hours: "05:00-21:00"),
        place("14", .pharmacy, "Concourse M Pharmacy", 41.9748, -87.8934, terminal: "5"),
        place("15", .charging, nil, 41.9742, -87.8924, terminal: "5"),
        place("16", .quiet, "Chapel", 41.9751, -87.8941, terminal: "5", level: "2"),
        place("17", .food, "Concourse C Pizza", 41.9788, -87.9043, terminal: "1"),
    ], terminals: [
        GuideTerminal(name: "Terminal 5", ref: "5", lat: 41.9747, lon: -87.8937),
        GuideTerminal(name: "Terminal 1", ref: "1", lat: 41.9800, lon: -87.9050),
    ])
}
