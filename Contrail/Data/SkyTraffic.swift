import Foundation

// The planes around a point, from adsb.fi's open data area query (https://github.com/adsbfi/opendata):
// GET https://opendata.adsb.fi/api/v3/lat/{lat}/lon/{lon}/dist/{nautical miles}. No key, at most one request per
// second (shared with the hex lookups through `ADSBRequestSpacer`), personal non-commercial use, and adsb.fi is credited
// with a link to https://adsb.fi wherever the planes are shown.

enum SkyTraffic {
    /// adsb.fi answers up to 250 nm; the sky view asks for 25.
    static let maxRadiusNm = 250.0
    /// How often the sky view asks again while it is on screen and in front (backing off after failures, see
    /// `nextDelay`). With the shared spacer that is still far under adsb.fi's one request a second.
    static let liveRefreshSeconds: TimeInterval = 5

    /// The area query for a point. Coordinates are rounded to four places (about 10 m), which is plenty for 25 nm.
    static func url(center: Coord, radiusNm: Double) -> URL? {
        guard (-90...90).contains(center.lat), (-180...180).contains(center.lon) else { return nil }
        let dist = Int(min(maxRadiusNm, max(1, radiusNm)).rounded())
        let s = String(format: "https://opendata.adsb.fi/api/v3/lat/%.4f/lon/%.4f/dist/%ld", locale: Locale(identifier: "en_US_POSIX"),
                       center.lat, center.lon, dist)
        return URL(string: s)
    }

    /// Asks adsb.fi for the planes within `radiusNm` of `center`: the planes (an empty list when the sky is empty), or
    /// why there is no answer. While adsb.fi is backing Contrail off (it answered 429 or 5xx), nothing is sent and the
    /// answer is `.busy`, never the last answer kept in memory: an old copy would come back looking fresh, and the sky
    /// view would show it as "updated just now" while the planes in it froze and then dropped out.
    static func fetch(around center: Coord, radiusNm: Double = SkyGeometry.radiusNm) async -> SkyFetch {
        guard let url = url(center: center, radiusNm: radiusNm) else { return .failed(.unreachable) }
        let key = HTTP.cacheKey(url, headers: [:])
        if await HTTP.gate.fresh(key) == nil {
            if await HTTP.gate.blockedError(url.host ?? "") != nil { return .failed(.busy) }
            await ADSBRequestSpacer.shared.reserve(ADSBNetwork.adsbFi.rawValue, spacing: ADSBNetwork.adsbFi.minSpacing)
        }
        do {
            let j = try await HTTP.json(url, ttl: 4)
            let found = SkyParser.planes(from: j, received: .now)
            // The plane details draw the path and the height and speed seen since Contrail opened.
            SkySessionLog.shared.record(found)
            return .planes(found)
        } catch NetError.notFound {
            return .planes([])
        } catch {
            return .failed(SkyFeedProblem.of(error))
        }
    }
}

/// Reads an ADSBexchange v2 style area answer ({"ac": [...], "now": ...}) into planes. Pure, for tests.
enum SkyParser {
    static func planes(from json: Any, received: Date) -> [SkyPlane] {
        guard let root = json as? JSONDict else { return [] }
        let list = (root["ac"] as? [JSONDict]) ?? (root["aircraft"] as? [JSONDict]) ?? []
        let now = ADSBParser.answerTime(root, received: received)
        var out: [SkyPlane] = []
        var seen = Set<String>()
        for e in list {
            let hex = (e.str("hex") ?? "").lowercased().replacingOccurrences(of: "~", with: "")
            guard !hex.isEmpty, let lat = e.num("lat"), let lon = e.num("lon"),
                  (-90...90).contains(lat), (-180...180).contains(lon), !(lat == 0 && lon == 0) else { continue }
            let age = e.num("seen_pos") ?? e.num("seen") ?? 0
            guard age >= 0, age <= ADSBParser.maxAge, seen.insert(hex).inserted else { continue }
            let onGround = (e["alt_baro"] as? String)?.lowercased() == "ground" || e.bool("gnd") == true
            let call = e.str("flight")?.trimmingCharacters(in: .whitespaces).uppercased()
            let reg = e.str("r")?.trimmingCharacters(in: .whitespaces)
            let type = e.str("t")?.trimmingCharacters(in: .whitespaces).uppercased()
            let squawk = e.str("squawk")?.trimmingCharacters(in: .whitespaces)
            let category = e.str("category")?.trimmingCharacters(in: .whitespaces).uppercased()
            let flags: Int? = e.num("dbFlags").flatMap { $0.isFinite && $0 >= 0 && $0 < 1_000_000 ? Int($0) : nil }
            out.append(SkyPlane(id: hex,
                                callsign: (call?.isEmpty ?? true) ? nil : call,
                                registration: (reg?.isEmpty ?? true) ? nil : reg,
                                typeCode: (type?.isEmpty ?? true) ? nil : type,
                                coordinate: Coord(lat: lat, lon: lon),
                                altitudeFt: onGround ? nil : (e.num("alt_geom") ?? e.num("alt_baro")),
                                trackDeg: e.num("track") ?? e.num("true_heading"),
                                groundSpeedKt: e.num("gs"),
                                onGround: onGround,
                                reportedAt: now.addingTimeInterval(-age),
                                verticalRateFpm: e.num("baro_rate") ?? e.num("geom_rate"),
                                squawk: (squawk?.isEmpty ?? true) ? nil : squawk,
                                emitterCategory: (category?.isEmpty ?? true) ? nil : category,
                                dbFlags: flags))
        }
        return out
    }
}

