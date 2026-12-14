import Foundation
import CryptoKit

// Live pages: share one flight as a web page anyone can open in a browser, served by your own Contrail server
// (backend/src/share.ts). Pure and tested in LiveShareTests.
//
// The app makes a random share id (16 bytes), a random page key (32 bytes) and a random write token (32 bytes).
// It seals a small summary of the flight with AES-256-GCM and uploads only the ciphertext. The link is
// https://<server>/s/<id>#<key>: a browser never sends the #fragment, so the server never has the key.
// The write token stays on this device and is the only way to update or stop the page.
//
// The summary holds the flight number, airline, route, times, gates, terminals, status, delay and position.
// Never the seat, cabin, booking code, notes, travel reason or anyone's name.

/// What the page shows. Times are milliseconds since 1970, the airports' time zones are IANA names.
struct LiveShareSummary: Codable, Equatable {
    struct End: Codable, Equatable {
        var code: String
        var city: String
        var tz: String
        var sched: Int64
        var est: Int64?
        var act: Int64?
        var terminal: String?
        var gate: String?
        /// Minutes late (negative: early) against the schedule.
        var delay: Int
    }

    struct Position: Codable, Equatable {
        var lat: Double
        var lon: Double
        var alt: Double?
        var kt: Double?
        var hdg: Double?
        var at: Int64
    }

    var v: Int = 1
    var number: String
    var airline: String
    var airlineCode: String
    /// A `FlightPhase` raw value.
    var status: String
    var dep: End
    var arr: End
    var pos: Position?
    /// When the times or status were last confirmed.
    var updated: Int64
}

/// One live page this device made. Kept in the Keychain, because the write token controls the page.
struct LiveShareRecord: Codable, Equatable, Identifiable {
    var flightID: UUID
    /// 22 characters, base64url of 16 random bytes.
    var shareID: String
    /// 43 characters, base64url of the 32-byte AES key.
    var pageKey: String
    /// 64 hex digits. The server stores only its SHA-256.
    var writeToken: String
    /// The server's base address, as it was when the page was made.
    var server: String
    var expiresAt: Date

    var id: String { shareID }
    var link: URL? { URL(string: server).flatMap { LiveShare.link(base: $0, shareID: shareID, pageKey: pageKey) } }
    var keyData: Data? { Data(base64URL: pageKey).flatMap { $0.count == 32 ? $0 : nil } }

    /// A new page with fresh random id, key and token.
    static func make(flightID: UUID, server: URL, expiresAt: Date) -> LiveShareRecord {
        LiveShareRecord(flightID: flightID, shareID: LiveShare.random(16).base64URLString, pageKey: LiveShare.random(32).base64URLString,
                        writeToken: LiveShare.random(32).hexString, server: server.absoluteString, expiresAt: expiresAt)
    }
}

/// The server's answer to an upload.
struct LiveSharePutResult: Decodable, Equatable {
    var id: String
    var updatedAt: Double
    /// Milliseconds since 1970.
    var expiresAt: Double
}

enum LiveShareError: LocalizedError, Equatable {
    case noServer, serverTooOld, ended, tooEarly, full

    var errorDescription: String? {
        switch self {
        case .noServer: return String(localized: "Add your Contrail server in Settings › Sync and email import first.")
        case .serverTooOld: return String(localized: "Your server needs an update for live pages. Redeploy it as described in its README.")
        case .ended: return String(localized: "This flight landed more than 6 hours ago, so its live page has ended.")
        case .tooEarly: return String(localized: "You can make a live page up to 30 days before the flight lands.")
        case .full: return String(localized: "Your server has too many live pages right now. Try again later.")
        }
    }

    /// The server's refusals that mean something specific for live pages.
    static func from(_ error: Error) -> Error {
        guard let backend = error as? BackendError, case .http(let code, let what) = backend else { return error }
        switch (code, what) {
        case (410, _): return LiveShareError.ended
        case (404, .some("not_found")), (405, _): return LiveShareError.serverTooOld
        case (503, .some("too_many_shares")): return LiveShareError.full
        case (400, .some("bad_arrival")): return LiveShareError.tooEarly
        default: return error
        }
    }
}

enum LiveShare {
    /// The page stays up this long after landing (the server enforces the same).
    static let grace: TimeInterval = 6 * 3600
    /// The server refuses landing times further ahead than this.
    static let maxAhead: TimeInterval = 30 * 86400
    static let aadPrefix = "contrail-share-v1:"

