import Foundation

// The detailed sky chart and map in "What's that plane?": the compass bezel, the sky's colour by the sun, the aircraft
// silhouettes by size, trails coloured by height, the line ahead of each plane, callsign labels that keep clear of
// each other, and the map's range rings. All pure (no UI types), so all unit-tested.

/// A colour as red, green and blue from 0 to 1, so colour choices can be tested without SwiftUI.
struct SkyRGB: Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    init(hex: UInt32) {
        self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255)
    }

    /// Straight mix: 0 gives `self`, 1 gives `other`.
    func mixed(with other: SkyRGB, _ t: Double) -> SkyRGB {
        let f = min(1, max(0, t))
        return SkyRGB(r + (other.r - r) * f, g + (other.g - g) * f, b + (other.b - b) * f)
    }

    /// Relative brightness (Rec. 709 weights), 0 to 1.
    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
}

/// A box on the chart or map in points: its top-left corner and size (y grows downward).
struct SkyBox: Hashable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    /// The box of size `w` by `h` centred on `c`.
    init(center c: SkyPoint, w: Double, h: Double) {
        self.init(x: c.x - w / 2, y: c.y - h / 2, w: w, h: h)
    }

    var center: SkyPoint { SkyPoint(x: x + w / 2, y: y + h / 2) }

    func intersects(_ o: SkyBox) -> Bool {
        x < o.x + o.w && o.x < x + w && y < o.y + o.h && o.y < y + h
    }

    func contains(_ o: SkyBox) -> Bool {
        o.x >= x && o.y >= y && o.x + o.w <= x + w && o.y + o.h <= y + h
    }
}

// MARK: - Aircraft size

/// Roughly how big a plane is, read from its ICAO type designator, for the silhouette drawn and its size.
enum SkyAircraftCategory: Int, CaseIterable, Hashable {
    /// Single and twin piston and turboprop planes, helicopters.
    case light
    /// Regional jets and turboprops, business jets.
    case regional
    /// Single-aisle airliners.
    case narrowbody
    /// Twin-aisle airliners and big freighters.
    case widebody

    /// Exact designators for twin-aisle and very large aircraft.
    private static let wideExact: Set<String> = [
        "A306", "A30B", "A310", "A3ST", "A124", "A225", "B701", "B703", "BLCF", "C5", "C5M", "C17", "DC10", "IL62",
        "IL76", "IL86", "IL96", "KC10", "L101", "MD11", "B52",
    ]
    /// Designator starts for twin-aisle families: 747, 767, 777, 787, A330, A340, A350, A380.
    private static let widePrefixes = ["B74", "B76", "B77", "B78", "A33", "A34", "A35", "A38"]

    /// Regional jets and turboprops, and business jets, which are drawn the same way (rear engines, T-tail).
    private static let regionalExact: Set<String> = [
        "B190", "B461", "B462", "B463", "D328", "J328", "F27", "F50", "F70", "F100", "JS31", "JS32", "JS41", "SB20",
        "SF34", "SU95", "RJ70", "RJ85", "RJ1H", "AN24", "AN26", "AN72", "AN148", "Y12", "GLEX", "GL5T", "GL7T", "G280",
        "F2TH", "F900", "PC24", "HDJT", "BE40", "PRM1", "H25B", "E50P", "E55P", "E545", "E550", "ASTR", "GALX", "C750",
    ]
    private static let regionalPrefixes = [
        "E13", "E14", "E17", "E19", "E29", "E75", "CRJ", "AT4", "AT7", "DH8", "GLF", "CL3", "CL6", "FA", "LJ", "C25",
        "C50", "C51", "C52", "C55", "C56", "C65", "C68",
    ]

