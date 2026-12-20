import Foundation

// Live positions from free community ADS-B networks, asked in turn, plus a small per-flight track of the fixes we saw.
//
// adsb.fi open data (https://adsb.fi, API https://github.com/adsbfi/opendata): no key, at most one request per second,
// personal and non-commercial use, and every use must credit adsb.fi with a link to its home page. adsb.lol
// (https://adsb.lol) answers in the same ADSBexchange v2 format; its terms for this use are not confirmed, so it stays
// off until you switch it on. OpenSky stays as the last fallback. Every fix keeps the name of the network it came from,
// so the provenance caption can say "as of 9:42 · adsb.fi".

/// A free network that answers "where is this aircraft now" by its 24-bit address.
enum ADSBNetwork: String, CaseIterable, Codable {
    case adsbFi, adsbLol, openSky

    /// Saved with each fix and shown in the provenance caption. Proper names, not translated.
    var sourceLabel: String {
        switch self {
        case .adsbFi: return "adsb.fi"
        case .adsbLol: return "adsb.lol"
        case .openSky: return "OpenSky ADS-B"
        }
    }

    /// The network's home page, for the credit its terms ask for.
    var homepage: URL {
        switch self {
        case .adsbFi: return URL(string: "https://adsb.fi")!
        case .adsbLol: return URL(string: "https://adsb.lol")!
        case .openSky: return URL(string: "https://opensky-network.org")!
        }
    }

    /// Shortest gap between two requests to the network. adsb.fi allows one request per second; adsb.lol publishes no
    /// fixed limit, so it gets the same courtesy. OpenSky keeps its own caching in `OpenSky.position`.
    var minSpacing: TimeInterval {
        switch self {
        case .adsbFi, .adsbLol: return 1.1
        case .openSky: return 0
        }
    }

    /// The lookup by hex address, for the networks that speak the ADSBexchange v2 format.
    func url(hex: String) -> URL? {
        let code = hex.lowercased().urlCode
        guard code.count == 6 else { return nil }
        switch self {
        case .adsbFi: return URL(string: "https://opendata.adsb.fi/api/v2/hex/\(code)")
        case .adsbLol: return URL(string: "https://api.adsb.lol/v2/hex/\(code)")
        case .openSky: return nil
        }
    }

    /// Networks to ask, in order: adsb.fi, then adsb.lol, then OpenSky, each only when switched on.
    static func order(adsbFi: Bool, adsbLol: Bool, openSky: Bool) -> [ADSBNetwork] {
        var out: [ADSBNetwork] = []
        if adsbFi { out.append(.adsbFi) }
        if adsbLol { out.append(.adsbLol) }
        if openSky { out.append(.openSky) }
        return out
    }

    /// True for a source label written by one of these networks.
    static func isADSB(_ source: String) -> Bool { allCases.contains { $0.sourceLabel == source } }
}

/// One position report, with the squawk code when the network sends it.
struct ADSBFix: Hashable {
    var position: LivePosition
    var squawk: String?
}

/// Reads ADSBexchange v2 style answers ({"ac": [...], "now": ...}) as sent by adsb.fi and adsb.lol. Pure, for tests.
enum ADSBParser {
    /// A fix older than this is not used at all.
    static let maxAge: TimeInterval = 60 * 60
    /// A fix this fresh is good enough to stop asking the next network.
    static let freshEnough: TimeInterval = 60

    /// The answer's own clock. adsb.fi and adsb.lol send milliseconds; readsb files send seconds.
    static func answerTime(_ root: JSONDict, received: Date) -> Date {
        guard let n = root.num("now"), n > 0 else { return received }
        return Date(timeIntervalSince1970: n > 100_000_000_000 ? n / 1000 : n)
    }

