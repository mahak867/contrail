import SwiftUI

// MARK: - Motion

/// Hero cards rise in with the stagger token the first time (only while `intro` is on), and scale a little
/// as they leave the edge of the scroll view. Neither happens under Reduce Motion.
struct PassportCardMotion: ViewModifier {
    var index: Int
    var intro: Bool
    @State private var shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(index: Int, intro: Bool) {
        self.index = index
        self.intro = intro
        _shown = State(initialValue: !intro)
    }

    func body(content: Content) -> some View {
        let visible = shown || reduceMotion
        let base = content
            .opacity(visible ? 1 : 0)
            .offset(y: visible ? 0 : 24)
            .onAppear {
                guard !shown else { return }
                withAnimation(Theme.Motion.resolve(Theme.Motion.stagger(index), reduceMotion: reduceMotion)) { shown = true }
            }
        if reduceMotion {
            base
        } else {
            base.scrollTransition(.animated) { view, phase in
                view.scaleEffect(phase.isIdentity ? 1 : 0.95).opacity(phase.isIdentity ? 1 : 0.7)
            }
        }
    }
}

extension View {
    func passportCardMotion(index: Int, intro: Bool) -> some View { modifier(PassportCardMotion(index: index, intro: intro)) }
}

// MARK: - Count-up number inside a hero

/// Label, big number that counts up from zero (first time only), and an optional caption.
struct PassportHeroStat: View {
    var label: String
    var value: String
    var target: Double
    var format: (Double) -> String
    var caption: String?
    var style: Theme.Hero
    @State private var shown: Bool
    @ScaledMetric(relativeTo: .title) private var size: CGFloat = 32
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(label: String, value: String, target: Double, caption: String? = nil, style: Theme.Hero, animates: Bool, format: @escaping (Double) -> String) {
        self.label = label
        self.value = value
        self.target = target
        self.caption = caption
        self.style = style
        self.format = format
        _shown = State(initialValue: !animates)
    }

    var body: some View {
        let shownValue = shown ? target : 0
        VStack(alignment: .leading, spacing: 2) {
            HeroLabel(text: label, style: style)
            CountingText(value: shownValue, format: format)
                .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
                .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.9), value: shownValue)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(style.secondaryInk).lineLimit(2).minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear { shown = true }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(caption.map { "\(value), \($0)" } ?? value)
    }
}

// MARK: - Hero 1: Logbook

struct LogbookHero: View {
    var stats: PassportStats
    var year: Int?
    var miles: Bool
    var intro: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    /// "1d 5h", or "5h 12m" under a day.
    static func flightTime(hours: Double) -> String {
        let totalMinutes = Int((hours * 60).rounded())
        let d = totalMinutes / 1440
        let h = (totalMinutes % 1440) / 60
        let m = totalMinutes % 60
        if d > 0 { return String(localized: "\(d)d \(h)h", comment: "Flight time: days and hours, e.g. 1d 5h") }
        return String(localized: "\(h)h \(m)m", comment: "Flight time: hours and minutes, e.g. 5h 12m")
    }

