import SwiftUI
import AVFoundation
import CoreMedia
import CoreMotion
import UIKit

// The camera view of "What's that plane?": hold the phone up and each plane's callsign floats where it is in the sky.
// Labels are placed from the plane's direction and height above the horizon, the phone's attitude (CoreMotion,
// true north when the phone knows it) and the camera's field of view; the maths is in `SkyProjection`. Planes out of
// view sit on the edge with an arrow the way to turn. Nothing is recorded: the camera feeds only the live preview.

/// The back camera's live preview, while the camera view is open.
final class SkyCamera: ObservableObject {
    enum State: Equatable { case idle, running, denied, unavailable }

    @Published private(set) var state: State = .idle
    /// The camera's angle of view across its long side, degrees.
    @Published private(set) var longSideFieldOfViewDeg = SkyProjection.defaultFieldOfViewDeg
    /// The picture's long side over its short side.
    @Published private(set) var sensorAspect = 16.0 / 9.0

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "app.contrail.sky-camera")
    /// Touched only on `queue`.
    private var configured = false

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            run()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted { self.run() } else { self.state = .denied }
                }
            }
        default:
            state = .denied
        }
    }

    func stop() {
        let session = self.session
        queue.async {
            if session.isRunning { session.stopRunning() }
        }
    }

    private func run() {
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back) else {
            state = .unavailable
            return
        }
        let session = self.session
        queue.async { [weak self] in
            guard let self else { return }
            if !self.configured {
                guard let input = try? AVCaptureDeviceInput(device: device) else {
                    DispatchQueue.main.async { self.state = .unavailable }
                    return
                }
                session.beginConfiguration()
                if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
                if session.canAddInput(input) { session.addInput(input) }
                session.commitConfiguration()
                self.configured = true
            }
            if !session.isRunning { session.startRunning() }
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let fov = Double(device.activeFormat.videoFieldOfView)
            let long = Double(max(dims.width, dims.height)), short = Double(min(dims.width, dims.height))
            DispatchQueue.main.async {
                self.state = .running
                if fov > 1 { self.longSideFieldOfViewDeg = fov }
                if short > 0 { self.sensorAspect = long / short }
            }
        }
    }
}

/// Which way the phone points, from CoreMotion, while the camera view is open.
final class SkyARMotion: ObservableObject {
    @Published private(set) var axes: SkyDeviceAxes?
    /// False when only magnetic north is available, so labels can be a few degrees off.
    @Published private(set) var trueNorth = true
    @Published private(set) var available = true

    private let manager = CMMotionManager()
    /// How to read the attitude matrix, settled from gravity on the first clear reading.
    private var rowsAreAxes: Bool?

    func start() {
        let frames = CMMotionManager.availableAttitudeReferenceFrames()
        guard manager.isDeviceMotionAvailable,
              frames.contains(.xTrueNorthZVertical) || frames.contains(.xMagneticNorthZVertical) else {
            available = false
            return
        }
        let frame: CMAttitudeReferenceFrame = frames.contains(.xTrueNorthZVertical) ? .xTrueNorthZVertical : .xMagneticNorthZVertical
        trueNorth = frame == .xTrueNorthZVertical
        manager.deviceMotionUpdateInterval = 1.0 / 30
        manager.startDeviceMotionUpdates(using: frame, to: .main) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let r = motion.attitude.rotationMatrix
            let m = SkyMatrix(m11: r.m11, m12: r.m12, m13: r.m13, m21: r.m21, m22: r.m22, m23: r.m23,
                              m31: r.m31, m32: r.m32, m33: r.m33)
            let g = SkyVector(x: motion.gravity.x, y: motion.gravity.y, z: motion.gravity.z)
            self.apply(m, gravity: g)
        }
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    private func apply(_ m: SkyMatrix, gravity: SkyVector) {
        if rowsAreAxes == nil { rowsAreAxes = SkyProjection.rowsAreAxes(m, gravity: gravity) }
        let next = SkyProjection.axes(m, rowsAreAxes: rowsAreAxes ?? true)
        // Ease towards each reading so labels don't shiver with the sensor.
        axes = axes.map { SkyProjection.blend($0, next, t: 0.35) } ?? next
    }
}

