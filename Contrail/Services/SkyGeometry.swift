import Foundation

// "What's that plane?": the aircraft over you, placed in your sky by direction and height above the horizon.
// Everything here is pure (no location, network or UI), so the geometry and the matching are unit-tested.

/// One aircraft from an area query, as the sky view needs it.
struct SkyPlane: Identifiable, Hashable {
    /// ICAO 24-bit address, lowercased.
    var id: String
    /// Callsign as broadcast, trimmed and upper-cased; nil when the aircraft sends none.
    var callsign: String?
    var registration: String?
    /// ICAO type designator, e.g. "B38M".
    var typeCode: String?
    var coordinate: Coord
    /// Altitude in feet (geometric when sent, else barometric); nil on the ground.
    var altitudeFt: Double?
    /// Track over the ground, degrees from true north.
    var trackDeg: Double?
    var groundSpeedKt: Double?
    var onGround: Bool
    /// When the position was taken.
    var reportedAt: Date
    /// Climb (positive) or descent in feet a minute, when the feed sends it.
    var verticalRateFpm: Double? = nil
    /// The four-digit transponder code set by the crew, when the feed sends it.
    var squawk: String? = nil
    /// The emitter category the transponder broadcasts, upper-cased: "A1" light to "A5" heavy, "A7" a helicopter,
    /// "B1" a glider and so on. Nil when the feed sends none.
    var emitterCategory: String? = nil
    /// adsb.fi's database flags for the airframe: bit 1 military, 2 interesting, 4 privacy (PIA), 8 LADD. Nil when
    /// the feed sends none.
    var dbFlags: Int? = nil
}

/// Where a plane is going, when its callsign matches one of the flights Contrail knows (yours or a friend's).
struct SkyRoute: Hashable {
    var from: String
    var to: String
    /// The flight's display number, e.g. "BA 12".
    var flightNumber: String
    /// The friend whose flight it is; nil for your own.
    var friendName: String?
    var isYours: Bool { friendName == nil }
}

/// A plane as seen from where you stand.
struct SkySighting: Identifiable, Hashable {
    var plane: SkyPlane
    /// Distance along the ground, km.
    var groundKm: Double
    /// Straight-line distance from you to the plane, km.
    var slantKm: Double
    /// Direction to the plane, degrees clockwise from true north.
    var bearingDeg: Double
    /// Height above your horizon, degrees (90 is straight up, below 0 is under the horizon).
    var elevationDeg: Double
    var route: SkyRoute?
    /// The airline's name, read from the callsign's three-letter prefix.
    var airlineName: String?

    var id: String { plane.id }
}

/// A point on the sky chart, relative to its centre, in points (y grows downward, as on screen).
struct SkyPoint: Hashable {
    var x: Double
    var y: Double
}

enum SkyGeometry {
    /// The area asked for, in nautical miles.
    static let radiusNm = 25.0
    static let kmPerNm = 1.852
    /// A position older than this is left out: the plane has moved on.
    static let maxAge: TimeInterval = 60
    /// How far either side of where you face a plane counts as "ahead of you".
    static let aheadToleranceDeg = 20.0

    private static let earthRadiusM = GeoMath.earthRadiusKm * 1_000

    /// Height above the horizon of a point `altitudeM` up and `groundKm` away along the Earth's surface, seen from
    /// `observerAltitudeM`. Uses a round Earth, so far, low planes drop below the horizon. No refraction.
    static func elevationDeg(groundKm: Double, altitudeM: Double, observerAltitudeM: Double = 0) -> Double {
        let v = vector(groundKm: groundKm, altitudeM: altitudeM, observerAltitudeM: observerAltitudeM)
        if abs(v.across) < 1e-9 && abs(v.up) < 1e-9 { return 90 }
        return GeoMath.deg(atan2(v.up, v.across))
    }

    /// Straight-line distance in km to a point `altitudeM` up and `groundKm` away along the surface.
    static func slantKm(groundKm: Double, altitudeM: Double, observerAltitudeM: Double = 0) -> Double {
        let v = vector(groundKm: groundKm, altitudeM: altitudeM, observerAltitudeM: observerAltitudeM)
        return (v.across * v.across + v.up * v.up).squareRoot() / 1_000
    }