    /// Light planes and helicopters.
    private static let lightPrefixes = [
        "C1", "C2", "C3", "C4", "PA", "P28", "P32", "P46", "SR2", "DA4", "DA2", "DA6", "BE", "M20", "TBM", "PC6", "PC7",
        "PC9", "PC12", "AA5", "R22", "R44", "R66", "EC", "H1", "H2", "AS3", "AS5", "B06", "B407", "B429", "A109", "A119",
        "A139", "S76", "AC", "DHC", "GA8", "T206", "T210", "RV", "AT3", "ULAC", "GLID", "BALL",
    ]

    /// The category for a type designator. Unknown types are drawn as a single-aisle airliner.
    static func of(typeCode: String?) -> SkyAircraftCategory {
        known(typeCode: typeCode) ?? .narrowbody
    }

    /// The category for a type designator the lists know; nil for a missing or unknown one.
    static func known(typeCode: String?) -> SkyAircraftCategory? {
        guard let raw = typeCode?.uppercased().trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        if wideExact.contains(raw) || widePrefixes.contains(where: { raw.hasPrefix($0) }) { return .widebody }
        if regionalExact.contains(raw) || regionalPrefixes.contains(where: { raw.hasPrefix($0) }) { return .regional }
        // Airbus A318 to A321 and the 737, 757, 717, MD-80 and DC-9 families: single-aisle.
        if ["A31", "A32", "A19N", "A20N", "A21N", "B73", "B37", "B38", "B39", "B3X", "B75", "B71", "B72", "MD8", "MD9",
            "DC9", "BCS", "C919", "T204"].contains(where: { raw.hasPrefix($0) }) {
            return .narrowbody
        }
        if lightPrefixes.contains(where: { raw.hasPrefix($0) }) { return .light }
        return nil
    }

    /// The silhouette's size on the chart and map, in points.
    var markerSize: Double {
        switch self {
        case .light: return 18
        case .regional: return 23
        case .narrowbody: return 27
        case .widebody: return 33
        }
    }
}

/// Top-down aircraft outlines in a square from -1 to 1 each way, nose up (towards -y), drawn left-right symmetric.
enum SkySilhouette {
    /// The right half from the nose to the tail, on or right of the centre line.
    private static func half(_ c: SkyAircraftCategory) -> [SkyPoint] {
        func p(_ x: Double, _ y: Double) -> SkyPoint { SkyPoint(x: x, y: y) }
        switch c {
        case .light:
            // Straight high wing, short fuselage, small tailplane.
            return [p(0, -0.92), p(0.07, -0.86), p(0.09, -0.70), p(0.09, -0.40), p(1.0, -0.40), p(1.0, -0.17),
                    p(0.09, -0.17), p(0.05, 0.60), p(0.36, 0.64), p(0.36, 0.84), p(0.04, 0.84), p(0, 0.90)]
        case .regional:
            // Slight sweep, slim body, T-tail with engines at the back.
            return [p(0, -1.0), p(0.05, -0.92), p(0.08, -0.80), p(0.08, -0.12), p(0.90, 0.10), p(0.90, 0.20),
                    p(0.08, 0.15), p(0.07, 0.72), p(0.34, 0.86), p(0.34, 0.94), p(0.05, 0.90), p(0, 0.98)]
        case .narrowbody:
            return [p(0, -1.0), p(0.06, -0.93), p(0.09, -0.82), p(0.09, -0.18), p(0.94, 0.22), p(0.94, 0.30),
                    p(0.09, 0.12), p(0.08, 0.62), p(0.38, 0.82), p(0.38, 0.90), p(0.06, 0.84), p(0, 0.98)]
        case .widebody:
            return [p(0, -1.0), p(0.08, -0.93), p(0.12, -0.80), p(0.12, -0.20), p(1.0, 0.28), p(1.0, 0.36),
                    p(0.12, 0.14), p(0.10, 0.64), p(0.42, 0.84), p(0.42, 0.92), p(0.07, 0.86), p(0, 0.98)]
        }
    }

