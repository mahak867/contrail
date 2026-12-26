import CoreMotion
import MapKit
import SceneKit
import SwiftUI

// The sky view: Apple's satellite land from high up, with every plane as a small solid model at its true height above it,
// lit by the real sun and with its shadow on the ground. Cloud and rain come over it when the weather has them.

/// The weather drawn over the sky view.
struct SkyWeather: Equatable {
    /// 0 to 1.
    var rain = 0.0
    var cloud = 0.35

    /// `-keepsky.shot.skyrain 0.8` rains in a screenshot run.
    static var shot: SkyWeather {
        let r = ScreenshotScenario.isActive ? UserDefaults.standard.double(forKey: "keepsky.shot.skyrain") : 0
        return SkyWeather(rain: r, cloud: r > 0 ? 0.95 : 0.35)
    }
}

/// Which model stands for a type. Only true matches: a type with no model of its own isn't shown as another.
enum SkyPlaneModel {
    private static let same: [String: String] = ["B789": "B789", "A21N": "A21N", "A321": "A321", "A359": "A359", "B77W": "B77W",
                                                 "B38M": "B38M", "B739": "B739", "E75L": "E75L", "E75S": "E75L"]
    static func name(_ type: String?) -> String? { type.flatMap { same[$0.uppercased()] } }

    @MainActor private static var loaded: [String: SCNNode] = [:]
    /// A copy to place in the scene, a metre to the unit, nose along -x.
    @MainActor static func node(_ name: String, accent: UIColor) -> (node: SCNNode, length: Double)? {
        if loaded[name] == nil {
            guard let url = Bundle.main.url(forResource: name, withExtension: "usdz"), let scene = try? SCNScene(url: url) else { return nil }
            let n = SCNNode()
            for c in scene.rootNode.childNodes { n.addChildNode(c) }
            loaded[name] = n
        }
        guard let base = loaded[name] else { return nil }
        let copy = base.clone()
        copy.enumerateHierarchy { n, _ in
            guard let g = n.geometry?.copy() as? SCNGeometry else { return }
            g.materials = g.materials.map { m in
                guard (m.name ?? "").contains("livery"), let own = m.copy() as? SCNMaterial else { return m }
                own.diffuse.contents = accent
                return own
            }
            n.geometry = g
        }
        let (lo, hi) = base.boundingBox
        return (copy, Double(max(hi.x - lo.x, hi.z - lo.z)))
    }
}

struct SkyWorldView: View {
    var sightings: [SkySighting]
    var trails: SkyTrails
    var observer: Coord
    var facing: Double?
    var now: Date
    var weather: SkyWeather = .shot
    var focusID: String?
    var onSelect: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var position: MapCameraPosition
    @State private var camera: SkyMapCamera?

    init(sightings: [SkySighting], trails: SkyTrails, observer: Coord, facing: Double?, now: Date, focusID: String?, onSelect: @escaping (String) -> Void) {
        self.sightings = sightings; self.trails = trails; self.observer = observer; self.facing = facing; self.now = now
        self.focusID = focusID; self.onSelect = onSelect
        _position = State(initialValue: .camera(MapCamera(centerCoordinate: observer.cl, distance: Self.far, heading: facing ?? 0, pitch: 72)))
    }

    /// Metres from the middle: near enough for the map to lean back, far enough to see the planes about.
    private static var far: Double {
        let set = ScreenshotScenario.isActive ? UserDefaults.standard.double(forKey: "keepsky.shot.skyfar") : 0
        return set > 0 ? set : 70_000
    }

    private func place(_ s: SkySighting) -> SkyMapCamera.Point {
        SkyMapCamera.place(s.plane.coordinate, up: max(0.1, (s.plane.altitudeFt ?? 0) * 0.000_304_8), from: observer)
    }

