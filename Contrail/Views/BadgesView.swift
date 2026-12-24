import SwiftUI

// MARK: - Names, symbols and colours

extension BadgeFamily {
    var name: String {
        switch self {
        case .airports: return String(localized: "Gate Hopper")
        case .countries: return String(localized: "Border Crosser")
        case .continents: return String(localized: "Continental Drift")
        case .airlines: return String(localized: "Airline Sampler")
        case .distance: return String(localized: "Long Way Round")
        case .flights: return String(localized: "Wheels Up")
        case .longest: return String(localized: "Long Hauler")
        case .redEye: return String(localized: "Night Owl")
        case .dawn: return String(localized: "Dawn Patrol")
        case .dateLine: return String(localized: "Time Traveller")
        case .equator: return String(localized: "Line Crosser")
        case .polar: return String(localized: "Polar Route")
        case .roundTrip: return String(localized: "There and Back")
        case .onTime: return String(localized: "Clockwork")
        case .early: return String(localized: "Ahead of Schedule")
        case .longDelay: return String(localized: "Worth the Wait")
        case .layover: return String(localized: "Terminal Tourist")
        }
    }

    /// What earns it, shown on locked badges too.
    var howToEarn: String {
        switch self {
        case .airports: return String(localized: "Fly from or to different airports.")
        case .countries: return String(localized: "Take off or land in different countries.")
        case .continents: return String(localized: "Fly to airports on different continents.")
        case .airlines: return String(localized: "Fly with different airlines.")
        case .distance: return String(localized: "Add up the distance of every flight you take.")
        case .flights: return String(localized: "Take flights. Every landing counts.")
        case .longest: return String(localized: "Fly farther in a single flight.")
        case .redEye: return String(localized: "Take an overnight flight: leave between 9 pm and 3 am local time and stay in the air for more than 4 hours.")
        case .dawn: return String(localized: "Leave between 4 and 7 am local time.")
        case .dateLine: return String(localized: "Cross the international date line, at 180° longitude.")
        case .equator: return String(localized: "Fly from one side of the equator to the other.")
        case .polar: return String(localized: "Fly inside the Arctic or Antarctic Circle.")
        case .roundTrip: return String(localized: "Fly the same route in both directions.")
        case .onTime: return String(localized: "Land on time (15 minutes late at most) flight after flight. Your best run is kept, so a late flight never takes a badge away.")
        case .early: return String(localized: "Reach the gate 10 minutes or more ahead of schedule.")
        case .longDelay: return String(localized: "Arrive 3 hours or more behind schedule. You made it anyway.")
        case .layover: return String(localized: "Wait 2 hours or more between two flights at the same airport.")
        }
    }

    var symbol: String {
        switch self {
        case .airports: return "building.columns.fill"
        case .countries: return "flag.fill"
        case .continents: return "globe.europe.africa.fill"
        case .airlines: return "ticket.fill"
        case .distance: return "globe.americas.fill"
        case .flights: return "airplane"
        case .longest: return "ruler.fill"
        case .redEye: return "moon.zzz.fill"
        case .dawn: return "sunrise.fill"
        case .dateLine: return "calendar"
        case .equator: return "sun.max.fill"
        case .polar: return "snowflake"
        case .roundTrip: return "arrow.left.arrow.right"
        case .onTime: return "clock.fill"
        case .early: return "hare.fill"
        case .longDelay: return "tortoise.fill"
        case .layover: return "cup.and.saucer.fill"
        }
    }

    /// The Moon levels of the distance badge wear the Moon.
    func symbol(level: Int) -> String {
        self == .distance && level >= 4 ? "moon.stars.fill" : symbol
    }

    /// Medallion gradient, from the Night Sector hero palette.
    var style: Theme.Hero {
        switch self {
        case .airports, .onTime, .early: return .airports
        case .countries, .continents, .longest: return .routes
        case .distance, .dateLine, .polar: return .logbook
        case .flights, .airlines, .redEye, .roundTrip: return .aircraft
        case .dawn, .equator, .longDelay, .layover: return .delays
        }
    }

