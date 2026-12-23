import SwiftUI
import UIKit

// MARK: - Palette

/// Fixed light and dark palettes for the story and the year card. Not the themed colours, because the shared image
/// leaves the app and has to look the same on any background and in either system appearance.
struct StoryPalette {
    var top: Color
    var bottom: Color
    var ink: Color
    var secondary: Color
    var accent: Color
    var track: Color

    var background: LinearGradient { LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom) }

    static func make(_ scheme: ColorScheme) -> StoryPalette {
        if scheme == .dark {
            return StoryPalette(top: Color(red: 0.05, green: 0.07, blue: 0.13), bottom: Color(red: 0.45, green: 0.05, blue: 0.32),
                                ink: .white, secondary: .white.opacity(0.78), accent: Color(red: 1.0, green: 0.31, blue: 0.72), track: .white.opacity(0.18))
        }
        let navy = Color(red: 0.05, green: 0.07, blue: 0.13)
        return StoryPalette(top: Color(red: 0.97, green: 0.98, blue: 1.0), bottom: Color(red: 0.98, green: 0.88, blue: 0.94),
                            ink: navy, secondary: navy.opacity(0.72), accent: Color(red: 0.76, green: 0.09, blue: 0.48), track: navy.opacity(0.12))
    }
}

// MARK: - Cards

struct StoryCard: Identifiable {
    enum Visual {
        case ring(fraction: Double, symbol: String)
        case routes([Flight])
        case arc(from: String, to: String)
        case chips([String])
        /// Every path of the year on one projection (Contrail Prints).
        case contrails([[PrintPoint]])
        /// A numbered list, most first ("LHR ⇄ JFK · 4 flights").
        case ranking([String])
        /// The whole year on one card.
        case recap(YearRecap)
    }

    var id: Int
    var eyebrow: String
    /// The headline, as final text.
    var big: String
    /// When set, the headline counts up to `countTarget` on screen.
    var countTarget: Double?
    var countFormat: ((Double) -> String)?
    var title: String
    var detail: String
    var visual: Visual
    /// What VoiceOver reads for the whole card.
    var speech: String
}

