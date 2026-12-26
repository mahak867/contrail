import SwiftUI
import SceneKit

// The plane itself in the aircraft card, to turn with a finger or the pointer: soft lights along the body, a polished
// floor that mirrors it, and a soft shadow. The models are made by tools/planes and shared with the sky view and the
// web app. The Mac app builds this file too.

enum PlaneModel {
    /// Only true matches: a type with no model of its own isn't shown as another.
    private static let own: [String: String] = ["B789": "B789", "A21N": "A21N", "A321": "A321", "B739": "B739", "A359": "A359", "B77W": "B77W", "B38M": "B38M", "E75L": "E75L", "E75S": "E75L"]
    static func file(for type: String?) -> URL? { type.flatMap { own[$0] }.flatMap { Bundle.main.url(forResource: $0, withExtension: "usdz") } }

    /// The airline's own colour for the tail and engines, otherwise a steady one made from its code (the same as the web app).
    static func tail(_ iata: String) -> Color {
        let code = iata.trimmingCharacters(in: .whitespaces).uppercased()
        if let c = colours[code] { return WindowColour.hex(c) }
        var h: UInt32 = 2_166_136_261
        for u in code.utf16 { h = (h ^ UInt32(u)) &* 16_777_619 }
        // hsl(hue, 45%, 38%), as hue, saturation and brightness.
        return Color(hue: Double(h % 360) / 360, saturation: 0.6207, brightness: 0.551)
    }
    private static let colours: [String: UInt32] = [
        "G9": 0xC8102E, "EK": 0xB5121B, "QR": 0x5C0632, "EY": 0x8C6A3F, "FZ": 0x1E3D6B, "6E": 0x1B2A7A,
        "AI": 0xC8102E, "UK": 0x5B2C6F, "SG": 0xD4202C, "IX": 0xE35205, "SV": 0x006C35, "WY": 0x7A1E2B,
        "GF": 0x8C6A3F, "KU": 0x1D3E7A, "J9": 0x00A1DE, "UA": 0x005DAA, "AA": 0x0078D2, "DL": 0xC01933,
        "WN": 0x304CB2, "B6": 0x003876, "AS": 0x01426A, "AC": 0xD22630, "BA": 0x075AAA, "LH": 0x05164D,
        "AF": 0x002157, "KL": 0x00A1DE, "TK": 0xC70A0C, "SQ": 0x1D2A5D, "CX": 0x006564, "QF": 0xE0001B,
        "NH": 0x13448F, "JL": 0xCC0000, "FR": 0x073590, "U2": 0xFF6600, "W6": 0xC6007E, "VS": 0xDA0530,
        "IB": 0xD7192D, "LX": 0xE2001A, "OS": 0xE2001A, "AY": 0x0B1560, "SK": 0x000F65, "EI": 0x007A53,
        "MH": 0x0B3B7A, "TG": 0x5C2D91, "KE": 0x00A0DE, "OZ": 0x9B2335, "CA": 0xD7000F, "MU": 0x1A3E85,
        "CZ": 0x0A4F9B, "ET": 0x078930,
    ]
}

@MainActor final class PlaneScene {
    let scene = SCNScene()
    let camera = SCNNode()
    private let turntable = SCNNode()

    init?(file: URL, tail: Color, dark: Bool) {
        guard let model = try? SCNScene(url: file) else { return nil }
        let ground = dark ? CGColor(srgbRed: 0.051, green: 0.086, blue: 0.149, alpha: 1) : CGColor(srgbRed: 0.796, green: 0.839, blue: 0.894, alpha: 1)
        let plane = SCNNode()
        for n in model.rootNode.childNodes { plane.addChildNode(n) }
        let (lo, hi) = plane.boundingBox
        let length = CGFloat(hi.x - lo.x)
        guard length > 0 else { return nil }
        let size = 10 / length
        plane.scale = SCNVector3(size, size, size)
        plane.position = SCNVector3(-CGFloat(lo.x + hi.x) / 2 * size, 0, 0)
        let accent = tail.resolve(in: EnvironmentValues()).cgColor
        plane.enumerateHierarchy { n, _ in
            for m in n.geometry?.materials ?? [] where m.name?.lowercased().contains("livery") == true { m.diffuse.contents = accent }
        }
        turntable.addChildNode(plane)
        scene.rootNode.addChildNode(turntable)
        scene.background.contents = ground
        scene.lightingEnvironment.contents = Self.studio(dark: dark)
        scene.lightingEnvironment.intensity = dark ? 1.5 : 1.7

        let floor = SCNFloor()
        floor.reflectivity = dark ? 0.3 : 0.2
        floor.reflectionFalloffEnd = 3.4
        floor.reflectionResolutionScaleFactor = 0.7
        floor.firstMaterial?.diffuse.contents = ground
        floor.firstMaterial?.lightingModel = .constant
        let floorNode = SCNNode(geometry: floor)
        floorNode.position = SCNVector3(0, CGFloat(lo.y) * size - 0.55, 0)
        scene.rootNode.addChildNode(floorNode)
        scene.fogColor = ground
        scene.fogStartDistance = 20
        scene.fogEndDistance = 44

        let sun = SCNNode(), light = SCNLight()
        light.type = .directional
        light.intensity = dark ? 380 : 520
        light.castsShadow = true
        light.shadowMode = .deferred
        light.shadowRadius = 9
        light.shadowSampleCount = 24
        light.shadowColor = CGColor(srgbRed: 0, green: 0.01, blue: 0.04, alpha: dark ? 0.55 : 0.32)
        light.orthographicScale = 9
        sun.light = light
        sun.position = SCNVector3(3.5, 12, 4.5)
        sun.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(sun)

        let lens = SCNCamera()
        lens.fieldOfView = 26
        lens.zNear = 0.5
        lens.zFar = 90
        lens.wantsHDR = true
        camera.camera = lens
        scene.rootNode.addChildNode(camera)
        aim(tip: 13, aspect: 1.6, floor: CGFloat(lo.y) * size)
        turn(to: 38)
    }