    /// Ring, pip and check colour on ordinary (light or dark) backgrounds.
    var accent: Color {
        switch style {
        case .airports: return Theme.ok
        case .delays: return Theme.warn
        case .aircraft, .sky: return Theme.route
        case .logbook, .routes: return Theme.sky
        }
    }
}

extension BadgeSection {
    var title: String {
        switch self {
        case .places: return String(localized: "Places")
        case .distance: return String(localized: "Distance")
        case .journeys: return String(localized: "Journeys")
        case .timekeeping: return String(localized: "Timekeeping")
        case .fun: return String(localized: "Just for fun")
        }
    }
}

extension BadgeTier {
    /// What this level asks for: "25 airports", "Once around the Earth".
    func caption(miles: Bool) -> String {
        let n = Int(threshold.rounded())
        switch family {
        case .airports: return String(localized: "\(n) airports")
        case .countries: return String(localized: "\(n) countries")
        case .continents: return String(localized: "\(n) continents")
        case .airlines: return String(localized: "\(n) airlines")
        case .distance:
            switch level {
            case 2: return String(localized: "Once around the Earth")
            case 4: return String(localized: "All the way to the Moon")
            case 5: return String(localized: "To the Moon and back")
            default: return String(localized: "\(Fmt.distance(threshold, miles: miles)) flown")
            }
        case .flights: return n == 1 ? String(localized: "Your first flight") : String(localized: "\(n) flights")
        case .longest: return String(localized: "\(Fmt.distance(threshold, miles: miles)) in one flight")
        case .redEye: return n == 1 ? String(localized: "Your first red-eye") : String(localized: "\(n) red-eyes")
        case .dawn: return n == 1 ? String(localized: "Your first dawn departure") : String(localized: "\(n) dawn departures")
        case .dateLine, .equator: return n == 1 ? String(localized: "Crossed once") : String(localized: "Crossed \(n) times")
        case .polar: return String(localized: "Inside a polar circle")
        case .roundTrip: return n == 1 ? String(localized: "One route both ways") : String(localized: "\(n) routes both ways")
        case .onTime: return String(localized: "\(n) on time in a row")
        case .early: return n == 1 ? String(localized: "Arrived early once") : String(localized: "Arrived early \(n) times")
        case .longDelay: return String(localized: "Made it through a 3-hour delay")
        case .layover: return n == 1 ? String(localized: "One long layover") : String(localized: "\(n) long layovers")
        }
    }
}

extension BadgeProgress {
    func amount(_ v: Double, miles: Bool) -> String {
        switch family {
        case .distance, .longest: return Fmt.distance(v, miles: miles)
        default: return Fmt.number(v.rounded(.down))
        }
    }

    /// "12 of 25", or "All levels earned".
    func statusLine(miles: Bool) -> String {
        guard let next = nextTier else { return String(localized: "All levels earned") }
        return String(localized: "\(amount(value, miles: miles)) of \(amount(next.threshold, miles: miles))")
    }

    /// What VoiceOver reads after the badge's name.
    func spokenStatus(miles: Bool) -> String {
        let level = isUnlocked ? String(localized: "Level \(earned.count) of \(family.thresholds.count)") : String(localized: "Not earned yet")
        return [level, statusLine(miles: miles)].joined(separator: ", ")
    }
}

// MARK: - Medallion

/// A badge drawn like an instrument dial: a gradient face with bezel ticks and the badge's symbol, and an optional
/// ring outside it that fills toward the next level. Locked badges are a dashed outline with a muted symbol.
struct BadgeMedallion: View {
    var family: BadgeFamily
    var level: Int
    /// 0 to 1 toward the next level; nil hides the ring.
    var progress: Double? = nil
    var size: CGFloat = 72