    static func random(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func isValidShareID(_ s: String) -> Bool {
        s.count == 22 && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    /// Landing (best known arrival) plus 6 hours.
    static func expiry(for f: Flight) -> Date { f.arrival.best.addingTimeInterval(grace) }

    /// Nil when a page can be made now, otherwise why not.
    static func unavailableReason(_ f: Flight, now: Date = .now) -> LiveShareError? {
        if expiry(for: f) <= now { return .ended }
        if f.arrival.best.timeIntervalSince(now) > maxAhead { return .tooEarly }
        return nil
    }

    /// https://<server>/s/<id>#<key>
    static func link(base: URL, shareID: String, pageKey: String) -> URL? {
        guard isValidShareID(shareID), var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return nil }
        while c.path.hasSuffix("/") { c.path.removeLast() }
        c.path += "/s/\(shareID)"
        c.query = nil
        c.fragment = pageKey
        return c.url
    }

    private static func ms(_ d: Date) -> Int64 { Int64((d.timeIntervalSince1970 * 1000).rounded()) }

    private static func end(_ e: FlightEndpoint) -> LiveShareSummary.End {
        let city = e.airport.city.isEmpty ? e.airport.name : e.airport.city
        func clean(_ s: String?) -> String? {
            guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
            return String(t.prefix(12))
        }
        return .init(code: e.airport.code, city: String(city.prefix(60)), tz: e.airport.tz, sched: ms(e.scheduled), est: e.revised.map(ms),
                     act: e.actual.map(ms), terminal: clean(e.terminal), gate: clean(e.gate), delay: e.delayMinutes)
    }

    /// The minimal summary the page shows. Nothing personal: see the note at the top of this file.
    static func summary(for f: Flight, now: Date = .now) -> LiveShareSummary {
        let phase = FlightClock.phase(f, at: now)
        var pos: LiveShareSummary.Position?
        if let p = f.position, !p.onGround, now.timeIntervalSince(p.reportedAt) < 30 * 60, phase == .enRoute || phase == .taxiOut {
            pos = .init(lat: (p.lat * 1000).rounded() / 1000, lon: (p.lon * 1000).rounded() / 1000, alt: p.altitudeFt, kt: p.groundSpeedKt,
                        hdg: p.trackDeg, at: ms(p.reportedAt))
        }
        let confirmed = [f.stamp(.status), f.stamp(.depTime), f.stamp(.arrTime)].compactMap { $0?.observedAt }.max() ?? f.lastUpdated ?? now
        let code = f.airlineIATA.isEmpty ? String(f.number.prefix(2)) : f.airlineIATA
        return LiveShareSummary(number: f.number, airline: String(f.airlineName.prefix(60)), airlineCode: code, status: phase.rawValue,
                                dep: end(f.departure), arr: end(f.arrival), pos: pos, updated: ms(min(confirmed, now)))
    }

    static func encode(_ s: LiveShareSummary) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(s)
    }

    /// AES-256-GCM, base64 of nonce + ciphertext + tag, bound to the share id. `nonce` is only fixed in tests.
    static func seal(_ plain: Data, key: Data, shareID: String, nonce: AES.GCM.Nonce? = nil) throws -> String {
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: key), nonce: nonce, authenticating: Data((aadPrefix + shareID).utf8))
        guard let combined = box.combined else { throw BackendError.crypto }
        return combined.base64EncodedString()
    }

    /// What the page does in the browser, here for tests.
    static func open(_ blob: String, key: Data, shareID: String) throws -> Data {
        guard let data = Data(base64Encoded: blob) else { throw BackendError.crypto }
        return try AES.GCM.open(try AES.GCM.SealedBox(combined: data), using: SymmetricKey(data: key), authenticating: Data((aadPrefix + shareID).utf8))
    }
}

extension BackendClient {
    /// PUT /v1/share/<id> with the page's own write token, never the sync key's token.
    func putShareRequest(shareID: String, writeToken: String, blob: String, arrival: Date) -> URLRequest {
        struct Body: Encodable { var arrival: Int; var blob: String }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        let body = (try? e.encode(Body(arrival: Int(arrival.timeIntervalSince1970), blob: blob))) ?? Data("{}".utf8)
        var r = request("PUT", "/v1/share/\(shareID)", json: body, authorized: false)
        r.setValue("Bearer \(writeToken)", forHTTPHeaderField: "Authorization")
        return r
    }

    func deleteShareRequest(shareID: String, writeToken: String) -> URLRequest {
        var r = request("DELETE", "/v1/share/\(shareID)", authorized: false)
        r.setValue("Bearer \(writeToken)", forHTTPHeaderField: "Authorization")
        return r
    }
}