    /// The target relative to the observer in the plane through both and the Earth's centre: metres along the local
    /// horizontal and metres up the local vertical.
    private static func vector(groundKm: Double, altitudeM: Double, observerAltitudeM: Double) -> (across: Double, up: Double) {
        let theta = max(0, groundKm) * 1_000 / earthRadiusM
        let r = earthRadiusM + altitudeM
        return (r * sin(theta), r * cos(theta) - (earthRadiusM + observerAltitudeM))
    }

    /// The plane as seen from `observer`.
    static func sighting(of p: SkyPlane, from observer: Coord, observerAltitudeM: Double = 0) -> SkySighting {
        let ground = GeoMath.distanceKm(observer, p.coordinate)
        let altM = (p.onGround ? 0 : (p.altitudeFt ?? 0)) * 0.3048
        let bearing = ground < 0.001 ? 0 : GeoMath.bearing(observer, p.coordinate)
        return SkySighting(plane: p, groundKm: ground,
                           slantKm: slantKm(groundKm: ground, altitudeM: altM, observerAltitudeM: observerAltitudeM),
                           bearingDeg: bearing,
                           elevationDeg: elevationDeg(groundKm: ground, altitudeM: altM, observerAltitudeM: observerAltitudeM),
                           route: nil, airlineName: SkyRoutes.airlineName(callsign: p.callsign))
    }

    /// The planes in the air within `radiusNm` of you with a fresh position, nearest first (along the ground; a tie goes
    /// to the higher one in your sky, then to the address so the order never flickers).
    static func overhead(_ planes: [SkyPlane], from observer: Coord, observerAltitudeM: Double = 0,
                         radiusNm: Double = SkyGeometry.radiusNm, now: Date) -> [SkySighting] {
        let limitKm = radiusNm * kmPerNm
        let seen = planes
            .filter { !$0.onGround && now.timeIntervalSince($0.reportedAt) <= maxAge }
            .map { sighting(of: $0, from: observer, observerAltitudeM: observerAltitudeM) }
            .filter { $0.groundKm <= limitKm }
        return Self.sorted(seen)
    }

    static func sorted(_ s: [SkySighting]) -> [SkySighting] {
        s.sorted { a, b in
            if abs(a.groundKm - b.groundKm) > 0.01 { return a.groundKm < b.groundKm }
            if abs(a.elevationDeg - b.elevationDeg) > 0.01 { return a.elevationDeg > b.elevationDeg }
            return a.id < b.id
        }
    }

    /// Angle from where you face to the plane, -180 (behind, turning left) to 180; negative is to your left.
    static func relativeBearing(_ bearingDeg: Double, heading: Double) -> Double {
        var d = (bearingDeg - heading).truncatingRemainder(dividingBy: 360)
        if d > 180 { d -= 360 }
        if d <= -180 { d += 360 }
        return d
    }

    /// Where a plane sits on a round sky chart of radius `radius`: straight up at the centre, the horizon on the rim,
    /// and the direction you face (`heading`) at the top. Below-horizon planes sit on the rim.
    static func chartPoint(bearingDeg: Double, elevationDeg: Double, heading: Double, radius: Double) -> SkyPoint {
        let e = min(90, max(0, elevationDeg))
        let r = radius * (90 - e) / 90
        let a = GeoMath.rad(relativeBearing(bearingDeg, heading: heading))
        return SkyPoint(x: r * sin(a), y: -r * cos(a))
    }

    /// Where to print a ring's label ("30°"): the first spot on the ring, tried clockwise from just right of the top,
    /// that keeps at least `clearance` points from every plane marker (its icon and callsign). Nil when every spot is
    /// taken, so the label is left out rather than drawn over a plane.
    static func ringLabelPoint(ringRadius: Double, markers: [SkyPoint], clearance: Double = 30) -> SkyPoint? {
        for deg in stride(from: 20.0, to: 360, by: 30) {
            let a = GeoMath.rad(deg)
            let p = SkyPoint(x: ringRadius * sin(a), y: -ringRadius * cos(a))
            // A marker's callsign sits about 22 points under its centre, so measure to both.
            let clear = markers.allSatisfy { m in
                hypot(m.x - p.x, m.y - p.y) >= clearance && hypot(m.x - p.x, m.y + 22 - p.y) >= clearance
            }
            if clear { return p }
        }
        return nil
    }