    /// The closed outline: down the right side from the nose, then back up the left.
    static func outline(_ c: SkyAircraftCategory) -> [SkyPoint] {
        let right = half(c)
        let left = right.dropFirst().dropLast().reversed().map { SkyPoint(x: -$0.x, y: $0.y) }
        return right + left
    }

    /// Engine pods (or the propeller for a light plane), as boxes in the same square.
    static func pods(_ c: SkyAircraftCategory) -> [SkyBox] {
        func pair(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> [SkyBox] {
            [SkyBox(center: SkyPoint(x: x, y: y), w: w, h: h), SkyBox(center: SkyPoint(x: -x, y: y), w: w, h: h)]
        }
        switch c {
        case .light: return [SkyBox(center: SkyPoint(x: 0, y: -0.95), w: 0.44, h: 0.05)]
        case .regional: return pair(0.15, 0.50, 0.09, 0.22)
        case .narrowbody: return pair(0.34, -0.12, 0.08, 0.20)
        case .widebody: return pair(0.42, -0.10, 0.11, 0.24)
        }
    }
}

// MARK: - Sky colour

/// How light the sky is, from the sun's height at your place.
enum SkyPhase: Int, CaseIterable, Hashable {
    case day, lowSun, twilight, night

    /// Day above 6°, low sun from the horizon to 6°, twilight down to 12° below (nautical), night under that.
    static func of(sunElevationDeg e: Double) -> SkyPhase {
        if e >= 6 { return .day }
        if e >= 0 { return .lowSun }
        if e >= -12 { return .twilight }
        return .night
    }

    /// Whether stars are drawn, and how many of them.
    var starFraction: Double {
        switch self {
        case .night: return 1
        case .twilight: return 0.4
        case .day, .lowSun: return 0
        }
    }
}

enum SkyChart {
    /// The area shown, in km (25 nautical miles).
    static var rangeKm: Double { SkyGeometry.radiusNm * SkyGeometry.kmPerNm }

    /// The sun from your place: direction (degrees from true north) and height above the horizon.
    static func sun(observer: Coord, date: Date) -> (azimuthDeg: Double, elevationDeg: Double) {
        let s = SunMath.subsolarPoint(date)
        return (GeoMath.bearing(observer, s), SunMath.elevation(at: observer, date: date))
    }

    /// The sky's colour overhead and at the horizon. Dark appearance keeps the instrument dark at any hour, tinted by
    /// the light outside; light appearance keeps it pale.
    static func skyColors(_ phase: SkyPhase, dark: Bool) -> (zenith: SkyRGB, horizon: SkyRGB) {
        switch (phase, dark) {
        case (.day, true): return (SkyRGB(hex: 0x0C2A4A), SkyRGB(hex: 0x1E5A86))
        case (.lowSun, true): return (SkyRGB(hex: 0x14234A), SkyRGB(hex: 0x5A4466))
        case (.twilight, true): return (SkyRGB(hex: 0x0B1230), SkyRGB(hex: 0x2B2350))
        case (.night, true): return (SkyRGB(hex: 0x05080F), SkyRGB(hex: 0x0E1A2E))
        case (.day, false): return (SkyRGB(hex: 0xBFDDF5), SkyRGB(hex: 0xE9F4FC))
        case (.lowSun, false): return (SkyRGB(hex: 0xC9D2F0), SkyRGB(hex: 0xF6E3D6))
        case (.twilight, false): return (SkyRGB(hex: 0xB9BEDD), SkyRGB(hex: 0xDCD6EA))
        case (.night, false): return (SkyRGB(hex: 0xA9B4C8), SkyRGB(hex: 0xD2D9E4))
        }
    }

    /// How strongly the glow around the sun shows, 0 to 1: strongest near sunrise and sunset, a soft glow by day,
    /// none after nautical twilight.
    static func sunGlow(sunElevationDeg e: Double) -> Double {
        if e < -12 { return 0 }
        if e < 0 { return (e + 12) / 12 }
        if e <= 6 { return 1 }
        if e < 30 { return 1 - (e - 6) / 24 * 0.7 }
        return 0.3
    }