extension YearStory {
    /// Up to six cards: distance, hours, most-flown route, longest flight, places, punctuality.
    /// A card is left out when the year has nothing honest to say for it.
    func cards(miles: Bool, calendar: Calendar = .current) -> [StoryCard] {
        guard !stats.flights.isEmpty else { return [] }
        let y = String(year)
        var out: [StoryCard] = []
        func add(eyebrow: String, big: String, count: Double? = nil, format: ((Double) -> String)? = nil,
                 title: String, detail: String, visual: StoryCard.Visual, speech: String) {
            out.append(StoryCard(id: out.count, eyebrow: eyebrow, big: big, countTarget: count, countFormat: format,
                                 title: title, detail: detail, visual: visual, speech: speech))
        }

        // 1. Distance, against the Earth's circumference.
        let laps = stats.earthLaps
        let lapsText = laps >= 1
            ? String(localized: "That's \(Fmt.number(laps, digits: 1)) times around the Earth")
            : String(localized: "That's \(Int((laps * 100).rounded()))% of the way around the Earth")
        let distance = Fmt.distance(stats.totalKm, miles: miles)
        add(eyebrow: String(localized: "Distance"), big: distance, count: stats.totalKm, format: { Fmt.distance($0, miles: miles) },
            title: String(localized: "flown"), detail: lapsText,
            visual: .ring(fraction: min(1, laps), symbol: "globe.europe.africa.fill"),
            speech: String(localized: "\(y): you flew \(distance). \(lapsText)."))

        // 2. Hours in the air.
        // The same figure and rounding as the logbook's "Flight time" (Fmt.flightTime), so the two never disagree.
        let hours = Fmt.flightTime(hours: stats.airborneHours)
        let days = String(localized: "About \(Fmt.number(daysAloft, digits: 1)) days aloft")
        add(eyebrow: String(localized: "Time"), big: hours, count: stats.airborneHours, format: { Fmt.flightTime(hours: $0) },
            title: String(localized: "above the clouds"), detail: days,
            visual: .routes(stats.flights),
            speech: String(localized: "\(y): \(Fmt.number(stats.airborneHours)) hours in the air. \(days)."))

        // 3. Most-flown route, only when something was flown more than once.
        if let top = stats.routes.first, top.count > 1 {
            let codes = top.name.components(separatedBy: "\u{2013}")
            if codes.count == 2 {
                let km = stats.flights.first { Set([$0.departure.airport.code, $0.arrival.airport.code]) == Set(codes) }?.distanceKm
                let times = String(localized: "flown \(top.count) times")
                let route = "\(codes[0]) \u{21C4} \(codes[1])"
                // With more than one route, the runners-up show too; with one, the arc between the two airports.
                let ranked = topRoutes()
                let visual: StoryCard.Visual = ranked.count >= 2
                    ? .ranking(ranked.map { "\($0.route)  \u{00B7}  \(Fmt.flights($0.count))" })
                    : .arc(from: codes[0], to: codes[1])
                add(eyebrow: String(localized: "Most-flown route"), big: route,
                    title: times, detail: km.map { Fmt.distance($0, miles: miles) } ?? "",
                    visual: visual,
                    speech: String(localized: "\(y): your most-flown route was \(codes[0]) to \(codes[1]), \(times)."))
            }
        }

        // 4. Longest flight.
        if let l = stats.longest {
            let route = "\(l.departure.airport.code) \u{2192} \(l.arrival.airport.code)"
            let month = PassportPeriod.label(first: l.departure.scheduled, last: l.departure.scheduled, hideExact: true, calendar: calendar)
            let detail = [Fmt.distance(l.distanceKm, miles: miles), Fmt.duration(l.bestDuration), month].joined(separator: " \u{00B7} ")
            add(eyebrow: String(localized: "Longest flight"), big: route,
                title: String(localized: "longest flight"), detail: detail,
                visual: .arc(from: l.departure.airport.code, to: l.arrival.airport.code),
                speech: String(localized: "\(y): your longest flight was \(l.departure.airport.code) to \(l.arrival.airport.code). \(detail)."))
        }

        // 4b. Most delayed flight, only when one landed 15 minutes or more late (live data only).
        if let d = mostDelayed {
            let minutes = d.arrival.delayMinutes
            let route = "\(d.departure.airport.code) \u{2192} \(d.arrival.airport.code)"
            let month = PassportPeriod.label(first: d.departure.scheduled, last: d.departure.scheduled, hideExact: true, calendar: calendar)
            let late = Fmt.duration(Double(minutes) * 60)
            add(eyebrow: String(localized: "Most delayed"), big: late,
                title: String(localized: "late into \(d.arrival.airport.code)", comment: "Year in review, after a delay such as 2h 15m: late into SIN"),
                detail: [d.number, route, month].joined(separator: " \u{00B7} "),
                visual: .ring(fraction: min(1, Double(minutes) / 180), symbol: "clock.badge.exclamationmark"),
                speech: String(localized: "\(y): your most delayed flight was \(d.number) from \(d.departure.airport.code) to \(d.arrival.airport.code), \(Fmt.spokenDuration(Double(minutes) * 60)) late."))
        }

        // 5. New airports and countries (or just the totals in the first year of data).
        if !stats.airports.isEmpty {
            let newOnes = hasEarlierFlights ? newAirports.map(\.code) : stats.airports.map(\.name)
            let big = hasEarlierFlights
                ? String(localized: "\(newAirports.count) new airports")
                : String(localized: "\(stats.airports.count) airports")
            let title = hasEarlierFlights
                ? String(localized: "\(newCountries.count) new countries")
                : String(localized: "in \(stats.countries.count) countries")
            let shown = Array(newOnes.prefix(8))
            add(eyebrow: String(localized: "Places"), big: big, title: title,
                detail: shown.isEmpty ? String(localized: "Every airport this year was one you had been to before") : "",
                visual: .chips(shown),
                speech: String(localized: "\(y): \(big), \(title). \(shown.joined(separator: ", "))"))
        }

        // 6. Punctuality, from the user's own flights.
        if let o = onTime {
            let pct = "\(o.percent)%"
            let title = String(localized: "of your flights landed on time")
            let detail = String(localized: "\(o.onTime) of \(o.total) arrived within 15 minutes of schedule")
            add(eyebrow: String(localized: "Punctuality"), big: pct, count: Double(o.percent), format: { "\(Int($0.rounded()))%" },
                title: title, detail: detail,
                visual: .ring(fraction: o.share, symbol: "clock.badge.checkmark"),
                speech: String(localized: "\(y): \(pct) \(title). \(detail)."))
        }
        return out
    }
}

