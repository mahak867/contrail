import SwiftUI
import AVFoundation
import ImageIO
import PhotosUI
import Vision
import VisionKit

// Scan a boarding pass: camera first, then a photo or screenshot, then pasted text.
// Everything the camera or an image returns is untrusted: it only ever goes through `BoardingPass.parse`,
// the raw payload is never stored or logged, and nothing leaves the phone.

// MARK: - Camera access

enum CameraAccess {
    enum Problem { case denied, unsupported, unavailable }

    /// Asks for camera permission the first time and says why the camera can't be used, or nil when it can.
    @MainActor
    static func check() async -> Problem? {
        guard DataScannerViewController.isSupported else { return .unsupported }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .denied, .restricted: return .denied
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            if !granted { return .denied }
        default: break
        }
        return DataScannerViewController.isAvailable ? nil : .unavailable
    }
}

// MARK: - Image reading (Vision)

enum BarcodeReader {
    /// Largest image file read from the photo library. A screenshot is a few MB; anything bigger is not a pass.
    static let maxBytes = 30_000_000

    /// Text payloads of every supported barcode in the image. Blocking: call off the main thread.
    static func read(_ image: UIImage) -> [String] {
        guard let cg = image.cgImage else { return [] }
        let req = VNDetectBarcodesRequest()
        req.symbologies = [.pdf417, .aztec, .qr, .dataMatrix]
        let handler = VNImageRequestHandler(cgImage: cg, orientation: CGImagePropertyOrientation(image.imageOrientation))
        guard (try? handler.perform([req])) != nil else { return [] }
        return (req.results ?? []).compactMap(\.payloadStringValue)
    }
}

// MARK: - Live scanner (VisionKit)

struct BarcodeScanner: UIViewControllerRepresentable {
    /// Called for every barcode seen. Return true to accept it and stop scanning.
    var onPayload: (String) -> Bool
    var onFailure: () -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.pdf417, .aztec, .qr, .dataMatrix])],
                                           qualityLevel: .balanced, recognizesMultipleItems: true,
                                           isHighFrameRateTrackingEnabled: false, isPinchToZoomEnabled: true,
                                           isGuidanceEnabled: false, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {
        context.coordinator.parent = self
        // Start once the controller is on screen; starting inside makeUIViewController can throw.
        if !context.coordinator.started && !vc.isScanning {
            context.coordinator.started = true
            do { try vc.startScanning() } catch { Task { @MainActor in onFailure() } }
        }
    }

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var parent: BarcodeScanner
        var started = false
        private var done = false
        /// Hashes of barcodes already refused, so a non-pass barcode in view is not re-parsed on every frame.
        private var refused = Set<Int>()
        init(_ parent: BarcodeScanner) { self.parent = parent }

        private func handle(_ items: [RecognizedItem], in scanner: DataScannerViewController) {
            guard !done else { return }
            for case .barcode(let b) in items {
                guard let s = b.payloadStringValue, s.count <= BoardingPass.maxLength, !refused.contains(s.hashValue) else { continue }
                if parent.onPayload(s) {
                    done = true
                    scanner.stopScanning()
                    return
                }
                if refused.count < 64 { refused.insert(s.hashValue) }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            handle(addedItems, in: dataScanner)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            handle(updatedItems, in: dataScanner)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            parent.onFailure()
        }
    }
}

// MARK: - Scan tab

