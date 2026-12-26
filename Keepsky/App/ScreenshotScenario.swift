import Foundation
import TipKit
import UIKit

/// Debug-only launch arguments that put the app on a known screen with demo data, so CI can take screenshots
/// without a person tapping through it. Release builds ignore them.
///
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.tab passport
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.flight "CB 515" -keepsky.shot.detent full -keepsky.shot.card rights
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.weather YES -keepsky.shot.airport DEL -keepsky.shot.section outlook
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.launch welcome        (or whatsNew)
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.empty YES -keepsky.shot.tab flights
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.flight "VL 3" -keepsky.shot.schedule YES   (Your flight changed)
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.flight "VL 12" -keepsky.shot.card arrivalForecast -keepsky.shot.holding YES
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.tab flights -keepsky.shot.sky YES   (sky view, sample planes)
///     ... -keepsky.shot.sky YES -keepsky.shot.skydetail VLA12   (that sample plane's details)
///     ... -keepsky.shot.sky YES -keepsky.shot.skymode map   (the map instead of the sky chart)
///     ... -keepsky.shot.sky YES -keepsky.shot.skylist YES   (scrolled to the list)
///     ... -keepsky.shot.sky YES -keepsky.shot.skygroup military   (one kind of plane picked in the filter chips)
///     ... -keepsky.shot.skydetail DAL481 -keepsky.shot.skydetailpart history   (route not known, aircraft looked up, scrolled)
///     ... -keepsky.shot.skydetail SWA2210   (a plane on an unknown route)
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.tab friends -keepsky.shot.feed list   (flight feed, sample posts)
///     -keepsky.shot 1 -onboarding.done YES -keepsky.shot.tab friends -keepsky.shot.feed profile   (a profile on the feed)
///     ... -keepsky.shot.feed list -keepsky.shot.feednet offline   (saved posts while offline, a post and a like waiting
///         to go out; also error and ratelimited: the feed's error and "Try again in N min" states; see FeedNetworkScenario)
///
/// Screenshot runs never show the welcome, What's new or the alerts ask unless `-keepsky.shot.launch` asks for one.
enum ScreenshotScenario {
    static var isActive: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "keepsky.shot") != nil
        #else
        return false
        #endif
    }

    /// Tab of the iPhone shell to open: flights, friends or passport.
    static var tab: ShellTab? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.tab").flatMap(ShellTab.init(rawValue:))
    }

    /// Display number of a flight to open, e.g. "CB 515".
    static var flightNumber: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.flight")
    }

    static var detent: DetailDetent? {
        guard isActive else { return nil }
        switch UserDefaults.standard.string(forKey: "keepsky.shot.detent") {
        case "collapsed": return .collapsed
        case "half": return .half
        case "full": return .full
        default: return nil
        }
    }

    /// Card of the flight details to scroll to, e.g. "rights".
    static var card: DetailCardKind? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.card").flatMap(DetailCardKind.init(rawValue:))
    }

    /// `-keepsky.shot.phrasebook large`: open the arrival phrasebook's full-screen view (with `-keepsky.shot.card arrival`).
    static var phrasebook: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.phrasebook")
    }

    /// IATA code of an airport screen to open, e.g. "DEL".
    static var airportCode: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.airport")
    }

    /// Part of the airport screen to scroll to: "outlook" or "insights".
    static var airportSection: String? {
        guard isActive, airportCode != nil else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.section") ?? "outlook"
    }

    /// `-keepsky.shot.orientation landscape`: ask for a landscape interface (iPad shots; simctl cannot rotate).
    static var wantsLandscape: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.string(forKey: "keepsky.shot.orientation") == "landscape"
    }

    @MainActor private static func requestOrientation() {
        guard wantsLandscape else { return }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: .landscape)) { _ in }
        }
    }

    /// Use made-up fog and storm forecasts (`DemoWeather`) instead of the live weather, so the outlook has something to show.
    static var demoWeather: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.weather")
    }

    /// First-run screen to show over the app: "welcome" or "whatsNew". Nothing otherwise.
    static var launchSheet: FirstRun.LaunchSheet? {
        guard isActive else { return nil }
        switch UserDefaults.standard.string(forKey: "keepsky.shot.launch") {
        case "welcome": return .welcome
        case "whatsNew": return .whatsNew
        default: return nil
        }
    }

    /// `-keepsky.shot.follow YES`: show "Follow this flight" for a made-up flight a friend sent by AirDrop.
    static var showsFollowOffer: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.follow")
    }

    /// The made-up flight for the "Follow this flight" shot: Vela Airlines from London to Delhi tomorrow, sent by Sam,
    /// with a live page.
    static func sampleFollowOffer(now: Date = .now) -> FlightOffer? {
        let dep = (now.addingTimeInterval(26 * 3600).timeIntervalSince1970 / 300).rounded() * 300
        let file = FlightFile(number: "VL 88", airline: "Vela Airlines", from: "LHR", to: "DEL", dep: dep, arr: dep + 9 * 3600,
                              by: "Sam", page: "https://keepsky.example/f/demo")
        return file.offer(isDemo: true)
    }

    /// `-keepsky.shot.replay YES`: give finished demo flights a made-up recorded track and open the replay of the flight
    /// shown (with `-keepsky.shot.flight`), part-way through.
    static var opensReplay: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.replay")
    }

    /// `-keepsky.shot.replays YES`: the same recorded tracks, and Passport opens its list of flight replays.
    static var opensReplayList: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.replays")
    }

    /// `-keepsky.shot.feed list|compose|comments|profile|activity|foryou`: open the flight feed from Friends with
    /// made-up posts (use with `-keepsky.shot.tab friends`), and the composer, the first post's comments, its author's
    /// profile or the Activity screen over it. `foryou` opens on For You with its trending row; the others open on
    /// Everyone. The feed says when it's ready.
    static var feedScreen: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.feed")
    }

    /// `-keepsky.shot.friends list|connect|agree|compare`: made-up friends in the Friends tab (use with
    /// `-keepsky.shot.tab friends`), and the Connect sheet, a friend's ask to compare or a comparison over them.
    static var friendsScreen: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.friends")
    }

    /// `-keepsky.shot.hazardmap YES`: switch on the flight map's hazard layer (with `-keepsky.shot.hazards YES` for
    /// made-up reports).
    static var showsHazardLayer: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.hazardmap")
    }

    /// `-keepsky.shot.hazardlegend YES`: open the hazard layer's legend, which starts folded.
    static var showsHazardLegend: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.hazardlegend")
    }

    /// `-keepsky.shot.guide YES`: open the full airport guide from its card (with `-keepsky.shot.card airportGuide`).
    static var opensAirportGuide: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.guide")
    }

    /// Start with no flights at all, to capture the empty states. The demo flights come back on the next shot.
    static var startsEmpty: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "keepsky.shot.empty")
    }

    /// File the app writes once the requested screen is on show, so tools/screenshots.sh captures it then and not on a
    /// fixed timer: on a busy simulator the first frame can take far longer than usual (a white launch screen otherwise).
    static var readyFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("keepsky-shot-ready")
    }

    /// Tells tools/screenshots.sh that the screen is ready. Does nothing outside screenshot runs.
    @MainActor static func markReady() {
        guard isActive else { return }
        try? Data().write(to: readyFile)
    }

    /// Call before `Tips.configure`: tips would cover the screens being captured (or the controls a UI test taps).
    static func prepareTips() {
        guard isActive || isUITest else { return }
        Tips.hideAllTipsForTesting()
    }

    // MARK: UI tests

    /// `-keepsky.uitest 1`: launched by KeepskyUITests. Debug builds only.
    static var isUITest: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "keepsky.uitest") != nil
        #else
        return false
        #endif
    }

    /// UI tests: no endless animations (the 15 Hz plane, the welcome's looping arc, pulsing rings), which would keep the
    /// app from ever going idle and make every XCUITest query wait out its timeout.
    static var calmMotion: Bool { isUITest }

    /// Call first thing at launch, before anything reads the saved flights or settings. With `-keepsky.uitest.reset YES`
    /// it starts from a new install: no flights, default settings, welcome not seen. `-keepsky.uitest.server <url>`
    /// stores a server address (no request is made), so screens that need one can be opened without a network.
    @MainActor static func prepareUITest() {
        #if DEBUG
        guard isUITest else { return }
        // UIKit transitions (sheets, pushes) finish at once, so the tests don't wait on them.
        UIView.setAnimationsEnabled(false)
        let standard = UserDefaults.standard
        if standard.bool(forKey: "keepsky.uitest.reset") {
            try? FileManager.default.removeItem(at: SharedStore.flightsURL)
            if let id = Bundle.main.bundleIdentifier { standard.removePersistentDomain(forName: id) }
            if let group = SharedStore.appGroupID { SharedStore.defaults.removePersistentDomain(forName: group) }
            try? FileManager.default.removeItem(at: readyFile)
        }
        if let server = standard.string(forKey: "keepsky.uitest.server"), !server.isEmpty {
            SharedStore.defaults.set(server, forKey: "backend.url")
        }
        #endif
    }

    /// With `-keepsky.shot.weather`, puts made-up forecasts on every airport the demo trips use (and the airport shot).
    @MainActor private static func seedWeather(_ model: AppModel) {
        guard demoWeather else { return }
        let codes = Set(model.flights.flatMap { [$0.departure.airport.code, $0.arrival.airport.code] } + [airportCode].compactMap { $0 })
        for code in codes {
            if let a = AirportDatabase.shared.airport(code), let w = DemoWeather.weather(for: a, now: .now) { model.seedWeather(w, for: code) }
        }
    }

    /// Opens the requested flight once the shell is on screen.
    @MainActor static func apply(to model: AppModel) async {
        guard isActive else { return }
        requestOrientation()
        if let d = detent { DetailPanelMemory.lastDetent = d }
        // Approximate positions of two Chicago O'Hare gates used by the demo connection, so the gate-to-gate
        // estimate shows without a network request.
        await GateLocator.shared.seed(airportCode: "ORD", gates: [
            GateRecord(ref: "C18", terminal: "1", lat: 41.9790, lon: -87.9047),
            GateRecord(ref: "M11", terminal: "5", lat: 41.9741, lon: -87.8926),
        ])
        await AirportGuideSamples.seed()
        seedWeather(model)
        if opensReplay || opensReplayList { TrackStore.shared.seedReplaysForScreenshots(model.flights) }
        // An airport screen says it's ready itself, once it has scrolled (AirportDetailView).
        guard airportCode == nil else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            seedWeather(model)   // again, in case a live fetch that started at launch finished in between
            return
        }
        guard let number = flightNumber else {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            // The "Follow this flight" sheet says it's ready itself, once it is on screen.
            if showsFollowOffer, let offer = sampleFollowOffer() {
                model.pendingFlightOffer = offer
                return
            }
            // The flight feed says it's ready itself, once its posts (and any sheet) are on screen.
            if feedScreen != nil || friendsScreen != nil { return }
            markReady()
            return
        }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        seedWeather(model)
        model.selectedFlightID = model.flights.first { $0.number == number && !$0.isFriend }?.id
        // With a card to scroll to, the detail panel marks the screen ready once it has scrolled there. The replay
        // marks itself ready once its map has settled (FlightReplayView).
        guard card == nil, !opensReplay else { return }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        markReady()
    }
}
