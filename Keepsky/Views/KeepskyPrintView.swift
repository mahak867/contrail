import SwiftUI
import Photos
import UIKit

extension PrintRGB {
    var color: Color { Color(red: r, green: g, blue: b) }
}

// MARK: - Formats

/// The sizes a print comes in. Layout sizes are in points; images render at 3x.
enum PrintFormat: String, CaseIterable {
    /// 4:5 with the caption mat. Also the share image (1080 x 1350).
    case card
    /// Lock Screen wallpaper (1170 x 2532).
    case wallpaper
    /// Square crop for a Photos watch face (1080 x 1080).
    case square
    /// Gallery tile.
    case thumbnail

    var size: CGSize {
        switch self {
        case .card, .thumbnail: return CGSize(width: 360, height: 450)
        case .wallpaper: return CGSize(width: 390, height: 844)
        case .square: return CGSize(width: 360, height: 360)
        }
    }

    var aspect: CGFloat { size.width / size.height }

    /// Where the trail is drawn, as fractions of the canvas.
    var artRegion: CGRect {
        switch self {
        case .card: return CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.46)
        case .thumbnail: return CGRect(x: 0.1, y: 0.12, width: 0.8, height: 0.6)
        case .wallpaper: return CGRect(x: 0.1, y: 0.36, width: 0.8, height: 0.26)
        case .square: return CGRect(x: 0.14, y: 0.2, width: 0.72, height: 0.5)
        }
    }
}

// MARK: - Art