    /// The plane you're facing: the one closest to straight ahead within `tolerance` degrees, the nearer one on a tie.
    static func ahead(_ s: [SkySighting], heading: Double, tolerance: Double = SkyGeometry.aheadToleranceDeg) -> SkySighting? {
        s.filter { abs(relativeBearing($0.bearingDeg, heading: heading)) <= tolerance }
            .min { a, b in
                let da = abs(relativeBearing(a.bearingDeg, heading: heading))
                let db = abs(relativeBearing(b.bearingDeg, heading: heading))
                if abs(da - db) > 0.5 { return da < db }
                return a.groundKm < b.groundKm
            }
    }

    /// Eight-point compass index for a bearing: 0 north, 1 northeast, ... 7 northwest.
    static func compassPoint(_ bearingDeg: Double) -> Int {
        let b = (bearingDeg.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        return Int(((b + 22.5) / 45).rounded(.down)) % 8
    }

    /// How the plane points on a heading-up chart: its track turned by the way you face.
    static func screenTrack(_ trackDeg: Double, heading: Double) -> Double {
        relativeBearing(trackDeg, heading: heading)
    }
}

/// Matches a broadcast callsign to the flights Contrail knows, and names the airline from its prefix.
enum SkyRoutes {
    /// Upper-cased with spaces removed, and the number part without leading zeros ("BAW012" → "BAW12").
    static func normalize(_ callsign: String) -> String {
        let s = callsign.uppercased().filter { !$0.isWhitespace }
        guard let firstDigit = s.firstIndex(where: \.isNumber) else { return s }
        let prefix = s[..<firstDigit]
        var rest = Substring(s[firstDigit...])
        while rest.count > 1, rest.first == "0", rest.dropFirst().first?.isNumber == true { rest = rest.dropFirst() }
        return String(prefix) + String(rest)
    }

    /// Callsigns a flight could be flying under: its own callsign when known, the ICAO airline code with the number,
    /// and the IATA code with the number.
    static func callsigns(for f: Flight) -> Set<String> {
        var out = Set<String>()
        if let c = f.callsign, !c.isEmpty { out.insert(normalize(c)) }
        let digits = f.flightNumberDigits
        guard !digits.isEmpty else { return out }
        if let icao = AirlineDirectory.airline(iata: f.airlineIATA)?.icao, !icao.isEmpty { out.insert(normalize(icao + digits)) }
        if !f.airlineIATA.isEmpty { out.insert(normalize(f.airlineIATA + digits)) }
        return out
    }

    /// The flight this callsign belongs to: one of `flights` that is between an hour before its departure and an hour
    /// after its arrival, your own before a friend's.
    static func route(callsign: String?, flights: [Flight], now: Date) -> SkyRoute? {
        guard let callsign, !callsign.isEmpty else { return nil }
        let want = normalize(callsign)
        let live = flights.filter {
            $0.phase != .cancelled
                && now >= min($0.departure.scheduled, $0.departure.best).addingTimeInterval(-3_600)
                && now <= max($0.arrival.scheduled, $0.arrival.best).addingTimeInterval(3_600)
        }
        let hit = live.filter { callsigns(for: $0).contains(want) }
            .sorted { a, b in a.isFriend != b.isFriend ? !a.isFriend : a.departure.best < b.departure.best }
            .first
        guard let f = hit else { return nil }
        let to = f.divertedTo?.code ?? f.arrival.airport.code
        return SkyRoute(from: f.departure.airport.code, to: to, flightNumber: f.number, friendName: f.friendName)
    }

    /// The airline flying under this callsign, from its three-letter ICAO prefix ("BAW12" → British Airways).
    static func airlineName(callsign: String?) -> String? {
        guard let c = callsign?.uppercased(), c.count >= 4 else { return nil }
        let chars = Array(c)
        guard chars[0...2].allSatisfy({ $0.isASCII && $0.isLetter }), chars[3].isNumber else { return nil }
        let prefix = String(chars[0...2])
        return AirlineDirectory.all.first { $0.icao == prefix }?.name
    }

    /// Adds where each plane is going, when its callsign matches a known flight.
    static func attach(_ s: [SkySighting], flights: [Flight], now: Date) -> [SkySighting] {
        s.map { x in
            var y = x
            y.route = route(callsign: x.plane.callsign, flights: flights, now: now)
            return y
        }
    }
}
