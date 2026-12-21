import Foundation

/// Fetches the airport guide's places from OpenStreetMap through a public Overpass API server, and caches them hard.
///
/// - One request per airport per day at most, whatever happens: every attempt (answered or not) is written to disk
///   with its time, and no new request goes out for that airport for 24 hours.
/// - An answer is kept for 7 days (places in a terminal change slowly), an empty answer for 1 day.
/// - When a request fails, the last answer is still shown, however old.
/// - Places are only looked up in the week before a flight (`AirportGuide.shouldLoad`).
///
/// The server is overpass.private.coffee, whose listing on the OpenStreetMap wiki invites use in any project. The main
/// overpass-api.de instance asks apps that only read OSM data to go elsewhere, so the guide doesn't use it.
/// Data is © OpenStreetMap contributors under the ODbL; the guide says so wherever it shows it.
actor AirportPlaces {
    static let shared = AirportPlaces()

    enum Answer: Equatable {
        case loaded(GuideData)
        case failed
    }

    static let endpoint = "https://overpass.private.coffee/api/interpreter"
    static let freshFor: TimeInterval = 7 * 24 * 3600
    static let emptyFreshFor: TimeInterval = 24 * 3600
    static let minimumGap: TimeInterval = 24 * 3600

    /// What is on disk for one airport.
    struct CacheFile: Codable, Equatable {
        /// When a request last went out, answered or not.
        var attempted: Date
        /// When the kept answer came back.
        var fetched: Date?
        var data: GuideData?
    }

    /// The cache's rules, pure so they can be unit tested.
    enum Policy {
        enum Decision: Equatable {
            /// Use what is kept, no request.
            case cached(GuideData)
            /// Too soon to ask again and nothing kept.
            case failed
            /// Send a request.
            case fetch
        }

        static func decide(_ file: CacheFile?, now: Date) -> Decision {
            guard let file else { return .fetch }
            if let data = file.data, let fetched = file.fetched {
                let ttl = data.places.isEmpty ? AirportPlaces.emptyFreshFor : AirportPlaces.freshFor
                if now.timeIntervalSince(fetched) < ttl { return .cached(data) }
            }
            if now.timeIntervalSince(file.attempted) < AirportPlaces.minimumGap {
                if let data = file.data { return .cached(data) }
                return .failed
            }
            return .fetch
        }

        /// The file after a request: the new answer when there is one, else the old one kept.
        static func record(_ old: CacheFile?, answer: GuideData?, now: Date) -> CacheFile {
            var f = old ?? CacheFile(attempted: now)
            f.attempted = now
            if let answer { f.fetched = now; f.data = answer }
            return f
        }
    }

    private var memory: [String: GuideData] = [:]
    private var inFlight: [String: Task<GuideData?, Never>] = [:]

    func guide(airportCode: String, near center: Coord) async -> Answer {
        let key = airportCode.uppercased()
        if let hit = memory[key] { return .loaded(hit) }
        // Screenshot runs and UI tests never reach the network: seeded airports only, the rest have nothing.
        if ScreenshotScenario.isActive { return .loaded(GuideData(places: [], terminals: [])) }
        if let running = inFlight[key] { return (await running.value).map(Answer.loaded) ?? .failed }
        let old = readDisk(key)
        switch Policy.decide(old, now: Date()) {
        case .cached(let data):
            memory[key] = data
            return .loaded(data)
        case .failed:
            return .failed
        case .fetch:
            break
        }
        // Written before the request goes out, so a crash or a quit mid-request still counts as today's attempt.
        writeDisk(key, Policy.record(old, answer: nil, now: Date()))
        let task = Task { await AirportPlaces.fetch(near: center) }
        inFlight[key] = task
        let answer = await task.value
        inFlight[key] = nil
        let file = Policy.record(old, answer: answer, now: Date())
        writeDisk(key, file)
        if let data = file.data {
            memory[key] = data
            return .loaded(data)
        }
        return .failed
    }

    /// Puts places in the memory cache, so no request is made. Used for the screenshot scenario.
    func seed(airportCode: String, data: GuideData) {
        memory[airportCode.uppercased()] = data
    }

    // MARK: Network

    private static func fetch(near c: Coord) async -> GuideData? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let url = URL(string: endpoint),
              let body = AirportGuide.overpassQuery(near: c).addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 30
        req.httpBody = Data("data=\(body)".utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Names the app only, as Overpass servers ask.
        req.setValue("Contrail-iOS/1.0 (airport guide; at most one request per airport per day)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, resp) = try await HTTP.session.data(for: req)
            guard let code = (resp as? HTTPURLResponse)?.statusCode, (200..<300).contains(code) else { return nil }
            return AirportGuide.parse(data)
        } catch {
            return nil
        }
    }

    // MARK: Disk cache

    private func fileURL(_ key: String) -> URL? {
        let safe = key.filter { $0.isLetter || $0.isNumber }
        guard !safe.isEmpty else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("airport-guide-\(safe).json")
    }

    private func readDisk(_ key: String) -> CacheFile? {
        guard let url = fileURL(key), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CacheFile.self, from: data)
    }

    private func writeDisk(_ key: String, _ file: CacheFile) {
        guard let url = fileURL(key), let data = try? JSONEncoder().encode(file) else { return }
        try? data.write(to: url, options: .atomic)
    }
}
