import SwiftUI

// The small pieces of Contrail Premium that other screens use: the gold mark, the card shown in place of something
// that is locked, a link that opens the paywall while its page is locked, and the Settings row.
// The paywall and the plan page are in PremiumPlanViews.swift.

// MARK: - The mark

/// Two contrails climbing across a gold disc: Contrail Premium's mark, beside a name in the feed and on locked things.
struct PremiumMark: View {
    @ScaledMetric private var size: CGFloat

    init(size: CGFloat = 15, relativeTo style: Font.TextStyle = .footnote) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
    }

    var body: some View {
        PremiumMarkTrails()
            .stroke(Theme.card, style: StrokeStyle(lineWidth: max(1, size * 0.1), lineCap: .round))
            .frame(width: size, height: size)
            .background(Theme.gold, in: Circle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Premium"))
    }
}

private struct PremiumMarkTrails: Shape {
    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        var p = Path()
        p.move(to: at(0.22, 0.60))
        p.addQuadCurve(to: at(0.74, 0.28), control: at(0.54, 0.56))
        p.move(to: at(0.32, 0.78))
        p.addQuadCurve(to: at(0.80, 0.48), control: at(0.62, 0.74))
        return p
    }
}

extension View {
    /// The Premium mark after a name, when the server says that person shows it.
    @ViewBuilder func premiumMark(_ shows: Bool?) -> some View {
        if shows == true {
            HStack(spacing: 5) {
                self
                PremiumMark()
            }
        } else {
            self
        }
    }

    /// The paywall as a sheet.
    func premiumPaywall(_ shows: Binding<Bool>) -> some View {
        sheet(isPresented: shows) { PaywallSheet() }
    }
}

// MARK: - Locked things

/// What stands where something locked would be: one plain line on what it shows, and a way to see Premium. It never
/// shows a blurred or made-up version of the real thing.
struct PremiumTeaser: View {
    var text: String
    var onSeePremium: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onSeePremium) {
                HStack(spacing: 7) {
                    PremiumMark().accessibilityHidden(true)
                    Text("See Premium").font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Theme.gold)
                .padding(.horizontal, 14)
                .frame(minHeight: 36)
                .background(Theme.gold.opacity(0.10), in: Capsule())
                .overlay(Capsule().strokeBorder(Theme.gold.opacity(0.45), lineWidth: 1))
                // A full-height touch target round the smaller capsule.
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("premium.see")
        }
    }
}

/// The delay forecast's place in the flight details while early warnings are locked.
struct LockedForecastCard: View {
    var onSeePremium: () -> Void

    var body: some View {
        DetailCard(title: String(localized: "Delay forecast"), systemImage: "wand.and.stars") {
            PremiumTeaser(text: String(localized: "See how likely a delay is, how long it could be and why, before the airline announces it."),
                          onSeePremium: onSeePremium)
        }
    }
}

/// A link to a page that is part of Premium: it opens the page, or the paywall while the page is locked.
/// `label` is told whether it is locked, so it can carry the mark.
struct PremiumLink<Destination: View, RowLabel: View>: View {
    var feature: PlanFeature
    var destination: () -> Destination
    var label: (Bool) -> RowLabel
    @ObservedObject private var plans = PlanStore.shared
    @State private var paywall = false

    init(_ feature: PlanFeature, @ViewBuilder destination: @escaping () -> Destination, @ViewBuilder label: @escaping (Bool) -> RowLabel) {
        self.feature = feature
        self.destination = destination
        self.label = label
    }

    var body: some View {
        // The sheet hangs on the stack, which stays when buying turns the button into a link, so the paywall can say so.
        ZStack {
            if plans.isLocked(feature) {
                Button { paywall = true } label: { label(true) }
                    .accessibilityHint(Text("Opens Contrail Premium"))
            } else {
                NavigationLink { destination() } label: { label(false) }
            }
        }
        .premiumPaywall($paywall)
    }
}

/// A settings row for something locked: its name and the mark in place of its switch. A tap opens the paywall.
struct PremiumLockedRow: View {
    var title: String
    var onSeePremium: () -> Void

    var body: some View {
        Button(action: onSeePremium) {
            HStack(spacing: 8) {
                Text(title).foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                PremiumMark(size: 20, relativeTo: .body)
            }
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(Text("Opens Contrail Premium"))
    }
}

// MARK: - Settings

/// The Premium row at the top of Settings. Nothing at all while plans are off.
struct PremiumSettingsSection: View {
    @ObservedObject private var plans = PlanStore.shared

    var body: some View {
        if let answer = plans.answer {
            Section {
                NavigationLink {
                    PremiumPlanView()
                } label: {
                    LabeledContent {
                        Text(PlanCopy.settingsValue(answer))
                    } label: {
                        Label {
                            Text("Contrail Premium")
                        } icon: {
                            PremiumMark(size: 24, relativeTo: .body).accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityIdentifier("settings.premium")
            } footer: {
                if !answer.isPremium {
                    Text("Delay forecasts, every replay, detailed stats and more. Flight tracking and announced changes stay free.")
                }
            }
        }
    }
}