    /// The aircraft with this hex address from an answer, as a fix. Nil when it isn't there, has no position or the
    /// position is more than an hour old.
    static func fix(from json: Any, hex: String, source: String, received: Date) -> ADSBFix? {
        guard let root = json as? JSONDict else { return nil }
        let list = (root["ac"] as? [JSONDict]) ?? (root["aircraft"] as? [JSONDict]) ?? []
        let want = hex.lowercased()
        func key(_ e: JSONDict) -> String { (e.str("hex") ?? "").lowercased().replacingOccurrences(of: "~", with: "") }
        guard let e = list.first(where: { key($0) == want }) else { return nil }
        let now = answerTime(root, received: received)

        var lat = e.num("lat"), lon = e.num("lon")
        var seen = e.num("seen_pos") ?? e.num("seen") ?? 0
        if lat == nil || lon == nil, let last = e.dict("lastPosition") {
            lat = last.num("lat")
            lon = last.num("lon")
            seen = last.num("seen_pos") ?? seen
        }
        guard let la = lat, let lo = lon, (-90...90).contains(la), (-180...180).contains(lo), !(la == 0 && lo == 0),
              seen >= 0, seen <= maxAge else { return nil }

        // "alt_baro": "ground" on the ground, a number in feet in the air.
        let onGround = (e["alt_baro"] as? String)?.lowercased() == "ground" || e.bool("gnd") == true
        let altitude = onGround ? nil : (e.num("alt_baro") ?? e.num("alt_geom"))
        let squawk = e.str("squawk")?.trimmingCharacters(in: .whitespaces)
        let position = LivePosition(lat: la, lon: lo, altitudeFt: altitude,
                                    groundSpeedKt: e.num("gs"),
                                    trackDeg: e.num("track") ?? e.num("true_heading"),
                                    verticalRateFpm: e.num("baro_rate") ?? e.num("geom_rate"),
                                    onGround: onGround,
                                    reportedAt: now.addingTimeInterval(-seen),
                                    source: source)
        return ADSBFix(position: position, squawk: (squawk?.isEmpty ?? true) ? nil : squawk)
    }

    /// The freshest of several fixes; on a tie the one asked first (the preferred network) wins.
    static func freshest(_ fixes: [ADSBFix]) -> ADSBFix? {
        var best: ADSBFix?
        for next in fixes {
            if let b = best, next.position.reportedAt <= b.position.reportedAt { continue }
            best = next
        }
        return best
    }

    static func isFreshEnough(_ fix: ADSBFix, now: Date) -> Bool {
        now.timeIntervalSince(fix.position.reportedAt) <= freshEnough
    }
}

/// Keeps requests to one network at least `minSpacing` apart, even when several refreshes ask at once.
actor ADSBRequestSpacer {
    static let shared = ADSBRequestSpacer()
    private var nextSlot: [String: Date] = [:]

    /// Seconds to wait before a request when the next free slot is `slot` (pure, for tests).
    static func wait(slot: Date?, now: Date) -> TimeInterval {
        guard let slot else { return 0 }
        return max(0, slot.timeIntervalSince(now))
    }

    /// Takes the next free slot for `key` and sleeps until it comes. The slot is taken before sleeping, so callers queue.
    func reserve(_ key: String, spacing: TimeInterval) async {
        guard spacing > 0 else { return }
        let now = Date()
        let wait = Self.wait(slot: nextSlot[key], now: now)
        nextSlot[key] = now.addingTimeInterval(wait + spacing)
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
    }
}

/// Asks the switched-on networks in turn for one aircraft and keeps the freshest fix.
enum LivePositions {
    static func fix(hex: String, networks: [ADSBNetwork]) async -> ADSBFix? {
        let code = hex.lowercased().urlCode
        guard code.count == 6 else { return nil }
        var found: [ADSBFix] = []
        for n in networks {
            guard let f = await fetch(n, hex: code) else { continue }
            found.append(f)
            if ADSBParser.isFreshEnough(f, now: .now) { break }
        }
        return ADSBParser.freshest(found)
    }

    static func fix(hex: String, settings: AppSettings) async -> ADSBFix? {
        await fix(hex: hex, networks: settings.liveNetworks)
    }

    private static func fetch(_ n: ADSBNetwork, hex: String) async -> ADSBFix? {
        switch n {
        case .openSky:
            return await OpenSky.position(icao24: hex).map { ADSBFix(position: $0, squawk: nil) }
        case .adsbFi, .adsbLol:
            guard let url = n.url(hex: hex) else { return nil }
            // A repeat within 10 s comes from memory and needs no slot.
            if await HTTP.gate.fresh(HTTP.cacheKey(url, headers: [:])) == nil {
                await ADSBRequestSpacer.shared.reserve(n.rawValue, spacing: n.minSpacing)
            }
            guard let j = try? await HTTP.json(url, ttl: 10) else { return nil }
            return ADSBParser.fix(from: j, hex: hex, source: n.sourceLabel, received: .now)
        }
    }

    /// Whether to ask for this flight's position now: from 15 minutes before the earlier of its scheduled and expected
    /// departure, until an ADS-B landing has been seen or an hour after its expected arrival. Wider than the schedule's
    /// own phase, so a schedule feed that runs late doesn't hide the takeoff or the landing.
    static func shouldPoll(_ f: Flight, now: Date, landingSeen: Bool) -> Bool {
        guard f.phase != .cancelled, f.aircraft?.icao24?.isEmpty == false, !landingSeen else { return false }
        let start = min(f.departure.scheduled, f.departure.best).addingTimeInterval(-15 * 60)
        let end = max(f.arrival.scheduled, f.arrival.best).addingTimeInterval(60 * 60)
        if f.position?.onGround == true, f.arrival.actual != nil { return false }
        return now >= start && now <= end
    }
}