    /// Stars at fixed places in the unit disc (x and y from -1 to 1), the same every time: a small linear
    /// congruential generator from a fixed seed, so screenshots and frames don't flicker.
    static func stars(count: Int, seed: UInt64 = 0x5EED_C0FF_EE) -> [(point: SkyPoint, size: Double, brightness: Double)] {
        var state = seed
        func next() -> Double {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(state >> 11) / Double(UInt64(1) << 53)
        }
        var out: [(point: SkyPoint, size: Double, brightness: Double)] = []
        var guardCount = 0
        while out.count < max(0, count) && guardCount < count * 10 + 10 {
            guardCount += 1
            let x = next() * 2 - 1
            let y = next() * 2 - 1
            let size = 0.6 + next() * 1.2
            let bright = 0.25 + next() * 0.6
            guard x * x + y * y <= 0.96 else { continue }
            out.append((point: SkyPoint(x: x, y: y), size: size, brightness: bright))
        }
        return out
    }

    // MARK: Height colours

    /// Colour stops for a plane's height, in feet: amber low, cyan in the middle, violet at cruise, the same colours
    /// as the chart's height bands, blending only near the band edges.
    static func altitudeStops(dark: Bool) -> [(ft: Double, rgb: SkyRGB)] {
        let amber = SkyRGB(hex: dark ? 0xFFB547 : 0x9A5B00)
        let cyan = SkyRGB(hex: dark ? 0x4FD2FF : 0x0B7DA3)
        let violet = SkyRGB(hex: dark ? 0xB4A2FF : 0x5B3FC4)
        return [(0, amber), (8_000, amber), (12_000, cyan), (23_000, cyan), (27_000, violet), (60_000, violet)]
    }

    /// The colour for a height; grey when it isn't known.
    static func altitudeRGB(_ ft: Double?, dark: Bool) -> SkyRGB {
        guard let ft, ft.isFinite else { return dark ? SkyRGB(hex: 0x8B98AB) : SkyRGB(hex: 0x5A6678) }
        let stops = altitudeStops(dark: dark)
        guard let first = stops.first, let last = stops.last else { return SkyRGB(0.5, 0.5, 0.5) }
        if ft <= first.ft { return first.rgb }
        if ft >= last.ft { return last.rgb }
        for i in 0..<(stops.count - 1) where ft >= stops[i].ft && ft <= stops[i + 1].ft {
            let span = stops[i + 1].ft - stops[i].ft
            return stops[i].rgb.mixed(with: stops[i + 1].rgb, span > 0 ? (ft - stops[i].ft) / span : 0)
        }
        return last.rgb
    }

    /// The heights along a drawn trail (as `SkyTrails.chartPath` lays it out), ending with the plane's own height
    /// when it is drawn at the end.
    static func trailAltitudes(_ trail: [SkyTrailPoint], currentAltitudeFt: Double?, includesCurrent: Bool) -> [Double?] {
        trail.map(\.altitudeFt) + (includesCurrent ? [currentAltitudeFt] : [])
    }

    // MARK: Line ahead

    /// Where the plane will be after `seconds` at its track, ground speed and climb rate. Nil without a track.
    static func ahead(of p: SkyPlane, seconds: Double = 60) -> (coordinate: Coord, altitudeFt: Double?)? {
        guard let track = p.trackDeg, track.isFinite, let gs = p.groundSpeedKt, gs.isFinite, gs > 1 else { return nil }
        let km = gs * SkyGeometry.kmPerNm * seconds / 3_600
        let c = GeoMath.destination(from: p.coordinate, bearingDeg: track, distanceKm: km)
        var alt = p.altitudeFt
        if let a = alt, let v = p.verticalRateFpm, v.isFinite { alt = max(0, a + v * seconds / 60) }
        return (c, alt)
    }

