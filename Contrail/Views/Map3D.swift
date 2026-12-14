import SwiftUI
import MapKit

// Shared pieces for the 3D real-world maps (backdrop and flight detail). MapKit only, original Contrail look.

// MARK: - Map style

/// The three looks of the map, persisted per device under `map.style`. Road traffic is stored separately under `map.roadTraffic`.
enum ContrailMapStyle: String, CaseIterable, Identifiable {
    case satellite3D, standard, dark

    static let storageKey = "map.style"
    static let trafficKey = "map.roadTraffic"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .satellite3D: return String(localized: "Satellite 3D")
        case .standard: return String(localized: "Standard")
        case .dark: return String(localized: "Dark")
        }
    }

    var symbol: String {
        switch self {
        case .satellite3D: return "globe.americas.fill"
        case .standard: return "map"
        case .dark: return "moon.stars.fill"
        }
    }

    /// Realistic elevation shows terrain and 3D buildings up close and the globe when zoomed far out.
    func mapStyle(traffic: Bool) -> MapStyle {
        switch self {
        case .satellite3D:
            return .hybrid(elevation: .realistic, pointsOfInterest: .excludingAll, showsTraffic: traffic)
        case .standard, .dark:
            return .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll, showsTraffic: traffic)
        }
    }
}

private struct ContrailMapStyleModifier: ViewModifier {
    var style: ContrailMapStyle
    var traffic: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .mapStyle(style.mapStyle(traffic: traffic))
            // Dark forces Apple's dark standard map whatever the system appearance is.
            .environment(\.colorScheme, style == .dark ? .dark : scheme)
    }
}

extension View {
    /// Applies a `ContrailMapStyle` (and the dark colour scheme for `.dark`) to a `Map`.
    func contrailMapStyle(_ style: ContrailMapStyle, traffic: Bool) -> some View {
        modifier(ContrailMapStyleModifier(style: style, traffic: traffic))
    }
}

/// Round glass button with a menu: three map styles (checkmark on the current one) and a road traffic toggle.
/// Reads and writes the same `@AppStorage` keys the maps read, so every map follows it.
struct MapStyleMenu: View {
    @AppStorage(ContrailMapStyle.storageKey) private var style: ContrailMapStyle = .satellite3D
    @AppStorage(ContrailMapStyle.trafficKey) private var traffic = false
    var size: CGFloat = 48

    var body: some View {
        Menu {
            Picker("Map style", selection: $style) {
                ForEach(ContrailMapStyle.allCases) { s in
                    Label(s.title, systemImage: s.symbol).tag(s)
                }
            }
            .pickerStyle(.inline)
            Toggle(isOn: $traffic) {
                Label("Traffic", systemImage: "car.fill")
            }
        } label: {
            Image(systemName: "square.stack.3d.up.fill")
                .font(.title3.weight(.medium))
                .foregroundStyle(Color.primary)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .contrailGlass(in: Circle(), interactive: true)
        .accessibilityLabel("Map style")
        .accessibilityValue(traffic ? "\(style.title), \(String(localized: "Traffic on"))" : style.title)
    }
}

// MARK: - Fly-in

enum MapFly {
    /// Runs a camera change with a slow eased move; assigns it at once under Reduce Motion.
    static func move(reduceMotion: Bool, slow: Bool = false, _ change: () -> Void) {
        if reduceMotion || ScreenshotScenario.calmMotion {
            change()
        } else {
            withAnimation(Theme.Motion.smooth.speed(slow ? 0.3 : 0.5)) { change() }
        }
    }
}

// MARK: - Globe framing

/// Pure camera maths: where to point a 3D `MapCamera` so a set of places fits. Long routes get a high, flat view that
/// shows the globe curving; short routes get a tilted, low view along the route.
enum GlobeFraming {
    struct Frame: Equatable {
        var center: Coord
        /// Metres from the centre point.
        var distance: Double
        var heading: Double
        var pitch: Double

        var mapCamera: MapCamera {
            MapCamera(centerCoordinate: center.cl, distance: distance, heading: heading, pitch: pitch)
        }
        var position: MapCameraPosition { .camera(mapCamera) }
    }

    /// Closest a fit may get (two airports in the same city).
    static let minFitDistance = 20_000.0
    static let maxDistance = 40_000_000.0

    /// Mean direction of the points on the sphere, so a set that straddles the date line still centres correctly.
    static func center(of coords: [Coord]) -> Coord? {
        guard !coords.isEmpty else { return nil }
        var x = 0.0, y = 0.0, z = 0.0
        for c in coords {
            let la = GeoMath.rad(c.lat), lo = GeoMath.rad(c.lon)
            x += cos(la) * cos(lo); y += cos(la) * sin(lo); z += sin(la)
        }
        let n = Double(coords.count)
        x /= n; y /= n; z /= n
        let h = (x * x + y * y).squareRoot()
        if h < 1e-9 && abs(z) < 1e-9 { return coords[0] }
        return Coord(lat: GeoMath.deg(atan2(z, h)), lon: GeoMath.deg(atan2(y, x)))
    }

    /// Distance in km from `center` to the farthest of the points.
    static func radiusKm(of coords: [Coord], around center: Coord) -> Double {
        coords.map { GeoMath.distanceKm(center, $0) }.max() ?? 0
    }

    /// Tilt for a fit radius: 40 degrees regionally, easing to flat for intercontinental spans.
    static func pitch(forRadiusKm r: Double) -> Double {
        switch r {
        case ..<1_200: return 40
        case ..<4_000: return 40 - 20 * (r - 1_200) / 2_800
        case ..<8_000: return 20 - 20 * (r - 4_000) / 4_000
        default: return 0
        }
    }