    var body: some View {
        let sun = SkyChart.sun(observer: observer, date: now)
        GeometryReader { box in
            MapReader { proxy in
                Map(position: $position, interactionModes: [.pan, .zoom, .rotate, .pitch]) {
                }
                .mapStyle(.imagery(elevation: .realistic))
                .mapControlVisibility(.hidden)
                .onMapCameraChange(frequency: .continuous) { c in
                    // The same camera comes round again while it rests: only a real move redraws the layers over it.
                    let next = measured(c.camera, proxy, box.size)
                    if next != camera { camera = next }
                }
            }
            .overlay {
                if let camera {
                    // Apple's pictures are always taken by day, so evening and night are laid over them.
                    Color(red: 0.01, green: 0.03, blue: 0.1).opacity(0.62 * max(0, min(1, (4 - sun.elevationDeg) / 14))).allowsHitTesting(false)
                    SkyTrailLines(sightings: sightings, trails: trails, camera: camera, now: now, focusID: focusID, place: place).allowsHitTesting(false)
                    SkyAirScene(camera: camera, planes: sightings.map { s in
                        SkyAirScene.Craft(id: s.id, at: place(s), track: s.plane.trackDeg ?? 0, climb: climb(s.plane), model: SkyPlaneModel.name(s.plane.typeCode),
                                          chosen: s.id == focusID, yours: s.route?.isYours == true)
                    }, sun: sun, weather: weather)
                    .allowsHitTesting(false)
                    if weather.rain > 0.02 { SkyRainGlass(rain: weather.rain, still: reduceMotion || ScreenshotScenario.calmMotion).allowsHitTesting(false) }
                    SkyNames(sightings: sightings, camera: camera, focusID: focusID, place: place, onSelect: onSelect)
                }
            }
        }
        .frame(height: 520)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func climb(_ p: SkyPlane) -> Double {
        let kms = max(60, p.groundSpeedKt ?? 300) * 1.852 / 3_600
        return max(-12, min(16, atan2((p.verticalRateFpm ?? 0) * 0.000_005_08, kms) * 180 / .pi * 1.6 + 1.5))
    }

    /// The map's own camera, with its lens measured from where the map puts a known point.
    private func measured(_ c: MapCamera, _ proxy: MapProxy, _ size: CGSize) -> SkyMapCamera {
        let center = Coord(lat: c.centerCoordinate.latitude, lon: c.centerCoordinate.longitude), km = c.distance / 1_000, across = km * 0.12
        let side = GeoMath.destination(from: center, bearingDeg: c.heading + 90, distanceKm: across)
        var focal = Double(size.height) / 2 / tan(15 * .pi / 180)
        if let a = proxy.convert(center.cl, to: .local), let b = proxy.convert(side.cl, to: .local) {
            let f = Double(hypot(b.x - a.x, b.y - a.y)) * km / across
            if f > focal * 0.4, f < focal * 2.5 { focal = f }
        }
        return SkyMapCamera(origin: observer, center: center, distance: km, heading: c.heading, pitch: c.pitch, focal: focal.rounded(), size: size)
    }
}

// MARK: - Trails

/// The way each plane has come, thinning and fading at the old end, and a fine line down to the place under it.
private struct SkyTrailLines: View {
    var sightings: [SkySighting]
    var trails: SkyTrails
    var camera: SkyMapCamera
    var now: Date
    var focusID: String?
    var place: (SkySighting) -> SkyMapCamera.Point