    private var low: CGFloat = 0
    func aim(tip: Double, aspect: CGFloat, floor: CGFloat? = nil) {
        if let floor { low = floor }
        let half = tan(13 * CGFloat.pi / 180), far = max(12.5, 6.1 / (half * aspect) + 2.4), t = CGFloat(tip) * .pi / 180
        camera.camera?.projectionDirection = .vertical
        camera.position = SCNVector3(0, sin(t) * far + low * 0.4, cos(t) * far)
        camera.look(at: SCNVector3(0, low * 0.42, 0))
    }

    func turn(to degrees: Double, over seconds: Double = 0) {
        SCNTransaction.begin()
        SCNTransaction.animationDuration = seconds
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
        turntable.eulerAngles = SCNVector3(0, degrees * .pi / 180, 0)
        SCNTransaction.commit()
    }

    /// Soft boxes to reflect: a long one overhead, a cool one to the left, a warm one to the right.
    private static func studio(dark: Bool) -> CGImage? {
        let w = 512, h = 256
        guard let g = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let base: CGFloat = dark ? 0.045 : 0.46
        g.setFillColor(CGColor(srgbRed: base * 0.9, green: base * 0.97, blue: base * 1.15, alpha: 1)); g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        func box(_ r: CGRect, _ c: (CGFloat, CGFloat, CGFloat)) {
            for i in stride(from: 10, through: 0, by: -2) {
                g.setFillColor(CGColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: i == 0 ? 1 : 0.16)); g.fill(r.insetBy(dx: -CGFloat(i), dy: -CGFloat(i)))
            }
        }
        box(CGRect(x: 40, y: 222, width: 432, height: 26), (1, 1, 1))
        box(CGRect(x: 20, y: 120, width: 60, height: 74), (0.72, 0.86, 1))
        box(CGRect(x: 430, y: 116, width: 46, height: 60), (1, 0.82, 0.62))
        box(CGRect(x: 170, y: 150, width: 170, height: 12), (0.9, 0.93, 1))
        return g.makeImage()
    }
}

struct PlaneStage: View {
    var file: URL
    var name: String
    var tail: Color
    @State private var stage: PlaneScene?
    @State private var yaw = 38.0
    @State private var tip = 13.0
    @State private var from: (yaw: Double, tip: Double)?
    @State private var touched = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                scheme == .dark ? WindowColour.hex(0x0D1626) : WindowColour.hex(0xCBD6E4)
                if let stage {
                    SceneView(scene: stage.scene, pointOfView: stage.camera, options: [], preferredFramesPerSecond: 60, antialiasingMode: .multisampling4X)
                        .transition(.opacity)
                }
                if stage != nil && !touched {
                    Text("Drag to turn").font(.caption.weight(.semibold)).foregroundStyle(scheme == .dark ? WindowColour.hex(0xA9B5C8) : WindowColour.hex(0x2F3B4E)).padding(.bottom, 10)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            // Sideways drags turn the plane; up and down still scrolls the page on a phone.
            .gesture(DragGesture(minimumDistance: 8).onChanged { v in
                let start = from ?? (yaw, tip)
                if from == nil { from = start; touched = true }
                yaw = start.yaw + Double(v.translation.width) * 0.55
                tip = max(3, min(60, start.tip + Double(v.translation.height) * 0.2))
                stage?.turn(to: yaw); stage?.aim(tip: tip, aspect: g.size.width / max(1, g.size.height))
            }.onEnded { v in
                from = nil
                guard !reduceMotion else { return }
                yaw += Double(v.predictedEndTranslation.width - v.translation.width) * 0.35
                stage?.turn(to: yaw, over: 0.9)
            })
            .task(id: scheme) {
                // Reading the model takes a moment; the card is already there with its own ground.
                await Task.yield()
                guard let s = PlaneScene(file: file, tail: tail, dark: scheme == .dark) else { return }
                s.aim(tip: tip, aspect: g.size.width / max(1, g.size.height))
                s.turn(to: reduceMotion ? yaw : yaw - 110)
                withAnimation(.easeOut(duration: 0.4)) { stage = s }
                if !reduceMotion { try? await Task.sleep(nanoseconds: 60_000_000); s.turn(to: yaw, over: 1.7) }
            }
            .onChange(of: g.size) { _, z in stage?.aim(tip: tip, aspect: z.width / max(1, z.height)) }
        }
        .accessibilityElement()
        .accessibilityLabel(Text("\(name) in 3D"))
        .accessibilityAdjustableAction { d in yaw += d == .increment ? 30 : -30; stage?.turn(to: yaw, over: 0.4) }
        .accessibilityIdentifier("aircraft.3d")
    }
}