/// The Scan tab: camera, photo or screenshot, pasted text, then a confirm card before anything is added.
struct ScanImport: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    /// Set by the "Scan boarding pass" button at the top of the sheet: open the camera straight away.
    @Binding var autoStart: Bool

    @State private var scanning = false
    @State private var problem: CameraAccess.Problem?
    @State private var photo: PhotosPickerItem?
    @State private var reading = false
    @State private var found: [ImportCandidate] = []
    @State private var message: String?
    @State private var hint: String?

    var body: some View {
        Group {
            if !found.isEmpty {
                BoardingPassConfirm(candidates: found, onScanAgain: reset) { dismiss() }
            } else if scanning {
                scanner
            } else {
                options
            }
        }
        .task {
            if autoStart { autoStart = false; await start() }
        }
        .onChange(of: autoStart) { _, go in
            if go { autoStart = false; Task { await start() } }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            photo = nil
            Task { await read(item) }
        }
    }

    // MARK: Camera

    private var scanner: some View {
        ZStack(alignment: .bottom) {
            BarcodeScanner(onPayload: accept(_:), onFailure: {
                scanning = false
                message = String(localized: "The camera stopped. Try again, or choose a screenshot.")
            })
            .accessibilityLabel("Boarding pass scanner. Point the camera at the barcode.")
            VStack(spacing: 10) {
                Text(hint ?? String(localized: "Point the camera at the barcode on your boarding pass"))
                    .font(.subheadline.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    // Glass, or an opaque card under Reduce Transparency / Increase Contrast (the camera feed behind is busy).
                    .contrailGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .accessibilityAddTraits(.updatesFrequently)
                Button("Stop scanning") { scanning = false; hint = nil }
                    .buttonStyle(.borderedProminent).tint(.black.opacity(0.6))
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(16)
    }

    private var options: some View {
        Form {
            Section {
                Button { Task { await start() } } label: { Label("Scan with camera", systemImage: "barcode.viewfinder") }
                    .disabled(problem == .unsupported)
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Choose a screenshot or photo", systemImage: "photo")
                }
                PasteButton(payloadType: String.self) { strings in handlePasted(strings.joined(separator: "\n")) }
                    .accessibilityHint("Reads a boarding pass copied as text")
                if reading { ProgressView().accessibilityLabel("Reading the image").frame(maxWidth: .infinity) }
            } header: {
                Text("Scan a boarding pass").accessibilityAddTraits(.isHeader)
            } footer: {
                Text("Reads the barcode on paper, PDF or Wallet boarding passes (IATA standard). The camera is only used to read the barcode. Nothing is recorded or uploaded.")
            }
            if let problem {
                Section {
                    switch problem {
                    case .denied:
                        InlineNotice(text: String(localized: "Camera access is off for Contrail. Turn it on in Settings to scan, or choose a screenshot instead."))
                        Button("Open Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        }
                    case .unsupported:
                        InlineNotice(text: String(localized: "This device can't scan with the camera. Choose a screenshot or paste the pass text instead."), tone: .info)
                    case .unavailable:
                        InlineNotice(text: String(localized: "The camera isn't available right now. Choose a screenshot instead."), tone: .info)
                    }
                }
            }
            if let message { Section { InlineNotice(text: message) } }
        }
    }

    // MARK: Actions

    private func start() async {
        message = nil; hint = nil
        problem = await CameraAccess.check()
        scanning = problem == nil
    }

    private func reset() {
        found = []; message = nil; hint = nil
    }

    /// Camera callback: true when the barcode was a valid boarding pass.
    private func accept(_ payload: String) -> Bool {
        let legs = ImportParser.parseBoardingPassLegs(payload)
        guard !legs.isEmpty else {
            let text = String(localized: "That barcode isn't a boarding pass.")
            if hint != text {
                hint = text
                AccessibilityNotification.Announcement(text).post()
            }
            return false
        }
        show(legs)
        return true
    }

    private func show(_ legs: [ImportCandidate]) {
        AddHaptics.success()
        scanning = false; hint = nil; message = nil
        found = legs
        AccessibilityNotification.Announcement(String(localized: "Boarding pass found. Check the details, then add the flight.")).post()
    }

    private func read(_ item: PhotosPickerItem) async {
        reading = true; message = nil
        defer { reading = false }
        guard let data = try? await item.loadTransferable(type: Data.self), data.count <= BarcodeReader.maxBytes else {
            message = String(localized: "Couldn't open that image.")
            return
        }
        let payloads: [String] = await Task.detached(priority: .userInitiated) { () -> [String] in
            guard let image = UIImage(data: data) else { return [] }
            return BarcodeReader.read(image)
        }.value
        for p in payloads where p.count <= BoardingPass.maxLength {
            let legs = ImportParser.parseBoardingPassLegs(p)
            if !legs.isEmpty { show(legs); return }
        }
        message = payloads.isEmpty ? String(localized: "No barcode found in that image.") : String(localized: "That barcode isn't a boarding pass.")
    }

    /// Pasted text is either the raw barcode text or an itinerary. Barcode text is checked first, line by line.
    private func handlePasted(_ text: String) {
        message = nil
        let clipped = String(text.prefix(20_000))
        for line in clipped.components(separatedBy: .newlines) where line.hasPrefix("M") {
            let legs = ImportParser.parseBoardingPassLegs(line)
            if !legs.isEmpty { show(legs); return }
        }
        let loose = ImportParser.parseText(clipped)
        if loose.isEmpty { message = String(localized: "No boarding pass found in that text.") } else { show(loose) }
    }
}

// MARK: - Confirm card

/// What was read from the pass, shown before anything is added. One card per leg.
struct BoardingPassConfirm: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var candidates: [ImportCandidate]
    var onScanAgain: () -> Void
    var onDone: () -> Void

    @State private var adding: UUID?
    @State private var added: Set<UUID> = []

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ForEach(candidates) { c in card(c) }
                Button("Scan another", action: onScanAgain)
                    .font(.subheadline)
                    .padding(.top, 4)
            }
            .padding(16)
        }
    }

    private func card(_ c: ImportCandidate) -> some View {
        let tz = c.from?.timeZone ?? .current
        let day = (c.date ?? c.departureTime).map { Fmt.dayYear($0, tz: tz) }
        let detail = [c.seat.map { String(localized: "Seat \($0)") }, c.cabin, c.bookingCode.map { String(localized: "Ref \($0)", comment: "Booking reference code") }]
            .compactMap { $0 }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(c.number).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted)
                if let f = c.from, let t = c.to {
                    Text("\(f.code) → \(t.code)").font(.largeTitle.weight(.bold).monospaced())
                    Text("\(f.city) to \(t.city)").font(.subheadline)
                } else {
                    InlineNotice(text: String(localized: "Airports missing: will look up by number"))
                }
                if let day { Text(day).font(.headline) }
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            .accessibilityElement(children: .combine)
            if added.contains(c.id) {
                Label("Added", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                    .transition(.scale.combined(with: .opacity))
            } else if adding == c.id {
                ProgressView().accessibilityLabel("Adding \(c.number)")
            } else {
                Button { add(c) } label: { Text("Add flight").frame(maxWidth: .infinity).padding(.vertical, 4) }
                    .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                    .accessibilityLabel("Add \(c.number)")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.line))
    }

    private func add(_ c: ImportCandidate) {
        adding = c.id
        Task {
            if await CandidateAdder.add(c, to: model) {
                withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { _ = added.insert(c.id) }
                AccessibilityNotification.Announcement(String(localized: "Added \(c.number)")).post()
                if added.count == candidates.count {
                    try? await Task.sleep(nanoseconds: 700_000_000)
                    onDone()
                }
            }
            adding = nil
        }
    }
}

// MARK: - Orientation

// Vision needs the EXIF-style orientation; UIKit only gives UIImage.Orientation, and the SDK has no initializer between them.
extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