    var body: some View {
        Canvas { g, _ in
            for s in sightings {
                let here = place(s), chosen = s.id == focusID
                guard let end = camera.project(here)?.at else { continue }
                if let foot = camera.project(.init(east: here.east, up: 0, north: here.north))?.at {
                    var p = Path(); p.move(to: end); p.addLine(to: foot)
                    g.stroke(p, with: .color(.white.opacity(chosen ? 0.7 : 0.28)), lineWidth: 1)
                }
                let way = trails.trail(for: s.id, now: now).compactMap { t in
                    camera.project(SkyMapCamera.place(t.coordinate, up: max(0.1, (t.altitudeFt ?? 0) * 0.000_304_8), from: camera.origin))?.at
                } + [end]
                for i in 1..<max(1, way.count) {
                    let k = Double(i) / Double(way.count)
                    var p = Path(); p.move(to: way[i - 1]); p.addLine(to: way[i])
                    g.stroke(p, with: .color((chosen ? Color(red: 0.6, green: 0.84, blue: 1) : .white).opacity(k * k * (chosen ? 0.95 : 0.7))), style: StrokeStyle(lineWidth: (chosen ? 4 : 2.6) * k, lineCap: .butt))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Names

/// Each plane's callsign and height beside it, white with a dark edge like the names on the satellite map.
private struct SkyNames: View {
    var sightings: [SkySighting]
    var camera: SkyMapCamera
    var focusID: String?
    var place: (SkySighting) -> SkyMapCamera.Point
    var onSelect: (String) -> Void

    var body: some View {
        let seen: [(s: SkySighting, at: CGPoint)] = sightings.compactMap { s in camera.project(place(s)).map { (s, $0.at) } }
        let ordered = seen.sorted { a, b in a.s.id == focusID && b.s.id != focusID }
        let spots = layout(ordered)
        ZStack(alignment: .topLeading) {
            if let you = camera.project(.init(east: 0, up: 0, north: 0))?.at {
                Circle().fill(Color(red: 0.12, green: 0.53, blue: 1)).frame(width: 15, height: 15)
                    .overlay(Circle().stroke(.white, lineWidth: 3)).shadow(color: .black.opacity(0.35), radius: 4).position(you)
            }
            ForEach(ordered, id: \.s.id) { item in
                Button { onSelect(item.s.id) } label: { Color.clear.contentShape(Circle()) }
                    .buttonStyle(.plain).frame(width: 56, height: 56).position(item.at)
                    .accessibilityHidden(true)
                if SkyPlaneModel.name(item.s.plane.typeCode) == nil {
                    Circle().fill(.white).frame(width: 7, height: 7).shadow(color: .black.opacity(0.6), radius: 3).position(item.at)
                }
                if let p = spots[item.s.id] {
                    VStack(spacing: 0) {
                        Text(verbatim: SkyChartLabel.text(item.s)).font(.system(size: item.s.id == focusID ? 15 : 13, weight: .bold))
                        Text(verbatim: height(item.s.plane)).font(.system(size: 11, weight: .semibold).monospacedDigit()).opacity(0.94)
                    }
                    .foregroundStyle(.white).shadow(color: .black.opacity(0.75), radius: 1.5, y: 1).shadow(color: .black.opacity(0.45), radius: 6)
                    .fixedSize().position(p).allowsHitTesting(false)
                }
            }
        }
    }

    private func height(_ p: SkyPlane) -> String {
        let r = p.verticalRateFpm ?? 0
        return SkyText.altitude(p.altitudeFt) + (r > 200 ? " ↑" : r < -200 ? " ↓" : "")
    }

    private func layout(_ list: [(s: SkySighting, at: CGPoint)]) -> [String: CGPoint] {
        var used: [CGRect] = list.map { CGRect(x: $0.at.x - 24, y: $0.at.y - 14, width: 48, height: 28) }, out: [String: CGPoint] = [:]
        if let you = camera.project(.init(east: 0, up: 0, north: 0)) { used.append(CGRect(x: you.at.x - 13, y: you.at.y - 13, width: 26, height: 26)) }
        let area = CGRect(origin: .zero, size: camera.size).insetBy(dx: 6, dy: 6)
        for item in list {
            let w = max(CGFloat(SkyChartLabel.text(item.s).count) * 9 + 4, 66), h: CGFloat = 31, big: CGFloat = item.s.id == focusID ? 12 : 0
            for c in [CGPoint(x: item.at.x, y: item.at.y + 34 + big), CGPoint(x: item.at.x, y: item.at.y - 34 - big), CGPoint(x: item.at.x + 34 + big + w / 2, y: item.at.y), CGPoint(x: item.at.x - 34 - big - w / 2, y: item.at.y)] {
                let r = CGRect(x: c.x - w / 2, y: c.y - h / 2, width: w, height: h)
                if area.contains(r), !used.contains(where: { $0.intersects(r) }) { used.append(r); out[item.s.id] = c; break }
            }
        }
        return out
    }
}

// MARK: - Planes, shadows and cloud

/// A clear layer over the map with the same camera, so what it draws sits in the map's own space.
struct SkyAirScene: UIViewRepresentable {
    struct Craft: Equatable {
        var id: String, at: SkyMapCamera.Point, track: Double, climb: Double, model: String?, chosen: Bool, yours: Bool
    }
    var camera: SkyMapCamera
    var planes: [Craft]
    var sun: (azimuthDeg: Double, elevationDeg: Double)
    var weather: SkyWeather

    func makeCoordinator() -> Stage { Stage() }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.backgroundColor = .clear
        v.isOpaque = false
        v.antialiasingMode = .multisampling4X
        v.scene = context.coordinator.scene
        v.pointOfView = context.coordinator.eye
        v.isUserInteractionEnabled = false
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) { context.coordinator.show(self) }

    @MainActor final class Stage {
        let scene = SCNScene(), eye = SCNNode()
        private let sun = SCNNode(), clouds = SCNNode()
        private var crafts: [String: (body: SCNNode, shade: SCNNode, model: String?, length: Double)] = [:]
        private var lit = "", cloudy = -1.0

        init() {
            eye.camera = SCNCamera()
            eye.camera?.zNear = 0.5
            eye.camera?.zFar = 2_000
            eye.camera?.wantsHDR = false
            sun.light = SCNLight()
            sun.light?.type = .directional
            for n in [eye, sun, clouds] { scene.rootNode.addChildNode(n) }
        }

        func show(_ s: SkyAirScene) {
            let f = s.camera.frame
            func v(_ p: SkyMapCamera.Point) -> SCNVector3 { SCNVector3(p.east, p.up, -p.north) }
            func simd(_ p: SkyMapCamera.Point) -> SIMD4<Float> { SIMD4(Float(p.east), Float(p.up), Float(-p.north), 0) }
            var m = simd_float4x4()
            m.columns = (simd(f.right), simd(f.above), -simd(f.into), SIMD4(Float(f.eye.east), Float(f.eye.up), Float(-f.eye.north), 1))
            eye.simdTransform = m
            eye.camera?.projectionDirection = .vertical
            eye.camera?.fieldOfView = CGFloat(2 * atan(Double(s.camera.size.height) / 2 / s.camera.focal) * 180 / .pi)

            let up = s.sun.elevationDeg, a = s.sun.azimuthDeg * .pi / 180, e = max(up, 14) * .pi / 180
            let to = SIMD3<Double>(sin(a) * cos(e), sin(e), -cos(a) * cos(e)), day = max(0, min(1, (up + 4) / 12)) * (1 - 0.86 * s.weather.rain)
            light(up: up, towards: to, rain: s.weather.rain)
            hangClouds(s.weather)

            for id in crafts.keys where !s.planes.contains(where: { $0.id == id }) {
                if let c = crafts.removeValue(forKey: id) { c.body.removeFromParentNode(); c.shade.removeFromParentNode() }
            }
            for p in s.planes {
                var c = crafts[p.id] ?? {
                    let new = (body: SCNNode(), shade: SCNNode(), model: String?.none, length: 60.0)
                    for n in [new.body, new.shade] { scene.rootNode.addChildNode(n) }
                    return new
                }()
                if c.model != p.model, let name = p.model, let made = SkyPlaneModel.node(name, accent: Self.accent(p)) {
                    c.body.childNodes.forEach { $0.removeFromParentNode() }
                    c.body.addChildNode(made.node); c.model = name; c.length = made.length
                    let g = SCNPlane(width: 88, height: 88), mat = SCNMaterial()
                    mat.lightingModel = .constant; mat.diffuse.contents = UIImage(named: "\(name)-shadow.png"); mat.isDoubleSided = true; mat.writesToDepthBuffer = false; mat.readsFromDepthBuffer = false
                    g.materials = [mat]; c.shade.childNodes.forEach { $0.removeFromParentNode() }
                    let flat = SCNNode(geometry: g); flat.eulerAngles.x = -.pi / 2; c.shade.addChildNode(flat); c.shade.renderingOrder = -5
                }
                crafts[p.id] = c
                let depth = s.camera.project(p.at)?.depth ?? 100
                // Each keeps its size on the screen, and big types stay bigger than small ones.
                let points = (30 + c.length * 0.8) * (p.chosen ? 1.35 : 1) * max(0.7, min(1.3, 85 / depth)), k = points * depth / s.camera.focal / c.length
                let t = p.track * .pi / 180, turn = atan2(-cos(t), -sin(t))
                c.body.position = v(p.at); c.body.scale = SCNVector3(k, k, k)
                c.body.simdOrientation = simd_quatf(angle: Float(turn), axis: [0, 1, 0]) * simd_quatf(angle: Float(-p.climb * .pi / 180), axis: [0, 0, 1])
                let lift = p.at.up / max(to.y, 0.34)
                c.shade.position = SCNVector3(p.at.east - to.x * lift, 0.05, -p.at.north - to.z * lift); c.shade.scale = SCNVector3(k, 1, k)
                c.shade.eulerAngles.y = Float(turn); c.shade.opacity = CGFloat(0.5 * day); c.shade.isHidden = c.model == nil || day < 0.04
            }
        }

        private static func accent(_ p: Craft) -> UIColor {
            if p.yours { return UIColor(red: 0.07, green: 0.25, blue: 0.56, alpha: 1) }
            let list: [UIColor] = [UIColor(red: 0.07, green: 0.25, blue: 0.56, alpha: 1), UIColor(red: 0.6, green: 0.11, blue: 0.1, alpha: 1), UIColor(red: 0.05, green: 0.42, blue: 0.38, alpha: 1), UIColor(red: 0.34, green: 0.15, blue: 0.5, alpha: 1), UIColor(red: 0.1, green: 0.12, blue: 0.17, alpha: 1)]
            return list[Int(p.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xffff }) % list.count]
        }

        private func light(up: Double, towards to: SIMD3<Double>, rain: Double) {
            let key = "\(Int(up))|\(Int(to.x * 20))|\(Int(to.z * 20))|\(Int(rain * 10))"
            guard key != lit else { return }
            lit = key
            let low = max(0, min(1, up / 18)), bright = max(0, min(1, (up + 4) / 12)), clear = 1 - rain * 0.86
            sun.simdLook(at: -SIMD3<Float>(to), up: [0, 1, 0], localFront: [0, 0, -1])
            sun.light?.color = UIColor(red: 1, green: 0.78 + 0.18 * low, blue: 0.55 + 0.36 * low, alpha: 1)
            sun.light?.intensity = CGFloat(1_500 * bright * clear + 130)
            scene.lightingEnvironment.contents = Self.air(up: up, towards: to, rain: rain)
            scene.lightingEnvironment.intensity = CGFloat(1.1 + 0.9 * bright)
        }

        /// What the paint and windows give back: the sky above, the ground below, and a soft sun.
        private static func air(up: Double, towards to: SIMD3<Double>, rain: Double) -> UIImage {
            let w = 128, h = 64, day = max(0.22, min(1, (up + 6) / 16)), warm = max(0, 1 - abs(up - 2) / 14) * (1 - rain)
            var px = [UInt8](repeating: 255, count: w * h * 4)
            for y in 0..<h { for x in 0..<w {
                let el = (0.5 - (Double(y) + 0.5) / Double(h)) * .pi, az = ((Double(x) + 0.5) / Double(w) - 0.5) * 2 * .pi
                let d = SIMD3(sin(az) * cos(el), sin(el), -cos(az) * cos(el)), k = d.y > 0 ? pow(1 - d.y, 3.5) : 1.0
                let grey = SIMD3(0.55, 0.6, 0.65), blue = SIMD3(0.2, 0.42, 0.75) * (1 - k) + SIMD3(0.78 + 0.18 * warm, 0.87 - 0.06 * warm, 0.95 - 0.3 * warm) * k
                var c = d.y > 0 ? blue * (1 - rain) + grey * rain : SIMD3(0.24, 0.26, 0.27) * (0.5 + 0.5 * pow(1 + d.y, 5))
                c *= day; c += SIMD3(1, 0.93, 0.8) * pow(max(0, (d * to).sum()), 50) * day * (1 - rain)
                for i in 0..<3 { px[(y * w + x) * 4 + i] = UInt8(max(0, min(255, c[i] * 255))) }
            } }
            return Self.picture(&px, w, h)
        }

        private static func picture(_ px: inout [UInt8], _ w: Int, _ h: Int) -> UIImage {
            let info = CGImageAlphaInfo.premultipliedLast.rawValue
            guard let c = px.withUnsafeMutableBytes({ CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info)?.makeImage() }) else { return UIImage() }
            return UIImage(cgImage: c)
        }

        /// Clouds are a stack of see-through sheets, each cut a little smaller than the one below, which reads as a round top.
        private func hangClouds(_ w: SkyWeather) {
            guard abs(cloudy - (w.cloud + w.rain * 10)) > 0.01 else { return }
            cloudy = w.cloud + w.rain * 10
            clouds.childNodes.forEach { $0.removeFromParentNode() }
            let cover = max(w.cloud * 0.5, w.rain * 0.62), n = 256, layers = 9
            guard cover > 0.08 else { return }
            let noise = Self.lumps(n)
            for l in 0..<layers {
                let up = Double(l) / Double(layers - 1), cut = 1 - cover + 0.28 * pow(up, 1.7) + 0.05 * (1 - up) * (1 - up)
                var px = [UInt8](repeating: 0, count: n * n * 4)
                for y in 0..<n { for x in 0..<n {
                    let v = noise[y * n + x], edge = max(0, min(1, (v - cut) / 0.06)), a = edge * edge * (3 - 2 * edge) * 0.46
                    guard a > 0 else { continue }
                    let to = noise[((y + 4) % n) * n + (x + 3) % n], lit = max(0, min(1, 0.6 + (v - to) * 3.4 + up * 0.5)), base = 0.52 + 0.46 * lit, grey = 0.4 + 0.46 * up, c = base * (1 - w.rain * 0.85) + grey * w.rain * 0.85, i = (y * n + x) * 4
                    px[i] = UInt8(c * a * 250); px[i + 1] = UInt8(c * a * 252); px[i + 2] = UInt8(min(1, c * 1.02) * a * 255); px[i + 3] = UInt8(a * 255)
                } }
                let g = SCNPlane(width: 150, height: 150), m = SCNMaterial()
                m.lightingModel = .constant; m.diffuse.contents = Self.picture(&px, n, n); m.diffuse.wrapS = .repeat; m.diffuse.wrapT = .repeat; m.diffuse.contentsTransform = SCNMatrix4MakeScale(2.6, 2.6, 1); m.diffuse.mipFilter = .linear
                m.isDoubleSided = true; m.writesToDepthBuffer = false; m.blendMode = .alpha; g.materials = [m]
                let node = SCNNode(geometry: g); node.eulerAngles.x = -.pi / 2; node.position.y = Float(1.4 + up * 1.8); node.renderingOrder = 5 + l; clouds.addChildNode(node)
            }
        }

        /// Soft noise that repeats, 0 to 1.
        private static func lumps(_ n: Int) -> [Double] {
            var seed: UInt64 = 7, sum = [Double](repeating: 0, count: n * n), amp = 1.0, cells = 4
            func rnd() -> Double { seed = (seed &* 48_271) % 2_147_483_647; return Double(seed) / 2_147_483_647 }
            for _ in 0..<6 {
                let g = (0..<cells * cells).map { _ in rnd() }
                func s(_ t: Double) -> Double { t * t * (3 - 2 * t) }
                for y in 0..<n { for x in 0..<n {
                    let fx = Double(x) / Double(n) * Double(cells), fy = Double(y) / Double(n) * Double(cells), i = Int(fx), j = Int(fy), u = s(fx - Double(i)), v = s(fy - Double(j)), i1 = (i + 1) % cells, j1 = (j + 1) % cells
                    let a = g[j * cells + i] * (1 - u) + g[j * cells + i1] * u, b = g[j1 * cells + i] * (1 - u) + g[j1 * cells + i1] * u
                    sum[y * n + x] += amp * (a * (1 - v) + b * v)
                } }
                amp *= 0.52; cells *= 2
            }
            let lo = sum.min() ?? 0, hi = sum.max() ?? 1
            return sum.map { ($0 - lo) / max(0.001, hi - lo) }
        }
    }
}

// MARK: - Rain on the glass

/// Rain in front of the sky view: thin streaks falling at three depths, and drops on the glass that grow, join and run
/// the way the phone leans. Still under Reduce Motion.
struct SkyRainGlass: View {
    var rain: Double
    var still: Bool
    @State private var pane = SkyRainPane()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 40, paused: still)) { t in
            Canvas(rendersAsynchronously: false) { g, size in
                pane.step(to: t.date, size: size, rain: rain, still: still)
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [Color(red: 0.45, green: 0.52, blue: 0.58).opacity(0.42 * rain), Color(red: 0.2, green: 0.25, blue: 0.3).opacity(0.4 * rain)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                for s in pane.streaks {
                    var p = Path(); p.move(to: s.at); p.addLine(to: CGPoint(x: s.at.x - s.length * pane.slant, y: s.at.y - s.length))
                    g.stroke(p, with: .linearGradient(Gradient(colors: [.white.opacity(s.alpha * rain), .white.opacity(0)]), startPoint: s.at, endPoint: CGPoint(x: s.at.x - s.length * pane.slant, y: s.at.y - s.length)), lineWidth: s.width)
                }
                for d in pane.drops {
                    let r = d.r, box = CGRect(x: d.x - r, y: d.y - r * 1.1, width: r * 2, height: r * 2.2), shape = Path(ellipseIn: box)
                    // Upside down inside a drop: the bright sky shows at the bottom and the dark land at the top.
                    g.fill(shape, with: .linearGradient(Gradient(stops: [.init(color: .black.opacity(0.34), location: 0), .init(color: .black.opacity(0.04), location: 0.5), .init(color: .white.opacity(0.42), location: 1)]), startPoint: CGPoint(x: d.x, y: box.minY), endPoint: CGPoint(x: d.x, y: box.maxY)))
                    if r > 2 {
                        g.stroke(shape, with: .color(.black.opacity(0.2)), lineWidth: 0.5)
                        g.fill(Path(ellipseIn: CGRect(x: d.x - r * 0.5, y: d.y - r * 0.7, width: r * 0.42, height: r * 0.34)), with: .color(.white.opacity(0.9)))
                    }
                }
            }
        }
        .onAppear { if !still { pane.feelLean() } }
        .onDisappear { pane.stop() }
        .accessibilityHidden(true)
    }
}

/// The water on the glass, in points.
final class SkyRainPane {
    struct Drop { var x: Double, y: Double, r: Double, vx = 0.0, vy = 0.0, left = 0.0 }
    struct Streak { var at: CGPoint, length: Double, width: Double, alpha: Double, speed: Double }
    private(set) var drops: [Drop] = [], streaks: [Streak] = []
    let slant = 0.16
    private var last: Date?, down = (x: 0.05, y: 1.0), motion: CMMotionManager?, random = SystemRandomNumberGenerator()
    private func rnd(_ a: Double = 0, _ b: Double = 1) -> Double { Double.random(in: a...b, using: &random) }

