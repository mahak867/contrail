import SwiftUI
import WatchConnectivity
import WatchKit
import WidgetKit

@main
struct ContrailWatchApp: App {
    @StateObject private var store = WatchStore.shared

    init() {
        WatchRefreshIntent.onRun = { WatchStore.shared.requestRefresh() }
    }

    var body: some Scene {
        WindowGroup {
            WatchRoot()
                .environmentObject(store)
                .tint(WatchStyle.route)
        }
        // A complication wake-up from the iPhone launches the app in the background: take what is waiting, then
        // let the system suspend it again.
        .backgroundTask(.watchConnectivity) {
            await WatchStore.shared.receivePending()
        }

        // Long-look notifications, one per kind of alert the iPhone sends (mirrored to the watch).
        WKNotificationScene(controller: GateNotificationController.self, category: WatchNotificationCategory.gate.rawValue)
        WKNotificationScene(controller: BoardingNotificationController.self, category: WatchNotificationCategory.boarding.rawValue)
        WKNotificationScene(controller: DelayNotificationController.self, category: WatchNotificationCategory.delay.rawValue)
        WKNotificationScene(controller: CancelledNotificationController.self, category: WatchNotificationCategory.cancelled.rawValue)
        WKNotificationScene(controller: DivertedNotificationController.self, category: WatchNotificationCategory.diverted.rawValue)
        WKNotificationScene(controller: GeneralNotificationController.self, category: WatchNotificationCategory.general.rawValue)
        WKNotificationScene(controller: CombinedNotificationController.self, category: WatchNotificationCategory.combined.rawValue)
    }
}

/// Plays a haptic "word" (WatchHaptics) on the wrist.
enum WatchHapticPlayer {
    static func type(_ t: WatchHapticTap) -> WKHapticType {
        switch t {
        case .notification: return .notification
        case .directionUp: return .directionUp
        case .directionDown: return .directionDown
        case .success: return .success
        case .failure: return .failure
        case .retry: return .retry
        case .start: return .start
        case .stop: return .stop
        case .click: return .click
        }
    }

    static func play(_ kind: WatchAlertKind) {
        var at: TimeInterval = 0
        for step in WatchHaptics.pattern(for: kind) {
            at += step.delay
            let t = type(step.tap)
            DispatchQueue.main.asyncAfter(deadline: .now() + at) { WKInterfaceDevice.current().play(t) }
        }
    }
}

/// News for one flight that arrived while the app was open.
struct WatchAlertEvent: Equatable {
    var flightID: UUID
    var kind: WatchAlertKind
    var at: Date
}

