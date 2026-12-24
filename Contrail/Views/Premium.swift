import SwiftUI
import UIKit

// MARK: - Premium palette

/// The "Night Sector" palette: deep instrument-panel inks with the navigation-display accents
/// (magenta route, cyan live data, amber caution) turned into rich gradients for hero surfaces.
/// Original to Contrail; see docs/DESIGN.md.
extension Theme {
    /// Sheet surface that sits over the full-screen map.
    static let sheet = dyn(0xF5F7FA, 0x0B111B)
    /// Hairline separators on the sheet.
    static let hairline = dyn(0xDCE2EA, 0x1C2635)
    /// Premium accent for small labels and highlights.
    static let gold = dyn(0x8A6414, 0xE8C27A)
    /// Big secondary numerals (countdown gutter).
    static let ink = dyn(0x0B1220, 0xF4F6FA)

    /// Gradient families for hero cards. Each is dark enough for white text at 4.5:1 or more,
    /// except `.sky`, which is light and uses `inkOnLight` text.
    enum Hero: CaseIterable {
        case logbook, delays, aircraft, sky, routes, airports

        var colors: [Color] {
            switch self {
            case .logbook:  return [Color(hex: 0x041422), Color(hex: 0x0A3442), Color(hex: 0x0E5A66)]
            case .delays:   return [Color(hex: 0x2B0B04), Color(hex: 0x7A2A08), Color(hex: 0xB8530F)]
            case .aircraft: return [Color(hex: 0x1A0820), Color(hex: 0x4E1648), Color(hex: 0x8E1F6A)]
            case .sky:      return [Color(hex: 0xE4ECF6), Color(hex: 0xEDE6F4), Color(hex: 0xF7E9EF)]
            case .routes:   return [Color(hex: 0x05101F), Color(hex: 0x13254A), Color(hex: 0x23407A)]
            case .airports: return [Color(hex: 0x06180F), Color(hex: 0x0D3A25), Color(hex: 0x17613E)]
            }
        }

        /// Accent used for the glow corner and the button tint.
        var glow: Color {
            switch self {
            case .logbook:  return Color(hex: 0x4FD2FF)
            case .delays:   return Color(hex: 0xFFB547)
            case .aircraft: return Color(hex: 0xFF4FB8)
            case .sky:      return Color(hex: 0xC2187A)
            case .routes:   return Color(hex: 0x8FB4FF)
            case .airports: return Color(hex: 0x3CCF8E)
            }
        }

        var isLight: Bool { self == .sky }
        var ink: Color { isLight ? Color(hex: 0x0B1220) : .white }
        var secondaryInk: Color { isLight ? Color(hex: 0x3D4A5C) : Color.white.opacity(0.74) }
    }
}

extension Color {
    init(hex: UInt32) { self.init(uiColor: UIColor(hex: hex)) }
}

// MARK: - Hero card

/// A full-bleed gradient card with an optional share button in the corner.
/// `share` renders the card's content as an image when tapped (not on every frame).
struct HeroCard<Content: View>: View {
    var style: Theme.Hero
    var shareTitle: String?
    @ViewBuilder var content: Content
    @State private var shareImage: ShareableImage?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .foregroundStyle(style.ink)
                // The card keeps its own night (or dawn) colours in either appearance, so pills, badges and gate
                // tiles inside take the palette made for that surface, not the light-mode one.
                .environment(\.colorScheme, style.isLight ? .light : .dark)
            if let shareTitle {
                Button { render(shareTitle) } label: {
                    Image(systemName: "square.and.arrow.up")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(style.ink)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.plain)
                .padding(8)
                .accessibilityLabel(Text("Share \(shareTitle)"))
            }
        }
        .background { HeroBackground(style: style) }
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous)
            .strokeBorder(style.isLight ? Color.black.opacity(0.06) : Color.white.opacity(0.10), lineWidth: 1))
        .sheet(item: $shareImage) { item in
            ActivitySheet(items: [item.image, item.title]).presentationDetents([.medium, .large])
        }
    }

    @MainActor
    private func render(_ title: String) {
        let card = VStack(alignment: .leading, spacing: 0) { content }
            .environment(\.isHeroSnapshot, true)
            .environment(\.colorScheme, style.isLight ? .light : .dark)
            .frame(width: 360, alignment: .leading)
            .padding(24)
            .foregroundStyle(style.ink)
            .background { HeroBackground(style: style) }
            .overlay(alignment: .bottomTrailing) {
                Text("Contrail").font(.caption.weight(.bold)).foregroundStyle(style.secondaryInk).padding(14)
            }
        let r = ImageRenderer(content: card)
        r.scale = 3
        if let ui = r.uiImage { shareImage = ShareableImage(image: ui, title: title) }
    }
}

