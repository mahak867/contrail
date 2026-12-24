import SwiftUI
import BackgroundTasks
import UserNotifications
import CoreSpotlight
import TipKit

@main
struct ContrailApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel.shared
    @Environment(\.scenePhase) private var phase

    init() {
        // UI tests may ask for a clean install; this must run before the model loads the saved flights.
        ScreenshotScenario.prepareUITest()
        // TipKit must be configured exactly once per launch, before any tip view appears.
        ScreenshotScenario.prepareTips()
        try? Tips.configure([.displayFrequency(.daily)])
        // Reads the airport list (5,000+ airports) off the main thread now, so the first search, import or refresh
        // that needs it doesn't stall the screen while it loads.
        if !LaunchEnvironment.isUnitTestHost { AirportDatabase.warmUp() }
    }

    var body: some Scene {
        WindowGroup {
            if LaunchEnvironment.isUnitTestHost {
                // The unit tests only need the process: no screens, refreshes or network work to compete with them
                // for the main thread or to change the shared model under them.
                Color.clear
            } else {
                appRoot
            }
        }
        .onChange(of: phase) { _, p in
            guard !LaunchEnvironment.isUnitTestHost else { return }
            if p == .active { Task { await model.refreshAll() } }
            // Likes, comments and posts made offline go out when the app comes back (only when some are waiting).
            if p == .active { Task { await FlightFeedStore.shared.resumeOutbox() } }
            // The Premium plan, asked for again after an hour, and a payment the server hasn't confirmed yet.
            if p == .active { Task { await PlanStore.shared.becameActive() } }
            if p == .background {
                BackgroundRefresh.schedule()
                AppModel.shared.refreshNextCheck()
                Task { await AppModel.shared.flushSaves() }
            }
        }
        .commands { ContrailCommands(model: model) }
    }

    private var appRoot: some View {
        RootView()
            .environmentObject(model)
            .tint(Theme.route)
            .onOpenURL { model.handle(url: $0) }
            .onContinueUserActivity(CSSearchableItemActionType) { act in
                if let id = act.userInfo?[CSSearchableItemActivityIdentifier] as? String { model.selectedFlightID = UUID(uuidString: id) }
            }
            // Handoff from another device (or a Siri suggestion): the flight you were looking at there.
            .onContinueUserActivity(FlightHandoff.activityType) { act in
                if let id = FlightHandoff.flightID(from: act.userInfo, in: model.flights) { model.selectedFlightID = id }
            }
            .sheet(item: $model.pendingFlightOffer) { offer in
                FollowFlightSheet(offer: offer).environmentObject(model)
            }
            .task {
                WatchBridge.shared.activate()
                Task { await PlanStore.shared.start() }
                // No permission prompt at launch: alerts are asked for once you have a flight to be alerted about
                // (the welcome's alerts page or the card on My Flights, FirstRun.offersAlerts).
                await model.refreshAll()
            }
    }
}

/// How this process was started.
enum LaunchEnvironment {
    /// True when the app only hosts the unit tests (ContrailTests): it then shows nothing and starts no refresh,
    /// network or watch work. UI tests and screenshot runs launch the app as usual. Always false in release builds.
    static let isUnitTestHost: Bool = {
        #if DEBUG
        return hostsUnitTests(environment: ProcessInfo.processInfo.environment,
                              uiTest: ScreenshotScenario.isUITest, screenshots: ScreenshotScenario.isActive)
        #else
        return false
        #endif
    }()

    /// XCTest hands its configuration to a process that hosts tests in one of these (the name has changed between
    /// Xcode versions). UI test and screenshot launches carry their own arguments and always get the full app.
    static let testHostKeys = ["XCTestConfigurationFilePath", "XCTestBundlePath", "XCTestSessionIdentifier"]

    static func hostsUnitTests(environment: [String: String], uiTest: Bool, screenshots: Bool) -> Bool {
        guard !uiTest, !screenshots else { return false }
        return testHostKeys.contains { environment[$0]?.isEmpty == false }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        BackgroundRefresh.register()
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        // Background actions (mute) are handled without opening a flight.
        if Notifier.handle(actionIdentifier: response.actionIdentifier, userInfo: info) { return }
        if response.actionIdentifier == Notifier.showGateAction, let s = info["gateURL"] as? String, let u = URL(string: s) {
            await MainActor.run { AppModel.shared.handle(url: u) }
            return
        }
        if let id = response.notification.request.content.userInfo["flightID"] as? String {
            await MainActor.run { AppModel.shared.selectedFlightID = UUID(uuidString: id) }
        }
    }
}

/// iOS decides when background refresh runs (usually every 15–60 minutes for an app you use).
/// Alerts fire when a refresh notices a change; true instant pushes need a server, which this app deliberately doesn't have.
enum BackgroundRefresh {
    static let id = "app.contrail.refresh"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: nil) { task in
            let work = Task { @MainActor in
                schedule()
                await AppModel.shared.refreshAll()
                // Once a day at most, and after the flights, which matter more in the few seconds iOS gives.
                await PlanStore.shared.refreshInBackground()
                task.setTaskCompleted(success: !Task.isCancelled)
            }
            task.expirationHandler = { work.cancel() }
        }
    }

    /// Asks for the next wake-up. The gap follows the nearest flight (10 minutes on travel day, up to 6 hours with
    /// nothing coming up) instead of a flat 10 minutes, so a quiet week doesn't cost a wake-up every 10 minutes.
    @MainActor static func schedule() {
        let r = BGAppRefreshTaskRequest(identifier: id)
        r.earliestBeginDate = Date().addingTimeInterval(AppModel.shared.backgroundRefreshDelay)
        try? BGTaskScheduler.shared.submit(r)
    }
}
