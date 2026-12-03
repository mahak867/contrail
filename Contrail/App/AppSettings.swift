import Foundation

struct AppSettings: Codable, Equatable {
    var useDemoData = true
    var displayName = ""
    var usesMiles = false
    var use24Hour = false
    var crewMode = false
    var citizenship = ""
    var homeAirport = ""
    var favoriteAirports: [String] = []

    var alertDelays = true
    var alertGates = true
    var alertCheckIn = true
    var alertBoarding = true
    var alertTakeoffLanding = true
    var alertBaggage = true
    var alertInbound = true
    var alertConnections = true
    var alertAircraftSwap = true
    var alertWhenToLeave = true
    var alertAirportDisruptions = true
    var alertFriends = true

    var autoLiveActivities = true
    var bufferDomestic = 90
    var bufferInternational = 150
    var leaveByTransit = false
    var useOpenSky = true
    var useFAA = true
    var useWeather = true

    static let key = "settings.v1"

    static func load() -> AppSettings {
        guard let d = SharedStore.defaults.data(forKey: key), let s = try? JSONDecoder().decode(AppSettings.self, from: d) else { return AppSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { SharedStore.defaults.set(d, forKey: Self.key) }
        SharedStore.usesMiles = usesMiles
    }
}