/// The picture itself, drawn with Canvas: the sky along the flight, stars over the night part, the arrival weather,
/// the double contrail with its holding loops. `progress` draws the trail from departure (0) to arrival (1).
struct PrintArt: View, Animatable {
    var print: KeepskyPrint
    var format: PrintFormat
    var progress: Double = 1

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { ctx, size in
            let full = CGRect(origin: .zero, size: size)
            let k = max(size.width / format.size.width, 0.1)
            drawSky(&ctx, full)
            drawStars(&ctx, full, k: k)
            let a = format.artRegion
            let art = CGRect(x: full.width * a.minX, y: full.height * a.minY, width: full.width * a.width, height: full.height * a.height)
            let sc = CGFloat(print.trailScale)
            let region = art.insetBy(dx: art.width * (1 - sc) / 2, dy: art.height * (1 - sc) / 2)
            let pts = Self.layout(print.points, in: region)
            drawSun(&ctx, full, art: art, end: pts.last, k: k)
            drawWeather(&ctx, full, k: k)
            drawTrail(&ctx, pts, k: k)
        }
        .accessibilityHidden(true)
    }

    /// Fits the unit-square points into `r`, keeping their shape.
    static func layout(_ pts: [PrintPoint], in r: CGRect) -> [CGPoint] {
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return [] }
        let w = max(maxX - minX, 1e-6), h = max(maxY - minY, 1e-6)
        let s = min(Double(r.width) / w, Double(r.height) / h)
        let cx = (minX + maxX) / 2, cy = (minY + maxY) / 2
        return pts.map { CGPoint(x: Double(r.midX) + ($0.x - cx) * s, y: Double(r.midY) + ($0.y - cy) * s) }
    }

    /// The ink for marks drawn where the flight was a share `t` of the way along.
    private func ink(at t: Double) -> PrintRGB {
        let s = print.samples
        guard !s.isEmpty else { return .white }
        return PrintSky.ink(on: PrintSky.tint(elevation: s[min(s.count - 1, max(0, Int((t * Double(s.count)).rounded(.down))))].sunElevation))
    }

    /// The sun where it stood at landing: above the arrival end, higher on the print the higher it was in the sky,
    /// larger and warmer near the horizon. Nothing once it had set more than a little.
    private func drawSun(_ ctx: inout GraphicsContext, _ full: CGRect, art: CGRect, end: CGPoint?, k: CGFloat) {
        let e = print.landingSunElevation
        guard e > -3 else { return }
        let h = min(max(e, -3), 60) / 60
        let x = min(max(end?.x ?? full.width * 0.8, full.width * 0.12), full.width * 0.88)
        let y = art.minY + art.height * CGFloat(0.62 - 0.55 * h)
        let r = (26 - 10 * CGFloat(h)) * k
        let warm = e < 8 ? Color(red: 1, green: 0.78, blue: 0.5) : Color(red: 1, green: 0.97, blue: 0.9)
        let glow = 5.5 * r
        ctx.fill(Path(ellipseIn: CGRect(x: x - glow, y: y - glow, width: 2 * glow, height: 2 * glow)),
                 with: .radialGradient(Gradient(colors: [warm.opacity(e < 8 ? 0.45 : 0.3), warm.opacity(0)]), center: CGPoint(x: x, y: y), startRadius: r, endRadius: glow))
        ctx.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: .color(warm.opacity(e < 0 ? 0.55 : 0.92)))
    }

    private func drawSky(_ ctx: inout GraphicsContext, _ full: CGRect) {
        let s = print.samples
        if s.count >= 2 {
            let stops = s.enumerated().map { Gradient.Stop(color: PrintSky.tint(elevation: $0.element.sunElevation).color, location: CGFloat($0.offset) / CGFloat(s.count - 1)) }
            ctx.fill(Path(full), with: .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: full.minX, y: full.midY), endPoint: CGPoint(x: full.maxX, y: full.midY)))
        } else {
            ctx.fill(Path(full), with: .color(PrintSky.night.color.color))
        }
        // Depth: the sky deepens towards the top, like looking up from the window.
        ctx.fill(Path(full), with: .linearGradient(Gradient(colors: [Color.black.opacity(0.28), Color.black.opacity(0), Color.black.opacity(0.08)]),
                                                   startPoint: CGPoint(x: 0, y: full.minY), endPoint: CGPoint(x: 0, y: full.maxY)))
    }

    private func drawStars(_ ctx: inout GraphicsContext, _ full: CGRect, k: CGFloat) {
        for star in print.stars {
            let d = CGFloat(star.size) * k
            let p = CGPoint(x: full.width * star.x, y: full.height * star.y * 0.8)
            ctx.fill(Path(ellipseIn: CGRect(x: p.x - d / 2, y: p.y - d / 2, width: d, height: d)), with: .color(.white.opacity(star.brightness)))
        }
    }

    private func drawWeather(_ ctx: inout GraphicsContext, _ full: CGRect, k: CGFloat) {
        var rng = PrintRandom(seed: print.seed ^ 0x5EED_C0DE)
        let W = full.width, H = full.height
        switch print.weather {
        case .clear:
            break
        case .cloud:
            ctx.drawLayer { layer in
                layer.addFilter(.blur(radius: 14 * k))
                for i in 0..<5 {
                    let w = W * (0.3 + 0.3 * rng.unit())
                    let x = W * (0.45 + 0.45 * rng.unit())
                    let y = H * (0.12 + 0.11 * Double(i)) + 18 * k * rng.unit()
                    layer.fill(Path(ellipseIn: CGRect(x: x - w / 2, y: y, width: w, height: 22 * k)), with: .color(.white.opacity(0.16)))
                }
            }
        case .rain:
            var streaks = Path()
            for _ in 0..<90 {
                let x = W * (0.42 + 0.6 * rng.unit()), y = H * rng.unit() * 0.75
                streaks.move(to: CGPoint(x: x, y: y))
                streaks.addLine(to: CGPoint(x: x - 6 * k, y: y + 18 * k))
            }
            ctx.stroke(streaks, with: .color(.white.opacity(0.22)), lineWidth: 0.8 * k)
        case .snow:
            for _ in 0..<110 {
                let d = (1.4 + 2.2 * rng.unit()) * k
                let x = W * (0.42 + 0.58 * rng.unit()), y = H * rng.unit() * 0.75
                ctx.fill(Path(ellipseIn: CGRect(x: x, y: y, width: d, height: d)), with: .color(.white.opacity(0.55)))
            }
        case .fog:
            ctx.fill(Path(CGRect(x: 0, y: H * 0.4, width: W, height: H * 0.6)),
                     with: .linearGradient(Gradient(colors: [Color.white.opacity(0), Color.white.opacity(0.3)]),
                                           startPoint: CGPoint(x: 0, y: H * 0.4), endPoint: CGPoint(x: 0, y: H * 0.72)))
        case .thunder:
            let c = CGPoint(x: W * 0.8, y: H * 0.22)
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - 130 * k, y: c.y - 130 * k, width: 260 * k, height: 260 * k)),
                     with: .radialGradient(Gradient(colors: [Color.white.opacity(0.2), Color.white.opacity(0)]), center: c, startRadius: 0, endRadius: 130 * k))
            var bolt = Path()
            bolt.move(to: CGPoint(x: c.x, y: c.y - 40 * k))
            bolt.addLine(to: CGPoint(x: c.x - 10 * k, y: c.y))
            bolt.addLine(to: CGPoint(x: c.x + 4 * k, y: c.y + 4 * k))
            bolt.addLine(to: CGPoint(x: c.x - 8 * k, y: c.y + 44 * k))
            ctx.stroke(bolt, with: .color(.white.opacity(0.4)), style: StrokeStyle(lineWidth: 1.6 * k, lineCap: .round, lineJoin: .round))
        }
    }

    private func drawTrail(_ ctx: inout GraphicsContext, _ pts: [CGPoint], k: CGFloat) {
        let fr = print.fractions
        guard pts.count > 1, fr.count == pts.count else { return }
        let shown = min(max(progress, 0), 1)

        // The part drawn so far, ending exactly at `shown`.
        var drawn: [(CGPoint, Double)] = []
        for i in pts.indices {
            if fr[i] <= shown { drawn.append((pts[i], fr[i])); continue }
            if i > 0, fr[i] > fr[i - 1] {
                let f = (shown - fr[i - 1]) / (fr[i] - fr[i - 1])
                let a = pts[i - 1], b = pts[i]
                drawn.append((CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f), shown))
            }
            break
        }
        guard drawn.count > 1 else { return }

        // Soft diffusion: widest at the departure end, where the trail is oldest.
        // Runs from departure to arrival in whatever direction the route points.
        let start = pts.first!, finish = pts.last!
        let endPoint = hypot(finish.x - start.x, finish.y - start.y) < 1 ? CGPoint(x: start.x + 1, y: start.y) : finish
        let along = { (stops: [Gradient.Stop]) -> GraphicsContext.Shading in
            .linearGradient(Gradient(stops: stops), startPoint: start, endPoint: endPoint)
        }
        var centre = Path()
        centre.move(to: drawn[0].0)
        for p in drawn.dropFirst() { centre.addLine(to: p.0) }
        ctx.drawLayer { layer in
            layer.addFilter(.blur(radius: 7 * k))
            layer.stroke(centre, with: along([.init(color: .white.opacity(0.3), location: 0), .init(color: .white.opacity(0.08), location: 1)]),
                         style: StrokeStyle(lineWidth: 16 * k, lineCap: .round, lineJoin: .round))
        }

        // The double contrail: two strokes that sit close behind the plane and drift apart and fade towards departure.
        let n = print.samples.count
        var stops: [Gradient.Stop] = []
        for (i, s) in print.samples.enumerated() {
            let t = n > 1 ? Double(i) / Double(n - 1) : 1
            stops.append(Gradient.Stop(color: PrintSky.ink(on: PrintSky.tint(elevation: s.sunElevation)).color.opacity(0.3 + 0.65 * t), location: CGFloat(t)))
        }
        for side in [-1.0, 1.0] {
            var line = Path()
            for (i, item) in drawn.enumerated() {
                let prev = drawn[max(0, i - 1)].0, next = drawn[min(drawn.count - 1, i + 1)].0
                let dx = next.x - prev.x, dy = next.y - prev.y
                let len = max(hypot(dx, dy), 0.0001)
                let gap = (7 - 4.5 * item.1) * Double(k)
                let o = side * gap / 2
                let p = CGPoint(x: item.0.x - dy / len * o, y: item.0.y + dx / len * o)
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            ctx.stroke(line, with: along(stops),
                       style: StrokeStyle(lineWidth: 2.4 * k, lineCap: .round, lineJoin: .round))
        }

        // Holding-pattern loops, one per 30 minutes late.
        for f in print.loops where f <= shown {
            guard let i = fr.firstIndex(where: { $0 >= f }), i > 0 else { continue }
            let p = pts[i], q = pts[i - 1]
            let dx = p.x - q.x, dy = p.y - q.y, len = max(hypot(dx, dy), 0.0001)
            let r = 6.5 * k
            let c = CGPoint(x: p.x + dy / len * r, y: p.y - dx / len * r)
            ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)),
                       with: .color(ink(at: f).color.opacity(0.85)), lineWidth: 1.4 * k)
        }

        // Ends: a ring where it started, a dot where it ended, and the plane while it is drawing.
        let o = pts[0], rr = 3.6 * k
        ctx.stroke(Path(ellipseIn: CGRect(x: o.x - rr, y: o.y - rr, width: 2 * rr, height: 2 * rr)),
                   with: .color(ink(at: 0).color.opacity(0.8)), lineWidth: 1.4 * k)
        let head = drawn.last!.0
        if shown >= 1 {
            let end = print.diverted ? Color(red: 1, green: 0.71, blue: 0.28) : ink(at: 1).color
            let d = 9 * k
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - d, y: head.y - d, width: 2 * d, height: 2 * d)), with: .color(end.opacity(0.18)))
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - d / 2, y: head.y - d / 2, width: d, height: d)), with: .color(end))
        } else {
            let d = 5 * k
            ctx.fill(Path(ellipseIn: CGRect(x: head.x - d / 2, y: head.y - d / 2, width: d, height: d)), with: .color(.white))
        }
    }
}

