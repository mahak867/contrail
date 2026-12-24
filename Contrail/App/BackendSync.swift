import Foundation
import SwiftUI
import CryptoKit

/// Runs the optional sync server: shared flight list and settings, the server's flight-status cache, and email import.
/// Off until a server address and a sync key are both set (Settings › Sync and email import).
@MainActor
final class BackendSync: ObservableObject {
    static let shared = BackendSync()

    private static let urlKey = "backend.url"
    private static let keychainKey = "backend.syncKey"
    private static let watchKey = "backend.watch"
    private static let shareKeyKey = "backend.shareProviderKey"
    private static let ledgerKey = "backend.ledger"
    private static let versionKey = "backend.syncVersion"
    private static let feedSinceKey = "backend.feedSince"
    private static let watchSentKey = "backend.watchSent"
    private static let providerKeySentKey = "backend.providerKeySent"
    private static let addressKey = "backend.importAddress"
    private static let lastSyncKey = "backend.lastSync"

    private let defaults = SharedStore.defaults

    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: Self.urlKey) } }
    @Published private(set) var identity: SyncIdentity?
    /// Let the server check your flights on a schedule and keep one fresh copy for all your devices.
    @Published var watchEnabled: Bool { didSet { defaults.set(watchEnabled, forKey: Self.watchKey) } }
    /// Send your AeroDataBox key to your server, only when the server has no key of its own.
    @Published var shareProviderKey: Bool { didSet { defaults.set(shareProviderKey, forKey: Self.shareKeyKey) } }
    @Published private(set) var info: BackendInfo?
    @Published private(set) var importAddress: String?
    @Published private(set) var lastSync: Date?
    @Published private(set) var lastError: String?
    @Published private(set) var isSyncing = false

    private var lastRun: Date?

    private init() {
        let d = SharedStore.defaults
        serverURL = d.string(forKey: Self.urlKey) ?? ""
        watchEnabled = d.object(forKey: Self.watchKey) as? Bool ?? true
        shareProviderKey = d.bool(forKey: Self.shareKeyKey)
        identity = Keychain.get(Self.keychainKey).flatMap { SyncIdentity(exported: $0) }
        importAddress = d.string(forKey: Self.addressKey)
        lastSync = d.object(forKey: Self.lastSyncKey) as? Date
    }

    var baseURL: URL? { serverURL.isEmpty ? nil : BackendClient.normalizedBaseURL(serverURL) }
    var isConfigured: Bool { baseURL != nil && identity != nil }
    private var client: BackendClient? { baseURL.map { BackendClient(baseURL: $0, identity: identity) } }

    // MARK: Setup

    /// Checks the address answers like a Contrail server and saves it.
    func connect(to raw: String) async -> Bool {
        guard let url = BackendClient.normalizedBaseURL(raw) else {
            lastError = BackendError.badURL.errorDescription
            return false
        }
        let c = BackendClient(baseURL: url, identity: identity)
        do {
            let i = try await c.send(c.infoRequest(), as: BackendInfo.self)
            guard i.api == 1 else { throw BackendError.decoding }
            info = i
            if url.absoluteString != serverURL { resetServerState() }
            serverURL = url.absoluteString
            lastError = nil
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    func disconnect() {
        serverURL = ""
        info = nil
        resetServerState()
    }

    func createKey() { use(SyncIdentity.generate()) }

    /// Joins the devices that share this key. Returns false when the text isn't a Contrail sync key.
    func join(_ text: String) -> Bool {
        guard let id = SyncIdentity(exported: text) else { return false }
        use(id)
        return true
    }

    /// Forgets the key on this device only. Your other devices and the server copy are untouched.
    func forgetKey() {
        Keychain.set(nil, for: Self.keychainKey)
        identity = nil
        resetServerState()
    }

    /// Deletes everything the server holds for this key, then forgets it here.
    func deleteServerData() async -> Bool {
        guard let c = client, identity != nil else { return false }
        do {
            struct Done: Decodable { var deleted: Bool }
            _ = try await c.send(c.deleteDataRequest(), as: Done.self)
            forgetKey()
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    private func use(_ id: SyncIdentity) {
        Keychain.set(id.exportString, for: Self.keychainKey)
        identity = id
        resetServerState()
    }

    /// What we remember about a server or key: start over so nothing from the old one leaks into the new one.
    private func resetServerState() {
        for k in [Self.ledgerKey, Self.versionKey, Self.feedSinceKey, Self.watchSentKey, Self.providerKeySentKey, Self.addressKey, Self.lastSyncKey] {
            defaults.removeObject(forKey: k)
        }
        importAddress = nil
        lastSync = nil
    }

    // MARK: Sync

    /// Called from every refresh. At most once a minute unless `force`.
    func syncIfConfigured(model: AppModel, force: Bool = false) async {
        guard isConfigured, !isSyncing else { return }
        if !force, let last = lastRun, Date().timeIntervalSince(last) < 60 { return }
        lastRun = Date()
        isSyncing = true
        defer { isSyncing = false }
        do {
            try await run(model: model)
            lastError = nil
            lastSync = Date()
            defaults.set(lastSync, forKey: Self.lastSyncKey)
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func run(model: AppModel) async throws {
        guard let c = client, let identity else { return }
        if info == nil { info = try await c.send(c.infoRequest(), as: BackendInfo.self) }
        let since = defaults.double(forKey: Self.feedSinceKey)
        let feed = try await c.send(c.feedRequest(since: since), as: FeedResponse.self)

        // 1. The flight list and settings, first: a status applied before the merge would count as a local edit made
        // now and win over an edit just made on another device (a seat, a note), undoing it.
        try await syncDocument(c, identity: identity, model: model, remoteVersion: feed.sync?.version ?? 0)

        // 2. Statuses the server already fetched, applied on top of the merged list as if this device had refreshed,
        // alerts included.
        if watchEnabled, !model.settings.useDemoData {
            var newest = since
            for s in feed.statuses {
                newest = max(newest, s.fetchedAt)
                let at = Date(timeIntervalSince1970: s.fetchedAt / 1000)
                for f in model.flights where f.source == .live && BackendClient.watchKey(for: f) == s.key {
                    if let fresh = BackendClient.pick(statusJSON: s.data, for: f, fetchedAt: at) { model.applyFetched(fresh, to: f.id, observedAt: at) }
                }
            }
            defaults.set(newest, forKey: Self.feedSinceKey)
        }

        // 3. Which flights the server should check.
        if let info, info.features.watch { try await syncWatches(c, info: info, model: model) }

        // 4. Email import.
        if let info, info.features.email {
            if importAddress == nil, let r = c.putInboxRequest() {
                importAddress = try await c.send(r, as: InboxAddress.self).address
                defaults.set(importAddress, forKey: Self.addressKey)
            }
            if feed.inbox > 0 { try await fetchInbox(c, identity: identity, model: model) }
        }
        model.persist()
    }

    private func syncDocument(_ c: BackendClient, identity: SyncIdentity, model: AppModel, remoteVersion: Int) async throws {
        let oldLedger = defaults.data(forKey: Self.ledgerKey).flatMap { try? JSONDecoder().decode(SyncLedger.self, from: $0) } ?? SyncLedger()
        let known = defaults.integer(forKey: Self.versionKey)
        // What the document is built from. The requests below suspend, and the flights or settings may change
        // meanwhile (a flight added, a seat edited); `apply` keeps those changes instead of the merged copy.
        let sentFlights = model.flights, sentSettings = model.settings
        let local = SyncMerge.localDocument(flights: sentFlights, settings: sentSettings, ledger: oldLedger, now: Date())
        guard local.changed || remoteVersion != known else { return }

        var state = try await c.send(c.getSyncRequest(), as: SyncState.self)
        for attempt in 0..<3 {
            var merged = local.doc
            if let blob = state.blob {
                let remote = try SyncMerge.decode(try SyncCrypto.open(blob, identity: identity))
                merged = SyncMerge.merge(local: local.doc, remote: remote)
            }
            let sealed = try SyncCrypto.seal(try SyncMerge.encode(merged), identity: identity)
            do {
                let put = try await c.send(c.putSyncRequest(baseVersion: state.version, blob: sealed), as: SyncPutResult.self)
                let applied = SyncMerge.apply(merged, localFlights: model.flights, localSettings: model.settings,
                                              sentFlights: sentFlights, sentSettings: sentSettings)
                if applied.flights != model.flights { model.flights = applied.flights }
                if applied.settings != model.settings { model.settings = applied.settings }
                defaults.set(try JSONEncoder().encode(applied.ledger), forKey: Self.ledgerKey)
                defaults.set(put.version, forKey: Self.versionKey)
                return
            } catch BackendError.conflict(let current) where attempt < 2 {
                // Another device saved first: merge with its copy and try again.
                state = current
            }
        }
    }

    private func syncWatches(_ c: BackendClient, info: BackendInfo, model: AppModel) async throws {
        let items = watchEnabled && !model.settings.useDemoData ? BackendClient.watchItems(for: model.flights) : []
        let fingerprint = (try? JSONEncoder().encode(items)).map(sha256Hex) ?? ""
        if defaults.string(forKey: Self.watchSentKey) != fingerprint {
            struct Watching: Decodable { var watching: [String] }
            _ = try await c.send(c.putWatchRequest(items), as: Watching.self)
            defaults.set(fingerprint, forKey: Self.watchSentKey)
        }
        // The user's own key goes to the server only when the server has none and they turned sharing on.
        let key = model.apiKey ?? ""
        let wantKey = watchEnabled && shareProviderKey && info.features.watchNeedsKey && !key.isEmpty
        let keyPrint = wantKey ? sha256Hex(Data(key.utf8)) : ""
        if defaults.string(forKey: Self.providerKeySentKey) ?? "" != keyPrint {
            struct OK: Decodable {}
            if wantKey { _ = try await c.send(c.putProviderKeyRequest(key), as: OK.self) } else { _ = try await c.send(c.deleteProviderKeyRequest(), as: OK.self) }
            defaults.set(keyPrint, forKey: Self.providerKeySentKey)
        }
    }

    private func fetchInbox(_ c: BackendClient, identity: SyncIdentity, model: AppModel) async throws {
        let inbox = try await c.send(c.getInboxRequest(), as: InboxResponse.self)
        guard !inbox.items.isEmpty else { return }
        var candidates: [ImportCandidate] = []
        for item in inbox.items {
            // An item this key can't open (sealed for an older key) is dropped with the rest.
            guard let plain = try? SyncCrypto.openInbox(item.box, identity: identity),
                  let payload = try? JSONDecoder().decode(EmailPayload.self, from: plain) else { continue }
            candidates += payload.candidates.compactMap { $0.importCandidate() }
        }
        struct Acked: Decodable { var deleted: Int }
        _ = try await c.send(c.ackInboxRequest(inbox.items.map(\.id)), as: Acked.self)
        let name = String(localized: "your forwarded email")
        if var pending = model.pendingSharedImport {
            pending.candidates += candidates
            model.pendingSharedImport = pending
        } else {
            model.pendingSharedImport = SharedImport(fileName: name, candidates: candidates)
        }
    }
}

private func sha256Hex(_ data: Data) -> String { Data(SHA256.hash(data: data)).hexString }