struct SkyARView: View {
    var sightings: [SkySighting]
    var miles: Bool
    /// Tapping a plane: close the camera view and open its details.
    var onPick: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = SkyCamera()
    @StateObject private var motion = SkyARMotion()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.state {
            case .running:
                SkyCameraPreview(session: camera.session).ignoresSafeArea()
                if motion.available {
                    GeometryReader { geo in
                        if let axes = motion.axes {
                            SkyARLabels(sightings: sightings, axes: axes, rotation: SkyARView.currentRotation(),
                                        tangents: SkyProjection.viewTangents(longSideFieldOfViewDeg: camera.longSideFieldOfViewDeg,
                                                                             sensorAspect: camera.sensorAspect,
                                                                             width: geo.size.width, height: geo.size.height),
                                        size: geo.size, miles: miles, onPick: pick)
                        }
                    }
                    .ignoresSafeArea()
                } else {
                    explanation("gyroscope", String(localized: "This device can't tell which way it points, so the camera view can't place planes. The sky chart still shows them."),
                                settings: false)
                }
            case .denied:
                explanation("video.slash", String(localized: "Contrail needs the camera to show planes over the live view. Allow it in Settings, or use the sky chart."),
                            settings: true)
            case .unavailable:
                explanation("video.slash", String(localized: "This device has no camera Contrail can use. The sky chart shows the same planes."),
                            settings: false)
            case .idle:
                ProgressView().tint(.white)
            }
            VStack {
                topBar
                Spacer()
                if camera.state == .running && motion.available {
                    hint
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            camera.start()
            motion.start()
        }
        .onDisappear {
            camera.stop()
            motion.stop()
        }
    }

    private func pick(_ id: String) {
        onPick(id)
        dismiss()
    }

    private var topBar: some View {
        HStack {
            Button {
                dismiss()
            } label: {
                Label(String(localized: "Sky chart"), systemImage: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .accessibilityHint(String(localized: "Closes the camera view and goes back to the sky chart"))
            Spacer()
            Text(String(localized: "Planes near you: \(sightings.count)"))
                .font(.footnote.weight(.semibold)).monospacedDigit()
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var hint: some View {
        VStack(spacing: 4) {
            Text(sightings.isEmpty ? String(localized: "No planes within 25 nm right now. Contrail keeps looking while this screen is open.")
                                   : String(localized: "Hold your phone up to the sky. Arrows at the edge point to planes out of view."))
            if !motion.trueNorth {
                Text(String(localized: "Using magnetic north, so labels can be a few degrees off."))
                    .foregroundStyle(.white.opacity(0.75))
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, 24)
        .padding(.bottom, 20)
    }

    private func explanation(_ symbol: String, _ text: String, settings: Bool) -> some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 40, weight: .semibold))
                .foregroundStyle(Theme.sky)
                .accessibilityHidden(true)
            Text(text)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
            if settings, let url = URL(string: UIApplication.openSettingsURLString) {
                Link(String(localized: "Open Settings"), destination: url)
                    .font(.body.weight(.semibold))
            }
            Button(String(localized: "Show the sky chart")) { dismiss() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.sky)
        }
        .padding(28)
        .frame(maxWidth: 420)
    }

    /// How the interface is turned now, for placing labels.
    @MainActor static func currentRotation() -> SkyScreenRotation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        switch scene?.interfaceOrientation {
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        case .portraitUpsideDown: return .upsideDown
        default: return .portrait
        }
    }
}

// MARK: - Labels

private struct SkyARLabels: View {
    var sightings: [SkySighting]
    var axes: SkyDeviceAxes
    var rotation: SkyScreenRotation
    var tangents: (horizontal: Double, vertical: Double)
    var size: CGSize
    var miles: Bool
    var onPick: (String) -> Void

    private struct Item: Identifiable {
        var sighting: SkySighting
        var place: SkyScreenPlacement
        var id: String { sighting.id }
    }

    var body: some View {
        let w = Double(size.width), h = Double(size.height)
        let items = sightings.map { s in
            Item(sighting: s, place: SkyProjection.place(bearingDeg: s.bearingDeg, elevationDeg: s.elevationDeg, axes: axes,
                                                         rotation: rotation, tangents: tangents, width: w, height: h))
        }
        // The plane nearest the middle of the view, if one is close to it, gets the big card.
        let centred = centredItem(items, width: w, height: h)
        ZStack {
            // Farthest first, so nearer planes draw on top.
            ForEach(Array(items.reversed())) { item in
                if item.place.onScreen {
                    onScreen(item, centred: item.id == centred?.id)
                } else {
                    edgeChip(item, width: w, height: h)
                }
            }
            if let c = centred {
                VStack {
                    Spacer()
                    centreCard(c.sighting)
                        .padding(.bottom, 110)
                        .padding(.horizontal, 20)
                }
                .transition(.opacity)
            }
        }
        .sensoryFeedback(.selection, trigger: centred?.id)
    }