// MARK: - Print with caption

/// A print in one of its formats: the art plus the caption mat (route, number, date, distance, block time, traits
/// and the numbered seal). Fixed type sizes, because it is a picture.
struct KeepskyPrintView: View {
    var print: KeepskyPrint
    var format: PrintFormat = .card
    var progress: Double = 1
    /// The seal stamps in during the reveal.
    var sealScale: CGFloat = 1
    var miles = false

    var body: some View {
        GeometryReader { g in
            let k = g.size.width / format.size.width
            ZStack(alignment: .bottom) {
                PrintArt(print: print, format: format, progress: progress)
                switch format {
                case .card:
                    mat(k).frame(height: g.size.height * 0.3)
                case .wallpaper:
                    mat(k)
                        .clipShape(RoundedRectangle(cornerRadius: 22 * k, style: .continuous))
                        .padding(.horizontal, 20 * k)
                        .padding(.bottom, g.size.height * 0.1)
                case .square, .thumbnail:
                    codes(k, large: format == .square)
                }
            }
        }
        .aspectRatio(format.aspect, contentMode: .fit)
        .environment(\.dynamicTypeSize, .large)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PrintText.spoken(print, miles: miles))
    }

    private func mat(_ k: CGFloat) -> some View {
        HStack(alignment: .top, spacing: 10 * k) {
            VStack(alignment: .leading, spacing: 5 * k) {
                Text(verbatim: "\(print.fromCode) \u{2192} \(print.toCode)")
                    .font(.system(size: 30 * k, weight: .heavy, design: .rounded))
                    .lineLimit(1).minimumScaleFactor(0.6)
                Text(verbatim: PrintText.numberAndDate(print))
                    .font(.system(size: 12 * k, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.78))
                Text(verbatim: PrintText.distanceAndTime(print, miles: miles))
                    .font(.system(size: 12 * k, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.78))
                if !print.traits.isEmpty {
                    HStack(spacing: 5 * k) {
                        ForEach(print.traits) { t in
                            HStack(spacing: 3 * k) {
                                Image(systemName: t.symbol)
                                Text(t.title).lineLimit(1).minimumScaleFactor(0.6)
                            }
                            .font(.system(size: 9.5 * k, weight: .semibold))
                            .padding(.horizontal, 6 * k).padding(.vertical, 3 * k)
                            .background(Capsule().fill(Color.white.opacity(0.13)))
                        }
                    }
                    .padding(.top, 2 * k)
                }
            }
            Spacer(minLength: 0)
            PrintSeal(number: print.sealNumber, code: print.sealCode, k: k)
                .scaleEffect(sealScale)
                .opacity(sealScale < 0.2 ? 0 : 1)
        }
        .padding(16 * k)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(PrintRGB.mat.color)
        .foregroundStyle(Color.white)
    }

    private func codes(_ k: CGFloat, large: Bool) -> some View {
        HStack(alignment: .lastTextBaseline) {
            Text(verbatim: "\(print.fromCode) \u{2192} \(print.toCode)")
                .font(.system(size: (large ? 26 : 30) * k, weight: .heavy, design: .rounded))
            Spacer(minLength: 0)
            Text(verbatim: "No. \(KeepskyPrint.sealLabel(print.sealNumber))")
                .font(.system(size: (large ? 12 : 16) * k, weight: .bold, design: .monospaced))
                .foregroundStyle(Color.white.opacity(0.8))
        }
        .lineLimit(1).minimumScaleFactor(0.6)
        .foregroundStyle(Color.white)
        .padding(.horizontal, 22 * k)
        .padding(.top, 40 * k)
        .padding(.bottom, (large ? 30 : 20) * k)
        .background(LinearGradient(colors: [PrintRGB.mat.color.opacity(0), PrintRGB.mat.color.opacity(0.9)], startPoint: .top, endPoint: .bottom))
    }
}

