import Foundation

/// One boarding gate from OpenStreetMap (`aeroway=gate`).
struct GateRecord: Codable, Hashable {
    /// Raw `ref` tag, e.g. "B12", "12", "A1;A2".
    var ref: String
    /// Raw `terminal` tag when mapped.
    var terminal: String?
    var lat: Double
    var lon: Double
    var coordinate: Coord { Coord(lat: lat, lon: lon) }
}

/// Pure parsing and matching, kept apart from the network so it can be unit tested.
enum GateMatcher {
    /// Finds the gate for a flight's gate string.
    ///
    /// Both sides are reduced with `GateNormalizer` (case, spaces, "Gate" word, leading zeros), then compared
    /// under every plausible spelling:
    /// - the query as typed ("B12") and, when the flight gives a terminal, with that terminal stripped ("12");
    /// - the OSM ref as mapped ("12") and with its own `terminal` tag prefixed ("B" + "12" = "B12") or stripped.
    /// A ref holding several gates ("A1;A2", "A1,A2") counts as each of them; ranges ("A1-A9") are ignored on purpose.
    /// If several gates match (e.g. "12" in two terminals) the one whose terminal tag equals the flight's terminal wins,
    /// otherwise the first match.
    static func match(gate: String, terminal: String? = nil, in gates: [GateRecord]) -> GateRecord? {
        let wanted = keys(gate: gate, terminal: terminal)
        guard !wanted.isEmpty else { return nil }
        let hits = gates.filter { g in
            let own = refs(g.ref).flatMap { keys(gate: $0, terminal: g.terminal) }
            return !wanted.isDisjoint(with: own)
        }
        guard hits.count > 1, !GateNormalizer.normalizeTerminal(terminal).isEmpty else { return hits.first }
        let t = GateNormalizer.normalizeTerminal(terminal)
        return hits.first { GateNormalizer.normalizeTerminal($0.terminal) == t } ?? hits.first
    }

    /// Splits "A1;A2" / "A1,A2" into single refs.
    static func refs(_ ref: String) -> [String] {
        ref.split(whereSeparator: { $0 == ";" || $0 == "," }).map { String($0) }
    }

    /// All canonical spellings of one gate.
    static func keys(gate: String, terminal: String?) -> Set<String> {
        var out: Set<String> = []
        let plain = GateNormalizer.normalize(gate: gate)
        guard !plain.isEmpty else { return out }
        out.insert(plain)
        let t = GateNormalizer.normalizeTerminal(terminal)
        if !t.isEmpty {
            out.insert(GateNormalizer.normalize(gate: gate, terminal: terminal))
            // "12" in terminal "B" can also be written "B12".
            if t.count == 1 { out.insert(GateNormalizer.normalize(gate: t + plain)) }
        }
        return out
    }

    /// Reads an Overpass `out center tags` response. Elements without a ref or coordinate are dropped.
    static func parse(_ data: Data) -> [GateRecord] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let elements = root["elements"] as? [[String: Any]] else { return [] }
        var out: [GateRecord] = []
        for e in elements {
            guard let tags = e["tags"] as? [String: Any],
                  let ref = (tags["ref"] as? String) ?? (tags["name"] as? String), !ref.isEmpty else { continue }
            let center = e["center"] as? [String: Any]
            guard let lat = (e["lat"] as? Double) ?? (center?["lat"] as? Double),
                  let lon = (e["lon"] as? Double) ?? (center?["lon"] as? Double) else { continue }
            out.append(GateRecord(ref: ref, terminal: tags["terminal"] as? String, lat: lat, lon: lon))
        }
        return out
    }
}

/// Looks a gate up on OpenStreetMap through the Overpass API.
///
/// One request per airport: every gate within 4 km is fetched once, kept in memory and on disk (Caches, JSON,
/// 30-day TTL), and every later tap is answered from the cache. Failures return nil and never reach the UI.
///
/// Asks the same Overpass server as the airport guide (`AirportPlaces.endpoint`): the main overpass-api.de instance
/// asks apps that only read OSM data to go elsewhere.
actor GateLocator {
    static let shared = GateLocator()
    static let endpoint: String = AirportPlaces.endpoint

    private struct CacheFile: Codable { var fetched: Date; var gates: [GateRecord] }

    private let ttl: TimeInterval = 30 * 24 * 3600
    private var memory: [String: [GateRecord]] = [:]
    private var inFlight: [String: Task<[GateRecord]?, Never>] = [:]
    /// When a request last failed, so a flaky network does not turn every tap into a new request.
    private var failedAt: [String: Date] = [:]
    private let retryAfterFailure: TimeInterval = 5 * 60

    /// Coordinate of `gate` at the airport, or nil when OSM has no matching gate (or the request failed).
    func coordinate(forGate gate: String, terminal: String?, airportCode: String, near center: Coord) async -> Coord? {
        let known = await gates(airportCode: airportCode, near: center)
        return GateMatcher.match(gate: gate, terminal: terminal, in: known)?.coordinate
    }

    /// Every gate OSM maps at the airport (from the cache when it can), e.g. to place a terminal on the map.
    func knownGates(airportCode: String, near center: Coord) async -> [GateRecord] {
        await gates(airportCode: airportCode, near: center)
    }

    /// Puts known gates in the memory cache, so a lookup needs no network. Used for the screenshot scenario.
    func seed(airportCode: String, gates: [GateRecord]) {
        memory[airportCode.uppercased()] = gates
    }

    private func gates(airportCode: String, near center: Coord) async -> [GateRecord] {
        let key = airportCode.uppercased()
        if let hit = memory[key] { return hit }
        if let disk = readDisk(key) { memory[key] = disk; return disk }
        if let running = inFlight[key] { return await running.value ?? [] }
        if let failed = failedAt[key], Date().timeIntervalSince(failed) < retryAfterFailure { return [] }
        let task = Task { await GateLocator.fetch(near: center) }
        inFlight[key] = task
        let fetched = await task.value
        inFlight[key] = nil
        if fetched == nil { failedAt[key] = Date() } else { failedAt[key] = nil }
        if let fetched {
            memory[key] = fetched
            // An empty answer may be a partial Overpass hiccup: remember it for this launch only, never on disk.
            if !fetched.isEmpty { writeDisk(key, fetched) }
            return fetched
        }
        return []
    }

    // MARK: Network

    /// nil means the request failed (so the next launch may retry); [] means OSM has no gates there.
    private static func fetch(near c: Coord) async -> [GateRecord]? {
        let ql = "[out:json][timeout:10];(node[\"aeroway\"=\"gate\"](around:4000,\(c.lat),\(c.lon));way[\"aeroway\"=\"gate\"](around:4000,\(c.lat),\(c.lon)););out center tags;"
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let url = URL(string: endpoint),
              let body = ql.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.httpBody = Data("data=\(body)".utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Overpass asks clients to identify themselves; this names the app only.
        req.setValue("Contrail-iOS/1.0 (gate lookup; cached per airport)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await HTTP.session.data(for: req)
            guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
            return GateMatcher.parse(data)
        } catch {
            return nil
        }
    }

    // MARK: Disk cache

    private func fileURL(_ key: String) -> URL? {
        let safe = key.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("gates-\(safe).json")
    }

    private func readDisk(_ key: String) -> [GateRecord]? {
        guard let url = fileURL(key), let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data),
              Date().timeIntervalSince(file.fetched) < ttl else { return nil }
        return file.gates
    }

    private func writeDisk(_ key: String, _ gates: [GateRecord]) {
        guard let url = fileURL(key), let data = try? JSONEncoder().encode(CacheFile(fetched: Date(), gates: gates)) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
