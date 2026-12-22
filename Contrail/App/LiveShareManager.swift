import Foundation
import CryptoKit

/// Keeps this device's live pages (see LiveShare.swift) up to date: makes them, re-uploads after each refresh
/// while the flight changes, and stops them. Needs only a server address, not a sync key.
@MainActor
final class LiveShareManager: ObservableObject {
    static let shared = LiveShareManager()

    private static let keychainKey = "liveShares"

    @Published private(set) var records: [LiveShareRecord]
    /// Share id → when this device last sent the page its flight (this run of the app only).
    @Published private(set) var lastSent: [String: Date] = [:]
    /// Share id → hash of the last summary sent, so an unchanged flight isn't uploaded again.
    private var sent: [String: String] = [:]
    private var syncing = false

    private init() {
        records = Keychain.get(Self.keychainKey).flatMap { try? JSONDecoder().decode([LiveShareRecord].self, from: Data($0.utf8)) } ?? []
    }

    /// The live page for this flight, while it lasts.
    func record(for flightID: UUID, now: Date = .now) -> LiveShareRecord? {
        records.first { $0.flightID == flightID && $0.expiresAt > now }
    }

    /// A live page can be made: a server address is set.
    var isAvailable: Bool { BackendSync.shared.baseURL != nil }

    private func save() {
        let text = (try? JSONEncoder().encode(records)).flatMap { String(data: $0, encoding: .utf8) }
        Keychain.set(records.isEmpty ? nil : text, for: Self.keychainKey)
    }

    private func client(for r: LiveShareRecord) -> BackendClient? {
        URL(string: r.server).map { BackendClient(baseURL: $0, identity: nil) }
    }

    // MARK: Start and stop

    /// Makes a live page for the flight, or returns the one it already has.
    func start(_ f: Flight) async throws -> LiveShareRecord {
        if let r = record(for: f.id) { return r }
        guard let base = BackendSync.shared.baseURL else { throw LiveShareError.noServer }
        if let reason = LiveShare.unavailableReason(f) { throw reason }
        let c = BackendClient(baseURL: base, identity: nil)
        // An older server answers 404 for the share routes; say so plainly instead.
        let info = try await c.send(c.infoRequest(), as: BackendInfo.self)
        guard info.features.share == true else { throw LiveShareError.serverTooOld }
        var r = LiveShareRecord.make(flightID: f.id, server: base, expiresAt: LiveShare.expiry(for: f))
        r = try await upload(r, flight: f)
        records.removeAll { $0.flightID == f.id }
        records.append(r)
        save()
        return r
    }

    /// Ends the page on the server. The record is kept if the server can't be reached, so stopping can be tried again.
    func stop(flightID: UUID) async throws {
        struct Deleted: Decodable { var deleted: Bool }
        for r in records where r.flightID == flightID {
            if r.expiresAt > .now, let c = client(for: r) {
                _ = try await c.send(c.deleteShareRequest(shareID: r.shareID, writeToken: r.writeToken), as: Deleted.self)
            }
            drop(r.shareID)
        }
    }

    private func drop(_ shareID: String) {
        records.removeAll { $0.shareID == shareID }
        sent[shareID] = nil
        lastSent[shareID] = nil
        save()
    }

    /// The page's summary of this flight now, as it would be sent: with its recorded track, thinned to fit.
    static func plainSummary(for f: Flight, now: Date = .now) throws -> Data {
        try LiveShare.encodeFitted(LiveShare.summary(for: f, now: now, track: TrackStore.shared.track(f.id)))
    }

    /// Sends the flight to its page now, whether or not it changed since the last upload.
    func sendNow(_ f: Flight) async throws {
        guard let r = record(for: f.id) else { return }
        do {
            let updated = try await upload(r, flight: f)
            if let i = records.firstIndex(where: { $0.shareID == r.shareID }), records[i] != updated {
                records[i] = updated
                save()
            }
        } catch LiveShareError.ended {
            drop(r.shareID)
            throw LiveShareError.ended
        }
    }

    /// Screenshot runs only: a made-up live page for this flight, kept in memory and never sent or saved.
    func seedForScreenshots(flightID: UUID, now: Date = .now) {
        guard ScreenshotScenario.isActive, let base = URL(string: "https://contrail-backend.example.workers.dev") else { return }
        var r = LiveShareRecord.make(flightID: flightID, server: base, expiresAt: now.addingTimeInterval(14 * 3600))
        r.shareID = "Q29udHJhaWxEZW1vUGFnZQ"
        records.removeAll { $0.flightID == flightID }
        records.append(r)
        lastSent[r.shareID] = now.addingTimeInterval(-90)
    }

    // MARK: Updates

    /// Seals the flight's current summary and uploads it. Returns the record with the server's expiry.
    private func upload(_ r: LiveShareRecord, flight f: Flight) async throws -> LiveShareRecord {
        guard let c = client(for: r), let key = r.keyData else { throw LiveShareError.noServer }
        let plain = try Self.plainSummary(for: f)
        let blob = try LiveShare.seal(plain, key: key, shareID: r.shareID)
        do {
            let result = try await c.send(c.putShareRequest(shareID: r.shareID, writeToken: r.writeToken, blob: blob, arrival: f.arrival.best),
                                          as: LiveSharePutResult.self)
            var updated = r
            updated.expiresAt = Date(timeIntervalSince1970: result.expiresAt / 1000)
            sent[r.shareID] = Data(SHA256.hash(data: plain)).hexString
            lastSent[r.shareID] = .now
            return updated
        } catch {
            throw LiveShareError.from(error)
        }
    }

    /// Called after every refresh: sends each live page's flight again when it changed, and tidies up pages that
    /// ended or whose flight was deleted.
    func syncAll(_ flights: [Flight], now: Date = .now) async {
        guard !syncing, !records.isEmpty else { return }
        syncing = true
        defer { syncing = false }
        for r in records {
            if r.expiresAt <= now { drop(r.shareID); continue }
            guard let f = flights.first(where: { $0.id == r.flightID }) else {
                // The flight is gone from the app: stop its page too.
                try? await stop(flightID: r.flightID)
                continue
            }
            guard let plain = try? Self.plainSummary(for: f, now: now),
                  sent[r.shareID] != Data(SHA256.hash(data: plain)).hexString else { continue }
            do {
                let updated = try await upload(r, flight: f)
                if let i = records.firstIndex(where: { $0.shareID == r.shareID }), records[i] != updated {
                    records[i] = updated
                    save()
                }
            } catch LiveShareError.ended {
                drop(r.shareID)
            } catch BackendError.http(403, _) {
                // Another token owns this id now (it expired and was reused): it isn't ours any more.
                drop(r.shareID)
            } catch {
                // Offline or busy: the next refresh tries again.
            }
        }
    }
}
