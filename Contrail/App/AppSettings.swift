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
    /// The airline retimes, renumbers, reroutes or cancels a flight, even weeks ahead.
    var alertScheduleChanges = true
    /// Holding, a go-around or a long slow stretch near the arrival, seen in the ADS-B track.
    var alertArrivalPatterns = true

    var autoLiveActivities = true
    var bufferDomestic = 90
    var bufferInternational = 150
    var leaveByTransit = false
    var useOpenSky = true
    /// adsb.fi open data, asked first for live positions (no key; credited in Settings and on every fix).
    var useADSBFi = true
    /// adsb.lol, asked after adsb.fi. Off until you switch it on: its terms for this use aren't confirmed.
    var useADSBLol = false
    /// "What's that plane?": a banner and a light tap when a plane is about to pass nearly over you.
    var skyHeadsUp = true
    /// "What's that plane?": look up the aircraft of a plane on no flight in Contrail by its transponder address, in
    /// adsbdb, when its details open. Routes aren't looked up. The name is kept so saved settings still read.
    var skyRouteLookup = true
    var useFAA = true
    var useWeather = true

    // Friends: order here is display order.
    var friends: [FriendProfile] = []
    var showMyFlightsWithFriends = true

    // Morning-of summary, holiday warnings and the airport routine for When to Leave.
    var alertMorningBrief = true
    var holidayWarnings = true
    var useRoutine = false
    var routine = AirportRoutine()

    /// Also add one all-day "Trip to ..." event spanning a multi-leg trip when you add a flight to your calendar.
    var calendarTripEvent = false

    /// iCal feed URLs (TripIt, airline or travel-agent calendars) that are re-read on refresh.
    var calendarFeeds: [String] = []
    /// Alternate app icon name; nil is the default icon.
    var appIcon: String?

    // First run (FirstRun). The welcome itself is the "onboarding.done" flag, kept where it always was.
    /// The What's new list last shown (`FirstRun.whatsNewVersion`); 0 for never. Belongs to this device.
    var whatsNewSeen = 0
    /// The one-time alerts ask after your first flight has been shown and answered. Belongs to this device.
    var alertsAskDone = false
    /// Flights added by "Try a demo trip", so they are labelled as a sample and removed together in one tap.
    var sampleTripIDs: [UUID] = []
    /// The flight feed rules version agreed to before posting or commenting (`FeedAgreement.rulesVersion`); 0 for
    /// never. Belongs to this device, like its feed account.
    var feedRulesAgreed = 0

    static let key = "settings.v1"

    /// Live-position networks to ask, in order (adsb.fi, adsb.lol, OpenSky), as switched on.
    var liveNetworks: [ADSBNetwork] { ADSBNetwork.order(adsbFi: useADSBFi, adsbLol: useADSBLol, openSky: useOpenSky) }
    /// True when any live-position network is switched on.
    var usesLivePositions: Bool { !liveNetworks.isEmpty }

    /// Saved values laid over the defaults, so settings saved by an older version (missing newer keys) still load.
    static func load() -> AppSettings {
        guard let d = SharedStore.defaults.data(forKey: key) else { return AppSettings() }
        return decode(stored: d)
    }

    /// Stored settings JSON laid over the defaults (pure, for `load` and its tests).
    static func decode(stored d: Data) -> AppSettings {
        guard let stored = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let defaultsData = try? JSONEncoder().encode(AppSettings()),
              var merged = try? JSONSerialization.jsonObject(with: defaultsData) as? [String: Any]
        else { return AppSettings() }
        merged.merge(stored) { _, saved in saved }
        guard let data = try? JSONSerialization.data(withJSONObject: merged),
              let s = try? JSONDecoder().decode(AppSettings.self, from: data) else { return AppSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { SharedStore.defaults.set(d, forKey: Self.key) }
        SharedStore.usesMiles = usesMiles
    }
}
