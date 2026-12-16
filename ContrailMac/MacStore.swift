import Foundation
import SwiftUI
import WidgetKit

/// Everything the menu bar, the window and the desktop widget show. Flights come from two places: the list your
/// iPhone keeps on your own sync server (read-only here), and flights you looked up on this Mac. Both are saved where
/// the desktop widget reads them.
@MainActor
final class MacStore: ObservableObject {
    @Published private(set) var syncedFlights: [Flight]
    @Published private(set) var localFlights: [Flight]
    @Published private(set) var now = Date()
    @Published private(set) var lastSync: Date? = nil
    @Published private(set) var lastError: String? = nil
    @Published private(set) var isRefreshing = false
    @Published private(set) var serverAddress: String
    @Published private(set) var hasSyncKey: Bool
    @Published private(set) var hasProviderKey: Bool
    @Published var selectedID: UUID? = nil
    @Published var alertsOn: Bool {
        didSet {
            defaults.set(alertsOn, forKey: K.alerts)
            if alertsOn { MacNotifier.shared.requestPermission() }
        }
    }

    private enum K {
        static let server = "mac.serverAddress"
        static let syncKey = "contrail.mac.syncKey"
        static let providerKey = "contrail.mac.aerodataboxKey"
        static let alerts = "mac.alertsOn"
        static let feedSince = "mac.feedSince"
        static let version = "mac.syncVersion"
        static let sent = "mac.sentAlerts"
        static let lastSync = "mac.lastSync"
        static let syncedFile = "mac-synced.json"
        static let localFile = "mac-local.json"
    }

    private let defaults = UserDefaults.standard
    private var timer: Timer?
    private var lastAttempt: Date?
    private var lastCheck: Date?
    private var sentAlerts: [String]
    private var published: [Flight]?

    /// Unit tests run inside the app: no network, no Keychain, no notifications then.
    static var isRunningTests: Bool { ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil }

    init() {
        let d = UserDefaults.standard
        let testing = Self.isRunningTests
        serverAddress = d.string(forKey: K.server) ?? ""
        hasSyncKey = testing ? false : Keychain.get(K.syncKey) != nil
        hasProviderKey = testing ? false : Keychain.get(K.providerKey) != nil
        alertsOn = d.object(forKey: K.alerts) as? Bool ?? true
        sentAlerts = d.stringArray(forKey: K.sent) ?? []
        lastSync = d.object(forKey: K.lastSync) as? Date
        syncedFlights = testing ? [] : Self.read(K.syncedFile)
        localFlights = testing ? [] : Self.read(K.localFile)
        if !testing { start() }
    }

    // MARK: What the views show

    var flights: [Flight] { MacUpcoming.combined(synced: syncedFlights, local: localFlights) }
    var featured: Flight? { SharedStore.featuredFlight(in: flights, now: now) }
    var upcoming: [Flight] { MacUpcoming.list(flights, now: now) }
    var past: [Flight] { MacUpcoming.past(flights, now: now) }
    var menuTitle: String { MacMenuBar.title(for: featured, now: now) }
    var selected: Flight? { selectedID.flatMap { id in flights.first { $0.id == id } } }
    var isSyncConfigured: Bool { hasSyncKey && MacSyncClient.normalizedBaseURL(serverAddress) != nil }
    func isLocal(_ id: UUID) -> Bool { localFlights.contains { $0.id == id } }

    // MARK: Running

    private func start() {
        MacNotifier.shared.setUp(askPermission: alertsOn)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        publishForWidgets()
        Task { await refresh() }
    }

    private func tick() {
        now = Date()
        guard !isRefreshing else { return }
        let since = lastAttempt.map { now.timeIntervalSince($0) } ?? .infinity
        let providerDue = hasProviderKey && localFlights.contains { MacSchedule.needsProviderRefresh($0, now: now) }
        if since >= MacSchedule.syncInterval || (providerDue && since >= 60) {
            Task { await refresh() }
        }
    }