    var body: some View {
        let style = Theme.Hero.logbook
        let columns = typeSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 16), GridItem(.flexible())]
        let longHaul = stats.longHaulCount
        let title = year.map { String(localized: "\(String($0)) logbook") } ?? String(localized: "All-time logbook")
        HeroCard(style: style, shareTitle: String(localized: "Logbook")) {
            Text(title).textCase(.uppercase)
                .font(.system(.title3, design: .default).weight(.light)).kerning(3)
                .lineLimit(2).minimumScaleFactor(0.7)
                .accessibilityAddTraits(.isHeader)
                .padding(.trailing, 48)
            HStack(spacing: 6) {
                Image(systemName: "book.closed.fill").font(.caption)
                Text("CONTRAIL · FLIGHT LOG").font(.caption.weight(.medium)).kerning(1.2)
            }
            .foregroundStyle(style.secondaryInk)
            .padding(.top, 6)
            .accessibilityHidden(true)

            LazyVGrid(columns: columns, alignment: .leading, spacing: 20) {
                PassportHeroStat(label: String(localized: "Flights"), value: "\(stats.flights.count)", target: Double(stats.flights.count),
                                 caption: longHaul > 0 ? String(localized: "\(longHaul) long haul") : nil, style: style, animates: intro) { "\(Int($0.rounded()))" }
                PassportHeroStat(label: String(localized: "Distance"), value: Fmt.distance(stats.totalKm, miles: miles), target: stats.totalKm,
                                 caption: String(localized: "\(Fmt.number(stats.earthLaps, digits: 1))× around the world"), style: style, animates: intro) { Fmt.distance($0, miles: miles) }
                PassportHeroStat(label: String(localized: "Flight time"), value: Self.flightTime(hours: stats.airborneHours), target: stats.airborneHours, style: style, animates: intro) { Self.flightTime(hours: $0) }
                PassportHeroStat(label: String(localized: "Airports"), value: "\(stats.airports.count)", target: Double(stats.airports.count), style: style, animates: intro) { "\(Int($0.rounded()))" }
                PassportHeroStat(label: String(localized: "Countries"), value: "\(stats.countries.count)", target: Double(stats.countries.count), style: style, animates: intro) { "\(Int($0.rounded()))" }
                PassportHeroStat(label: String(localized: "Airlines"), value: "\(stats.airlines.count)", target: Double(stats.airlines.count), style: style, animates: intro) { "\(Int($0.rounded()))" }
            }
            .padding(.vertical, 22)

            NavigationLink {
                AllFlightStatsView(stats: stats, year: year, miles: miles)
            } label: {
                HeroLinkLabel(title: String(localized: "All flight stats"), style: style)
            }
            .buttonStyle(.plain)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Hero 2: Delays

struct DelaysHero: View {
    var stats: PassportStats
    var scopeFlights: [Flight]
    var intro: Bool
    @State private var shown: Bool
    @ScaledMetric(relativeTo: .largeTitle) private var bigSize: CGFloat = 72
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(stats: PassportStats, scopeFlights: [Flight], intro: Bool) {
        self.stats = stats
        self.scopeFlights = scopeFlights
        self.intro = intro
        _shown = State(initialValue: !intro)
    }

    var body: some View {
        let style = Theme.Hero.delays
        let d = stats.delaySummary
        let target = Double(d.totalLostMinutes)
        let shownValue = shown ? target : 0
        HeroCard(style: style, shareTitle: String(localized: "Delays")) {
            HeroLabel(text: String(localized: "Delays"), style: style)
                .accessibilityAddTraits(.isHeader)
            CountingText(value: shownValue) { Fmt.number($0) }
                .font(.system(size: bigSize, weight: .heavy, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.5)
                .animation(reduceMotion ? nil : Animation.easeOut(duration: 1.0), value: shownValue)
                .padding(.top, 8)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Minutes lost to delays")
                .accessibilityValue(Fmt.number(target))
            Text("minutes lost to delays").font(.title3.weight(.medium))
            Text(d.delayed.isEmpty
                 ? String(localized: "Every flight on time so far")
                 : String(localized: "Delayed flights averaged \(d.averageLateMinutes) min late"))
                .font(.subheadline).foregroundStyle(style.secondaryInk)
                .padding(.top, 4)
                .padding(.bottom, 20)
            NavigationLink {
                DelayStatsView(stats: stats, scopeFlights: scopeFlights)
            } label: {
                HeroLinkLabel(title: String(localized: "All delay stats"), style: style)
            }
            .buttonStyle(.plain)
        }
        .onAppear { shown = true }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Hero 3: Aircraft

struct AircraftHero: View {
    var stats: PassportStats
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let style = Theme.Hero.sky
        let top = stats.aircraftReport.types.first
        HeroCard(style: style, shareTitle: String(localized: "Aircraft")) {
            Text("Most flown aircraft").font(.headline).foregroundStyle(style.secondaryInk)
                .accessibilityAddTraits(.isHeader)
                .padding(.trailing, 48)
            if let top {
                Text(top.name)
                    .scaledRoundedFont(48, weight: .heavy)
                    .lineLimit(2).minimumScaleFactor(0.5)
                    .padding(.top, 4)
                Text(Fmt.flights(top.flights)).font(.title3.weight(.medium)).foregroundStyle(style.secondaryInk)
            } else {
                Text("No aircraft yet").scaledRoundedFont(34, weight: .heavy).padding(.top, 4)
                Text("Types appear as your flights fill them in.").font(.subheadline).foregroundStyle(style.secondaryInk)
            }
            if !typeSize.isAccessibilitySize {
                AirlinerIllustration()
                    .frame(width: 340)
                    .offset(x: 70)
                    // minWidth 0 keeps the wide drawing from widening the card (and with it the whole Passport column).
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .trailing)
                    .padding(.top, 8).padding(.bottom, 10)
            }
            NavigationLink {
                AircraftStatsView(stats: stats)
            } label: {
                HeroLinkLabel(title: String(localized: "All aircraft stats"), style: style)
            }
            .buttonStyle(.plain)
            .padding(.top, typeSize.isAccessibilitySize ? 16 : 0)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Hero 4: Top route and airports

struct RoutesHero: View {
    var stats: PassportStats

    var body: some View {
        let style = Theme.Hero.routes
        let route = stats.routes.first
        let airport = stats.airports.first
        let flags = stats.countries.compactMap { CountryFlag.emoji(for: $0) }
        HeroCard(style: style, shareTitle: String(localized: "Routes and airports")) {
            HeroLabel(text: String(localized: "Most flown route"), style: style)
                .accessibilityAddTraits(.isHeader)
                .padding(.trailing, 48)
            if let route {
                let parts = route.name.components(separatedBy: "–")
                let shown = parts.count == 2 ? "\(parts[0]) ⇄ \(parts[1])" : route.name
                let spokenRoute = parts.count == 2 ? parts[0] + " – " + parts[1] : route.name
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(shown).scaledRoundedFont(34, weight: .heavy).lineLimit(1).minimumScaleFactor(0.5)
                    Text("· \(route.count)×").font(.title3.weight(.medium)).foregroundStyle(style.secondaryInk)
                }
                .padding(.top, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Most flown route, \(spokenRoute), \(Fmt.flights(route.count))"))
            } else {
                Text("No routes yet").scaledRoundedFont(28, weight: .heavy, relativeTo: .title).padding(.top, 4)
            }

            Divider().overlay(Color.white.opacity(0.18)).padding(.vertical, 18)

            HeroLabel(text: String(localized: "Top airport"), style: style)
            if let airport {
                let ref = stats.airport(code: airport.name)
                HStack(spacing: 12) {
                    FlagCoin(country: ref?.country ?? "", size: 44)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(airport.name).scaledRoundedFont(30, weight: .heavy)
                        Text(airport.detail.isEmpty ? (ref?.name ?? "") : airport.detail).font(.subheadline).foregroundStyle(style.secondaryInk).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(Fmt.flights(airport.count)).font(.subheadline.weight(.medium)).foregroundStyle(style.secondaryInk)
                }
                .padding(.top, 6)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Top airport, \(airport.name), \(Fmt.flights(airport.count))"))
            } else {
                Text("No airports yet").font(.title3.weight(.semibold)).padding(.top, 4)
            }

            Divider().overlay(Color.white.opacity(0.18)).padding(.vertical, 18)

            HStack(alignment: .firstTextBaseline) {
                HeroLabel(text: String(localized: "Countries"), style: style)
                Spacer()
                Text("\(stats.countries.count)").monospacedDigit().scaledRoundedFont(30, weight: .heavy)
            }
            .accessibilityElement(children: .combine)
            if !flags.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(flags.prefix(8).enumerated()), id: \.offset) { _, e in
                        Text(e).font(.title2)
                    }
                    if flags.count > 8 {
                        Text("+\(flags.count - 8)").font(.subheadline.weight(.semibold)).foregroundStyle(style.secondaryInk)
                    }
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Original airliner illustration

/// Side-profile twin-engine airliner, nose to the right. Drawn from simple curves in a box 1.0 wide and 0.36 tall.
struct AirlinerIllustration: View {
    var body: some View {
        ZStack {
            AirlinerTailplane().fill(LinearGradient(colors: [Color(hex: 0xD3D9E6), Color(hex: 0xB9C1D3)], startPoint: .top, endPoint: .bottom))
            AirlinerFin().fill(LinearGradient(colors: [Color.white, Color(hex: 0xDDE3EE)], startPoint: .top, endPoint: .bottom))
            AirlinerFin().stroke(Color.black.opacity(0.06), lineWidth: 0.6)
            AirlinerWing().fill(LinearGradient(colors: [Color(hex: 0xE3E8F1), Color(hex: 0xAEB8CC)], startPoint: .top, endPoint: .bottom))
            AirlinerEngine().fill(LinearGradient(colors: [Color(hex: 0xF4F6FA), Color(hex: 0xB4BDD0)], startPoint: .top, endPoint: .bottom))
            AirlinerFuselage().fill(LinearGradient(colors: [Color.white, Color(hex: 0xF1EEF6), Color(hex: 0xD6DBE8)], startPoint: .top, endPoint: .bottom))
            AirlinerFuselage().stroke(Color.black.opacity(0.07), lineWidth: 0.8)
            AirlinerStripe().fill(Color(hex: 0xC2187A).opacity(0.55))
            AirlinerWindows().fill(Color(hex: 0x39455C).opacity(0.85))
            AirlinerCockpit().fill(Color(hex: 0x2A3448).opacity(0.9))
        }
        .aspectRatio(1 / 0.36, contentMode: .fit)
        .shadow(color: Color.black.opacity(0.18), radius: 14, x: 0, y: 12)
        .accessibilityHidden(true)
    }
}

/// Scale helper: points are in units of the shape's width.
private func airlinerPoint(_ r: CGRect, _ x: CGFloat, _ y: CGFloat) -> CGPoint {
    CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.width)
}

private struct AirlinerFuselage: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.12, 0.12))
        path.addLine(to: p(0.80, 0.12))
        path.addQuadCurve(to: p(0.985, 0.19), control: p(0.95, 0.12))      // nose, top
        path.addQuadCurve(to: p(0.84, 0.225), control: p(0.975, 0.225))   // nose, chin
        path.addLine(to: p(0.22, 0.225))
        path.addQuadCurve(to: p(0.03, 0.135), control: p(0.08, 0.225))    // tail cone upsweep
        path.addQuadCurve(to: p(0.12, 0.12), control: p(0.05, 0.12))
        path.closeSubpath()
        return path
    }
}

private struct AirlinerFin: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.13, 0.125))
        path.addLine(to: p(0.045, 0.015))
        path.addQuadCurve(to: p(0.115, 0.015), control: p(0.08, 0.005))
        path.addLine(to: p(0.27, 0.125))
        path.closeSubpath()
        return path
    }
}