    /// The end of the line ahead of a plane on the sky chart.
    static func aheadPoint(of p: SkyPlane, observer: Coord, observerAltitudeM: Double = 0, heading: Double,
                           radius: Double, seconds: Double = 60) -> SkyPoint? {
        guard let a = ahead(of: p, seconds: seconds) else { return nil }
        let ground = GeoMath.distanceKm(observer, a.coordinate)
        let bearing = ground < 0.001 ? 0 : GeoMath.bearing(observer, a.coordinate)
        let e = SkyGeometry.elevationDeg(groundKm: ground, altitudeM: (a.altitudeFt ?? 0) * 0.3048,
                                         observerAltitudeM: observerAltitudeM)
        return SkyGeometry.chartPoint(bearingDeg: bearing, elevationDeg: e, heading: heading, radius: radius)
    }

    // MARK: Compass

    /// A mark on the compass bezel.
    struct Tick: Hashable {
        enum Kind: Int, Hashable { case minor, major, cardinal }
        var deg: Int
        var kind: Kind
    }

    /// A tick every 10°, longer every 30°, longest at north, east, south and west.
    static let ticks: [Tick] = stride(from: 0, to: 360, by: 10).map { d in
        Tick(deg: d, kind: d % 90 == 0 ? .cardinal : (d % 30 == 0 ? .major : .minor))
    }

    /// The degree label for a 30° tick that isn't a cardinal point (those get letters); nil otherwise.
    static func degreeLabel(_ deg: Int) -> String? {
        guard deg % 30 == 0, deg % 90 != 0 else { return nil }
        return "\(deg)"
    }

    /// The outline of the "ahead of you" wedge: from the centre out to the rim, `tolerance` degrees either side of
    /// where you face, as points on the chart.
    static func facingWedge(facing: Double, chartHeading: Double, radius: Double,
                            tolerance: Double = SkyGeometry.aheadToleranceDeg) -> [SkyPoint] {
        var out = [SkyPoint(x: 0, y: 0)]
        let steps = 10
        for i in 0...steps {
            let b = facing - tolerance + 2 * tolerance * Double(i) / Double(steps)
            out.append(SkyGeometry.chartPoint(bearingDeg: b, elevationDeg: 0, heading: chartHeading, radius: radius))
        }
        return out
    }

    // MARK: Map

    /// The map area around you that shows the whole range with a little room: centre and spans in degrees.
    static func mapRegion(around c: Coord, radiusKm: Double = SkyChart.rangeKm, margin: Double = 1.12)
        -> (center: Coord, latSpan: Double, lonSpan: Double) {
        let latSpan = 2 * radiusKm * margin / 111.32
        let lonSpan = latSpan / max(0.05, cos(GeoMath.rad(c.lat)))
        return (c, latSpan, min(350, lonSpan))
    }

    /// Range rings on the map inside the outer limit, in km: every 10 km, or every 5 miles with miles on.
    static func rangeRingsKm(miles: Bool, limitKm: Double = SkyChart.rangeKm) -> [Double] {
        let step = miles ? 5 * 1.609_344 : 10
        var out: [Double] = []
        var d = step
        while d < limitKm - 0.5 {
            out.append(d)
            d += step
        }
        return out
    }

    /// Where a place sits on a map view showing the area centred on `center` with the given spans, in points from
    /// the view's top-left. Straight scaling: close enough over the few dozen kilometres shown.
    static func mapPoint(_ c: Coord, center: Coord, latSpan: Double, lonSpan: Double, width: Double, height: Double) -> SkyPoint {
        guard latSpan > 0, lonSpan > 0 else { return SkyPoint(x: width / 2, y: height / 2) }
        var dLon = c.lon - center.lon
        if dLon > 180 { dLon -= 360 }
        if dLon < -180 { dLon += 360 }
        return SkyPoint(x: width / 2 + dLon / lonSpan * width, y: height / 2 - (c.lat - center.lat) / latSpan * height)
    }