    /// The on-screen plane closest to the middle, within 90 points of it.
    private func centredItem(_ items: [Item], width: Double, height: Double) -> Item? {
        var best: Item?
        var bestDistance = 90.0
        for item in items where item.place.onScreen {
            let d = hypot(item.place.x - width / 2, item.place.y - height / 2)
            if d < bestDistance {
                bestDistance = d
                best = item
            }
        }
        return best
    }

    private func tint(_ s: SkySighting) -> Color {
        if let r = s.route { return r.isYours ? Theme.route : Theme.sky }
        return .white
    }

    @ViewBuilder private func onScreen(_ item: Item, centred: Bool) -> some View {
        let s = item.sighting
        Circle()
            .stroke(tint(s), lineWidth: centred ? 3 : 2)
            .frame(width: centred ? 34 : 26, height: centred ? 34 : 26)
            .shadow(color: .black.opacity(0.5), radius: 3)
            .position(x: item.place.x, y: item.place.y)
            .accessibilityHidden(true)
        Button {
            onPick(s.id)
        } label: {
            VStack(spacing: 1) {
                Text(verbatim: s.plane.callsign ?? s.plane.id.uppercased())
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                Text(verbatim: "\(SkyText.altitude(s.plane.altitudeFt)) · \(Fmt.walkDistance(meters: s.groundKm * 1_000, miles: miles))")
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .opacity(0.85)
            }
            .foregroundStyle(tint(s))
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize()
        }
        .buttonStyle(.plain)
        .position(x: item.place.x, y: item.place.y + (centred ? 44 : 38))
        .accessibilityLabel(SkyText.spoken(s, miles: miles))
        .accessibilityHint(String(localized: "Shows this plane's details"))
    }

    private func edgeChip(_ item: Item, width: Double, height: Double) -> some View {
        let s = item.sighting
        // Keep the whole chip on screen and clear of the top bar and the hint.
        let x = min(max(item.place.x, 64), width - 64)
        let y = min(max(item.place.y, 110), height - 150)
        return Button {
            onPick(s.id)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 12, weight: .heavy))
                    .rotationEffect(.radians(item.place.angle))
                Text(verbatim: s.plane.callsign ?? s.plane.id.uppercased())
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .fixedSize()
            }
            .foregroundStyle(tint(s))
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(.black.opacity(0.5), in: Capsule())
        }
        .buttonStyle(.plain)
        .position(x: x, y: y)
        .accessibilityLabel(SkyText.spoken(s, miles: miles))
        .accessibilityHint(String(localized: "Out of view. Shows this plane's details"))
    }

    private func centreCard(_ s: SkySighting) -> some View {
        Button {
            onPick(s.id)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(verbatim: s.plane.callsign ?? s.plane.id.uppercased())
                            .font(.system(.title3, design: .rounded).weight(.heavy))
                        if let t = s.plane.typeCode {
                            Text(verbatim: t).font(.caption.weight(.bold)).foregroundStyle(Theme.sky)
                        }
                    }
                    if let r = s.route {
                        Text(verbatim: "\(r.from) → \(r.to)")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(r.isYours ? Theme.route : Theme.sky)
                    } else if let a = s.airlineName {
                        Text(verbatim: a).font(.subheadline).foregroundStyle(.white.opacity(0.8))
                    }
                    Text(verbatim: "\(SkyText.altitude(s.plane.altitudeFt)) · \(SkyText.elevation(s.elevationDeg))")
                        .font(.caption).monospacedDigit().foregroundStyle(.white.opacity(0.8))
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.body.weight(.bold)).foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: 420)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .environment(\.colorScheme, .dark)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(SkyText.spoken(s, miles: miles))
        .accessibilityHint(String(localized: "Shows this plane's details"))
    }
}

// MARK: - Camera preview

private struct SkyCameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    func makeUIView(context: Context) -> SkyPreviewUIView {
        let v = SkyPreviewUIView()
        v.previewLayer.session = session
        v.previewLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: SkyPreviewUIView, context: Context) {
        uiView.updateRotation()
    }
}

final class SkyPreviewUIView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateRotation()
    }

    /// Turns the picture with the interface (the camera's own "up" is landscape, top of the phone to the left).
    func updateRotation() {
        guard let c = previewLayer.connection else { return }
        let angle: CGFloat
        switch window?.windowScene?.interfaceOrientation ?? .portrait {
        case .landscapeRight: angle = 0
        case .landscapeLeft: angle = 180
        case .portraitUpsideDown: angle = 270
        default: angle = 90
        }
        if c.isVideoRotationAngleSupported(angle), c.videoRotationAngle != angle {
            c.videoRotationAngle = angle
        }
    }
}