/// The round seal with the print's number in your logbook.
struct PrintSeal: View {
    var number: Int
    var code: String
    var k: CGFloat

    var body: some View {
        ZStack {
            Circle().strokeBorder(Color.white.opacity(0.85), lineWidth: 1.5 * k)
            Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.8 * k).padding(4 * k)
            VStack(spacing: 0) {
                Text(verbatim: "No.").font(.system(size: 8 * k, weight: .bold))
                Text(verbatim: KeepskyPrint.sealLabel(number)).font(.system(size: 14 * k, weight: .heavy, design: .monospaced))
                Text(verbatim: code).font(.system(size: 7 * k, weight: .medium, design: .monospaced)).opacity(0.7)
            }
        }
        .frame(width: 60 * k, height: 60 * k)
        .rotationEffect(.degrees(-8))
        .accessibilityHidden(true)
    }
}

// MARK: - Words

enum PrintText {
    static func numberAndDate(_ p: KeepskyPrint) -> String {
        "\(p.number) \u{00B7} \(Fmt.dayYear(p.date, tz: p.timeZone))"
    }

    static func distanceAndTime(_ p: KeepskyPrint, miles: Bool) -> String {
        "\(Fmt.distance(p.distanceKm, miles: miles)) \u{00B7} \(Fmt.duration(TimeInterval(p.blockMinutes * 60)))"
    }