private struct AirlinerTailplane: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.10, 0.17))
        path.addLine(to: p(0.02, 0.215))
        path.addLine(to: p(0.075, 0.225))
        path.addLine(to: p(0.27, 0.185))
        path.closeSubpath()
        return path
    }
}

private struct AirlinerWing: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.50, 0.19))
        path.addLine(to: p(0.66, 0.19))
        path.addLine(to: p(0.47, 0.325))
        path.addQuadCurve(to: p(0.405, 0.325), control: p(0.435, 0.335))
        path.closeSubpath()
        return path
    }
}

private struct AirlinerEngine: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        // Pylon
        path.addRect(CGRect(x: p(0.545, 0.215).x, y: p(0.545, 0.215).y, width: 0.03 * r.width, height: 0.035 * r.width))
        // Nacelle
        path.addRoundedRect(in: CGRect(x: p(0.50, 0.25).x, y: p(0.50, 0.25).y, width: 0.135 * r.width, height: 0.062 * r.width),
                            cornerSize: CGSize(width: 0.03 * r.width, height: 0.03 * r.width), style: .continuous)
        return path
    }
}

private struct AirlinerStripe: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.20, 0.188))
        path.addLine(to: p(0.90, 0.188))
        path.addLine(to: p(0.90, 0.196))
        path.addLine(to: p(0.20, 0.196))
        path.closeSubpath()
        return path
    }
}