    /// One piece of a plane's trail on the map.
    struct MapSegment: Identifiable, Hashable {
        var id: String
        var planeID: String
        var from: Coord
        var to: Coord
        var altitudeFt: Double?
        var opacity: Double
    }

    /// A plane's trail on the map as pieces, oldest first, faint at the old end, ending at its drawn position.
    static func mapTrail(_ trail: [SkyTrailPoint], planeID: String, current: Coord, currentAltitudeFt: Double?) -> [MapSegment] {
        let coords = trail.map(\.coordinate) + [current]
        let alts = trail.map(\.altitudeFt) + [currentAltitudeFt]
        guard coords.count >= 2 else { return [] }
        let n = coords.count - 1
        return (0..<n).map { i in
            MapSegment(id: "\(planeID)-\(i)", planeID: planeID, from: coords[i], to: coords[i + 1], altitudeFt: alts[i + 1],
                       opacity: SkyTrails.opacity(segment: i, of: n))
        }
    }

    // MARK: Side view

    /// The plane in the small side view of a list row: across from you (0) to the edge of the range (1), and up from
    /// the ground (0) to `ceilingFt` (1).
    static func sideView(groundKm: Double, altitudeFt: Double?, rangeKm: Double = SkyChart.rangeKm,
                         ceilingFt: Double = 45_000) -> SkyPoint {
        let x = rangeKm > 0 ? min(1, max(0, groundKm / rangeKm)) : 0
        let y = ceilingFt > 0 ? min(1, max(0, (altitudeFt ?? 0) / ceilingFt)) : 0
        return SkyPoint(x: x, y: y)
    }
}

// MARK: - Labels

/// Places callsign labels beside their planes so no two overlap and none covers a plane: each tries spots around its
/// plane in turn and takes the first that is clear, or is left out.
enum SkyLabelLayout {
    struct Item: Hashable {
        var id: String
        /// The plane's position.
        var anchor: SkyPoint
        /// The label's size.
        var width: Double
        var height: Double
        /// Half the size of the plane's marker.
        var markerRadius: Double
    }

    /// The spots tried, in order: under, over, right, left, then the four corners.
    enum Slot: Int, CaseIterable {
        case below, above, right, left, belowRight, belowLeft, aboveRight, aboveLeft
    }

    /// A rough label width for `characters` characters of the small rounded callsign font, with its padding and the
    /// height-band mark.
    static func estimatedWidth(characters: Int, extras: Int = 0) -> Double {
        Double(max(1, characters)) * 6.6 + 14 + Double(extras) * 10
    }

    static let gap = 2.0

    /// Where a label's centre goes for a slot.
    static func center(_ item: Item, _ slot: Slot) -> SkyPoint {
        let a = item.anchor, m = item.markerRadius + gap
        let dx = m + item.width / 2, dy = m + item.height / 2
        switch slot {
        case .below: return SkyPoint(x: a.x, y: a.y + dy)
        case .above: return SkyPoint(x: a.x, y: a.y - dy)
        case .right: return SkyPoint(x: a.x + dx, y: a.y)
        case .left: return SkyPoint(x: a.x - dx, y: a.y)
        case .belowRight: return SkyPoint(x: a.x + m + item.width / 2 - item.markerRadius, y: a.y + dy)
        case .belowLeft: return SkyPoint(x: a.x - m - item.width / 2 + item.markerRadius, y: a.y + dy)
        case .aboveRight: return SkyPoint(x: a.x + m + item.width / 2 - item.markerRadius, y: a.y - dy)
        case .aboveLeft: return SkyPoint(x: a.x - m - item.width / 2 + item.markerRadius, y: a.y - dy)
        }
    }

