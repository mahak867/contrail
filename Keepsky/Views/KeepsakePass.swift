import SwiftUI
import ImageIO
import UniformTypeIdentifiers
#if os(iOS)
import CoreMotion
#endif

// A keepsake pass for every flight: it follows the flight, leans in the hand with light running along its foil, gets an
// ink stamp on arrival, and can be shared as a picture. It is a souvenir and says so: no booking code, and nothing a
// scanner could read. The Mac app builds this file too. The web app has the same pass in web/src/flights/pass.

// MARK: - What it says

struct PassFacts: Equatable {
    struct End: Equatable { var code: String; var city: String; var time: String; var was: String? }
    struct Cell: Equatable, Hashable { var name: String; var value: String }
    struct Stamp: Equatable { var code: String; var day: String }

    var number: String
    var airline: String
    var sample: Bool
    var from: End
    var to: End
    var cells: [Cell]
    var stub: Cell
    /// The flight was cancelled or diverted.
    var stopped: Bool
    /// 0 to 1 along the way, gate to gate; nil when it isn't flying.
    var along: Double?
    var stamp: Stamp?
    var light: WindowLight

    init(_ f: Flight, at now: Date) {
        let ph = FlightClock.phase(f, at: now), d = f.departure, a = f.arrival, arrival = f.divertedTo ?? a.airport
        func end(_ e: FlightEndpoint, _ airport: AirportRef) -> End {
            let time = Fmt.time(e.best, tz: airport.timeZone), was = Fmt.time(e.scheduled, tz: airport.timeZone)
            return End(code: airport.code, city: airport.city.isEmpty ? airport.name : airport.city, time: time, was: abs(e.delayMinutes) >= 5 && was != time ? was : nil)
        }
        func at(_ name: String, _ date: Date, _ airport: AirportRef) -> Cell { Cell(name: name, value: Fmt.time(date, tz: airport.timeZone)) }
        number = f.number
        airline = f.airlineName
        sample = f.source == .demo
        from = end(d, d.airport)
        to = end(a, arrival)
        light = WindowLight(flight: f, at: now)
        stopped = ph == .cancelled || ph == .diverted
        switch ph {
        case .cancelled: stub = Cell(name: String(localized: "This flight"), value: String(localized: "Cancelled"))
        case .diverted: stub = Cell(name: String(localized: "This flight"), value: String(localized: "Diverted"))
        case .boarding: stub = at(String(localized: "Doors close"), FlightClock.doorsClose(f), d.airport)
        case .gateClosed, .taxiOut: stub = at(String(localized: "Takes off"), FlightClock.takeoff(f), d.airport)
        case .enRoute: stub = at(String(localized: "Lands"), FlightClock.landing(f), arrival)
        case .landed: stub = at(String(localized: "At the gate"), a.best, arrival)
        case .arrived: stub = at(String(localized: "Arrived"), a.best, arrival)
        default: stub = at(String(localized: "Boards about", comment: "Before a time that is an estimate"), FlightClock.boardingStart(f), d.airport)
        }
        let gone = ph.hasDeparted && ph != .diverted, side = gone ? a : d, toCome = String(localized: "To come", comment: "A gate or terminal the airport hasn't published yet")
        func known(_ s: String?) -> String { s.flatMap { $0.isEmpty ? nil : $0 } ?? toCome }
        cells = [Cell(name: String(localized: "Date"), value: Self.day(d.best, d.airport.timeZone)),
                 Cell(name: String(localized: "Terminal"), value: known(side.terminal)), Cell(name: String(localized: "Gate"), value: known(side.gate))]
        if gone, let belt = a.baggageBelt, !belt.isEmpty { cells.append(Cell(name: String(localized: "Belt"), value: belt)) }
        along = stopped ? nil : FlightClock.gateProgress(f, at: now)
        stamp = ph == .arrived ? Stamp(code: arrival.code, day: Fmt.dayYear(a.best, tz: arrival.timeZone)) : nil
    }

    private static func day(_ d: Date, _ tz: TimeZone) -> String {
        var style = Date.FormatStyle.dateTime.day().month(.abbreviated)
        style.timeZone = tz
        return d.formatted(style)
    }