    /// Polyline segments for a route of this length: 24 for short ones up to 96 for the longest.
    static func segments(forKm km: Double) -> Int {
        min(96, max(24, Int(km / 70)))
    }

    /// Camera that fits all `coords`. `routeBearing` (degrees) turns the camera along the route when the span is short.
    /// `bottomBias` slides the view so the content sits higher on screen (for a sheet covering the lower part).
    static func frame(fitting coords: [Coord], routeBearing: Double? = nil, bottomBias: Double = 0) -> Frame? {
        guard let c0 = center(of: coords) else { return nil }
        let r = radiusKm(of: coords, around: c0)
        let tilt = pitch(forRadiusKm: r)
        let heading: Double = {
            guard let b = routeBearing, r < 750 else { return 0 }
            return (b.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        }()
        var centre = c0
        if bottomBias > 0, r > 0 {
            centre = GeoMath.destination(from: c0, bearingDeg: heading + 180, distanceKm: r * bottomBias)
        }
        let d = min(maxDistance, max(minFitDistance, r * 1_000 * 3.2 * (1 + tilt / 150)))
        return Frame(center: centre, distance: d, heading: heading, pitch: tilt)
    }

    /// Close, tilted view of one airport.
    static func airport(_ c: Coord, distance: Double = 9_000, heading: Double = 0, pitch: Double = 50) -> Frame {
        Frame(center: c, distance: distance, heading: heading, pitch: pitch)
    }

    /// Chase camera: looks along the track, a little ahead of the plane, from further back the higher it flies.
    static func chase(at c: Coord, trackDeg: Double, altitudeFt: Double, onGround: Bool = false) -> Frame {
        let altM = max(0, altitudeFt) * 0.3048
        let d = onGround ? 3_000 : min(90_000, max(12_000, 25_000 + altM * 4))
        let ahead = GeoMath.destination(from: c, bearingDeg: trackDeg, distanceKm: d / 1_000 * 0.25)
        return Frame(center: ahead, distance: d, heading: trackDeg, pitch: 55)
    }
}

// MARK: - Glowing route

/// A great-circle route drawn as a wide soft glow under a thin bright core. The flown part is solid, the rest dashed.
struct GlowRoute: MapContent {
    enum Progress: Equatable {
        /// Not flown: all dashed.
        case planned
        /// Flown: all solid.
        case complete
        /// In the air: solid up to this point, dashed after it.
        case partial(Coord)
    }

    var from: Coord
    var to: Coord
    var progress: Progress = .planned
    /// Fades the whole route (a diverted flight's original route).
    var dimmed = false
    var tint: Color = Theme.route

    private func line(_ a: Coord, _ b: Coord) -> [CLLocationCoordinate2D] {
        GeoMath.greatCircle(a, b, segments: GlobeFraming.segments(forKm: GeoMath.distanceKm(a, b))).map(\.cl)
    }

    private var flownEnd: Coord? {
        switch progress {
        case .planned: return nil
        case .complete: return to
        case .partial(let p): return p
        }
    }

    @MapContentBuilder
    private func stroke(_ pts: [CLLocationCoordinate2D], solid: Bool) -> some MapContent {
        MapPolyline(coordinates: pts)
            .stroke(tint.opacity(dimmed ? 0.10 : (solid ? 0.25 : 0.12)),
                    style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        if solid {
            MapPolyline(coordinates: pts)
                .stroke(tint.opacity(dimmed ? 0.5 : 1), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
        } else {
            MapPolyline(coordinates: pts)
                .stroke(tint.opacity(dimmed ? 0.35 : 0.8), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [4, 6]))
        }
    }

    var body: some MapContent {
        if let end = flownEnd {
            if progress != .complete {
                stroke(line(end, to), solid: false)
            }
            stroke(line(from, end), solid: true)
        } else {
            stroke(line(from, to), solid: false)
        }
    }
}

// MARK: - Plane marker

/// Airplane symbol turned to its true heading, with a soft shadow that drifts away and blurs as altitude grows.
/// The pulse ring shows only for a live position and never under Reduce Motion.
struct AltitudePlaneMarker: View {
    /// Aircraft track in degrees clockwise from north.
    var heading: Double
    /// Current heading of the map camera, so the symbol keeps pointing the true way on a rotated map.
    var mapHeading: Double = 0
    var altitudeFt: Double?
    var isLive: Bool
    var estimated = false
    var reduceMotion = false
    var size: CGFloat = 26

    private var lift: Double { min(1, max(0, (altitudeFt ?? 0) / 40_000)) }
    private var angle: Angle { .degrees(heading - 90 - mapHeading) }

    var body: some View {
        ZStack {
            PulseRing(color: Theme.sky, active: isLive && !estimated && !reduceMotion)
                .frame(width: size + 4, height: size + 4)
                .opacity(isLive && !estimated ? 1 : 0)
            Image(systemName: "airplane")
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(Color.black.opacity(0.45 - 0.2 * lift))
                .blur(radius: 1.5 + 5 * lift)
                .rotationEffect(angle)
                .offset(x: 3 + 10 * lift, y: 5 + 16 * lift)
            Image(systemName: "airplane")
                .font(.system(size: size, weight: .bold))
                .foregroundStyle(estimated ? Theme.muted : Color.white)
                .shadow(color: (estimated ? Color.clear : Theme.route).opacity(0.9), radius: 3)
                .rotationEffect(angle)
        }
        .accessibilityHidden(true)
    }
}