    /// The first of `candidates` (box centres) where a `w` by `h` box keeps clear of `obstacles` and inside `bounds`;
    /// nil when none is clear. For labels with a few fixed places to go, such as a range ring's distance.
    static func firstClear(_ candidates: [SkyPoint], w: Double, h: Double, obstacles: [SkyBox], bounds: SkyBox? = nil) -> Int? {
        candidates.firstIndex { c in
            let box = SkyBox(center: c, w: w, h: h)
            if let b = bounds, !b.contains(box) { return false }
            return !obstacles.contains { $0.intersects(box) }
        }
    }

    /// Label centres by plane id, in the order given (put the plane that matters most first). A plane missing from
    /// the answer gets no label. `obstacles` are other things to keep clear of, such as your own marker.
    static func place(_ items: [Item], bounds: SkyBox? = nil, obstacles: [SkyBox] = []) -> [String: SkyPoint] {
        var taken = obstacles + items.map {
            SkyBox(center: $0.anchor, w: $0.markerRadius * 2, h: $0.markerRadius * 2)
        }
        var out: [String: SkyPoint] = [:]
        for item in items {
            for slot in Slot.allCases {
                let c = center(item, slot)
                let box = SkyBox(center: c, w: item.width, h: item.height)
                if let b = bounds, !b.contains(box) { continue }
                if taken.contains(where: { $0.intersects(box) }) { continue }
                taken.append(box)
                out[item.id] = c
                break
            }
        }
        return out
    }
}

// MARK: - Map markers

/// Keeps plane markers on the map from sitting on top of each other or on your own spot. Planes close together in the
/// air (or one over another at different heights) would draw as one blob, so each marker after the first that would
/// come within `gap` of one already placed, or of your spot, is nudged out to the nearest clear spot, and a short line
/// joins it to where the plane really is. The plane that matters most goes first and moves only to clear your spot.
/// When the map zooms in far enough to part them, the nudges go back to zero.
enum SkyMapDeclutter {
    struct Marker: Hashable {
        var id: String
        /// Where the plane really is, in points.
        var anchor: SkyPoint
        /// Half the marker's drawn size.
        var radius: Double
    }

    /// Room left between two markers, and between a marker and your spot: enough for the selected plane's ring and
    /// the soft shadow under each disc to stay apart.
    static let gap = 6.0
    /// Directions tried round a marker, in degrees either side of the way out from what it overlaps.
    static let turnStep = 30.0
    /// Distances tried, as multiples of the marker's radius; a marker moves no further than the last.
    static let reach: [Double] = [0.35, 0.7, 1.1, 1.5, 2.0, 2.6, 3.2, 4.0]

    /// The selected plane's marker is drawn this much bigger.
    static let focusScale = 1.12

    /// Half a plane's marker on the map: its outline (nine tenths of the chart's size) on a disc 8 points wider,
    /// bigger for the selected plane.
    static func markerRadius(typeCode: String?, focused: Bool) -> Double {
        let size = SkyAircraftCategory.of(typeCode: typeCode).markerSize * 0.9 + 8
        return size * (focused ? focusScale : 1) / 2
    }

    /// Half your own spot on the map: the dot, or with a compass the circle the arrow beside it sweeps as it turns
    /// (its tip is 19 points out; with `gap` on top a marker keeps clear of it).
    static func youRadius(facing: Bool) -> Double { facing ? 14 : 9 }

    /// Extra room kept round each marker when placing callsigns, so a label doesn't touch a marker's ring.
    static let labelPadding = 2.0

    /// Whether two markers' circles, at `a` and `b`, keep `gap` apart.
    static func clear(_ a: SkyPoint, _ ra: Double, _ b: SkyPoint, _ rb: Double) -> Bool {
        hypot(a.x - b.x, a.y - b.y) >= ra + rb + gap - 1e-9
    }