    var body: some View {
        let ring = max(3, size * 0.055)
        ZStack {
            if let progress {
                Circle().stroke(Theme.line, lineWidth: ring)
                Circle()
                    .trim(from: 0, to: CGFloat(min(1, max(0, progress))))
                    .stroke(level > 0 ? family.accent : Theme.muted, style: StrokeStyle(lineWidth: ring, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            face.padding(progress == nil ? 0 : ring * 1.8)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var face: some View {
        let style = family.style
        if level > 0 {
            ZStack {
                Circle().fill(LinearGradient(colors: style.colors, startPoint: .bottomLeading, endPoint: .topTrailing))
                Circle().fill(RadialGradient(colors: [style.glow.opacity(0.45), .clear], center: .topTrailing, startRadius: 0, endRadius: size * 0.7))
                BadgeDialTicks(count: 36)
                    .stroke(style.glow.opacity(0.6), lineWidth: max(0.8, size * 0.012))
                    .padding(size * 0.06)
                Circle()
                    .strokeBorder(Color.white.opacity(0.22), lineWidth: max(1, size * 0.014))
                    .padding(size * 0.17)
                Image(systemName: family.symbol(level: level))
                    .font(.system(size: size * 0.3, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .shadow(color: style.glow.opacity(0.7), radius: size * 0.05)
            }
        } else {
            ZStack {
                Circle().fill(Theme.card)
                Circle().strokeBorder(Theme.muted.opacity(0.6), style: StrokeStyle(lineWidth: max(1, size * 0.02), dash: [size * 0.05, size * 0.045]))
                Image(systemName: family.symbol(level: 1))
                    .font(.system(size: size * 0.28, weight: .medium))
                    .foregroundStyle(Theme.muted)
            }
        }
    }
}

/// Bezel ticks around a dial, every third one longer.
struct BadgeDialTicks: Shape {
    var count: Int

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let r = min(rect.width, rect.height) / 2
        for i in 0..<max(count, 1) {
            let a = Double(i) / Double(max(count, 1)) * 2 * .pi
            let inner = r * (i % 3 == 0 ? 0.86 : 0.93)
            p.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * inner, y: c.y + CGFloat(sin(a)) * inner))
            p.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * r, y: c.y + CGFloat(sin(a)) * r))
        }
        return p
    }
}

/// One small bar per level, filled for each level earned.
struct BadgeLevelPips: View {
    var total: Int
    var earned: Int
    var color: Color

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<total, id: \.self) { i in
                Capsule().fill(i < earned ? color : Theme.line).frame(width: 10, height: 4)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Grid

struct BadgeCell: View {
    var badge: BadgeProgress
    var miles: Bool

    var body: some View {
        VStack(spacing: 8) {
            BadgeMedallion(family: badge.family, level: badge.level, progress: badge.progress, size: 76)
            Text(badge.family.name)
                .font(.footnote.weight(.semibold))
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            BadgeLevelPips(total: badge.family.thresholds.count, earned: badge.level, color: badge.family.accent)
            Text(badge.statusLine(miles: miles))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.vertical, 12)
        .padding(.horizontal, 6)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(badge.family.name)
        .accessibilityValue(badge.spokenStatus(miles: miles))
        .accessibilityHint(Text("Shows how to earn it"))
        .accessibilityAddTraits(.isButton)
    }
}

/// Every badge, grouped, with a ring toward the next level. Earned only from your own flights that have landed.
struct BadgesView: View {
    @EnvironmentObject var model: AppModel
    @State private var selected: BadgeFamily?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let board = Achievements.evaluate(model.flights)
        let miles = model.settings.usesMiles
        let columns = [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 170 : 104), spacing: 12, alignment: .top)]
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hero(board)
                ForEach(BadgeSection.allCases) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(section.title)
                            .font(.title3.weight(.bold))
                            .accessibilityAddTraits(.isHeader)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(section.families) { family in
                                Button { selected = family } label: {
                                    BadgeCell(badge: board.progress(family), miles: miles)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
                Text("Badges come only from your own flights once they land. Friends' flights never count, and past flights you import earn them too.")
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle("Badges")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .sheet(item: $selected) { family in
            BadgeDetailSheet(family: family)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: selected) { _, new in new != nil }
    }

    private func hero(_ board: BadgeBoard) -> some View {
        let style = Theme.Hero.aircraft
        let share = board.totalCount == 0 ? 0 : Double(board.earnedCount) / Double(board.totalCount)
        return HeroCard(style: style, shareTitle: nil) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Your badges")
                    .font(.caption.weight(.heavy))
                    .kerning(1.6)
                    .textCase(.uppercase)
                    .foregroundStyle(style.glow)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(board.earnedCount, format: .number)
                        .monospacedDigit()
                        .scaledRoundedFont(48, weight: .heavy)
                    Text("of \(board.totalCount) levels earned")
                        .font(.headline)
                        .foregroundStyle(style.secondaryInk)
                }
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.16))
                        Capsule().fill(style.glow).frame(width: max(6, g.size.width * share))
                    }
                }
                .frame(height: 6)
                .accessibilityHidden(true)
                let latest = board.latest(5)
                if !latest.isEmpty {
                    HStack(spacing: -10) {
                        ForEach(latest) { e in
                            BadgeMedallion(family: e.tier.family, level: e.tier.level, size: 40)
                                .overlay(Circle().stroke(Color.white.opacity(0.25), lineWidth: 1.5))
                        }
                    }
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The Passport's way in: the newest badges and how many levels are earned.
struct BadgesEntryCard: View {
    var flights: [Flight]

    var body: some View {
        let board = Achievements.evaluate(flights)
        let latest = board.latest(3)
        HStack(spacing: 14) {
            HStack(spacing: -14) {
                if latest.isEmpty {
                    BadgeMedallion(family: .flights, level: 0, size: 44)
                } else {
                    ForEach(latest) { e in
                        BadgeMedallion(family: e.tier.family, level: e.tier.level, size: 44)
                            .overlay(Circle().stroke(Theme.card, lineWidth: 2))
                    }
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("Badges").font(.headline)
                Text("\(board.earnedCount) of \(board.totalCount) earned")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Badges"))
        .accessibilityValue(Text("\(board.earnedCount) of \(board.totalCount) earned"))
        .accessibilityAddTraits(.isLink)
    }
}

// MARK: - Detail

struct BadgeDetailSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    var family: BadgeFamily

    var body: some View {
        let badge = Achievements.evaluate(model.flights).progress(family)
        let miles = model.settings.usesMiles
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    BadgeMedallion(family: family, level: badge.level, progress: badge.progress, size: 150)
                        .padding(.top, 8)
                    Text(family.name)
                        .font(.system(.title2, design: .rounded).weight(.bold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text(family.howToEarn)
                        .font(.subheadline)
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(badge.statusLine(miles: miles))
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(badge.isUnlocked ? family.accent : Theme.muted)
                    Card(title: String(localized: "Levels"), systemImage: "list.number") {
                        ForEach(family.tiers) { tier in
                            levelRow(tier, earned: badge.earned.first { $0.tier == tier }, miles: miles)
                        }
                    }
                }
                .padding(20)
                .readableWidth()
            }
            .background(Theme.ground)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }

    private func levelRow(_ tier: BadgeTier, earned: EarnedTier?, miles: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: earned != nil ? "checkmark.seal.fill" : "seal")
                .font(.title3)
                .foregroundStyle(earned != nil ? family.accent : Theme.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(tier.caption(miles: miles)).font(.subheadline.weight(.semibold))
                Text(earned.map(earnedLine) ?? String(localized: "Not earned yet"))
                    .font(.caption)
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .accessibilityElement(children: .combine)
    }

    private func earnedLine(_ e: EarnedTier) -> String {
        let day = Fmt.dayYear(e.date)
        guard let f = model.flight(e.flightID) else { return String(localized: "Earned \(day)") }
        return String(localized: "Earned \(day) on \(f.departure.airport.code) → \(f.arrival.airport.code)")
    }
}

// MARK: - Unlock moment

/// The pop-up when a landed flight earns a badge: the medallion springs in, a short burst of confetti and contrail
/// streaks, and a success haptic. Under Reduce Motion it simply fades in, with no particles.
struct BadgeUnlockView: View {
    var earned: EarnedTier
    var flight: Flight?
    var miles: Bool
    var onDone: () -> Void
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let family = earned.tier.family
        let style = family.style
        let still = shown || reduceMotion
        ZStack {
            Color.black.opacity(shown ? 0.55 : 0)
                .ignoresSafeArea()
                .onTapGesture { onDone() }
                .accessibilityHidden(true)
            VStack(spacing: 12) {
                Text("Badge earned")
                    .font(.caption.weight(.heavy))
                    .kerning(1.6)
                    .textCase(.uppercase)
                    .foregroundStyle(style.glow)
                BadgeMedallion(family: family, level: earned.tier.level, size: 132)
                    .scaleEffect(still ? 1 : 0.4)
                    .rotationEffect(.degrees(still ? 0 : -30))
                    .overlay {
                        if shown && !reduceMotion {
                            ParticleBurst(colors: [style.glow, .white, family == .flights ? Color(hex: 0x4FD2FF) : Color(hex: 0xFF4FB8), Color(hex: 0xFFB547)])
                                .frame(width: 340, height: 340)
                        }
                    }
                    .padding(.vertical, 6)
                Text(family.name)
                    .font(.system(.title, design: .rounded).weight(.bold))
                    .multilineTextAlignment(.center)
                Text(earned.tier.caption(miles: miles))
                    .font(.headline)
                    .foregroundStyle(style.secondaryInk)
                    .multilineTextAlignment(.center)
                if family.thresholds.count > 1 {
                    Text("Level \(earned.tier.level) of \(family.thresholds.count)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(style.secondaryInk)
                }
                if let flight {
                    Text(verbatim: "\(flight.number) · \(flight.departure.airport.code) → \(flight.arrival.airport.code)")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(style.secondaryInk)
                }
                Button(action: onDone) {
                    Text("Nice!")
                        .font(.headline)
                        .foregroundStyle(Color(hex: 0x0B1220))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(style.glow, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
            .foregroundStyle(style.ink)
            .padding(24)
            .frame(maxWidth: 340)
            .background {
                HeroBackground(style: style)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 10)
            }
            .padding(24)
            .scaleEffect(still ? 1 : 0.92)
            .opacity(shown ? 1 : 0)
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(.isModal)
            .accessibilityAction(.escape) { onDone() }
        }
        .sensoryFeedback(.success, trigger: shown) { _, new in new }
        .onAppear {
            withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { shown = true }
            AccessibilityNotification.Announcement(String(localized: "Badge earned: \(family.name), \(earned.tier.caption(miles: miles))")).post()
        }
    }
}

/// A one-shot burst of confetti, dots and short contrail streaks drawn on a Canvas. It stops by itself after
/// `duration` (no loop), and the timeline pauses once it is over.
struct ParticleBurst: View {
    var colors: [Color]
    var duration: Double = 2.4
    @State private var start = Date()
    @State private var finished = false
    private let particles: [Particle]

    private struct Particle {
        var angle: Double
        var speed: Double
        var size: Double
        var delay: Double
        var spin: Double
        var life: Double
        var kind: Int
        var color: Int
    }

    init(colors: [Color], duration: Double = 2.4) {
        self.colors = colors.isEmpty ? [.white] : colors
        self.duration = duration
        self.particles = Self.make(count: 72, colors: max(colors.count, 1))
    }

    /// Fixed seed, so the burst looks the same every time.
    private static func make(count: Int, colors: Int) -> [Particle] {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> Double {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Double(seed >> 11) / Double(UInt64(1) << 53)
        }
        return (0..<count).map { i in
            Particle(angle: Double(i) / Double(count) * 2 * .pi + next() * 0.6,
                     speed: 0.45 + next() * 0.55,
                     size: 3 + next() * 4,
                     delay: next() * 0.25,
                     spin: (next() - 0.5) * 12,
                     life: 1.3 + next() * 0.9,
                     kind: Int(next() * 3) % 3,
                     color: Int(next() * Double(colors)) % colors)
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: finished)) { timeline in
            Canvas { ctx, size in
                let t = timeline.date.timeIntervalSince(start)
                guard t >= 0, t < duration else { return }
                let cx = Double(size.width) / 2, cy = Double(size.height) / 2
                let reach = Double(min(size.width, size.height)) / 2
                for p in particles {
                    let local = t - p.delay
                    guard local > 0, local < p.life else { continue }
                    let u = local / p.life
                    let travel = reach * p.speed * (1 - pow(1 - u, 3))
                    let x = cx + cos(p.angle) * travel
                    let y = cy + sin(p.angle) * travel + 30 * u * u
                    let alpha = u < 0.7 ? 1 : max(0, 1 - (u - 0.7) / 0.3)
                    let color = colors[p.color % colors.count].opacity(alpha)
                    switch p.kind {
                    case 0:
                        var layer = ctx
                        layer.translateBy(x: x, y: y)
                        layer.rotate(by: .radians(p.spin * local))
                        let rect = CGRect(x: -p.size, y: -p.size * 0.4, width: p.size * 2, height: p.size * 0.8)
                        layer.fill(Path(roundedRect: rect, cornerRadius: p.size * 0.3), with: .color(color))
                    case 1:
                        let rect = CGRect(x: x - p.size / 2, y: y - p.size / 2, width: p.size, height: p.size)
                        ctx.fill(Path(ellipseIn: rect), with: .color(color))
                    default:
                        let tail = 10 + 18 * (1 - u)
                        var path = Path()
                        path.move(to: CGPoint(x: x, y: y))
                        path.addLine(to: CGPoint(x: x - cos(p.angle) * tail, y: y - sin(p.angle) * tail))
                        ctx.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: max(1, p.size * 0.35), lineCap: .round))
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            finished = true
        }
    }
}

// MARK: - Celebration host

/// Watches the logbook and shows the unlock pop-up once for each badge level a landed flight earns.
/// Screenshot runs (`-contrail.shot.badges grid` or `unlock`) show the grid or a pop-up instead, and never touch the ledger.
private struct BadgeCelebrationHost: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var queue: [EarnedTier] = []
    @State private var showsGrid = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay {
                if let current = queue.first, model.selectedFlightID == nil {
                    BadgeUnlockView(earned: current, flight: model.flight(current.flightID), miles: model.settings.usesMiles) {
                        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) {
                            if !queue.isEmpty { queue.removeFirst() }
                        }
                    }
                    .id(current.id)
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .sheet(isPresented: $showsGrid) {
                NavigationStack { BadgesView() }
            }
            .onChange(of: model.flights.count) { _, _ in check() }
            .task {
                if ScreenshotScenario.isActive {
                    await screenshot()
                    return
                }
                while !Task.isCancelled {
                    await check()
                    // Flights land by the clock, not only when their data changes.
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                }
            }
    }

    @MainActor private func check() {
        guard !ScreenshotScenario.isActive else { return }
        let board = Achievements.evaluate(model.flights)
        let before = CelebrationStore.load()
        let result = Achievements.celebrations(for: board, ledger: before)
        if result.ledger != before { CelebrationStore.save(result.ledger) }
        let fresh = result.show.filter { e in !queue.contains { $0.id == e.id } }
        guard !fresh.isEmpty else { return }
        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { queue.append(contentsOf: fresh) }
    }

    @MainActor private func screenshot() async {
        guard let mode = UserDefaults.standard.string(forKey: "contrail.shot.badges") else { return }
        try? await Task.sleep(nanoseconds: 700_000_000)
        switch mode {
        case "grid":
            showsGrid = true
        case "unlock":
            // A distance level the demo logbook has really reached, with the flight that reached it, so the pop-up
            // never claims more than Passport shows (it once said "once around the Earth" beside "0.9× around the world").
            let board = Achievements.evaluate(model.flights)
            if let reached = board.progress(.distance).earned.last ?? board.earned.last {
                queue = [reached]
            } else {
                let flight = model.flights.first { $0.number == "VL 12" && !$0.isFriend } ?? model.myFlights.first
                queue = [EarnedTier(tier: BadgeTier(family: .flights, level: 1), flightID: flight?.id ?? UUID(), date: .now)]
            }
        default:
            break
        }
    }
}

extension View {
    /// Shows the badge unlock pop-up over this view when a landed flight earns a new badge level.
    func badgeCelebrations() -> some View { modifier(BadgeCelebrationHost()) }
}
