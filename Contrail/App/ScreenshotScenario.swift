import Foundation
import TipKit
import UIKit

/// Debug-only launch arguments that put the app on a known screen with demo data, so CI can take screenshots
/// without a person tapping through it. Release builds ignore them.
///
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.tab passport
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.flight "CB 515" -contrail.shot.detent full -contrail.shot.card rights
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.weather YES -contrail.shot.airport DEL -contrail.shot.section outlook
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.launch welcome        (or whatsNew)
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.empty YES -contrail.shot.tab flights
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.flight "VL 3" -contrail.shot.schedule YES   (Your flight changed)
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.flight "VL 12" -contrail.shot.card arrivalForecast -contrail.shot.holding YES
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.tab flights -contrail.shot.sky YES   (sky view, sample planes)
///     ... -contrail.shot.sky YES -contrail.shot.skydetail VLA12   (that sample plane's details)
///     ... -contrail.shot.sky YES -contrail.shot.skymode map   (the map instead of the sky chart)
///     ... -contrail.shot.sky YES -contrail.shot.skylist YES   (scrolled to the list)
///     ... -contrail.shot.sky YES -contrail.shot.skygroup military   (one kind of plane picked in the filter chips)
///     ... -contrail.shot.skydetail DAL481 -contrail.shot.skydetailpart history   (a route looked up by callsign, scrolled)
///     ... -contrail.shot.skydetail SWA2210   (a plane on an unknown route)
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.tab friends -contrail.shot.feed list   (flight feed, sample posts)
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.tab friends -contrail.shot.feed profile   (a profile on the feed)
///     ... -contrail.shot.feed list -contrail.shot.feednet offline   (saved posts while offline, a post and a like waiting
///         to go out; also error and ratelimited: the feed's error and "Try again in N min" states; see FeedNetworkScenario)
///     -contrail.shot 1 -onboarding.done YES -contrail.shot.plans free -contrail.shot.premium paywall   (Contrail Premium
///         with sample prices; also plan and settings, and -contrail.shot.plans premium for someone who has it)
///
/// Premium is off in screenshot runs unless `-contrail.shot.plans` asks for it, so every other screen looks as it does
/// without it. Screenshot runs never show the welcome, What's new or the alerts ask unless `-contrail.shot.launch` asks for one.
enum ScreenshotScenario {
    static var isActive: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "contrail.shot") != nil
        #else
        return false
        #endif
    }

    /// Tab of the iPhone shell to open: flights, friends or passport.
    static var tab: ShellTab? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.tab").flatMap(ShellTab.init(rawValue:))
    }

    /// Display number of a flight to open, e.g. "CB 515".
    static var flightNumber: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.flight")
    }

    static var detent: DetailDetent? {
        guard isActive else { return nil }
        switch UserDefaults.standard.string(forKey: "contrail.shot.detent") {
        case "collapsed": return .collapsed
        case "half": return .half
        case "full": return .full
        default: return nil
        }
    }

    /// Card of the flight details to scroll to, e.g. "rights".
    static var card: DetailCardKind? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.card").flatMap(DetailCardKind.init(rawValue:))
    }

    /// `-contrail.shot.phrasebook large`: open the arrival phrasebook's full-screen view (with `-contrail.shot.card arrival`).
    static var phrasebook: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.phrasebook")
    }

    /// IATA code of an airport screen to open, e.g. "DEL".
    static var airportCode: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.airport")
    }

    /// Part of the airport screen to scroll to: "outlook" or "insights".
    static var airportSection: String? {
        guard isActive, airportCode != nil else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.section") ?? "outlook"
    }

    /// `-contrail.shot.orientation landscape`: ask for a landscape interface (iPad shots; simctl cannot rotate).
    static var wantsLandscape: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.string(forKey: "contrail.shot.orientation") == "landscape"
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
        return UserDefaults.standard.bool(forKey: "contrail.shot.weather")
    }

    /// First-run screen to show over the app: "welcome" or "whatsNew". Nothing otherwise.
    static var launchSheet: FirstRun.LaunchSheet? {
        guard isActive else { return nil }
        switch UserDefaults.standard.string(forKey: "contrail.shot.launch") {
        case "welcome": return .welcome
        case "whatsNew": return .whatsNew
        default: return nil
        }
    }

    /// `-contrail.shot.follow YES`: show "Follow this flight" for a made-up flight a friend sent by AirDrop.
    static var showsFollowOffer: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.follow")
    }

    /// The made-up flight for the "Follow this flight" shot: Vela Airlines from London to Delhi tomorrow, sent by Sam,
    /// with a live page.
    static func sampleFollowOffer(now: Date = .now) -> FlightOffer? {
        let dep = (now.addingTimeInterval(26 * 3600).timeIntervalSince1970 / 300).rounded() * 300
        let file = FlightFile(number: "VL 88", airline: "Vela Airlines", from: "LHR", to: "DEL", dep: dep, arr: dep + 9 * 3600,
                              by: "Sam", page: "https://contrail.example/f/demo")
        return file.offer(isDemo: true)
    }

    /// `-contrail.shot.replay YES`: give finished demo flights a made-up recorded track and open the replay of the flight
    /// shown (with `-contrail.shot.flight`), part-way through.
    static var opensReplay: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.replay")
    }

    /// `-contrail.shot.replays YES`: the same recorded tracks, and Passport opens its list of flight replays.
    static var opensReplayList: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.replays")
    }

    /// `-contrail.shot.feed list|compose|comments|profile|activity|foryou`: open the flight feed from Friends with
    /// made-up posts (use with `-contrail.shot.tab friends`), and the composer, the first post's comments, its author's
    /// profile or the Activity screen over it. `foryou` opens on For You with its trending row; the others open on
    /// Everyone. The feed says when it's ready.
    static var feedScreen: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.feed")
    }

    /// `-contrail.shot.plans free|premium`: Contrail Premium switched on, for someone without or with it (PlanSamples).
    static var plans: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.plans")
    }

    /// `-contrail.shot.premium paywall|plan|settings`: open that screen over the app (with `-contrail.shot.plans`).
    static var premiumScreen: String? {
        guard isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.premium")
    }

    /// `-contrail.shot.hazardmap YES`: switch on the flight map's hazard layer (with `-contrail.shot.hazards YES` for
    /// made-up reports).
    static var showsHazardLayer: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.hazardmap")
    }

    /// `-contrail.shot.hazardlegend YES`: open the hazard layer's legend, which starts folded.
    static var showsHazardLegend: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.hazardlegend")
    }

    /// `-contrail.shot.guide YES`: open the full airport guide from its card (with `-contrail.shot.card airportGuide`).
    static var opensAirportGuide: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.guide")
    }

    /// Start with no flights at all, to capture the empty states. The demo flights come back on the next shot.
    static var startsEmpty: Bool {
        guard isActive else { return false }
        return UserDefaults.standard.bool(forKey: "contrail.shot.empty")
    }

    /// File the app writes once the requested screen is on show, so tools/screenshots.sh captures it then and not on a
    /// fixed timer: on a busy simulator the first frame can take far longer than usual (a white launch screen otherwise).
    static var readyFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("contrail-shot-ready")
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

    /// `-contrail.uitest 1`: launched by ContrailUITests. Debug builds only.
    static var isUITest: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "contrail.uitest") != nil
        #else
        return false
        #endif
    }

    /// UI tests: no endless animations (the 15 Hz plane, the welcome's looping arc, pulsing rings), which would keep the
    /// app from ever going idle and make every XCUITest query wait out its timeout.
    static var calmMotion: Bool { isUITest }

    /// Call first thing at launch, before anything reads the saved flights or settings. With `-contrail.uitest.reset YES`
    /// it starts from a new install: no flights, default settings, welcome not seen. `-contrail.uitest.server <url>`
    /// stores a server address (no request is made), so screens that need one can be opened without a network.
    @MainActor static func prepareUITest() {
        #if DEBUG
        guard isUITest else { return }
        // UIKit transitions (sheets, pushes) finish at once, so the tests don't wait on them.
        UIView.setAnimationsEnabled(false)
        let standard = UserDefaults.standard
        if standard.bool(forKey: "contrail.uitest.reset") {
            try? FileManager.default.removeItem(at: SharedStore.flightsURL)
            if let id = Bundle.main.bundleIdentifier { standard.removePersistentDomain(forName: id) }
            if let group = SharedStore.appGroupID { SharedStore.defaults.removePersistentDomain(forName: group) }
            try? FileManager.default.removeItem(at: readyFile)
        }
        if let server = standard.string(forKey: "contrail.uitest.server"), !server.isEmpty {
            SharedStore.defaults.set(server, forKey: "backend.url")
        }
        #endif
    }

    /// With `-contrail.shot.weather`, puts made-up forecasts on every airport the demo trips use (and the airport shot).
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
            if feedScreen != nil { return }
            // So do the Premium screens (PremiumShot).
            if premiumScreen != nil { return }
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