    /// What VoiceOver reads for the picture.
    static func spoken(_ p: KeepskyPrint, miles: Bool) -> String {
        let from = p.fromCity.isEmpty ? p.fromCode : p.fromCity
        let to = p.toCity.isEmpty ? p.toCode : p.toCity
        let route = String(localized: "Keepsky print number \(p.sealNumber): \(p.number), \(from) to \(to), \(Fmt.dayYear(p.date, tz: p.timeZone)).")
        let traits = p.traits.map(\.title).joined(separator: ", ")
        return traits.isEmpty ? route : route + " " + traits + "."
    }
}

// MARK: - Images

@MainActor
enum PrintRenderer {
    /// The print as an image at 3x, from the Caches folder when it was made before.
    static func image(_ p: KeepskyPrint, format: PrintFormat, miles: Bool) -> UIImage? {
        let url = PrintImageCache.url(p, format: format, miles: miles)
        if let cached = UIImage(contentsOfFile: url.path) { return cached }
        let view = KeepskyPrintView(print: p, format: format, miles: miles)
            .frame(width: format.size.width, height: format.size.height)
        let r = ImageRenderer(content: view)
        r.scale = 3
        r.isOpaque = true
        guard let ui = r.uiImage else { return nil }
        PrintImageCache.store(ui, at: url)
        return ui
    }
}