extension YearStory {
    /// "Your year in contrails": every path of the year drawn on one sky. Nil when the year has no flights.
    func contrailsCard(id: Int) -> StoryCard? {
        guard !stats.flights.isEmpty else { return nil }
        let y = String(year)
        let n = stats.flights.count
        let paths = ContrailPrint.overlay(stats.flights.map { ContrailPrint.geoPath(for: $0) })
        return StoryCard(id: id, eyebrow: String(localized: "Contrail Prints"), big: "\(n)", countTarget: Double(n),
                         countFormat: { "\(Int($0.rounded()))" },
                         title: String(localized: "Your year in contrails"),
                         detail: String(localized: "Every path you flew in \(y), drawn on one sky."),
                         visual: .contrails(paths),
                         speech: String(localized: "\(y): your year in contrails, \(n) flight paths drawn on one sky."))
    }
}

extension YearStory {
    /// The year on one card, made to be shared: every total, the records, the top routes and what was new.
    func recapCard(id: Int, miles: Bool) -> StoryCard? {
        guard let r = recap(miles: miles) else { return nil }
        let n = stats.flights.count
        return StoryCard(id: id, eyebrow: String(localized: "Year in review"), big: Fmt.flights(n), countTarget: nil, countFormat: nil,
                         title: String(localized: "Your year in the air"), detail: "", visual: .recap(r), speech: r.speech)
    }
}

// MARK: - Card view

/// One story card. `fixed` is the 360 x 640 pt layout that is rendered at 3x for sharing (1080 x 1920);
/// on screen the card fills its space and follows Dynamic Type.
struct StoryCardView: View {
    var card: StoryCard
    var year: Int
    var scheme: ColorScheme
    /// "Card 2 of 6", spoken before the card.
    var position = ""
    var fixed = false
    /// Count-up and ring draw. Off for the share image and under Reduce Motion.
    var animate = false
    @State private var shown = false
    @ScaledMetric(relativeTo: .largeTitle) private var bigSize: CGFloat = 52