/// Receives the phone's flight list over WatchConnectivity and keeps a copy for offline use.
final class WatchStore: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchStore()
    @Published var flights: [Flight] = []
    @Published var usesMiles = false
    /// Connection and passenger-rights facts the phone works out, keyed by flight ID.
    @Published var info: [String: WatchFlightInfo] = [:]
    /// When the iPhone last sent anything, for the "last known" line when it has gone quiet.
    @Published var lastSync: Date?
    /// The latest news while the app is open: the page flashes it and the wrist gets its tap.
    @Published var lastAlert: WatchAlertEvent?
    /// A refresh asked of the iPhone is running.
    @Published var refreshing = false

    func extras(for f: Flight) -> WatchFlightInfo? { info[f.id.uuidString] }

    func alert(for id: UUID) -> WatchAlertEvent? { lastAlert?.flightID == id ? lastAlert : nil }

    /// Lives in the shared App Group container so the watch complications (ContrailWatchWidgets) can read it too.
    private var cacheURL: URL { SharedStore.flightsURL }
    private var legacyCacheURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("flights.json") }
    private static let lastSyncKey = "watch.lastSync"

    override init() {
        super.init()
        usesMiles = SharedStore.usesMiles
        info = SharedStore.loadWatchInfo()
        let t = SharedStore.defaults.double(forKey: Self.lastSyncKey)
        lastSync = t > 0 ? Date(timeIntervalSince1970: t) : nil
        // Prefer the shared container; fall back to the pre-App-Group copy in Documents and migrate it.
        if let d = try? Data(contentsOf: cacheURL), let f = try? SharedStore.decoder.decode([Flight].self, from: d) {
            flights = f
        } else if let d = try? Data(contentsOf: legacyCacheURL), let f = try? SharedStore.decoder.decode([Flight].self, from: d) {
            flights = f
            try? d.write(to: cacheURL, options: .atomic)
        }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    // MARK: Receiving

    /// The whole list (application context).
    private func apply(_ ctx: [String: Any]) {
        guard let data = ctx[WatchSync.flightsKey] as? Data, let f = try? SharedStore.decoder.decode([Flight].self, from: data) else { return }
        try? data.write(to: cacheURL, options: .atomic)
        let miles = ctx[WatchSync.milesKey] as? Bool ?? false
        SharedStore.usesMiles = miles
        // An older iPhone app sends no info; an empty list then clears what an earlier one sent.
        let infoData = ctx[WatchSync.infoKey] as? Data
        let newInfo = infoData.flatMap { try? SharedStore.decoder.decode([String: WatchFlightInfo].self, from: $0) } ?? [:]
        if let infoData, !newInfo.isEmpty {
            try? infoData.write(to: SharedStore.watchInfoURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: SharedStore.watchInfoURL)
        }
        let synced = WatchSync.sentAt(ctx) ?? Date()
        SharedStore.defaults.set(synced.timeIntervalSince1970, forKey: Self.lastSyncKey)
        WidgetCenter.shared.reloadAllTimelines()
        DispatchQueue.main.async {
            self.publish(f, hint: nil)
            self.usesMiles = miles
            self.info = newInfo
            self.lastSync = synced
        }
    }

    /// One flight from a complication wake-up, merged into the cached list.
    private func applyFeatured(_ u: WatchSync.Featured) {
        let cached = (try? Data(contentsOf: cacheURL)).flatMap { try? SharedStore.decoder.decode([Flight].self, from: $0) } ?? []
        let merged = WatchSync.merge(u.flight, into: cached)
        if let data = try? SharedStore.encoder.encode(merged) { try? data.write(to: cacheURL, options: .atomic) }
        var newInfo = SharedStore.loadWatchInfo()
        newInfo[u.flight.id.uuidString] = u.info
        if let d = try? SharedStore.encoder.encode(newInfo) { try? d.write(to: SharedStore.watchInfoURL, options: .atomic) }
        if let m = u.miles { SharedStore.usesMiles = m }
        let synced = u.sentAt ?? Date()
        SharedStore.defaults.set(synced.timeIntervalSince1970, forKey: Self.lastSyncKey)
        // The face first: this is what the wake-up is for.
        WidgetCenter.shared.reloadAllTimelines()
        let hint = u.alert.map { WatchAlertEvent(flightID: u.flight.id, kind: $0, at: Date()) }
        DispatchQueue.main.async {
            self.publish(merged, hint: hint)
            self.info = newInfo
            if let m = u.miles { self.usesMiles = m }
            self.lastSync = synced
        }
    }

    /// Swaps in the new list and works out the one tap it deserves, comparing each of your flights before and after.
    /// The iPhone's own verdict (`hint`) is used when the watch had no earlier copy of that flight to compare with.
    private func publish(_ new: [Flight], hint: WatchAlertEvent?) {
        let now = Date()
        var before: [UUID: WatchPushSnapshot] = [:]
        for f in flights where !f.isFriend { before[f.id] = WatchPushSnapshot(f, now: now) }
        let after = new.filter { !$0.isFriend }.map { WatchPushSnapshot($0, now: now) }
        flights = new
        if let found = WatchHaptics.strongest(old: before, new: after) {
            lastAlert = WatchAlertEvent(flightID: found.flightID, kind: found.kind, at: now)
        } else if let hint, before[hint.flightID] == nil {
            lastAlert = hint
        }
    }

    /// Called from the WatchConnectivity background task: activates the session and waits (up to 20 seconds) until
    /// everything the iPhone queued has been delivered to the delegate.
    func receivePending() async {
        guard WCSession.isSupported() else { return }
        let s = WCSession.default
        if s.delegate == nil { s.delegate = self }
        if s.activationState != .activated { s.activate() }
        for _ in 0..<40 {
            if s.activationState == .activated && !s.hasContentPending { break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    // MARK: Asking the iPhone

    var canRefresh: Bool { WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isReachable }

    /// Asks the iPhone to check every flight now. The answer arrives as a new context; the reply only ends the spinner.
    func requestRefresh() {
        guard canRefresh else {
            DispatchQueue.main.async { self.refreshing = false }
            return
        }
        DispatchQueue.main.async { self.refreshing = true }
        WCSession.default.sendMessage([WatchSync.requestKey: WatchSync.refreshRequest], replyHandler: { _ in
            DispatchQueue.main.async { self.refreshing = false }
        }, errorHandler: { _ in
            DispatchQueue.main.async { self.refreshing = false }
        })
    }

    // MARK: WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }

    /// Complication wake-ups (and any queued transfer) from the iPhone.
    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        if let u = WatchSync.readFeatured(userInfo) { applyFeatured(u) } else { apply(userInfo) }
    }
}

/// Vertical pages of upcoming flights; news that arrives while the app is open taps the wrist in its own pattern.
struct WatchRoot: View {
    @EnvironmentObject var store: WatchStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [UUID] = []
    @State private var selection: UUID?
    /// When the app saw each flight's gate move while open, for the orange gate tile.
    @State private var gateChangedAt: [UUID: Date] = [:]

    var body: some View {
        NavigationStack(path: $path) {
            TimelineView(.everyMinute) { ctx in
                let now = ctx.date
                let list = store.flights
                    .filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }
                    .sorted { $0.departure.best < $1.departure.best }
                if list.isEmpty {
                    WatchEmptyView(lastSync: store.lastSync, now: now)
                } else {
                    TabView(selection: $selection) {
                        ForEach(list) { f in
                            WatchFlightPage(flight: f, info: store.extras(for: f), now: now, localGateChange: gateChangedAt[f.id],
                                            alert: store.alert(for: f.id), lastSync: store.lastSync) { path.append(f.id) }
                                .tag(Optional(f.id))
                        }
                    }
                    .tabViewStyle(.verticalPage)
                }
            }
            .navigationDestination(for: UUID.self) { WatchFlightDetail(flightID: $0) }
        }
        .onAppear {
            if selection == nil { selection = SharedStore.featuredFlight(in: store.flights)?.id }
        }
        .onChange(of: store.lastAlert) { _, a in
            guard let a else { return }
            if a.kind == .gateChange { gateChangedAt[a.flightID] = a.at }
            // Custom taps only while Contrail is in front; the system's notification tap covers the rest.
            guard scenePhase == .active, Date().timeIntervalSince(a.at) < 10 else { return }
            WatchHapticPlayer.play(a.kind)
            withAnimation(.spring(response: 0.45, dampingFraction: 0.8)) { selection = a.flightID }
        }
    }
}

/// No flights yet, or none left: where to add them, and how old the last word from the iPhone is.
struct WatchEmptyView: View {
    var lastSync: Date?
    var now: Date

    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                Image(systemName: "airplane.departure").font(.title2).foregroundStyle(WatchStyle.route)
                    .accessibilityHidden(true)
                Label("Add flights in Contrail on your iPhone.", systemImage: "iphone")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let t = WatchFreshness.offlineText(lastSync: lastSync, now: now) {
                    Label(t, systemImage: "iphone.slash").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
        }
    }
}