extension View {
    /// A soft dark backing for a tinted pill or badge on a dark hero, so its text stays readable where the glow is
    /// brightest (cyan "In the air" on the Next up card: 4.6:1 or more with it, under 3:1 without). Nothing on `.sky`.
    func heroChipBacking(_ style: Theme.Hero) -> some View {
        background(Color.black.opacity(style.isLight ? 0 : 0.35), in: Capsule())
    }
}

struct ShareableImage: Identifiable {
    let id = UUID()
    let image: UIImage
    let title: String
}

/// Layered gradient: base linear gradient, a soft radial glow in the top-right, and a faint
/// diagonal "contrail" streak. MeshGradient on iOS 18+.
struct HeroBackground: View {
    var style: Theme.Hero
    /// The faint diagonal contrail. Off where something else is drawn across the card and the text sits under it.
    var streak = true

    var body: some View {
        let c = style.colors
        ZStack {
            if #available(iOS 18.0, *) {
                MeshGradient(width: 3, height: 3, points: [
                    [0, 0], [0.5, 0], [1, 0],
                    [0, 0.5], [0.62, 0.45], [1, 0.5],
                    [0, 1], [0.5, 1], [1, 1]
                ], colors: [c[0], c[0], c[1], c[0], c[1], c[2], c[1], c[2], c[2]])
            } else {
                LinearGradient(colors: c, startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            RadialGradient(colors: [style.glow.opacity(style.isLight ? 0.18 : 0.32), .clear],
                           center: .topTrailing, startRadius: 0, endRadius: 260)
            if streak {
                ContrailStreak().stroke(style.glow.opacity(style.isLight ? 0.10 : 0.14), lineWidth: 1.2)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Two faint parallel arcs across the card, like a contrail in a dusk sky.
struct ContrailStreak: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        for off in [0.0, 7.0] {
            p.move(to: CGPoint(x: r.minX - 10, y: r.maxY * 0.92 + off))
            p.addQuadCurve(to: CGPoint(x: r.maxX + 10, y: r.minY + r.height * 0.18 + off),
                           control: CGPoint(x: r.midX * 1.1, y: r.maxY * 0.55 + off))
        }
        return p
    }
}

/// Full-width "All … Stats ›" button inside a hero card.
struct HeroLinkLabel: View {
    var title: String
    var style: Theme.Hero
    /// Shows the Premium mark: the page behind it is part of Premium and locked now.
    var premium = false

    @Environment(\.isHeroSnapshot) private var snapshot

    var body: some View {
        if !snapshot { row }
    }

    private var row: some View {
        HStack {
            Text(title).font(.headline)
            Spacer()
            if premium { PremiumMark(size: 20, relativeTo: .headline) }
            Image(systemName: "chevron.right").font(.headline)
        }
        .foregroundStyle(style.ink)
        .padding(.horizontal, 18).frame(minHeight: 52)
        .background((style.isLight ? Color.black : Color.white).opacity(style.isLight ? 0.06 : 0.12),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder((style.isLight ? Color.black : Color.white).opacity(0.12), lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Small uppercase label used above hero numbers ("FLIGHTS", "DISTANCE").
struct HeroLabel: View {
    var text: String
    var style: Theme.Hero
    var body: some View {
        Text(text).font(.footnote.weight(.semibold)).kerning(0.6).textCase(.uppercase)
            .foregroundStyle(style.secondaryInk)
    }
}

struct ActivitySheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// MARK: - Airline badge

/// An airline's two-letter code on a colour tile. Contrail ships no airline logos (they are
/// third-party trademarks); the tile colour is a stable hue per airline, curated for common carriers.
struct AirlineBadge: View {
    var iata: String
    var name: String = ""
    var size: CGFloat = 36

    var body: some View {
        let code = iata.trimmingCharacters(in: .whitespaces).uppercased()
        Text(code.isEmpty ? "✈︎" : code)
            .font(.system(size: size * 0.38, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .minimumScaleFactor(0.5)
            .frame(width: size, height: size)
            .background(AirlineBadge.color(for: code).gradient,
                        in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
            .accessibilityLabel(name.isEmpty ? code : name)
    }

    /// Curated hues for common carriers, otherwise a stable hash of the code.
    static func color(for code: String) -> Color {
        let known: [String: UInt32] = [
            "G9": 0xC8102E, "EK": 0xB5121B, "QR": 0x5C0632, "EY": 0x8C6A3F, "FZ": 0x1E3D6B,
            "6E": 0x1B2A7A, "AI": 0xC8102E, "UK": 0x5B2C6F, "SG": 0xD4202C, "IX": 0xE35205,
            "SV": 0x006C35, "WY": 0x7A1E2B, "GF": 0x8C6A3F, "KU": 0x1D3E7A, "J9": 0x00A1DE,
            "UA": 0x005DAA, "AA": 0x0078D2, "DL": 0xC01933, "WN": 0x304CB2, "B6": 0x003876,
            "AS": 0x01426A, "AC": 0xD22630, "BA": 0x075AAA, "LH": 0x05164D, "AF": 0x002157,
            "KL": 0x00A1DE, "TK": 0xC70A0C, "SQ": 0x1D2A5D, "CX": 0x006564, "QF": 0xE0001B,
            "NH": 0x13448F, "JL": 0xCC0000, "FR": 0x073590, "U2": 0xFF6600, "W6": 0xC6007E,
            "VS": 0xDA0530, "IB": 0xD7192D, "LX": 0xE2001A, "OS": 0xE2001A, "AY": 0x0B1560,
            "SK": 0x000F65, "EI": 0x007A53, "MH": 0x0B3B7A, "TG": 0x5C2D91, "KE": 0x00A0DE,
            "OZ": 0x9B2335, "CA": 0xD7000F, "MU": 0x1A3E85, "CZ": 0x0A4F9B, "ET": 0x078930
        ]
        if let hex = known[code] { return Color(hex: hex) }
        var h: UInt32 = 2166136261
        for b in code.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return Color(hue: Double(h % 360) / 360, saturation: 0.62, brightness: 0.62)
    }
}

// MARK: - Country flag

enum CountryFlag {
    /// Region code (e.g. "AE") for an English country name as stored in the airport database.
    static func regionCode(forCountryName name: String) -> String? {
        if name.count == 2, name == name.uppercased() { return name }
        return byName[name.lowercased()]
    }

    /// Unicode flag emoji for a country name or region code, or nil.
    static func emoji(for country: String) -> String? {
        guard let code = regionCode(forCountryName: country) else { return nil }
        var s = ""
        for u in code.unicodeScalars {
            guard let scalar = UnicodeScalar(127397 + u.value) else { return nil }
            s.unicodeScalars.append(scalar)
        }
        return s
    }

    private static let byName: [String: String] = {
        let en = Locale(identifier: "en_US")
        var map: [String: String] = [:]
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            if let n = en.localizedString(forRegionCode: region.identifier) { map[n.lowercased()] = region.identifier }
        }
        // Names the OpenFlights data spells differently from Foundation.
        let aliases: [String: String] = [
            "united states": "US", "united kingdom": "GB", "south korea": "KR", "north korea": "KP",
            "russia": "RU", "vietnam": "VN", "czech republic": "CZ", "iran": "IR", "syria": "SY",
            "laos": "LA", "taiwan": "TW", "hong kong": "HK", "macau": "MO", "burma": "MM",
            "congo (kinshasa)": "CD", "congo (brazzaville)": "CG", "cote d'ivoire": "CI", "ivory coast": "CI",
            "palestine": "PS", "turkey": "TR", "cape verde": "CV", "swaziland": "SZ", "macedonia": "MK",
            "east timor": "TL", "micronesia": "FM", "brunei": "BN", "moldova": "MD", "bolivia": "BO",
            "venezuela": "VE", "tanzania": "TZ", "virgin islands": "VI", "british virgin islands": "VG"
        ]
        for (k, v) in aliases { map[k] = v }
        return map
    }()
}

/// A round flag "coin" for an airport's country; falls back to a globe.
struct FlagCoin: View {
    var country: String
    var size: CGFloat = 36

    var body: some View {
        ZStack {
            Circle().fill(Theme.card)
            if let e = CountryFlag.emoji(for: country) {
                Text(e).font(.system(size: size * 0.95)).scaleEffect(1.35).clipShape(Circle())
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.5)).foregroundStyle(Theme.muted)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Theme.hairline, lineWidth: 0.5))
        .accessibilityLabel(country)
    }
}

// MARK: - Countdown gutter

/// The big number in a flight row's left gutter: "2 DAYS", "5 HRS", "40 MIN", "NOW", "LANDED".
enum CountdownGutter {
    struct Value: Equatable { var number: String; var unit: String }

    static func value(for f: Flight, now: Date) -> Value {
        let ph = FlightClock.phase(f, at: now)
        if ph.isFinished { return Value(number: "✓", unit: String(localized: "LANDED")) }
        if ph.hasDeparted { return Value(number: "✈︎", unit: String(localized: "IN AIR")) }
        let secs = f.departure.best.timeIntervalSince(now)
        if secs <= 0 { return Value(number: "0", unit: String(localized: "NOW")) }
        let mins = Int(secs / 60)
        if mins < 60 { return Value(number: "\(max(mins, 1))", unit: String(localized: "MIN")) }
        let hours = mins / 60
        // Calendar days in the departure airport's zone, so "1 DAY" means tomorrow there.
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        let days = cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: f.departure.best)).day ?? 0
        if hours < 24 || days == 0 { return Value(number: "\(hours)", unit: hours == 1 ? String(localized: "HOUR") : String(localized: "HOURS")) }
        return Value(number: "\(days)", unit: days == 1 ? String(localized: "DAY") : String(localized: "DAYS"))
    }
}

struct CountdownGutterView: View {
    var flight: Flight
    var now: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let v = CountdownGutter.value(for: flight, now: now)
        VStack(spacing: 2) {
            Text(v.number)
                .monospacedDigit()
                .scaledRoundedFont(40, weight: .semibold)
                .foregroundStyle(Theme.ink)
                .contentTransition(.numericText(countsDown: true))
                .lineLimit(1).minimumScaleFactor(0.5)
            Text(v.unit).font(.caption.weight(.medium)).kerning(0.4).foregroundStyle(Theme.muted)
                .lineLimit(1).minimumScaleFactor(0.7)
        }
        // Fixed-width gutter beside the row; the row stacks at accessibility sizes, where the number may grow.
        .frame(width: typeSize.isAccessibilitySize ? nil : 64, alignment: typeSize.isAccessibilitySize ? .leading : .center)
        .contrailAnimation(Theme.Motion.snappy, value: v)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("\(v.number) \(v.unit)"))
    }
}

// MARK: - Sheet header

/// Large title with the round share and profile buttons, as used at the top of each main section's sheet.
struct SheetHeader: View {
    var title: String
    var subtitle: String?
    var onShare: (() -> Void)?
    var onProfile: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).scaledRoundedFont(34, weight: .bold)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle { Text(subtitle).font(.subheadline).foregroundStyle(Theme.muted) }
            }
            Spacer(minLength: 8)
            ContrailGlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    if let onShare {
                        Button(action: onShare) {
                            Image(systemName: "square.and.arrow.up").font(.title3.weight(.medium)).frame(width: 48, height: 48)
                        }
                        .buttonStyle(.plain)   // independent tap targets inside List rows
                        .contrailGlass(in: Circle(), interactive: true)
                        .accessibilityLabel("Share")
                        .accessibilityIdentifier("header.share")
                        .accessibilityShowsLargeContentViewer { Label("Share", systemImage: "square.and.arrow.up") }
                    }
                    if let onProfile {
                        Button(action: onProfile) {
                            Image(systemName: "person.crop.circle.fill")
                                .symbolRenderingMode(.hierarchical)
                                .font(.system(size: 30)).frame(width: 48, height: 48)
                        }
                        .buttonStyle(.plain)
                        .contrailGlass(in: Circle(), interactive: true)
                        .accessibilityLabel("Profile and settings")
                        .accessibilityIdentifier("header.settings")
                        .accessibilityShowsLargeContentViewer { Label("Profile and settings", systemImage: "person.crop.circle.fill") }
                    }
                }
            }
            .foregroundStyle(.primary)
        }
    }
}

// MARK: - Shell environment

private struct HeroSnapshotKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while a hero card is being rendered to an image for sharing: interactive rows hide themselves.
    var isHeroSnapshot: Bool {
        get { self[HeroSnapshotKey.self] }
        set { self[HeroSnapshotKey.self] = newValue }
    }
}

/// Lets screens inside the map-first shell drive the shared backdrop map and open shell-level sheets.
struct ShellActions {
    var openSettings: () -> Void = {}
    var openSearch: () -> Void = {}
    /// Flights the backdrop map should draw for the current section.
    var showOnMap: ([Flight]) -> Void = { _ in }
    /// True when the screen is hosted in the map-first shell (iPhone); false in the iPad split view.
    var isShell = false
}

private struct ShellActionsKey: EnvironmentKey { static let defaultValue = ShellActions() }

extension EnvironmentValues {
    var shell: ShellActions {
        get { self[ShellActionsKey.self] }
        set { self[ShellActionsKey.self] = newValue }
    }
}
