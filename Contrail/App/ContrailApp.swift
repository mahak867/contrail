import SwiftUI
import BackgroundTasks
import UserNotifications
import WatchConnectivity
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
                .task {
                    WatchBridge.shared.activate()
                    // No permission prompt at launch: alerts are asked for once you have a flight to be alerted about
                    // (the welcome's alerts page or the card on My Flights, FirstRun.offersAlerts).
                    await model.refreshAll()
                }
        }
        .onChange(of: phase) { _, p in
            if p == .active { Task { await model.refreshAll() } }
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

/// Sends the flight list to the Apple Watch app.
final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    /// Sends the flights plus the connection and passenger-rights facts the watch shows (it lacks the airport and
    /// airline data to work them out). A connection whose two gates are known gets its walk timed from the gates'
    /// map positions in the background (one cached OpenStreetMap lookup per airport), then the context goes again.
    @MainActor func send(_ flights: [Flight], citizenship: String) {
        lastFlights = flights
        lastCitizenship = citizenship
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isPaired, WCSession.default.isWatchAppInstalled else { return }
        let now = Date()
        let relevant = flights.filter { $0.arrival.best > now.addingTimeInterval(-12 * 3600) && $0.departure.best < now.addingTimeInterval(14 * 86400) }
        guard let data = try? SharedStore.encoder.encode(relevant) else { return }
        let plans = ConnectionAnalyzer.plans(for: relevant, citizenship: citizenship)
        var known: [UUID: GateWalk.Estimate] = [:]
        for p in plans {
            guard let key = WatchPayload.walkKey(p) else { continue }
            if let w = walks[key] { known[p.id] = w } else { measureWalk(p, key: key) }
        }
        let info = (try? SharedStore.encoder.encode(WatchPayload.info(flights: relevant, plans: plans, walks: known))) ?? Data()
        let miles = SharedStore.usesMiles
        // Every save called this; the watch only needs a new context when what it shows changed.
        guard data != lastPayload || info != lastInfo || miles != lastMiles else { return }
        if (try? WCSession.default.updateApplicationContext(["flights": data, "info": info, "miles": miles])) != nil {
            lastPayload = data
            lastInfo = info
            lastMiles = miles
        }
    }

    @MainActor private func measureWalk(_ p: ConnectionPlan, key: String) {
        guard !measuring.contains(key), let g1 = p.first.arrival.gate, let g2 = p.next.departure.gate else { return }
        measuring.insert(key)
        let hub = p.first.arrival.airport
        let t1 = p.first.arrival.terminal, t2 = p.next.departure.terminal
        let change = GateWalk.terminalChange(p)
        Task { @MainActor in
            async let a = GateLocator.shared.coordinate(forGate: g1, terminal: t1, airportCode: hub.code, near: hub.coordinate)
            async let b = GateLocator.shared.coordinate(forGate: g2, terminal: t2, airportCode: hub.code, near: hub.coordinate)
            let from = await a
            let to = await b
            // Not found (unmapped gates or offline): keep the usual guess and don't ask again until the app restarts.
            guard let from, let to else { return }
            self.walks[key] = GateWalk.estimate(from: from, to: to, terminalChange: change)
            self.measuring.remove(key)
            self.send(self.lastFlights, citizenship: self.lastCitizenship)
        }
    }

    private var lastPayload: Data?
    private var lastInfo: Data?
    private var lastMiles: Bool?
    private var lastFlights: [Flight] = []
    private var lastCitizenship = ""
    /// Gate-to-gate estimates by `WatchPayload.walkKey`, and the lookups still running.
    private var walks: [String: GateWalk.Estimate] = [:]
    private var measuring: Set<String> = []

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.send(AppModel.shared.flights, citizenship: AppModel.shared.settings.citizenship) }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }
}