    /// How far to move each marker from its plane, by id, in the order given (put the selected plane first, then the
    /// nearest). Markers that need no move are left out. `obstacles` are fixed circles to keep clear of too, such as
    /// your own spot; `bounds` keeps a moved marker on screen.
    static func offsets(_ markers: [Marker], bounds: SkyBox? = nil,
                        obstacles: [(center: SkyPoint, radius: Double)] = []) -> [String: SkyPoint] {
        var placed: [(center: SkyPoint, radius: Double)] = []
        var out: [String: SkyPoint] = [:]
        for m in markers {
            let spot = position(for: m, placed: placed, obstacles: obstacles, bounds: bounds)
            placed.append((center: spot, radius: m.radius))
            let dx = spot.x - m.anchor.x
            let dy = spot.y - m.anchor.y
            if abs(dx) > 0.01 || abs(dy) > 0.01 { out[m.id] = SkyPoint(x: dx, y: dy) }
        }
        return out
    }

    /// How far short of clear a marker at `p` is of the thing in `others` it overlaps most, in points (0 or less is
    /// clear of them all).
    private static func shortfall(_ p: SkyPoint, _ r: Double, _ others: [(center: SkyPoint, radius: Double)]) -> Double {
        var worst = -Double.infinity
        for o in others {
            let need = r + o.radius + gap - hypot(p.x - o.center.x, p.y - o.center.y)
            worst = max(worst, need)
        }
        return worst
    }

    /// Where one marker goes: its own place when that is clear of everything, else the first clear spot tried, else
    /// the spot tried that comes closest to clear (never worse than its own place).
    private static func position(for m: Marker, placed: [(center: SkyPoint, radius: Double)],
                                 obstacles: [(center: SkyPoint, radius: Double)], bounds: SkyBox?) -> SkyPoint {
        let others = placed + obstacles
        // A marker that overlaps nothing stays put, even part off screen; only a moved one is kept inside `bounds`.
        if others.allSatisfy({ clear(m.anchor, m.radius, $0.center, $0.radius) }) { return m.anchor }
        func inBounds(_ p: SkyPoint) -> Bool {
            guard let b = bounds else { return true }
            return b.contains(SkyBox(center: p, w: m.radius * 2, h: m.radius * 2))
        }
        let away = awayAngle(m, others)
        var best = m.anchor
        var bestShort = shortfall(m.anchor, m.radius, others)
        for k in reach {
            let d = k * m.radius
            for turn in turns {
                let a = (away + turn) * .pi / 180
                let p = SkyPoint(x: m.anchor.x + d * cos(a), y: m.anchor.y + d * sin(a))
                guard inBounds(p) else { continue }
                let short = shortfall(p, m.radius, others)
                if short <= 1e-9 { return p }
                if short < bestShort - 0.5 {
                    best = p
                    bestShort = short
                }
            }
        }
        return best
    }

    /// The way out, in degrees (0 is +x, 90 is down the screen): away from everything the marker overlaps, each
    /// pushing harder the deeper the overlap. Straight up when the pushes cancel out, as when two sit exactly on top
    /// of each other.
    private static func awayAngle(_ m: Marker, _ others: [(center: SkyPoint, radius: Double)]) -> Double {
        var sx = 0.0
        var sy = 0.0
        for o in others {
            let dx = m.anchor.x - o.center.x
            let dy = m.anchor.y - o.center.y
            let dist = hypot(dx, dy)
            let depth = m.radius + o.radius + gap - dist
            guard depth > 0, dist > 0.5 else { continue }
            sx += dx / dist * depth
            sy += dy / dist * depth
        }
        if hypot(sx, sy) < 0.5 { return -90 }
        return atan2(sy, sx) * 180 / .pi
    }

    /// 0, then +30, -30, +60, -60 and so on round to 180.
    private static var turns: [Double] {
        var out: [Double] = [0]
        var t = turnStep
        while t < 180 {
            out.append(t)
            out.append(-t)
            t += turnStep
        }
        out.append(180)
        return out
    }
}
