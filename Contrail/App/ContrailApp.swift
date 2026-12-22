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
    }

    var body: some Scene {
        WindowGroup {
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
                    // No permission prompt at launch: alerts are asked for once you have a flight to be alerted about
                    // (the welcome's alerts page or the card on My Flights, FirstRun.offersAlerts).
                    await model.refreshAll()
                }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await model.refreshAll() } }
            // Likes, comments and posts made offline go out when the app comes back (only when some are waiting).
            if p == .active { Task { await FlightFeedStore.shared.resumeOutbox() } }
            if p == .background {
                BackgroundRefresh.schedule()
                AppModel.shared.refreshNextCheck()
                Task { await AppModel.shared.flushSaves() }
            }
        }
        .commands { ContrailCommands(model: model) }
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
