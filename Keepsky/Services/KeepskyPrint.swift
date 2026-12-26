import Foundation

// MARK: - Colours (pure, so contrast can be tested without UIKit)

/// An sRGB colour as plain numbers. Prints use a fixed palette, so the image looks the same in light and dark mode
/// and wherever it is shared.
struct PrintRGB: Hashable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    init(hex: UInt32) {
        r = Double((hex >> 16) & 0xFF) / 255
        g = Double((hex >> 8) & 0xFF) / 255
        b = Double(hex & 0xFF) / 255
    }

    /// WCAG relative luminance.
    var luminance: Double {
        func lin(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }

    /// WCAG contrast ratio, 1...21.
    static func contrast(_ a: PrintRGB, _ b: PrintRGB) -> Double {
        let la = a.luminance, lb = b.luminance
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    static let white = PrintRGB(hex: 0xFFFFFF)
    /// Instrument navy, the mat under the caption.
    static let mat = PrintRGB(hex: 0x0B1220)
}

/// The sky outside the window, by the sun's elevation. Built from the Night Sector colours (DESIGN.md).
enum PrintSky: String, CaseIterable, Hashable {
    case night, twilight, golden, day

    /// Below -12°: night. -12° to -0.8°: twilight. -0.8° to 6°: golden hour. Above 6°: day.
    static func band(elevation e: Double) -> PrintSky {
        if e < -12 { return .night }
        if e < -0.8 { return .twilight }
        if e < 6 { return .golden }
        return .day
    }

    var color: PrintRGB {
        switch self {
        case .night: return PrintRGB(hex: 0x0B1530)      // instrument navy
        case .twilight: return PrintRGB(hex: 0x5A1450)   // magenta dusk
        case .golden: return PrintRGB(hex: 0xB4530F)     // ember amber
        case .day: return PrintRGB(hex: 0xDCE8F5)        // pale dawn sky
        }
    }

    /// Marks and text drawn over this band (the trail, the seal). At least 4.5:1 against `color`.
    var ink: PrintRGB { self == .day ? PrintRGB.mat : PrintRGB.white }

    /// The sky's colour at a sun height, blended smoothly, so a 9 AM flight, a 4 PM flight and a dusk flight each get
    /// their own light rather than one of four flat colours.
    static func tint(elevation e: Double) -> PrintRGB {
        let stops: [(Double, PrintRGB)] = [
            (-18, PrintRGB(hex: 0x070D22)),  // deep night
            (-12, PrintRGB(hex: 0x0B1530)),  // instrument navy
            (-6, PrintRGB(hex: 0x3A1650)),   // blue hour
            (-2, PrintRGB(hex: 0x7A1E52)),   // magenta dusk
            (1, PrintRGB(hex: 0xB4530F)),    // ember amber
            (5, PrintRGB(hex: 0xE39A55)),    // golden hour
            (12, PrintRGB(hex: 0xEED9C0)),   // low morning or evening sun
            (25, PrintRGB(hex: 0xDCE8F5)),   // pale day
            (55, PrintRGB(hex: 0xA9CBEB)),   // high noon blue
        ]
        if e <= stops[0].0 { return stops[0].1 }
        for (a, b) in zip(stops, stops.dropFirst()) where e <= b.0 {
            let t = (e - a.0) / (b.0 - a.0)
            return PrintRGB(r: a.1.r + (b.1.r - a.1.r) * t, g: a.1.g + (b.1.g - a.1.g) * t, b: a.1.b + (b.1.b - a.1.b) * t)
        }
        return stops.last!.1
    }

    /// White or navy, whichever reads better on `c`.
    static func ink(on c: PrintRGB) -> PrintRGB {
        PrintRGB.contrast(.white, c) >= PrintRGB.contrast(.mat, c) ? .white : .mat
    }
}

// MARK: - Weather texture

/// The weather you flew into, as a texture on the print.
enum PrintWeather: String, CaseIterable, Hashable {
    case clear, cloud, rain, snow, fog, thunder

    /// From a WMO weather code (Open-Meteo).
    static func from(wmoCode c: Int) -> PrintWeather {
        switch c {
        case 0, 1: return .clear
        case 45, 48: return .fog
        case 51...67, 80...82: return .rain
        case 71...77, 85, 86: return .snow
        case 95...99: return .thunder
        default: return .cloud
        }
    }

    /// From a METAR's present weather, flight category and ceiling.
    static func from(metar wx: String?, category: String?, ceilingFt: Int?) -> PrintWeather {
        let w = (wx ?? "").uppercased()
        if w.contains("TS") { return .thunder }
        if w.contains("SN") || w.contains("SG") || w.contains("PL") { return .snow }
        if w.contains("RA") || w.contains("DZ") { return .rain }
        if w.contains("FG") || w.contains("BR") || w.contains("HZ") { return .fog }
        if let c = ceilingFt, c < 5000 { return .cloud }
        if let cat = category?.uppercased(), ["MVFR", "IFR", "LIFR"].contains(cat) { return .cloud }
        return .clear
    }

    static func from(_ w: AirportWeather) -> PrintWeather {
        from(metar: w.weather, category: w.category, ceilingFt: w.ceilingFt)
    }

    /// The arrival report counts only when it was observed within 3 hours of landing; otherwise it says nothing
    /// about the weather you flew into.
    static func atLanding(_ w: AirportWeather?, landing: Date) -> PrintWeather? {
        guard let w, let seen = w.observed, abs(seen.timeIntervalSince(landing)) <= 3 * 3600 else { return nil }
        return from(w)
    }
}

// MARK: - Pieces of a print

/// A point in the print's unit square: x to the right, y down.
struct PrintPoint: Hashable {
    var x: Double
    var y: Double
}

/// Where the plane was at one moment of the flight, and what the sky looked like there.
struct PrintSample: Hashable {
    /// 0 at takeoff, 1 at landing (share of the distance flown).
    var fraction: Double
    var time: Date
    var coord: Coord
    var sunElevation: Double
    var sky: PrintSky
}

struct PrintStar: Hashable {
    var x: Double
    var y: Double
    var size: Double
    var brightness: Double
}

/// SplitMix64: small, fast and the same on every device, so a print never changes between launches.
struct PrintRandom {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// 0..<1
    mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

// MARK: - The print

/// A one-of-a-kind picture of one finished flight, made only from its real data: the great-circle path,
/// the sun's elevation along it, the arrival weather and the delay. Pure and deterministic: the same flight
/// always gives the same print.
struct KeepskyPrint: Hashable, Identifiable {
    var id: UUID { flightID }
    var flightID: UUID
    var number: String
    var fromCode: String
    /// Where the flight ended: the diversion airport for a diverted flight.
    var toCode: String
    var fromCity: String
    var toCity: String
    /// Scheduled departure, shown as a date in the departure time zone.
    var date: Date
    var timeZoneID: String
    /// Length of the drawn path.
    var distanceKm: Double
    /// Gate to gate.
    var blockMinutes: Int
    var geoPath: [Coord]
    /// The path projected into the unit square (azimuthal equidistant around the route's middle), departure on the left.
    var points: [PrintPoint]
    /// Share of the distance flown at each point of `points`, 0...1.
    var fractions: [Double]
    var samples: [PrintSample]
    var weather: PrintWeather
    var stars: [PrintStar]
    /// Where the holding-pattern loops sit along the trail (share of the distance), one per 30 minutes late, at most 4.
    var loops: [Double]
    var sealNumber: Int
    var sealCode: String
    var traits: [PrintTrait]
    var diverted: Bool
    var seed: UInt64

    var timeZone: TimeZone { TimeZone(identifier: timeZoneID) ?? .current }
    /// How much of the picture the trail fills, from its real length: a hop stays small, a long haul spans the print.
    var trailScale: Double { Self.trailScale(km: distanceKm) }
    /// The sun's height at landing, in degrees. It sets the sun's place on the print and how warm the light is.
    var landingSunElevation: Double { samples.last?.sunElevation ?? -30 }
    /// Skies from takeoff to landing, for the background gradient.
    var skies: [PrintSky] { samples.map(\.sky) }
    /// The sky at the arrival end.
    var landingSky: PrintSky { samples.last?.sky ?? .night }
    /// Changes whenever the picture would change, for the image cache.
    var cacheKey: String { "\(flightID.uuidString)-\(sealNumber)-\(weather.rawValue)-\(traits.map(\.rawValue).joined(separator: "."))-v2" }

    static let sampleCount = 24
    static let pathSegments = 96
    static let maxLoops = 4
    /// A print is ready this long after landing (or straight away once the flight is at the gate).
    static let readyAfterLanding: TimeInterval = 15 * 60

    // MARK: Eligibility

    /// Only your own flights, only once they are done: arrived at the gate, landed 15 minutes ago, or diverted and down.
    static func isEligible(_ f: Flight, now: Date = .now) -> Bool {
        guard !f.isFriend, f.phase != .cancelled else { return false }
        let landedLongEnough = now >= FlightClock.landing(f).addingTimeInterval(readyAfterLanding)
        if f.phase == .diverted { return f.divertedTo != nil && landedLongEnough }
        switch FlightClock.phase(f, at: now) {
        case .arrived: return true
        case .landed: return landedLongEnough
        default: return false
        }
    }

    // MARK: Building

    static func make(for f: Flight, history: [Flight]? = nil, weather: PrintWeather = .clear) -> KeepskyPrint {
        let path = geoPath(for: f)
        let fr = fractions(along: path)
        let takeoff = FlightClock.takeoff(f)
        var landing = FlightClock.landing(f)
        if landing <= takeoff { landing = takeoff.addingTimeInterval(60) }
        let s = samples(along: path, takeoff: takeoff, landing: landing)
        let rngSeed = Self.seed(for: f)
        let isDiverted = f.phase == .diverted && f.divertedTo != nil
        let end = isDiverted ? f.divertedTo! : f.arrival.airport
        let traits = Array(PrintTraits.evaluate(flight: f, samples: s, path: path, history: history).prefix(PrintTraits.maxShown))
        return KeepskyPrint(
            flightID: f.id, number: f.number,
            fromCode: f.departure.airport.code, toCode: end.code,
            fromCity: f.departure.airport.city, toCity: end.city,
            date: f.departure.scheduled, timeZoneID: f.departure.airport.tz,
            distanceKm: length(of: path),
            blockMinutes: max(0, Int(f.arrival.best.timeIntervalSince(f.departure.best) / 60)),
            geoPath: path, points: project(path), fractions: fr, samples: s, weather: weather,
            stars: stars(seed: rngSeed, samples: s), loops: loops(delayMinutes: f.departure.delayMinutes),
            sealNumber: sealNumber(for: f, among: history ?? [f]), sealCode: sealCode(seed: rngSeed),
            traits: traits, diverted: isDiverted, seed: rngSeed)
    }

    /// The route flown: the great circle, or for a diverted flight the planned route up to where it came closest to
    /// the diversion airport, then a kink to it.
    static func geoPath(for f: Flight) -> [Coord] {
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        let planned = GeoMath.greatCircle(a, b, segments: pathSegments)
        guard f.phase == .diverted, let d = f.divertedTo else { return planned }
        let target = d.coordinate
        let lo = pathSegments / 10, hi = pathSegments * 9 / 10
        var turn = lo
        for i in lo...hi where GeoMath.distanceKm(planned[i], target) < GeoMath.distanceKm(planned[turn], target) { turn = i }
        let leg = GeoMath.greatCircle(planned[turn], target, segments: 24)
        return Array(planned[0...turn]) + leg.dropFirst()
    }

    static func length(of path: [Coord]) -> Double {
        zip(path, path.dropFirst()).reduce(0) { $0 + GeoMath.distanceKm($1.0, $1.1) }
    }

    /// Share of the distance at each point, from 0 to 1.
    static func fractions(along path: [Coord]) -> [Double] {
        guard path.count > 1 else { return path.map { _ in 0 } }
        var acc = [0.0]
        for (p, q) in zip(path, path.dropFirst()) { acc.append(acc.last! + GeoMath.distanceKm(p, q)) }
        let total = acc.last!
        guard total > 0 else { return acc.indices.map { Double($0) / Double(acc.count - 1) } }
        return acc.map { $0 / total }
    }

    /// The point a share `f` of the way along the path.
    static func point(along path: [Coord], fraction f: Double) -> Coord {
        guard let first = path.first else { return Coord(lat: 0, lon: 0) }
        let fr = fractions(along: path)
        let t = min(max(f, 0), 1)
        for i in 1..<max(path.count, 1) where fr[i] >= t {
            let span = fr[i] - fr[i - 1]
            let local = span > 0 ? (t - fr[i - 1]) / span : 0
            return GeoMath.interpolate(path[i - 1], path[i], local)
        }
        return path.last ?? first
    }

    /// 24 moments from takeoff to landing, evenly spread over the distance, each with the sun's elevation there and then.
    static func samples(along path: [Coord], takeoff: Date, landing: Date, count: Int = KeepskyPrint.sampleCount) -> [PrintSample] {
        let span = landing.timeIntervalSince(takeoff)
        return (0..<count).map { i in
            let f = count > 1 ? Double(i) / Double(count - 1) : 0
            let c = point(along: path, fraction: f)
            let t = takeoff.addingTimeInterval(span * f)
            let e = SunMath.elevation(at: c, date: t)
            return PrintSample(fraction: f, time: t, coord: c, sunElevation: e, sky: PrintSky.band(elevation: e))
        }
    }

    // MARK: Projection

    /// Azimuthal equidistant projection centred on the middle of the route, north up, then scaled into the unit square.
    /// The route keeps its real compass direction, so a flight east, west, north or south each draws its own shape.
    static func project(_ path: [Coord]) -> [PrintPoint] {
        guard let a = path.first, let b = path.last else { return [] }
        let center = GeoMath.interpolate(a, b, 0.5)
        return normalize(path.map { raw(project: $0, center: center) })
    }

    /// Every path of a year on one shared projection (not turned), for the Year in Review slide.
    static func overlay(_ paths: [[Coord]]) -> [[PrintPoint]] {
        let all = paths.flatMap { $0 }
        guard !all.isEmpty else { return [] }
        // Centre on the mean direction of all points (unit vectors), so routes on both sides of the date line still meet.
        var x = 0.0, y = 0.0, z = 0.0
        for c in all {
            let la = GeoMath.rad(c.lat), lo = GeoMath.rad(c.lon)
            x += cos(la) * cos(lo); y += cos(la) * sin(lo); z += sin(la)
        }
        let center = Coord(lat: GeoMath.deg(atan2(z, hypot(x, y))), lon: GeoMath.deg(atan2(y, x)))
        let projected = paths.map { $0.map { raw(project: $0, center: center) } }
        let flat = normalize(projected.flatMap { $0 })
        var out: [[PrintPoint]] = []
        var i = 0
        for p in projected {
            out.append(Array(flat[i..<(i + p.count)]))
            i += p.count
        }
        return out
    }

    private static func raw(project c: Coord, center: Coord) -> PrintPoint {
        let d = GeoMath.distanceKm(center, c) / GeoMath.earthRadiusKm
        let th = GeoMath.rad(GeoMath.bearing(center, c))
        return PrintPoint(x: d * sin(th), y: -d * cos(th))
    }

    /// Scales points into the unit square, keeping their shape and centring them.
    static func normalize(_ pts: [PrintPoint]) -> [PrintPoint] {
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return [] }
        let w = maxX - minX, h = maxY - minY
        guard max(w, h) > 1e-12 else {
            // Same airport at both ends: a short level line, so there is still something to draw.
            let n = max(pts.count - 1, 1)
            return pts.indices.map { PrintPoint(x: 0.35 + 0.3 * Double($0) / Double(n), y: 0.5) }
        }
        let s = 1 / max(w, h)
        let ox = (1 - w * s) / 2, oy = (1 - h * s) / 2
        return pts.map { PrintPoint(x: ($0.x - minX) * s + ox, y: ($0.y - minY) * s + oy) }
    }

    // MARK: Decoration

    /// 0.42 for a short hop, up to 1 from about 9,000 km.
    static func trailScale(km: Double) -> Double { 0.42 + 0.58 * min(max(km, 0) / 9000, 1) }

    static func loops(delayMinutes: Int) -> [Double] {
        let n = min(maxLoops, max(0, delayMinutes) / 30)
        return (0..<n).map { 0.14 + 0.08 * Double($0) }
    }

    /// Stars only over the night part of the flight, placed by the flight's own seed.
    static func stars(seed: UInt64, samples: [PrintSample], count: Int = 140) -> [PrintStar] {
        guard !samples.isEmpty else { return [] }
        var rng = PrintRandom(seed: seed)
        var out: [PrintStar] = []
        for _ in 0..<count {
            let x = rng.unit(), y = rng.unit(), size = 0.6 + rng.unit() * 1.6, bright = 0.35 + rng.unit() * 0.6
            let i = min(samples.count - 1, Int(x * Double(samples.count)))
            if samples[i].sky == .night { out.append(PrintStar(x: x, y: y, size: size, brightness: bright)) }
        }
        return out
    }

    /// FNV-1a of the flight's id and scheduled departure.
    static func seed(for f: Flight) -> UInt64 {
        var h: UInt64 = 1_469_598_103_934_665_603
        for b in "\(f.id.uuidString)|\(Int(f.departure.scheduled.timeIntervalSince1970))".utf8 {
            h = (h ^ UInt64(b)) &* 1_099_511_628_211
        }
        return h
    }

    /// Four characters printed on the seal, from the seed.
    static func sealCode(seed: UInt64) -> String {
        let alphabet = Array("0123456789ABCDEFGHJKLMNPQRSTUVWXYZ")
        var v = seed, s = ""
        for _ in 0..<4 { s.append(alphabet[Int(v % UInt64(alphabet.count))]); v /= UInt64(alphabet.count) }
        return s
    }

    /// The flight's place in your logbook: 1 for your first flight. Friends' and cancelled flights don't count.
    static func sealNumber(for f: Flight, among flights: [Flight]) -> Int {
        let earlier = flights.filter { o in
            !o.isFriend && o.phase != .cancelled && o.id != f.id
                && (o.departure.scheduled < f.departure.scheduled
                    || (o.departure.scheduled == f.departure.scheduled && o.id.uuidString < f.id.uuidString))
        }
        return earlier.count + 1
    }

    /// "No. 0042"
    static func sealLabel(_ n: Int) -> String { String(format: "%04d", n) }
}

// MARK: - Gallery

enum PrintGallery {
    /// Newest first; with a trait, only prints that carry it.
    static func filter(_ prints: [KeepskyPrint], by trait: PrintTrait?) -> [KeepskyPrint] {
        let sorted = prints.sorted { $0.date == $1.date ? $0.sealNumber > $1.sealNumber : $0.date > $1.date }
        guard let trait else { return sorted }
        return sorted.filter { $0.traits.contains(trait) }
    }

    /// Traits present in at least one print, in the order of `PrintTrait.allCases`.
    static func traits(in prints: [KeepskyPrint]) -> [PrintTrait] {
        let present = Set(prints.flatMap(\.traits))
        return PrintTrait.allCases.filter(present.contains)
    }

    /// Prints for every eligible flight in the logbook.
    static func prints(flights: [Flight], now: Date = .now, weather: (Flight) -> PrintWeather = { _ in .clear }) -> [KeepskyPrint] {
        let mine = flights.filter { !$0.isFriend }
        return filter(mine.filter { KeepskyPrint.isEligible($0, now: now) }.map { KeepskyPrint.make(for: $0, history: mine, weather: weather($0)) }, by: nil)
    }
}