private struct AirlinerWindows: Shape {
    func path(in r: CGRect) -> Path {
        var path = Path()
        let radius = 0.0065 * r.width
        var x: CGFloat = 0.20
        while x < 0.78 {
            let c = airlinerPoint(r, x, 0.153)
            path.addEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))
            x += 0.026
        }
        return path
    }
}

private struct AirlinerCockpit: Shape {
    func path(in r: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { airlinerPoint(r, x, y) }
        var path = Path()
        path.move(to: p(0.875, 0.135))
        path.addLine(to: p(0.925, 0.135))
        path.addQuadCurve(to: p(0.955, 0.158), control: p(0.945, 0.138))
        path.addLine(to: p(0.885, 0.158))
        path.closeSubpath()
        return path
    }
}

// MARK: - Past flights

/// Pushes a flight's detail. In the map shell the shell registers the UUID destination; elsewhere the link carries its own.
struct PassportFlightLink<Label: View>: View {
    var id: UUID
    @ViewBuilder var label: Label
    @Environment(\.shell) private var shell

    var body: some View {
        if shell.isShell {
            NavigationLink(value: id) { label }.buttonStyle(.plain)
        } else {
            NavigationLink { FlightDetailView(flightID: id) } label: { label }.buttonStyle(.plain)
        }
    }
}