    /// What VoiceOver reads for the picture.
    var spoken: String {
        let facts = (cells + [stub]).map { "\($0.name): \($0.value)" }.joined(separator: ". ")
        return String(localized: "Keepsake pass for \(number), \(from.city) to \(to.city). Leaves \(from.time), arrives \(to.time).") + " " + facts + ". " + Self.notice
    }

    static var notice: String { String(localized: "A keepsake from Keepsky. Not valid for travel.") }
}

// MARK: - The print

private extension Color {
    static let passPaper = WindowColour.hex(0xFBF6EC), passInk = WindowColour.hex(0x15171C), passSoft = WindowColour.hex(0x6A6459)
    static let passBlue = WindowColour.hex(0x1A4CA8), passRule = WindowColour.hex(0xDDD3C2)
}

/// Round corners, and a notch bitten out of each side at the fold.
struct PassOutline: Shape {
    static let fold: CGFloat = 1034.0 / 1400.0

    func path(in r: CGRect) -> Path {
        let k = r.width / 1000, c = 46 * k, n = 27 * k, y = r.minY + r.height * Self.fold
        var p = Path()
        p.move(to: CGPoint(x: r.minX + c, y: r.minY))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.maxY), radius: c)
        p.addLine(to: CGPoint(x: r.maxX, y: y - n))
        p.addArc(center: CGPoint(x: r.maxX, y: y), radius: n, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY), radius: c)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.minY), radius: c)
        p.addLine(to: CGPoint(x: r.minX, y: y + n))
        p.addArc(center: CGPoint(x: r.minX, y: y), radius: n, startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.minY), tangent2End: CGPoint(x: r.maxX, y: r.minY), radius: c)
        p.closeSubpath()
        return p
    }
}

/// The mark's trail across the sky at the top of the pass.
struct PassTrail: Shape {
    func path(in r: CGRect) -> Path {
        let k = r.width / 1000
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * k, y: r.minY + y * k) }
        var o = Path()
        o.move(to: p(-20, 356))
        o.addCurve(to: p(930, 134), control1: p(300, 322), control2: p(640, 254))
        o.addLine(to: p(955, 140))
        o.addCurve(to: p(-20, 420), control1: p(700, 292), control2: p(370, 376))
        o.closeSubpath()
        return o
    }
}

/// The pass as it is printed, at any width. The type is part of the picture, so it doesn't follow the text size setting;
/// VoiceOver reads `PassFacts.spoken`, and the flight page says all of it in ordinary text.
struct PassFace: View {
    static let aspect: CGFloat = 1000.0 / 1400.0
    var facts: PassFacts
    var width: CGFloat
    /// Only for the owner's own screen, never for a picture that leaves it.
    var seat: String?