// MARK: - Recorded track

/// One stored fix. Short keys keep the file small.
struct TrackPoint: Codable, Hashable {
    var t: Date
    var lat: Double
    var lon: Double
    /// Barometric altitude, feet; nil on the ground.
    var alt: Double?
    /// Ground speed, knots.
    var gs: Double?
    /// Track over the ground, degrees.
    var trk: Double?
    var gnd: Bool
    var sqk: String?
    var src: String?

    var coord: Coord { Coord(lat: lat, lon: lon) }

    init(t: Date, lat: Double, lon: Double, alt: Double? = nil, gs: Double? = nil, trk: Double? = nil, gnd: Bool = false,
         sqk: String? = nil, src: String? = nil) {
        self.t = t; self.lat = lat; self.lon = lon; self.alt = alt; self.gs = gs; self.trk = trk; self.gnd = gnd
        self.sqk = sqk; self.src = src
    }

    init(_ fix: ADSBFix) {
        let p = fix.position
        self.init(t: p.reportedAt, lat: p.lat, lon: p.lon, alt: p.altitudeFt, gs: p.groundSpeedKt, trk: p.trackDeg,
                  gnd: p.onGround, sqk: fix.squawk, src: p.source)
    }
}

/// The fixes seen for one flight, thinned to about one every 30 to 60 seconds.
struct FlightTrack: Codable, Hashable {
    var points: [TrackPoint] = []
    /// Time of the newest point.
    var updatedAt: Date

    /// Points closer together than this are dropped unless something that matters changed.
    static let minSpacing: TimeInterval = 30
    /// Past this many points the middle of the track is thinned.
    static let maxPoints = 2_000

    init(points: [TrackPoint] = [], updatedAt: Date? = nil) {
        self.points = points
        self.updatedAt = updatedAt ?? points.last?.t ?? .distantPast
    }

    /// Adds a fix unless it is older than the last one, or within 30 seconds of it with nothing new: the on-ground state,
    /// the squawk, or reaching takeoff-roll speed on the ground are always kept, because the milestones read them.
    @discardableResult
    mutating func append(_ p: TrackPoint) -> Bool {
        if let last = points.last {
            guard p.t > last.t else { return false }
            let rollStarted = p.gnd && last.gnd && (p.gs ?? 0) >= ADSBMilestones.rollSpeedKt && (last.gs ?? 0) < ADSBMilestones.rollSpeedKt
            let changed = p.gnd != last.gnd || p.sqk != last.sqk || rollStarted
            if p.t.timeIntervalSince(last.t) < Self.minSpacing && !changed { return false }
        }
        points.append(p)
        updatedAt = max(updatedAt, p.t)
        if points.count > Self.maxPoints { points = Self.decimate(points) }
        return true
    }

    /// Drops every second point that marks no change, keeping the first and last.
    static func decimate(_ pts: [TrackPoint]) -> [TrackPoint] {
        guard pts.count > 2 else { return pts }
        var out: [TrackPoint] = [pts[0]]
        for i in 1..<(pts.count - 1) {
            let p = pts[i], prev = pts[i - 1], next = pts[i + 1]
            let marks = p.gnd != prev.gnd || p.gnd != next.gnd || p.sqk != prev.sqk
            if marks || i % 2 == 0 { out.append(p) }
        }
        out.append(pts[pts.count - 1])
        return out
    }

    /// Coordinates to draw, at most `limit` of them, keeping the first and last.
    func drawable(limit: Int = 600) -> [Coord] {
        guard points.count > limit, limit > 1 else { return points.map(\.coord) }
        let step = Double(points.count - 1) / Double(limit - 1)
        return (0..<limit).map { points[Int((Double($0) * step).rounded())].coord }
    }
}

/// How long tracks are kept. Pure, for tests.
enum TrackRetention {
    static let keepDays: Double = 30

    /// Your own flights that aren't cancelled (they're in Passport once flown) keep their track; anything else, a friend's
    /// flight, a cancelled or deleted one, goes 30 days after its last point.
    static func keeps(_ track: FlightTrack, flight: Flight?, now: Date) -> Bool {
        if let f = flight, !f.isFriend, f.phase != .cancelled { return true }
        return now.timeIntervalSince(track.updatedAt) < keepDays * 86_400
    }