/// Made-up planes over San Francisco for screenshot runs and previews: no network, no location.
enum SkySample {
    static let observer = Coord(lat: 37.7793, lon: -122.4193)
    /// The way the sample observer faces, degrees from true north.
    static let heading = 300.0

    static func planes(now: Date) -> [SkyPlane] {
        func at(_ bearing: Double, _ km: Double) -> Coord {
            GeoMath.destination(from: observer, bearingDeg: bearing, distanceKm: km)
        }
        return [
            SkyPlane(id: "a1c0d1", callsign: "VLA12", registration: "N812VL", typeCode: "B789", coordinate: at(296, 9),
                     altitudeFt: 11_500, trackDeg: 275, groundSpeedKt: 310, onGround: false, reportedAt: now,
                     verticalRateFpm: 2_200, squawk: "2614"),
            SkyPlane(id: "a2b3c4", callsign: "UAL1544", registration: "N37502", typeCode: "B38M", coordinate: at(40, 14),
                     altitudeFt: 6_200, trackDeg: 120, groundSpeedKt: 240, onGround: false, reportedAt: now,
                     verticalRateFpm: 1_800),
            SkyPlane(id: "ab12ef", callsign: "ASA331", registration: "N928AK", typeCode: "B739", coordinate: at(155, 22),
                     altitudeFt: 23_000, trackDeg: 330, groundSpeedKt: 420, onGround: false, reportedAt: now,
                     verticalRateFpm: -1_500, squawk: "4521"),
            SkyPlane(id: "a7f001", callsign: "SWA2210", registration: "N8710M", typeCode: "B38M", coordinate: at(215, 31),
                     altitudeFt: 35_000, trackDeg: 140, groundSpeedKt: 455, onGround: false, reportedAt: now,
                     verticalRateFpm: 0),
            SkyPlane(id: "a0c9e2", callsign: "N172SF", registration: "N172SF", typeCode: "C172", coordinate: at(340, 5),
                     altitudeFt: 2_400, trackDeg: 20, groundSpeedKt: 105, onGround: false, reportedAt: now),
            SkyPlane(id: "a4d5e6", callsign: "DAL481", registration: "N381DN", typeCode: "A321", coordinate: at(95, 40),
                     altitudeFt: 29_000, trackDeg: 260, groundSpeedKt: 440, onGround: false, reportedAt: now,
                     verticalRateFpm: -64),
            // Coming straight at you, low and descending: it passes nearly overhead in about 20 s, for the heads-up.
            SkyPlane(id: "a5e7f2", callsign: "SKW5521", registration: "N621SK", typeCode: "E75L", coordinate: at(250, 2.3),
                     altitudeFt: 7_000, trackDeg: 70, groundSpeedKt: 220, onGround: false, reportedAt: now,
                     verticalRateFpm: -900),
            // A helicopter low over the bay (emitter category A7) and a military transport (adsb.fi's military
            // flag), so every filter chip has planes in the sample sky.
            SkyPlane(id: "a3b7c8", callsign: "N135LF", registration: "N135LF", typeCode: "EC35", coordinate: at(128, 11),
                     altitudeFt: 1_500, trackDeg: 40, groundSpeedKt: 100, onGround: false, reportedAt: now,
                     verticalRateFpm: 0, emitterCategory: "A7"),
            SkyPlane(id: "ae5c21", callsign: "RCH871", registration: nil, typeCode: "C17", coordinate: at(262, 33),
                     altitudeFt: 18_000, trackDeg: 200, groundSpeedKt: 400, onGround: false, reportedAt: now,
                     verticalRateFpm: 0, emitterCategory: "A5", dbFlags: 1),
        ]
    }

    /// The last two minutes of each sample plane, worked back along its track, so the trails show.
    static func trails(now: Date) -> SkyTrails {
        var t = SkyTrails()
        let current = planes(now: now)
        for back in stride(from: 120.0, through: 10, by: -10) {
            let earlier = current.map { p -> SkyPlane in
                var q = p
                let km = (p.groundSpeedKt ?? 0) * SkyGeometry.kmPerNm * back / 3_600
                q.coordinate = GeoMath.destination(from: p.coordinate, bearingDeg: (p.trackDeg ?? 0) + 180, distanceKm: km)
                if let a = p.altitudeFt { q.altitudeFt = max(0, a - (p.verticalRateFpm ?? 0) * back / 60) }
                q.reportedAt = now.addingTimeInterval(-back)
                return q
            }
            t.record(earlier, now: now)
        }
        return t
    }

    /// The pass the sample sky announces.
    static func headsUp(now: Date) -> SkyPass? {
        SkyMotion.nextHeadsUp(planes(now: now), observer: observer, now: now, announced: [])
    }

    /// The first sample plane is drawn as one of your own flights, so the route line shows.
    static let route = SkyRoute(from: "SFO", to: "NRT", flightNumber: "VL 12", friendName: nil)

    static func sightings(now: Date) -> [SkySighting] {
        var s = SkyGeometry.overhead(planes(now: now), from: observer, now: now)
        if let i = s.firstIndex(where: { $0.plane.callsign == "VLA12" }) { s[i].route = route }
        return s
    }
}