/// Rendered prints live in Caches: cheap to make again, never synced or backed up.
enum PrintImageCache {
    static var folder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("KeepskyPrints", isDirectory: true)
    }

    static func url(_ p: KeepskyPrint, format: PrintFormat, miles: Bool) -> URL {
        folder.appendingPathComponent("\(p.cacheKey)-\(format.rawValue)-\(miles ? "mi" : "km").png")
    }

    static func store(_ image: UIImage, at url: URL) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? image.pngData()?.write(to: url, options: .atomic)
    }
}

/// Adds an image to Photos with add-only access: Keepsky never reads the library.
enum PhotoSaver {
    static func save(_ image: UIImage) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
            return true
        } catch {
            return false
        }
    }
}

// MARK: - Glue to the app's data

/// The reveal plays once per print.
enum PrintReveal {
    private static let key = "prints.revealed"

    static func hasPlayed(_ id: UUID) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(id.uuidString)
    }

    static func markPlayed(_ id: UUID) {
        var ids = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !ids.contains(id.uuidString) else { return }
        ids.append(id.uuidString)
        UserDefaults.standard.set(Array(ids.suffix(500)), forKey: key)
    }
}

/// The arrival weather is kept with the print the first time it is known near landing, so the print stays the same later.
enum PrintWeatherMemory {
    private static let key = "prints.weather"

    static func weather(for f: Flight, current: AirportWeather?) -> PrintWeather {
        var all = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]
        if let raw = all[f.id.uuidString], let w = PrintWeather(rawValue: raw) { return w }
        guard let w = PrintWeather.atLanding(current, landing: FlightClock.landing(f)) else { return .clear }
        all[f.id.uuidString] = w.rawValue
        UserDefaults.standard.set(all, forKey: key)
        return w
    }
}

@MainActor
enum PrintLibrary {
    private static func arrivalWeather(_ f: Flight, _ model: AppModel) -> PrintWeather {
        PrintWeatherMemory.weather(for: f, current: model.weather[(f.divertedTo ?? f.arrival.airport).code])
    }

    static func print(for f: Flight, model: AppModel) -> KeepskyPrint {
        KeepskyPrint.make(for: f, history: model.myFlights, weather: arrivalWeather(f, model))
    }

    /// Every print in the logbook, newest first.
    static func all(_ model: AppModel, now: Date = .now) -> [KeepskyPrint] {
        PrintGallery.prints(flights: model.flights, now: now) { arrivalWeather($0, model) }
    }
}

// MARK: - Detail card

/// The print on a landed or arrived flight, revealed once with the trail drawing itself in.
struct PrintCard: View {
    var flight: Flight
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress: Double
    @State private var fade: Double
    @State private var sealScale: CGFloat
    @State private var isNew: Bool
    @State private var revealTick = 0

    init(flight: Flight) {
        self.flight = flight
        let played = PrintReveal.hasPlayed(flight.id)
        _progress = State(initialValue: played ? 1 : 0)
        _fade = State(initialValue: played ? 1 : 0)
        _sealScale = State(initialValue: played ? 1 : 0.01)
        _isNew = State(initialValue: !played)
    }

    var body: some View {
        let p = PrintLibrary.print(for: flight, model: model)
        DetailCard(title: String(localized: "Keepsky print"), systemImage: "scribble.variable", glow: Theme.route) {
            if isNew {
                Text("Your print is ready").font(.headline)
            }
            KeepskyPrintView(print: p, format: .card, progress: progress, sealScale: sealScale, miles: model.settings.usesMiles)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .opacity(fade)
            ForEach(Array(p.traits.enumerated()), id: \.element) { i, t in
                PrintTraitRow(trait: t)
                    .opacity(sealScale < 0.2 ? 0 : 1)
                    .animation(reduceMotion ? Theme.Motion.reduced : Theme.Motion.stagger(i).delay(1.2), value: sealScale < 0.2)
            }
            PrintActions(print: p, miles: model.settings.usesMiles)
        }
        .onAppear { reveal(p) }
        .sensoryFeedback(.success, trigger: revealTick)
    }