    private var k: CGFloat { width / 1000 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.passPaper
            head.frame(width: width, height: 392 * k).clipped()
            ends.padding(.horizontal, 62 * k).offset(y: 430 * k)
            Color.passRule.frame(width: 876 * k, height: 3 * k).offset(x: 62 * k, y: 722 * k)
            line(facts.airline, 34, .semibold, .passSoft).padding(.horizontal, 62 * k).offset(y: 748 * k)
            cells.padding(.horizontal, 62 * k).offset(y: 838 * k)
            FoldLine().stroke(WindowColour.hex(0xCBBFA9), style: StrokeStyle(lineWidth: 5 * k, lineCap: .round, dash: [1 * k, 17 * k]))
                .frame(width: 876 * k, height: 5 * k).offset(x: 62 * k, y: PassOutline.fold * 1400 * k - 2.5 * k)
            stub.padding(.horizontal, 62 * k).offset(y: 1080 * k)
            if let s = facts.stamp { StampInk(stamp: s, k: k).frame(width: 250 * k, height: 250 * k).rotationEffect(.degrees(-11)).offset(x: 683 * k, y: 1065 * k) }
            LinearGradient(colors: [.white.opacity(0.18), .clear, WindowColour.hex(0x5A4320).opacity(0.12)], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        .frame(width: width, height: width / Self.aspect, alignment: .topLeading)
        .clipShape(PassOutline())
        .overlay(PassOutline().stroke(.white.opacity(0.5), lineWidth: 2 * k))
        .dynamicTypeSize(.large)
        .environment(\.colorScheme, .light)
    }

    private func line(_ t: String, _ size: CGFloat, _ weight: Font.Weight, _ colour: Color) -> some View {
        Text(verbatim: t).font(.system(size: size * k, weight: weight)).foregroundStyle(colour).lineLimit(1).minimumScaleFactor(0.6)
    }

    private var head: some View {
        ZStack(alignment: .topLeading) {
            Self.sky(facts.light.under)
            Self.sky(facts.light.over).opacity(facts.light.mix)
            PassTrail().fill(Self.foil).shadow(color: WindowColour.hex(0x0A1C44).opacity(0.4), radius: 8 * k, y: 7 * k)
            HStack {
                line("Keepsky", 40, .bold, .white)
                Spacer(minLength: 20 * k)
                line(facts.sample ? String(localized: "\(facts.number), sample") : facts.number, 40, .bold, .white)
            }
            .padding(.horizontal, 62 * k).padding(.top, 50 * k)
        }
    }

    private var ends: some View {
        HStack(alignment: .top, spacing: 0) {
            end(facts.from, .leading)
            FlightArc(along: facts.along, k: k).frame(width: 200 * k, height: 120 * k).padding(.top, 10 * k)
            end(facts.to, .trailing)
        }
    }

    private func end(_ e: PassFacts.End, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 6 * k) {
            Text(verbatim: e.code).font(.system(size: 128 * k, weight: .bold)).kerning(-5 * k).foregroundStyle(Color.passInk).lineLimit(1).minimumScaleFactor(0.6)
            line(e.city, 34, .semibold, .passSoft)
            HStack(spacing: 14 * k) {
                if side == .trailing { was(e) }
                line(e.time, 46, .bold, .passInk)
                if side == .leading { was(e) }
            }
        }
        .frame(maxWidth: .infinity, alignment: side == .leading ? .leading : .trailing)
    }

    @ViewBuilder private func was(_ e: PassFacts.End) -> some View { if let w = e.was { line(w, 32, .semibold, .passSoft).strikethrough() } }