    static func prune(_ tracks: [UUID: FlightTrack], flights: [Flight], now: Date) -> [UUID: FlightTrack] {
        let byID = Dictionary(flights.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return tracks.filter { keeps($0.value, flight: byID[$0.key], now: now) }
    }
}

/// Tracks on disk, in their own file keyed by flight ID, apart from the flights file the widgets read.
@MainActor
final class TrackStore: ObservableObject {
    static let shared = TrackStore()

    @Published private(set) var tracks: [UUID: FlightTrack] = [:]
    private var dirty = false

    static var fileURL: URL { SharedStore.directory.appendingPathComponent("tracks.json") }

    private init() {
        if let d = try? Data(contentsOf: Self.fileURL), let t = try? SharedStore.decoder.decode([UUID: FlightTrack].self, from: d) {
            tracks = t
        }
    }

    func track(_ id: UUID) -> FlightTrack? { tracks[id] }

    /// Adds a fix to a flight's track (thinned). Saved by `save()`.
    func record(_ fix: ADSBFix, for id: UUID) {
        var t = tracks[id] ?? FlightTrack(updatedAt: fix.position.reportedAt)
        if t.append(TrackPoint(fix)) {
            tracks[id] = t
            dirty = true
        }
    }

    func remove(_ id: UUID) {
        guard tracks.removeValue(forKey: id) != nil else { return }
        dirty = true
    }

    func prune(flights: [Flight], now: Date = .now) {
        let kept = TrackRetention.prune(tracks, flights: flights, now: now)
        guard kept.count != tracks.count else { return }
        tracks = kept
        dirty = true
    }

    /// Writes the tracks off the main thread when anything changed since the last save.
    func save() async {
        guard dirty else { return }
        dirty = false
        let snapshot = tracks, url = Self.fileURL
        await Task.detached(priority: .utility) {
            if let d = try? SharedStore.encoder.encode(snapshot) { try? d.write(to: url, options: .atomic) }
        }.value
    }

    /// Screenshot runs only: a made-up track for each demo flight in the air, so the flown line can be captured.
    func seedForScreenshots(_ flights: [Flight], now: Date = .now) {
        for f in flights where f.source == .demo && !f.isFriend && FlightClock.phase(f, at: now) == .enRoute {
            tracks[f.id] = DemoTrack.track(for: f, now: now)
        }
    }

    /// Screenshot runs only (`-contrail.shot.replay`, `-contrail.shot.replays`): a whole made-up recorded flight for each
    /// finished demo flight, so the replay can be captured.
    func seedReplaysForScreenshots(_ flights: [Flight], now: Date = .now) {
        for f in flights where f.source == .demo && !f.isFriend && tracks[f.id] == nil {
            let ph = FlightClock.phase(f, at: now)
            guard ph == .landed || ph == .arrived else { continue }
            tracks[f.id] = FlightReplay.demoTrack(for: f)
        }
    }
}

/// A made-up but plausible track for a demo flight: a takeoff roll, a departure that swings off the great circle and
/// rejoins it, then cruise up to where the plane is estimated now. Used only by screenshot runs and tests.
enum DemoTrack {
    static func track(for f: Flight, now: Date) -> FlightTrack {
        let a = f.departure.airport.coordinate
        let end = FlightClock.position(f, at: now).coord
        let takeoff = FlightClock.takeoff(f)
        var t = FlightTrack()
        // Ground roll: two fixes on the runway, the second past 60 kt.
        t.append(TrackPoint(t: takeoff.addingTimeInterval(-70), lat: a.lat, lon: a.lon, gs: 18, gnd: true, src: "Demo"))
        t.append(TrackPoint(t: takeoff.addingTimeInterval(-20), lat: a.lat, lon: a.lon, gs: 118, gnd: true, src: "Demo"))
        let span = max(60, now.timeIntervalSince(takeoff))
        let steps = max(2, Int(span / 60))
        let bearing = GeoMath.bearing(a, end)
        for i in 0...steps {
            let frac = Double(i) / Double(steps)
            let base = GeoMath.interpolate(a, end, frac)
            // Up to about 60 km to the side early on, back on the line at the end.
            let side = 60 * sin(.pi * min(1, frac * 1.6)) * (1 - frac)
            let c = GeoMath.destination(from: base, bearingDeg: bearing + 90, distanceKm: side)
            let alt = min(37_000, 1_500 + frac * 400_000)
            t.append(TrackPoint(t: takeoff.addingTimeInterval(span * frac), lat: c.lat, lon: c.lon, alt: alt,
                                gs: min(480, 160 + frac * 3_000), trk: bearing, gnd: false, src: "Demo"))
        }
        return t
    }
}