/// One past flight. Comfortable: airline badge, number and codes, date, "Sharjah to Bahrain". Compact: one line.
struct PassportFlightRow: View {
    var flight: Flight
    var compact: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    private static func name(_ a: AirportRef) -> String { a.city.isEmpty ? a.code : a.city }

    private var dateText: String { Fmt.dayYear(flight.departure.scheduled, tz: flight.departure.airport.timeZone) }
    private var codes: String { "\(flight.departure.airport.code) → \(flight.arrival.airport.code)" }
    private var spoken: String {
        "\(flight.number), \(Self.name(flight.departure.airport)) to \(Self.name(flight.arrival.airport)), \(dateText)"
    }

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 10) {
                    Text(codes).font(.subheadline.weight(.semibold).monospaced()).lineLimit(1).minimumScaleFactor(0.7)
                    Text(flight.number).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 6)
                    Text(dateText).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.vertical, 10)
            } else if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    AirlineBadge(iata: flight.airlineIATA, name: flight.airlineName, size: 36)
                    title
                    Text("\(flight.number)  \(codes)").font(.caption).foregroundStyle(Theme.muted)
                    Text(dateText).font(.caption).foregroundStyle(Theme.muted)
                }
                .padding(.vertical, 10)
            } else {
                HStack(alignment: .center, spacing: 12) {
                    AirlineBadge(iata: flight.airlineIATA, name: flight.airlineName, size: 36)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(flight.number)  \(codes)").font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
                            Spacer(minLength: 6)
                            Text(dateText).font(.caption).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        title
                    }
                }
                .padding(.vertical, 10)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityAddTraits(.isLink)
    }

    private var title: some View {
        (Text(verbatim: Self.name(flight.departure.airport)).fontWeight(.semibold)
         + Text(verbatim: " \(String(localized: "to")) ").fontWeight(.regular)
         + Text(verbatim: Self.name(flight.arrival.airport)).fontWeight(.semibold))
            .font(.body)
            .lineLimit(2)
    }
}

enum PassportSortKey: String, CaseIterable, Identifiable {
    case date, from, to, airline, aircraft
    var id: String { rawValue }
    var label: String {
        switch self {
        case .date: return String(localized: "Date")
        case .from: return String(localized: "From")
        case .to: return String(localized: "To")
        case .airline: return String(localized: "Airline")
        case .aircraft: return String(localized: "Aircraft")
        }
    }

    func text(_ f: Flight) -> String {
        switch self {
        case .date: return ""
        case .from: return (f.departure.airport.city.isEmpty ? f.departure.airport.code : f.departure.airport.city).lowercased()
        case .to: return (f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city).lowercased()
        case .airline: return (f.airlineName.isEmpty ? f.airlineIATA : f.airlineName).lowercased()
        case .aircraft: return (f.aircraft?.model ?? "").lowercased()
        }
    }
}