    private var cells: some View {
        let list = seat.map { Array(facts.cells.prefix(3)) + [PassFacts.Cell(name: String(localized: "Seat"), value: $0)] } ?? facts.cells
        return HStack(alignment: .top, spacing: 20 * k) {
            ForEach(list, id: \.self) { c in
                VStack(alignment: .leading, spacing: 6 * k) { line(c.name, 30, .semibold, .passSoft); line(c.value, 46, .bold, .passInk) }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var stub: some View {
        VStack(alignment: .leading, spacing: 0) {
            line(facts.stub.name, 34, .semibold, .passSoft)
            Text(verbatim: facts.stub.value).font(.system(size: 100 * k, weight: .bold)).kerning(-3 * k)
                .foregroundStyle(facts.stopped ? WindowColour.hex(0xB82A2A) : .passInk).lineLimit(1).minimumScaleFactor(0.5)
            line(PassFacts.notice, 30, .semibold, .passSoft).padding(.top, 34 * k)
        }
        .frame(maxWidth: facts.stamp == nil ? .infinity : 610 * k, alignment: .leading)
    }

    static func sky(_ s: WindowLight.Sky) -> LinearGradient {
        let stops: [(UInt32, CGFloat)]
        switch s {
        case .night: stops = [(0x070D20, 0), (0x12264F, 0.55), (0x33548C, 1)]
        case .dusk: stops = [(0x1A2A5E, 0), (0x5A5590, 0.45), (0xC47F74, 0.78), (0xF0B081, 1)]
        case .sun: stops = [(0x15408F, 0), (0x5B92D6, 0.5), (0xBCD0E6, 0.76), (0xF6D3AD, 0.9), (0xF1AE7C, 1)]
        case .day: stops = [(0x1A4CA8, 0), (0x4A86D0, 0.5), (0x9CC3EC, 0.82), (0xDCEBF8, 1)]
        }
        return LinearGradient(stops: stops.map { .init(color: WindowColour.hex($0.0), location: $0.1) }, startPoint: .top, endPoint: .bottom)
    }

    static let foil = LinearGradient(stops: [(0xC9A87A, 0), (0xFFF3DC, 0.22), (0xE0C08F, 0.4), (0xFFFAF0, 0.58), (0xD3B07E, 0.78), (0xFFF6E4, 1)].map { .init(color: WindowColour.hex($0.0), location: $0.1) },
                                     startPoint: .bottomLeading, endPoint: .topTrailing)
}

private struct FoldLine: Shape {
    func path(in r: CGRect) -> Path { Path { $0.move(to: CGPoint(x: r.minX, y: r.midY)); $0.addLine(to: CGPoint(x: r.maxX, y: r.midY)) } }
}

/// A small arc between the codes, inked in as far as the flight has come.
private struct FlightArc: View {
    var along: Double?
    var k: CGFloat

    var body: some View {
        Canvas { g, size in
            let a = CGPoint(x: 6 * k, y: size.height - 8 * k), b = CGPoint(x: size.width - 6 * k, y: size.height - 8 * k), c = CGPoint(x: size.width / 2, y: -size.height * 0.75)
            var way = Path(); way.move(to: a); way.addQuadCurve(to: b, control: c)
            g.stroke(way, with: .color(along == nil ? WindowColour.hex(0xB9AE9B) : .passBlue), style: StrokeStyle(lineWidth: 5 * k, lineCap: .round, dash: [1 * k, 13 * k]))
            guard let u = along else { return }
            if u > 0 { g.stroke(way.trimmedPath(from: 0, to: u), with: .color(.passBlue), style: StrokeStyle(lineWidth: 6 * k, lineCap: .round)) }
            func at(_ u: CGFloat) -> CGPoint {
                let v = 1 - u
                return CGPoint(x: v * v * a.x + 2 * u * v * c.x + u * u * b.x, y: v * v * a.y + 2 * u * v * c.y + u * u * b.y)
            }
            let here = at(u), p = at(max(0, u - 0.02)), n = at(min(1, u + 0.02))
            g.translateBy(x: here.x, y: here.y)
            g.rotate(by: .radians(atan2(n.y - p.y, n.x - p.x)))
            let plane = g.resolve(Text(Image(systemName: "airplane")).font(.system(size: 52 * k, weight: .bold)).foregroundStyle(Color.passBlue))
            g.fill(Path(ellipseIn: CGRect(x: -26 * k, y: -26 * k, width: 52 * k, height: 52 * k)), with: .color(.passPaper.opacity(0.85)))
            g.draw(plane, at: .zero)
        }
    }
}

/// An inked postmark, a little uneven, as if pressed by hand.
private struct StampInk: View {
    var stamp: PassFacts.Stamp
    var k: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(lineWidth: 6 * k).padding(3 * k)
            Circle().stroke(lineWidth: 2.5 * k).padding(17 * k)
            VStack(spacing: 0) {
                Text("Arrived").font(.system(size: 25 * k, weight: .semibold))
                Text(verbatim: stamp.code).font(.system(size: 72 * k, weight: .bold))
                Text(verbatim: stamp.day).font(.system(size: 25 * k, weight: .semibold))
            }
            .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 34 * k)
        }
        .foregroundStyle(Color.passBlue)
        .mask {
            Canvas { g, size in
                g.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.black))
                g.blendMode = .destinationOut
                for i in 0..<90 {
                    let a = Double(i) * 2.4, r = (18 + Double((i * 53) % 108)) * k, d = (1.6 + Double(i % 4) * 1.1) * k
                    g.fill(Path(ellipseIn: CGRect(x: size.width / 2 + cos(a) * r, y: size.height / 2 + sin(a) * r, width: d, height: d)), with: .color(.black.opacity(0.75)))
                }
            }
        }
        .opacity(0.88)
    }
}

// MARK: - In the hand

#if os(iOS)
/// How the phone is held, as a lean from -1 to 1 each way. Runs only while a pass is on screen.
@MainActor private final class HandTilt: ObservableObject {
    @Published var lean = CGSize.zero
    private let motion = CMMotionManager()
    private var rest: (Double, Double)?

    func start() {
        guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates(to: .main) { [weak self] m, _ in
            guard let g = m?.gravity else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                // However the phone is held when the pass opens is level; it eases back there when held still.
                let r = self.rest ?? (g.x, g.y)
                self.rest = (r.0 + (g.x - r.0) * 0.01, r.1 + (g.y - r.1) * 0.01)
                func clamp(_ v: Double) -> Double { max(-1, min(1, v * 2.6)) }
                self.lean = CGSize(width: clamp(g.x - r.0), height: clamp(g.y - r.1))
            }
        }
    }

    func stop() { motion.stopDeviceMotionUpdates(); rest = nil; lean = .zero }
}
#endif