    func refresh() async {
        guard !isRefreshing, !Self.isRunningTests else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastAttempt = Date()
        let before = flights
        let previousCheck = lastCheck ?? Date()
        var errors: [String] = []

        if let client = syncClient() {
            do {
                try await pullSync(client)
                lastSync = Date()
                defaults.set(lastSync, forKey: K.lastSync)
            } catch {
                errors.append(error.localizedDescription)
            }
        }
        if let key = Keychain.get(K.providerKey), !key.isEmpty {
            let provider = AeroDataBoxProvider(apiKey: key)
            for f in localFlights where MacSchedule.needsProviderRefresh(f, now: Date()) {
                do {
                    let fresh = try await provider.refresh(f)
                    if let i = localFlights.firstIndex(where: { $0.id == f.id }) { localFlights[i] = MacFlightMerge.apply(fresh, onto: f) }
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
        }
        lastError = errors.first
        now = Date()
        save()
        notify(old: before, previousCheck: previousCheck)
        lastCheck = now
    }

    private func syncClient() -> MacSyncClient? {
        guard let url = MacSyncClient.normalizedBaseURL(serverAddress), let raw = Keychain.get(K.syncKey),
              let key = MacSyncKey(exported: raw) else { return nil }
        return MacSyncClient(baseURL: url, key: key)
    }

    private func pullSync(_ c: MacSyncClient) async throws {
        let since = defaults.double(forKey: K.feedSince)
        let feed = try await c.send(c.feedRequest(since: since), as: MacFeed.self)
        let known = defaults.object(forKey: K.version) as? Int
        if known == nil || feed.sync?.version != known {
            let got = try await c.flights()
            if let list = got.flights { syncedFlights = MacFlightMerge.combine(remote: list, current: syncedFlights) }
            defaults.set(got.version, forKey: K.version)
        }
        // Statuses the server's own flight checks fetched since last time, applied like a refresh.
        var newest = since
        for s in feed.statuses {
            newest = max(newest, s.fetchedAt)
            let at = Date(timeIntervalSince1970: s.fetchedAt / 1000)
            for (i, f) in syncedFlights.enumerated() where f.source == .live && MacFeedPick.watchKey(for: f) == s.key {
                guard (f.lastUpdated ?? .distantPast) < at, let fresh = MacFeedPick.pick(statusJSON: s.data, for: f, fetchedAt: at) else { continue }
                syncedFlights[i] = MacFlightMerge.apply(fresh, onto: f)
            }
        }
        defaults.set(newest, forKey: K.feedSince)
    }

    private func notify(old: [Flight], previousCheck: Date) {
        guard alertsOn, !old.isEmpty else { return }
        let alerts = MacAlerts.changes(old: old, new: flights, previousCheck: previousCheck, now: now)
            .filter { !sentAlerts.contains($0.key) }
        guard !alerts.isEmpty else { return }
        for a in alerts { MacNotifier.shared.post(a) }
        sentAlerts = Array((sentAlerts + alerts.map(\.key)).suffix(300))
        defaults.set(sentAlerts, forKey: K.sent)
    }

    // MARK: Settings

    /// Saves the server and sync key. Returns a message to show when either is wrong.
    func connect(server raw: String, syncKey text: String) -> String? {
        guard let url = MacSyncClient.normalizedBaseURL(raw) else { return MacSyncError.badURL.localizedDescription }
        guard let key = MacSyncKey(exported: text) else {
            return String(localized: "That isn't a Contrail sync key. Copy it again from the other device.")
        }
        Keychain.set(key.exportString, for: K.syncKey)
        serverAddress = url.absoluteString
        defaults.set(serverAddress, forKey: K.server)
        hasSyncKey = true
        resetSyncState()
        Task { await refresh() }
        return nil
    }

    func disconnect() {
        Keychain.set(nil, for: K.syncKey)
        serverAddress = ""
        defaults.removeObject(forKey: K.server)
        hasSyncKey = false
        resetSyncState()
        syncedFlights = []
        lastError = nil
        save()
    }

    private func resetSyncState() {
        defaults.removeObject(forKey: K.version)
        defaults.removeObject(forKey: K.feedSince)
        defaults.removeObject(forKey: K.lastSync)
        lastSync = nil
    }

    func setProviderKey(_ raw: String) {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(key.isEmpty ? nil : key, for: K.providerKey)
        hasProviderKey = !key.isEmpty
    }

    // MARK: Flights on this Mac

    func lookup(number: String, day: Date) async throws -> [Flight] {
        guard let key = Keychain.get(K.providerKey), !key.isEmpty else { throw NetError.noKey }
        guard FlightNumber.parse(number) != nil else { throw NetError.notFound }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let comps = cal.dateComponents([.year, .month, .day], from: day)
        return try await AeroDataBoxProvider(apiKey: key).lookupAll(number: FlightNumber.display(number), day: comps)
    }

    func add(_ f: Flight) {
        localFlights.append(f)
        selectedID = f.id
        save()
    }

    func removeLocal(_ id: UUID) {
        localFlights.removeAll { $0.id == id }
        if selectedID == id { selectedID = nil }
        save()
    }

    /// contrail://open?id=<uuid>, from the desktop widget.
    func open(_ url: URL) {
        guard url.scheme == "contrail", let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value.flatMap(UUID.init(uuidString:)) else { return }
        selectedID = id
    }

    // MARK: Disk

    private static func url(_ name: String) -> URL { SharedStore.directory.appendingPathComponent(name) }

    private static func read(_ name: String) -> [Flight] {
        guard let data = try? Data(contentsOf: url(name)) else { return [] }
        return (try? SharedStore.decoder.decode([Flight].self, from: data)) ?? []
    }

    private func save() {
        guard !Self.isRunningTests else { return }
        if let d = try? SharedStore.encoder.encode(syncedFlights) { try? d.write(to: Self.url(K.syncedFile), options: .atomic) }
        if let d = try? SharedStore.encoder.encode(localFlights) { try? d.write(to: Self.url(K.localFile), options: .atomic) }
        publishForWidgets()
    }

    /// The combined list goes where the desktop widget reads it; the widget reloads only when it changed.
    private func publishForWidgets() {
        let all = flights
        guard all != published else { return }
        published = all
        SharedStore.saveFlights(all)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
