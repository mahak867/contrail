import SwiftUI
import WatchConnectivity
import WatchKit
import WidgetKit

@main
struct ContrailWatchApp: App {
    @StateObject private var store = WatchStore.shared

    var body: some Scene {
        WindowGroup {
            WatchRoot()
                .environmentObject(store)
                .tint(Color(red: 0.95, green: 0.31, blue: 0.72))
        }
    }
}

/// Receives the phone's flight list over WatchConnectivity and keeps a copy for offline use.
final class WatchStore: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchStore()
    @Published var flights: [Flight] = []
    @Published var usesMiles = false
    /// Connection and passenger-rights facts the phone works out, keyed by flight ID.
    @Published var info: [String: WatchFlightInfo] = [:]

    func extras(for f: Flight) -> WatchFlightInfo? { info[f.id.uuidString] }

    /// Lives in the shared App Group container so the watch complications (ContrailWatchWidgets) can read it too.
    private var cacheURL: URL { SharedStore.flightsURL }
    private var legacyCacheURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("flights.json") }

    override init() {
        super.init()
        usesMiles = SharedStore.usesMiles
        info = SharedStore.loadWatchInfo()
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

    private func apply(_ ctx: [String: Any]) {
        guard let data = ctx["flights"] as? Data, let f = try? SharedStore.decoder.decode([Flight].self, from: data) else { return }
        try? data.write(to: cacheURL, options: .atomic)
        let miles = ctx["miles"] as? Bool ?? false
        SharedStore.usesMiles = miles
        // An older iPhone app sends no info; an empty list then clears what an earlier one sent.
        let infoData = ctx["info"] as? Data
        let newInfo = infoData.flatMap { try? SharedStore.decoder.decode([String: WatchFlightInfo].self, from: $0) } ?? [:]
        if let infoData, !newInfo.isEmpty {
            try? infoData.write(to: SharedStore.watchInfoURL, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: SharedStore.watchInfoURL)
        }
        WidgetCenter.shared.reloadAllTimelines()
        DispatchQueue.main.async {
            self.flights = f
            self.usesMiles = miles
            self.info = newInfo
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }
}

/// Vertical pages of upcoming flights; a gate change that arrives while the app is open taps the wrist.
struct WatchRoot: View {
    @EnvironmentObject var store: WatchStore
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [UUID] = []
    @State private var selection: UUID?
    /// Last departure gate seen per flight ("" = none yet), to spot changes.
    @State private var seenGates: [UUID: String] = [:]
    @State private var gateChangedAt: [UUID: Date] = [:]

    var body: some View {
        NavigationStack(path: $path) {
            TimelineView(.everyMinute) { ctx in
                let now = ctx.date
                let list = store.flights
                    .filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }
                    .sorted { $0.departure.best < $1.departure.best }
                if list.isEmpty {
                    ScrollView {
                        Label("Add flights in Contrail on your iPhone.", systemImage: "iphone")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } else {
                    TabView(selection: $selection) {
                        ForEach(list) { f in
                            WatchFlightPage(flight: f, info: store.extras(for: f), now: now, localGateChange: gateChangedAt[f.id]) { path.append(f.id) }
                                .tag(Optional(f.id))
                        }
                    }
                    .tabViewStyle(.verticalPage)
                }
            }
            .navigationDestination(for: UUID.self) { WatchFlightDetail(flightID: $0) }
        }
        .onAppear {
            checkGates(store.flights)
            if selection == nil { selection = SharedStore.featuredFlight(in: store.flights)?.id }
        }
        .onChange(of: store.flights) { _, new in checkGates(new) }
    }

    private func checkGates(_ flights: [Flight]) {
        var buzz = false
        for f in flights where !f.isFriend {
            let g = f.departure.gate ?? ""
            if let old = seenGates[f.id], old != g, !g.isEmpty, !FlightClock.phase(f).hasDeparted {
                if !old.isEmpty { gateChangedAt[f.id] = .now }
                buzz = true
            }
            seenGates[f.id] = g
        }
        if buzz && scenePhase == .active { WKInterfaceDevice.current().play(.notification) }
    }
}