/// The pass with thickness, a shadow and foil that catches the light. Leans towards a finger or the pointer, and on
/// iPhone with the hand that holds it.
struct PassInHand: View {
    var facts: PassFacts
    var seat: String?
    var width: CGFloat
    @State private var held: CGSize?
    @State private var up = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @StateObject private var hand = HandTilt()
    private var carried: CGSize { hand.lean }
    #else
    private var carried: CGSize { .zero }
    #endif

    private var lean: CGSize { held ?? CGSize(width: max(-1, min(1, -0.42 + carried.width)), height: max(-1, min(1, 0.34 + carried.height))) }

    var body: some View {
        let h = width / PassFace.aspect
        ZStack {
            RoundedRectangle(cornerRadius: 24).fill(WindowColour.hex(0x0A1226)).opacity(0.4).blur(radius: 22)
                .frame(width: width * 0.92, height: h * 0.96).offset(x: -lean.width * 14, y: 24 + lean.height * 8)
            // The card's thickness, seen along the edge that is turned away.
            ForEach(1..<4) { i in
                PassOutline().fill(WindowColour.hex([0xCDBD9F, 0xBDA985, 0xA8936D][3 - i])).offset(x: lean.width * CGFloat(4 - i) * 1.1, y: -lean.height * CGFloat(4 - i) * 0.9)
            }
            PassFace(facts: facts, width: width, seat: seat)
            light(h)
        }
        .frame(width: width, height: h)
        .rotation3DEffect(.degrees(lean.height * 12), axis: (1, 0, 0), perspective: 0.5)
        .rotation3DEffect(.degrees(lean.width * 18), axis: (0, 1, 0), perspective: 0.5)
        .rotationEffect(.degrees(lean.width * 1.4))
        .scaleEffect(up ? 1 : 0.9).offset(y: up ? 0 : 60).rotation3DEffect(.degrees(up ? 0 : -34), axis: (1, 0, 0)).opacity(up ? 1 : 0)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            let to = CGSize(width: max(-1, min(1, v.location.x / width * 2 - 1)), height: max(-1, min(1, 1 - v.location.y / h * 2)))
            withAnimation(.interactiveSpring(response: 0.18)) { held = to }
        }.onEnded { _ in withAnimation(.spring(response: 0.6, dampingFraction: 0.7)) { held = nil } })
        .onAppear {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.62, dampingFraction: 0.82)) { up = true }
            #if os(iOS)
            if !reduceMotion && !ScreenshotScenario.isActive { hand.start() }
            #endif
        }
        #if os(iOS)
        .onDisappear { hand.stop() }
        #endif
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(Text(verbatim: seat.map { facts.spoken + " " + String(localized: "Seat \($0)") } ?? facts.spoken))
        .accessibilityIdentifier("pass.card")
    }

    /// Bands of light along the foil, and one across the paper, that slide as the pass leans.
    private func light(_ h: CGFloat) -> some View {
        let slide = (lean.width * 0.55 + lean.height * 0.25) * width
        return ZStack {
            LinearGradient(stops: [.init(color: .clear, location: 0.36), .init(color: .white.opacity(0.95), location: 0.46), .init(color: WindowColour.hex(0xB98D52).opacity(0.7), location: 0.53),
                                   .init(color: .white.opacity(0.8), location: 0.6), .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .init(x: 1, y: 0.25))
                .frame(width: width * 2).offset(x: slide)
                .frame(width: width, height: h)
                .mask(alignment: .top) { PassTrail().frame(width: width, height: 392 * width / 1000).clipped().frame(height: h, alignment: .top) }
            LinearGradient(stops: [.init(color: .clear, location: 0.4), .init(color: .white.opacity(0.28), location: 0.5), .init(color: .clear, location: 0.6)], startPoint: .topLeading, endPoint: .bottomTrailing)
                .frame(width: width * 2).offset(x: slide)
                .frame(width: width, height: h)
                .clipShape(PassOutline())
        }
        .allowsHitTesting(false)
    }
}

// MARK: - The picture to share

/// The pass lying in the light of its own sky, without the seat.
private struct PassPicture: View {
    var facts: PassFacts