struct PastFlightsSection: View {
    var flights: [Flight]
    @AppStorage("passport.pastFlights.compact") private var compact = false
    @State private var sort: PassportSortKey = .date
    @State private var ascending = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct YearGroup: Identifiable {
        var id: String
        var title: String?
        var flights: [Flight]
    }

    private func sorted() -> [Flight] {
        flights.sorted { a, b in
            if sort == .date {
                return ascending ? a.departure.scheduled < b.departure.scheduled : a.departure.scheduled > b.departure.scheduled
            }
            let x = sort.text(a), y = sort.text(b)
            if x != y {
                // Flights with no value (for example no aircraft) always sink to the bottom.
                if x.isEmpty { return false }
                if y.isEmpty { return true }
                return ascending ? x < y : x > y
            }
            return a.departure.scheduled > b.departure.scheduled
        }
    }

    private func groups() -> [YearGroup] {
        let list = sorted()
        guard sort == .date else { return [YearGroup(id: "all", title: nil, flights: list)] }
        var out: [YearGroup] = []
        for f in list {
            let y = String(Calendar.current.component(.year, from: f.departure.scheduled))
            if let last = out.last, last.id == y { out[out.count - 1].flights.append(f) }
            else { out.append(YearGroup(id: y, title: y, flights: [f])) }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Past Flights").font(.title2.weight(.bold)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                densityToggle
            }
            if flights.isEmpty {
                Text("Completed flights show up here.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                sortChips
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: []) {
                    ForEach(groups()) { g in
                        if let title = g.title {
                            HStack {
                                Text(title).font(.footnote.weight(.semibold))
                                Spacer()
                                Text(Fmt.flights(g.flights.count)).textCase(.uppercase).font(.caption.weight(.medium))
                            }
                            .foregroundStyle(Theme.muted)
                            .padding(.top, 16).padding(.bottom, 4)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(title), \(Fmt.flights(g.flights.count))")
                            .accessibilityAddTraits(.isHeader)
                        }
                        ForEach(g.flights) { f in
                            PassportFlightLink(id: f.id) { PassportFlightRow(flight: f, compact: compact) }
                            Divider().overlay(Theme.hairline)
                        }
                    }
                }
            }
        }
    }

    private var densityToggle: some View {
        HStack(spacing: 2) {
            densityButton(symbol: "equal", isCompact: false, label: String(localized: "Comfortable rows"))
            densityButton(symbol: "line.3.horizontal", isCompact: true, label: String(localized: "Compact rows"))
        }
        .padding(3)
        .contrailGlass(in: Capsule())
    }

    private func densityButton(symbol: String, isCompact: Bool, label: String) -> some View {
        Button {
            withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { compact = isCompact }
        } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)   // 44 pt minimum tap target
                .foregroundStyle(compact == isCompact ? Theme.sheet : Color.primary)
                .background { if compact == isCompact { Capsule().fill(Theme.ink) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(compact == isCompact ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: compact)
    }

    private var sortChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PassportSortKey.allCases) { key in
                    let selected = sort == key
                    Button {
                        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                            if selected { ascending.toggle() } else { sort = key; ascending = key != .date }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(key.label).font(.subheadline.weight(.semibold))
                            if selected { Image(systemName: ascending ? "arrow.up" : "arrow.down").font(.caption.weight(.bold)) }
                        }
                        .padding(.horizontal, 14).frame(minHeight: 44)
                        .foregroundStyle(selected ? Theme.sheet : Color.primary)
                        .background(selected ? Theme.ink : Theme.card, in: Capsule())
                        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: selected ? 0 : 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(String(localized: "Sort by \(key.label)"))
                    .accessibilityValue(selected ? (ascending ? String(localized: "Ascending") : String(localized: "Descending")) : "")
                    .accessibilityHint(selected ? String(localized: "Tap again to reverse the order") : "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .sensoryFeedback(.selection, trigger: sort)
    }
}