    var body: some View {
        let p = StoryPalette.make(scheme)
        // The recap leads with its title and puts the numbers under it; every other card leads with its picture.
        let isRecap: Bool = { if case .recap = card.visual { return true } else { return false } }()
        let content = VStack(alignment: .leading, spacing: isRecap ? 10 : 12) {
            Text("CONTRAIL \u{00B7} \(String(year))").font(.caption.weight(.bold)).kerning(2).foregroundStyle(p.secondary)
            if !isRecap {
                Spacer(minLength: 0)
                visual(p)
            }
            Text(card.eyebrow.uppercased()).font(.caption.weight(.bold)).kerning(2).foregroundStyle(p.accent)
            headline
                .font(.system(size: isRecap ? (fixed ? 40 : bigSize * 0.75) : (fixed ? 52 : bigSize), weight: .heavy, design: .rounded)).monospacedDigit()
                .foregroundStyle(p.ink).minimumScaleFactor(0.4).lineLimit(2)
            Text(card.title).font(.title2.weight(.semibold)).foregroundStyle(p.ink)
            if !card.detail.isEmpty { Text(card.detail).font(.body).foregroundStyle(p.secondary) }
            if isRecap { visual(p) }
            Spacer(minLength: 0)
            if fixed { Text("Tracked with Contrail").font(.caption).foregroundStyle(p.secondary) }
        }
        .padding(28)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(position.isEmpty ? card.speech : "\(position). \(card.speech)")
        .environment(\.colorScheme, scheme)
        .onAppear { shown = true }

        if fixed {
            content
                .frame(width: 360, height: 640, alignment: .topLeading)
                .background(p.background)
                .environment(\.dynamicTypeSize, .large)
        } else {
            // Capped so the fixed-height card still fits; the text scales up to the largest accessibility size that fits.
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
    }

    @ViewBuilder
    private var headline: some View {
        if let target = card.countTarget, let format = card.countFormat, !fixed {
            let value = (animate && !shown) ? 0 : target
            CountingText(value: value, format: format)
                .animation(animate ? Animation.easeOut(duration: 1.1) : nil, value: value)
        } else {
            Text(card.big)
        }
    }

    @ViewBuilder
    private func visual(_ p: StoryPalette) -> some View {
        switch card.visual {
        case .ring(let fraction, let symbol):
            StoryRing(fraction: fraction, symbol: symbol, palette: p, drawn: !animate || shown)
                .frame(width: 150, height: 150)
        case .routes(let flights):
            StickerRoutes(flights: flights, line: p.accent, dot: p.ink)
                .frame(height: 150)
                .opacity(!animate || shown ? 1 : 0)
                .animation(animate ? Animation.easeOut(duration: 0.8) : nil, value: shown)
        case .arc(let from, let to):
            StoryArc(from: from, to: to, palette: p, drawn: !animate || shown)
                .frame(height: 150)
        case .contrails(let paths):
            StoryContrails(paths: paths, palette: p, drawn: !animate || shown)
                .frame(height: 170)
        case .ranking(let rows):
            StoryRanking(rows: rows, palette: p)
        case .recap(let recap):
            StoryRecap(recap: recap, palette: p)
                .dynamicTypeSize(...DynamicTypeSize.xLarge)
        case .chips(let codes):
            if !codes.isEmpty {
                Text(codes.joined(separator: "  \u{00B7}  "))
                    .font(.system(.title3, design: .monospaced).weight(.semibold)).foregroundStyle(p.accent)
                    .lineLimit(4)
            }
        }
    }
}

/// The most-flown routes, numbered.
private struct StoryRanking: View {
    var rows: [String]
    var palette: StoryPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(verbatim: "\(i + 1)")
                        .font(.system(.title2, design: .rounded).weight(.heavy))
                        .foregroundStyle(i == 0 ? palette.accent : palette.secondary)
                        .frame(minWidth: 22, alignment: .leading)
                    Text(row)
                        .font(.system(.headline, design: .monospaced))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// The year on one card: the totals in a grid, then the records, the top routes and what was new.
private struct StoryRecap: View {
    var recap: YearRecap
    var palette: StoryPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                ForEach(0..<((recap.totals.count + 1) / 2), id: \.self) { row in
                    GridRow {
                        cell(recap.totals[row * 2])
                        if row * 2 + 1 < recap.totals.count { cell(recap.totals[row * 2 + 1]) }
                    }
                }
            }
            ForEach(recap.records) { r in
                VStack(alignment: .leading, spacing: 1) {
                    Text(r.label.uppercased()).font(.caption2.weight(.bold)).kerning(1.5).foregroundStyle(palette.accent)
                    Text(r.value).font(.subheadline.weight(.semibold)).foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                }
            }
            if !recap.topRoutes.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Top routes").uppercased()).font(.caption2.weight(.bold)).kerning(1.5).foregroundStyle(palette.accent)
                    ForEach(Array(recap.topRoutes.enumerated()), id: \.offset) { i, route in
                        Text(verbatim: "\(i + 1)  \(route)")
                            .font(.system(.footnote, design: .monospaced).weight(.semibold))
                            .foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.6)
                    }
                }
            }
            if let fresh = recap.newThisYear {
                Label(fresh, systemImage: "sparkles")
                    .font(.footnote.weight(.semibold)).foregroundStyle(palette.secondary)
                    .lineLimit(2).minimumScaleFactor(0.7)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityHidden(true)
    }

    private func cell(_ s: YearRecap.Stat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(s.value)
                .font(.system(.title3, design: .rounded).weight(.heavy)).monospacedDigit()
                .foregroundStyle(palette.ink).lineLimit(1).minimumScaleFactor(0.5)
            Text(s.label).font(.caption).foregroundStyle(palette.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct StoryRing: View {
    var fraction: Double
    var symbol: String
    var palette: StoryPalette
    var drawn: Bool

    var body: some View {
        ZStack {
            Circle().stroke(palette.track, lineWidth: 14)
            Circle().trim(from: 0, to: drawn ? max(0.004, fraction) : 0)
                .stroke(palette.accent, style: StrokeStyle(lineWidth: 14, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(Animation.easeOut(duration: 1.1), value: drawn)
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(palette.ink)
        }
        .padding(7)
    }
}

/// A great-circle-looking arc between two airport codes.
private struct StoryArc: View {
    var from: String
    var to: String
    var palette: StoryPalette
    var drawn: Bool

    private struct ArcShape: Shape {
        func path(in r: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: r.minX + 8, y: r.maxY - 28))
            p.addQuadCurve(to: CGPoint(x: r.maxX - 8, y: r.maxY - 28), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.45))
            return p
        }
    }

    var body: some View {
        GeometryReader { g in
            ZStack {
                ArcShape().stroke(palette.track, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [2, 7]))
                ArcShape().trim(from: 0, to: drawn ? 1 : 0)
                    .stroke(palette.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .animation(Animation.easeOut(duration: 1.1), value: drawn)
                Image(systemName: "airplane").font(.title3).foregroundStyle(palette.ink)
                    .position(x: g.size.width / 2, y: g.size.height * 0.33)
                    .opacity(drawn ? 1 : 0)
                    .animation(Animation.easeOut(duration: 0.4).delay(0.6), value: drawn)
                HStack {
                    Text(from); Spacer(); Text(to)
                }
                .font(.system(.footnote, design: .monospaced).weight(.bold)).foregroundStyle(palette.secondary)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
    }
}

/// The year's paths, sharing one projection, drawing themselves in.
private struct StoryContrails: View {
    var paths: [[PrintPoint]]
    var palette: StoryPalette
    var drawn: Bool

    private struct Trails: Shape {
        var paths: [[PrintPoint]]
        func path(in r: CGRect) -> Path {
            let side = min(r.width, r.height)
            var p = Path()
            for line in paths where line.count > 1 {
                for (i, pt) in line.enumerated() {
                    let c = CGPoint(x: r.midX + (pt.x - 0.5) * side, y: r.midY + (pt.y - 0.5) * side)
                    if i == 0 { p.move(to: c) } else { p.addLine(to: c) }
                }
            }
            return p
        }
    }

    var body: some View {
        ZStack {
            Trails(paths: paths).trim(from: 0, to: drawn ? 1 : 0)
                .stroke(palette.accent.opacity(0.35), style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                .blur(radius: 4)
            Trails(paths: paths).trim(from: 0, to: drawn ? 1 : 0)
                .stroke(palette.ink.opacity(0.9), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .animation(Animation.easeOut(duration: 1.4), value: drawn)
        .accessibilityHidden(true)
    }
}

// MARK: - Rendering

enum StoryRenderer {
    /// The card as a 1080 x 1920 image in the chosen appearance.
    @MainActor
    static func image(_ card: StoryCard, year: Int, scheme: ColorScheme) -> Image? {
        let r = ImageRenderer(content: StoryCardView(card: card, year: year, scheme: scheme, fixed: true))
        r.scale = 3
        r.isOpaque = true
        return r.uiImage.map { Image(uiImage: $0) }
    }
}

// MARK: - Story

/// Full-screen, tap-through story for one year. Tap right or left to move, hold or use the pause button to pause,
/// swipe down to close.
struct YearStoryView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("passport.share.light") private var light = false

    var year: Int
    @State private var cards: [StoryCard]
    @State private var index = 0
    @State private var progress = 0.0
    @State private var held = false
    /// Set by the pause button; unlike holding, it stays paused until tapped again.
    @State private var paused = false
    @State private var touchStart: Date?
    @State private var dragY: CGFloat = 0
    /// Set once the person uses the share controls, so the story stops moving under them.
    @State private var engaged = false
    @State private var voiceOver = UIAccessibility.isVoiceOverRunning
    @State private var shareImage: Image?
    @State private var ticker = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private static let secondsPerCard = 6.0

    /// `startAtRecap` opens on the last card, the year on one card (used by screenshot runs).
    init(year: Int, flights: [Flight], miles: Bool, startAtRecap: Bool = false) {
        self.year = year
        let story = YearStory(year: year, flights: flights)
        var all = story.cards(miles: miles)
        if let prints = story.contrailsCard(id: all.count) { all.append(prints) }
        if let recap = story.recapCard(id: all.count, miles: miles) { all.append(recap) }
        _cards = State(initialValue: all)
        _index = State(initialValue: startAtRecap ? max(0, all.count - 1) : 0)
    }

    private var scheme: ColorScheme { light ? .light : .dark }
    /// Never advances by itself with VoiceOver or Reduce Motion: those people move at their own pace.
    private var autoAdvance: Bool { !reduceMotion && !voiceOver }

    var body: some View {
        let p = StoryPalette.make(scheme)
        GeometryReader { geo in
            ZStack {
                p.background.ignoresSafeArea()
                if cards.indices.contains(index) {
                    StoryCardView(card: cards[index], year: year, scheme: scheme,
                                  position: String(localized: "Card \(index + 1) of \(cards.count)"), animate: !reduceMotion)
                        .id(index)
                        .transition(.opacity)
                        .padding(.top, 64)
                        .padding(.bottom, 96)
                        .offset(y: dragY)
                        .scaleEffect(reduceMotion ? 1 : 1 - min(dragY, 300) / 3000)
                        .contentShape(Rectangle())
                        .gesture(drag(width: geo.size.width))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: go(1)
                            case .decrement: go(-1)
                            @unknown default: break
                            }
                        }
                        .accessibilityAction(named: Text("Next card")) { go(1) }
                        .accessibilityAction(named: Text("Previous card")) { go(-1) }
                        .accessibilityAction(.escape) { dismiss() }
                } else {
                    Text("No flights this year yet.").font(.title3.weight(.semibold)).foregroundStyle(p.ink)
                }
            }
            .overlay(alignment: .top) { topBar(p) }
            .overlay(alignment: .bottom) { shareBar }
        }
        .accessibilityElement(children: .contain)
        .onReceive(ticker) { _ in tick() }
        .onReceive(NotificationCenter.default.publisher(for: UIAccessibility.voiceOverStatusDidChangeNotification)) { _ in
            voiceOver = UIAccessibility.isVoiceOverRunning
        }
        .task(id: "\(index)-\(light)") { await renderShare() }
        .sensoryFeedback(.selection, trigger: index)
        .preferredColorScheme(light ? .light : .dark)
    }

    // MARK: Pieces

    private func topBar(_ p: StoryPalette) -> some View {
        HStack(alignment: .center, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(cards.indices, id: \.self) { i in
                    Capsule().fill(p.track).frame(height: 3)
                        .overlay(alignment: .leading) {
                            GeometryReader { g in
                                Capsule().fill(p.ink).frame(width: g.size.width * fill(i))
                            }
                        }
                }
            }
            .accessibilityHidden(true)   // the card itself says "Card 2 of 6"
            if autoAdvance {
                Button { paused.toggle() } label: {
                    Image(systemName: paused ? "play.fill" : "pause.fill")
                        .font(.headline).foregroundStyle(p.ink).frame(width: 44, height: 44)
                        .contentTransition(.symbolEffect(.replace))
                }
                .contrailGlass(in: Circle(), interactive: true)
                .accessibilityLabel(paused ? "Play" : "Pause")
            }
            Button { dismiss() } label: {
                Image(systemName: "xmark").font(.headline).foregroundStyle(p.ink).frame(width: 44, height: 44)
            }
            .contrailGlass(in: Circle(), interactive: true)
            .accessibilityLabel("Close")
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var shareBar: some View {
        HStack(spacing: 12) {
            Picker("Card appearance", selection: $light) {
                Text("Dark").tag(false)
                Text("Light").tag(true)
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 190)
            Spacer(minLength: 0)
            if let shareImage {
                ShareLink(item: shareImage, preview: SharePreview("My \(String(year)) in the air", image: shareImage)) {
                    Label("Share card", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold))
                }
                .simultaneousGesture(TapGesture().onEnded { engaged = true })
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .contrailGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
        .onChange(of: light) { _, _ in engaged = true }
    }

    private func fill(_ i: Int) -> CGFloat {
        if i < index { return 1 }
        if i > index { return 0 }
        return autoAdvance ? CGFloat(progress) : 1
    }

    // MARK: Behaviour

    private func tick() {
        guard autoAdvance, !held, !paused, !engaged, scenePhase == .active, cards.indices.contains(index) else { return }
        progress += 0.05 / Self.secondsPerCard
        if progress >= 1 {
            progress = 1
            if index < cards.count - 1 { go(1) }   // the last card waits, so it can be shared
        }
    }

    private func go(_ delta: Int) {
        let next = index + delta
        if next >= cards.count { dismiss(); return }
        progress = 0
        guard next >= 0 else { return }
        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { index = next }
    }

    /// One gesture for the whole card: a quick tap steps (left third goes back), a long touch holds, a pull down closes.
    private func drag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                if touchStart == nil { touchStart = .now }
                held = true
                if v.translation.height > 0, v.translation.height > abs(v.translation.width) { dragY = v.translation.height }
            }
            .onEnded { v in
                let duration = Date.now.timeIntervalSince(touchStart ?? .now)
                touchStart = nil
                held = false
                let t = v.translation
                if t.height > 100, t.height > abs(t.width) { dismiss(); return }
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { dragY = 0 }
                if duration < 0.3, hypot(t.width, t.height) < 12 {
                    go(v.startLocation.x < width / 3 ? -1 : 1)
                }
            }
    }

    @MainActor
    private func renderShare() {
        guard cards.indices.contains(index) else { shareImage = nil; return }
        shareImage = StoryRenderer.image(cards[index], year: year, scheme: scheme)
    }
}