    var body: some View {
        ZStack {
            PassFace.sky(facts.light.under)
            PassFace.sky(facts.light.over).opacity(facts.light.mix)
            RadialGradient(colors: [.white.opacity(0.17), WindowColour.hex(0x050B1F).opacity(0.4)], center: .init(x: 0.28, y: 0.1), startRadius: 20, endRadius: 360)
            PassFace(facts: facts, width: 276).shadow(color: WindowColour.hex(0x04091A).opacity(0.5), radius: 22, x: 4, y: 14).rotationEffect(.degrees(-3))
        }
        .frame(width: 360, height: 450)
    }
}

struct PassFile: Transferable {
    var facts: PassFacts

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { f in try await MainActor.run { try f.png() } }
            .suggestedFileName { "Keepsky-\($0.facts.number.filter { $0.isLetter || $0.isNumber }).png" }
    }

    @MainActor func png() throws -> Data {
        let r = ImageRenderer(content: PassPicture(facts: facts))
        r.scale = 3
        r.isOpaque = true
        let out = NSMutableData()
        guard let image = r.cgImage, let to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(to, image, nil)
        guard CGImageDestinationFinalize(to) else { throw CocoaError(.fileWriteUnknown) }
        return out as Data
    }
}

/// The whole pass, to lean and to share.
struct KeepsakePassPage: View {
    var flight: Flight
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TimelineView(.periodic(from: .now, by: 20)) { ctx in
                let facts = PassFacts(flight, at: ctx.date), seat = flight.isFriend ? nil : flight.seat.flatMap { $0.isEmpty ? nil : $0 }
                GeometryReader { g in
                    let width = min(g.size.width - 72, 330, max(180, (g.size.height - 190) * PassFace.aspect))
                    ScrollView {
                        VStack(spacing: 30) {
                            PassInHand(facts: facts, seat: seat, width: width).padding(.top, 18)
                            VStack(spacing: 12) {
                                ShareLink(item: PassFile(facts: facts), preview: SharePreview(Text("\(facts.number) keepsake pass"))) {
                                    Label("Share picture", systemImage: "square.and.arrow.up").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 30)
                                }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                                .accessibilityIdentifier("pass.share")
                                Text(seat == nil ? String(localized: "A souvenir, not a boarding pass: an airport can't scan it. It never shows a booking code.")
                                     : String(localized: "A souvenir, not a boarding pass: an airport can't scan it. The picture you share leaves out your seat."))
                                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: 420)
                        }
                        .padding(.horizontal, 20).padding(.bottom, 24)
                        .frame(maxWidth: .infinity, minHeight: g.size.height)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }
            }
            .navigationTitle(Text("Keepsake pass"))
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() }.accessibilityIdentifier("pass.done") } }
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
        }
        #if os(macOS)
        .frame(width: 440, height: 640)
        #endif
    }
}

/// On an open flight: the pass in its pocket. Press it for the whole one.
struct KeepsakePassCard: View {
    var flight: Flight
    var now: Date
    var surface: Color
    @State private var open = ScreenshotLook.opensPass

    var body: some View {
        let facts = PassFacts(flight, at: now)
        Button { open = true } label: {
            HStack(spacing: 16) {
                PassFace(facts: facts, width: 82).rotationEffect(.degrees(-5), anchor: .bottom).shadow(color: .black.opacity(0.28), radius: 6, y: 4)
                    .frame(width: 82, height: 84, alignment: .top).offset(y: 14).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Keepsake pass").font(.headline).foregroundStyle(.primary)
                    Text(facts.stamp == nil ? String(localized: "It follows this flight, and gets a stamp when you land.") : String(localized: "Stamped on arrival. Yours to keep or share."))
                        .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.leading, 20).padding(.trailing, 16)
            .background(surface)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("card.pass")
        .sheet(isPresented: $open) { KeepsakePassPage(flight: flight) }
    }
}

/// Screenshot runs: `-keepsky.shot.pass YES` opens the pass of the open flight.
enum ScreenshotLook {
    static var opensPass: Bool {
        #if DEBUG
        return UserDefaults.standard.object(forKey: "keepsky.shot") != nil && UserDefaults.standard.bool(forKey: "keepsky.shot.pass")
        #else
        return false
        #endif
    }
}