    func feelLean() {
        let m = CMMotionManager()
        guard m.isDeviceMotionAvailable else { return }
        m.deviceMotionUpdateInterval = 1.0 / 20
        m.startDeviceMotionUpdates(to: .main) { [weak self] d, _ in
            guard let g = d?.gravity else { return }
            let n = max(0.35, hypot(g.x, g.y)); self?.down = (g.x / n, -g.y / n)
        }
        motion = m
    }
    func stop() { motion?.stopDeviceMotionUpdates(); motion = nil }

    func step(to t: Date, size: CGSize, rain: Double, still: Bool) {
        let w = Double(size.width), h = Double(size.height)
        guard w > 1, h > 1 else { return }
        if last == nil {
            for _ in 0..<Int(w * h / 2_300 * rain) { drops.append(Drop(x: rnd(0, w), y: rnd(0, h), r: 1.1 + pow(rnd(), 3.2) * 7)) }
            for i in 0..<Int(110 * rain) {
                let deep = Double(i % 3)
                streaks.append(Streak(at: CGPoint(x: rnd(-40, w + 40), y: rnd(0, h)), length: 74 - deep * 22, width: 1.1 - deep * 0.3, alpha: 0.4 - deep * 0.1, speed: 1_050 - deep * 260))
            }
        }
        let dt = min(0.05, t.timeIntervalSince(last ?? t)); last = t
        guard !still, dt > 0 else { return }
        for i in streaks.indices {
            streaks[i].at.y += streaks[i].speed * dt; streaks[i].at.x += streaks[i].speed * dt * slant
            if Double(streaks[i].at.y) - streaks[i].length > h { streaks[i].at = CGPoint(x: rnd(-60, w), y: rnd(-60, 0)) }
        }
        if rnd() < rain * dt * w * h / 26_000, drops.count < 200 { drops.append(Drop(x: rnd(0, w), y: rnd(0, h), r: 1.1 + pow(rnd(), 3.2) * 6)) }
        var beads: [Drop] = []
        for i in drops.indices {
            // Small drops hold on to the glass; big ones let go.
            let pull = max(0, drops[i].r - 4.4) * 34, hold = exp(-dt * 3.2)
            drops[i].vx = drops[i].vx * hold + (down.x * pull + rnd(-0.25, 0.25) * pull) * dt * 3.2; drops[i].vy = drops[i].vy * hold + down.y * pull * dt * 3.2
            drops[i].x += drops[i].vx * dt; drops[i].y += drops[i].vy * dt; drops[i].left += hypot(drops[i].vx, drops[i].vy) * dt
            if drops[i].left > drops[i].r * 2.6 {
                drops[i].left = 0; let r = drops[i].r * rnd(0.16, 0.32); beads.append(Drop(x: drops[i].x, y: drops[i].y - drops[i].r * 1.2, r: r)); drops[i].r = max(2, drops[i].r - r * r * 0.03)
                for j in drops.indices where j != i && drops[j].r > 0 && drops[j].r <= drops[i].r && hypot(drops[j].x - drops[i].x, drops[j].y - drops[i].y) < drops[i].r + drops[j].r * 0.6 { drops[i].r = min(9, cbrt(pow(drops[i].r, 3) + pow(drops[j].r, 3))); drops[j].r = 0 }
            }
        }
        drops = (drops + beads).filter { $0.r > 0.4 && $0.x > -20 && $0.x < w + 20 && $0.y > -20 && $0.y < h + 20 }
        if drops.count > 230 { drops.removeFirst(drops.count - 230) }
    }
}