    private func reveal(_ p: KeepskyPrint) {
        guard !PrintReveal.hasPlayed(p.flightID) else { return }
        PrintReveal.markPlayed(p.flightID)
        if reduceMotion {
            progress = 1
            sealScale = 1
            withAnimation(.easeInOut(duration: 0.5)) { fade = 1 }
        } else {
            fade = 1
            withAnimation(.easeInOut(duration: 1.2)) { progress = 1 }
            withAnimation(Theme.Motion.bouncy.delay(1.1)) { sealScale = 1 }
        }
        revealTick += 1
    }
}

struct PrintTraitRow: View {
    var trait: PrintTrait

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: trait.symbol).foregroundStyle(Theme.route).frame(width: 22).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(trait.title).font(.subheadline.weight(.semibold))
                Text(trait.explanation).font(.footnote).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Share (print and wallpaper sizes), Save to Photos, and the square crop for a watch face.
struct PrintActions: View {
    var print: KeepskyPrint
    var miles: Bool
    @State private var shareImage: Image?
    @State private var wallpaperImage: Image?
    @State private var note: String?
    @State private var saving = false

    private var title: String { "\(print.fromCode) \u{2192} \(print.toCode)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow {
                if let shareImage {
                    ShareLink(item: shareImage, preview: SharePreview(title, image: shareImage)) {
                        Label("Share", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                }
                if let wallpaperImage {
                    ShareLink(item: wallpaperImage, preview: SharePreview(title, image: wallpaperImage)) {
                        Label("Wallpaper", systemImage: "iphone").frame(maxWidth: .infinity, minHeight: 32)
                    }
                    .buttonStyle(.bordered)
                }
            }
            AdaptiveRow {
                Button { save(.card) } label: {
                    Label("Save to Photos", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                Button { save(.square) } label: {
                    Label("Watch face", systemImage: "applewatch").frame(maxWidth: .infinity, minHeight: 32)
                }
                .buttonStyle(.bordered)
                .accessibilityHint(Text("Saves a square version to Photos for a Photos watch face"))
            }
            .disabled(saving)
            if let note {
                Text(note).font(.footnote).foregroundStyle(Theme.muted).accessibilityAddTraits(.updatesFrequently)
            }
        }
        .tint(Theme.route)
        .task(id: "\(print.cacheKey)-\(miles)") { render() }
    }

    private func render() {
        shareImage = PrintRenderer.image(print, format: .card, miles: miles).map { Image(uiImage: $0) }
        wallpaperImage = PrintRenderer.image(print, format: .wallpaper, miles: miles).map { Image(uiImage: $0) }
    }

    private func save(_ format: PrintFormat) {
        guard !saving, let ui = PrintRenderer.image(print, format: format, miles: miles) else { return }
        saving = true
        Task {
            let ok = await PhotoSaver.save(ui)
            saving = false
            if !ok {
                note = String(localized: "Keepsky can't add to Photos. Allow it in Settings > Privacy & Security > Photos.")
            } else if format == .square {
                note = String(localized: "Saved to Photos. In the Watch app on your iPhone, add a Photos face and choose this print.")
            } else {
                note = String(localized: "Saved to Photos.")
            }
        }
    }
}

// MARK: - Placement in the flight details

/// Puts the print card beside the host card that `DetailLayout.printPlacement` names, once the print is ready.
private struct PrintSlot: ViewModifier {
    var flight: Flight
    var host: DetailCardKind

    func body(content: Content) -> some View {
        TimelineView(.everyMinute) { tl in
            let place = DetailLayout.printPlacement(for: FlightClock.phase(flight, at: tl.date), flight: flight, now: tl.date)
            VStack(spacing: 14) {
                if place == .before(host) { PrintCard(flight: flight) }
                content
                if place == .after(host) { PrintCard(flight: flight) }
            }
        }
    }
}

extension View {
    /// Shows the flight's Keepsky print next to this card when the layout puts it here.
    func printSlot(_ flight: Flight, host: DetailCardKind) -> some View {
        modifier(PrintSlot(flight: flight, host: host))
    }
}
