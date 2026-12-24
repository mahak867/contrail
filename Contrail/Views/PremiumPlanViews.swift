import SwiftUI

// Contrail Premium's two screens (docs/PREMIUM.md): the paywall, and the page about the plan someone has. Prices come
// from the App Store; whether Premium is on comes from the server (PlanStore).

// MARK: - Hero

/// The night sky the paywall and the plan page open on: a route arc drawn in gold, with the plane at its tip.
private struct PremiumHero: View {
    var title: String
    var subtitle: String
    /// How far along its arc the plane is.
    var progress: Double
    /// Full width at the top of a sheet, clear of the close button; otherwise a card.
    var bleeds = false
    @State private var drawn = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let style = Theme.Hero.routes
        // The plane flies its arc once as the screen appears; under Reduce Motion it is simply there.
        let shown = drawn || reduceMotion ? progress : 0
        VStack(alignment: .leading, spacing: 6) {
            if !typeSize.isAccessibilitySize {
                PremiumArc(progress: shown)
                    .frame(height: 76)
                    .contrailAnimation(Theme.Motion.smooth, value: shown)
                    .padding(.trailing, bleeds ? 56 : 0)
                    .padding(.bottom, 10)
            }
            Text(title)
                .scaledRoundedFont(32, weight: .bold)
                .lineLimit(2)
                .minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, bleeds && typeSize.isAccessibilitySize ? 56 : 0)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.body.weight(.medium))
                .foregroundStyle(style.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(style.ink)
        .padding(.horizontal, 20)
        .padding(.top, bleeds ? 28 : 20)
        .padding(.bottom, 22)
        // The night sky keeps its own colours in either appearance, so the gold on it is the bright one.
        .environment(\.colorScheme, .dark)
        .onAppear { drawn = true }
    }
}

/// The hero's arc: dashed ahead, a double gold trail behind.
private struct PremiumArc: View, Animatable {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        GeometryReader { geo in
            let plane: CGFloat = 20
            let inset: CGFloat = 12
            let size = CGSize(width: max(1, geo.size.width - inset * 2), height: max(1, geo.size.height - inset * 2 - 7))
            let t = MotionPlan.arcParameter(forFraction: progress, in: size)
            let point = MotionPlan.arcPoint(t, in: size)
            let trail = LinearGradient(colors: [Theme.gold.opacity(0.15), Theme.gold], startPoint: .leading, endPoint: .trailing)
            ZStack(alignment: .topLeading) {
                FlightArcShape()
                    .stroke(Color.white.opacity(0.30), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 6]))
                    .frame(width: size.width, height: size.height)
                    .offset(x: inset, y: inset)
                FlightArcShape()
                    .trim(from: 0, to: MotionPlan.clamp(progress - 0.03))
                    .stroke(trail, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .frame(width: size.width, height: size.height)
                    .offset(x: inset, y: inset + 7)
                    .opacity(0.5)
                FlightArcShape()
                    .trim(from: 0, to: MotionPlan.clamp(progress))
                    .stroke(trail, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .frame(width: size.width, height: size.height)
                    .offset(x: inset, y: inset)
                Image(systemName: "airplane")
                    .font(.system(size: plane, weight: .semibold))
                    .foregroundStyle(Theme.gold)
                    .rotationEffect(.radians(MotionPlan.arcAngle(t, in: size)))
                    .frame(width: plane + 4, height: plane + 4)
                    .offset(x: inset + point.x - (plane + 4) / 2, y: inset + point.y - (plane + 4) / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - What Premium adds

/// The five features, one row each.
private struct PremiumFeatureList: View {
    var body: some View {
        VStack(spacing: 0) {
            ForEach(PlanFeature.allCases) { feature in
                if feature != PlanFeature.allCases.first {
                    Divider().overlay(Theme.hairline).padding(.leading, 66)
                }
                PremiumFeatureRow(feature: feature)
            }
        }
        .padding(.vertical, 6)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

private struct PremiumFeatureRow: View {
    var feature: PlanFeature
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
        layout {
            Image(systemName: feature.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(Theme.gold)
                .frame(width: 36, height: 36)
                .background(Theme.gold.opacity(0.10), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(feature.title).font(.subheadline.weight(.semibold))
                Text(feature.detail).font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Notices

/// Something about the purchase worth saying: a payment waiting, an error, a subscription on another account.
private struct PlanNotice {
    enum Action { case restore, sendAgain }

    var symbol: String
    var tint: Color
    var text: String
    var action: Action?

    /// Nothing for the states the buttons already show.
    init?(_ phase: PlanStore.Phase) {
        switch phase {
        case .idle, .purchasing, .restoring, .done:
            return nil
        case .pending:
            symbol = "hourglass"
            tint = Theme.warn
            text = String(localized: "Waiting for the purchase to be approved. Premium turns on by itself after that.")
        case .paidButNotSent:
            symbol = "arrow.triangle.2.circlepath"
            tint = Theme.warn
            text = String(localized: "Your payment went through. Contrail can't reach its server yet, and will turn Premium on as soon as it can.")
            action = .sendAgain
        case .onAnotherAccount:
            symbol = "person.2"
            tint = Theme.warn
            text = PlanError.onAnotherAccount.localizedDescription
            action = .restore
        case .nothingToRestore:
            symbol = "info.circle"
            tint = Theme.muted
            text = String(localized: "There's no active Premium subscription on this Apple Account.")
        case .failed(let message):
            symbol = "exclamationmark.triangle"
            tint = Theme.bad
            text = message
        }
    }
}

private struct PlanNoticeView: View {
    var notice: PlanNotice

    var body: some View {
        Label {
            Text(notice.text).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: notice.symbol).foregroundStyle(notice.tint)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("premium.notice")
    }
}

// MARK: - Paywall

/// What Premium adds, what it costs and how it renews. The monthly plan starts selected: it commits to the least.
struct PaywallSheet: View {
    @ObservedObject private var plans = PlanStore.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var period: PlanPeriod = .monthly
    @State private var showsPrivacy = false

    private var chosen: PlanProduct? {
        guard case .ready(let products) = plans.offers else { return nil }
        return products.first { $0.period == period } ?? products.first
    }

    var body: some View {
        let done = plans.isPremium
        ScrollView {
            VStack(spacing: 0) {
                hero(done: done)
                VStack(alignment: .leading, spacing: 20) {
                    if done {
                        PremiumFeatureList()
                        if typeSize.isAccessibilitySize { actions(done: true) }
                    } else {
                        offer
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
                .readableWidth()
                .background(Theme.sheet)
            }
        }
        // Above the hero when pulled down it stays night; below the content it is the sheet.
        .background {
            VStack(spacing: 0) {
                Theme.Hero.routes.colors[0]
                Theme.sheet
            }
            .ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // At accessibility sizes the bar would cover most of the screen, so its content scrolls instead.
            if !typeSize.isAccessibilitySize && (done || chosen != nil || PlanNotice(plans.phase) != nil) {
                actions(done: done).background(.bar)
            }
        }
        .overlay(alignment: .topTrailing) { closeButton }
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showsPrivacy) { PrivacyPolicySheet() }
        .task { await plans.paywallOpened() }
        .sensoryFeedback(trigger: done) { old, new in new && !old ? SensoryFeedback.success : nil }
        .onChange(of: plans.phase) { _, phase in
            if let notice = PlanNotice(phase) { AccessibilityNotification.Announcement(notice.text).post() }
        }
    }

    private func hero(done: Bool) -> some View {
        PremiumHero(title: done ? String(localized: "Premium is on") : String(localized: "Contrail Premium"),
                    subtitle: done ? String(localized: "Thank you. This is all yours now.") : String(localized: "Know sooner, and look back further."),
                    progress: done ? 1 : 0.68, bleeds: true)
            .readableWidth()
            .background { HeroBackground(style: .routes).clipped().ignoresSafeArea(edges: .horizontal) }
    }

    private var closeButton: some View {
        Button { dismiss() } label: {
            Image(systemName: "xmark")
                .font(.footnote.weight(.bold))
                .foregroundStyle(Color.primary)
                .frame(width: 32, height: 32)
                .background(Theme.card, in: Circle())
                .overlay(Circle().strokeBorder(Theme.line, lineWidth: 1))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 10)
        .padding(.trailing, 10)
        .accessibilityLabel(Text("Close"))
        .accessibilityIdentifier("premium.close")
        .accessibilityShowsLargeContentViewer { Label("Close", systemImage: "xmark") }
    }

    // MARK: The offer

    @ViewBuilder private var offer: some View {
        // Someone who had a plan (paused, ended, refunded) sees where it stands before paying for another.
        if let answer = plans.answer, answer.state != PlanState.none {
            Label(PlanCopy.status(answer), systemImage: "info.circle")
                .font(.footnote)
                .fixedSize(horizontal: false, vertical: true)
        }
        PremiumFeatureList()
        Label {
            Text("Flight status, gates, delays, boarding and your passenger rights stay free.")
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark.circle").foregroundStyle(Theme.ok)
        }
        .font(.footnote)
        .padding(.horizontal, 4)
        prices
        if typeSize.isAccessibilitySize { actions(done: false) }
        links
    }

    @ViewBuilder private var prices: some View {
        switch plans.offers {
        case .notLoaded, .loading:
            HStack(spacing: 10) {
                ProgressView()
                Text("Getting prices from the App Store…").font(.subheadline).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 88)
            .accessibilityElement(children: .combine)
        case .unavailable(let reason):
            VStack(spacing: 10) {
                Text(reason)
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await plans.loadOffers() } }
                    .buttonStyle(.bordered)
                    .tint(Theme.route)
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: .infinity, minHeight: 88)
        case .ready(let products):
            choices(products)
            if let chosen { terms(chosen) }
        }
    }

    private func choices(_ products: [PlanProduct]) -> some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return layout {
            ForEach(products) { product in
                PlanChoice(product: product, saving: product.period == .yearly ? PlanProduct.saving(in: products) : nil,
                           selected: product.period == chosen?.period) { period = product.period }
            }
        }
        // Both cards as tall as the taller one.
        .fixedSize(horizontal: false, vertical: true)
        .disabled(plans.phase.isBusy)
        .sensoryFeedback(.selection, trigger: period)
    }

    private func terms(_ product: PlanProduct) -> some View {
        Text(product.period == .monthly
             ? String(localized: "\(product.displayPrice) is charged to your Apple Account every month. The plan renews by itself until you cancel. Cancel in Settings › Apple Account › Subscriptions at least a day before it renews.")
             : String(localized: "\(product.displayPrice) is charged to your Apple Account every year. The plan renews by itself until you cancel. Cancel in Settings › Apple Account › Subscriptions at least a day before it renews."))
            .font(.caption)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 4)
    }

    private var links: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 22) { linkItems }
            VStack(alignment: .leading, spacing: 0) { linkItems }
        }
        .font(.footnote.weight(.semibold))
        .tint(Theme.route)
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var linkItems: some View {
        Button("Restore purchases") { Task { await plans.restore() } }
            .disabled(plans.phase.isBusy)
            .frame(minHeight: 44)
            .accessibilityIdentifier("premium.restore")
        Button("Privacy policy") { showsPrivacy = true }
            .frame(minHeight: 44)
        Link("Terms of use", destination: AppLinks.standardTerms)
            .frame(minHeight: 44)
    }

    // MARK: Buttons

    /// The one thing to do next, with anything to know about it: pinned under the offer, or at its end in large text.
    private func actions(done: Bool) -> some View {
        VStack(spacing: 10) {
            if done {
                primary(String(localized: "Done")) { dismiss() }
            } else {
                let notice = PlanNotice(plans.phase)
                if let notice { PlanNoticeView(notice: notice) }
                switch notice?.action {
                case .restore?:
                    primary(String(localized: "Restore purchases")) { Task { await plans.restore() } }
                case .sendAgain?:
                    primary(String(localized: "Try again")) { Task { await plans.sendAgain() } }
                case nil:
                    if let chosen {
                        primary(subscribeTitle(chosen)) { Task { await plans.buy(chosen.period) } }
                        Text("Renews until you cancel. Cancel any time in Settings.")
                            .font(.caption)
                            .foregroundStyle(Theme.muted)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, typeSize.isAccessibilitySize ? 0 : 16)
        .padding(.vertical, 10)
        .readableWidth()
    }

    private func subscribeTitle(_ product: PlanProduct) -> String {
        product.period == .monthly
            ? String(localized: "Subscribe for \(product.displayPrice) a month")
            : String(localized: "Subscribe for \(product.displayPrice) a year")
    }

    private func primary(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if plans.phase.isBusy { ProgressView().tint(.white) }
                Text(plans.phase.isBusy ? String(localized: "Waiting for the App Store…") : title)
                    .font(.headline)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.routeFill)
        .disabled(plans.phase.isBusy)
        .accessibilityIdentifier("premium.primary")
    }
}

/// One of the two plans, with its App Store price.
private struct PlanChoice: View {
    var product: PlanProduct
    var saving: Int?
    var selected: Bool
    var onSelect: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(product.period.title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 8)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(selected ? Theme.route : Theme.muted)
                        .accessibilityHidden(true)
                }
                Text(verbatim: product.displayPrice)
                    .monospacedDigit()
                    .scaledRoundedFont(26, weight: .bold, relativeTo: .title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text(product.period == .monthly ? String(localized: "a month") : String(localized: "a year"))
                    .font(.footnote)
                    .foregroundStyle(Theme.muted)
                if let perMonth = product.perMonth {
                    Text("\(perMonth) a month").font(.footnote.weight(.semibold)).padding(.top, 4)
                }
                if let saving {
                    Text("\(saving)% less than paying monthly").font(.footnote).foregroundStyle(Theme.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .multilineTextAlignment(.leading)
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(selected ? Theme.route.opacity(0.10) : Color.clear, in: shape)
            .background(Theme.card, in: shape)
            .overlay(shape.strokeBorder(selected ? Theme.route : Theme.line, lineWidth: selected ? 1.5 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .contrailAnimation(Theme.Motion.snappy, value: selected)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("premium.plan.\(product.period.rawValue)")
    }
}

// MARK: - Your plan

/// Settings › Contrail Premium: what plan you have, when it renews, where to manage it, and the feed mark.
struct PremiumPlanView: View {
    @ObservedObject private var plans = PlanStore.shared
    @State private var paywall = false

    var body: some View {
        Form {
            if let answer = plans.answer {
                heroSection(answer)
                if let notice = PlanNotice(plans.phase) { noticeSection(notice) }
                if answer.isPremium { detailsSection(answer) }
                if answer.isPremium { badgeSection(answer) }
                restoreSection
            } else {
                // Plans were switched off, or the server's address removed, while this page was open.
                Text("Premium isn't available on this server.").foregroundStyle(Theme.muted)
            }
        }
        .readableList(background: Color(.systemGroupedBackground))
        .navigationTitle(Text("Your plan"))
        .navigationBarTitleDisplayMode(.inline)
        .premiumPaywall($paywall)
        .task { await plans.refresh() }
        .accessibilityIdentifier("premium.planPage")
    }

    private func heroSection(_ answer: PlanAnswer) -> some View {
        Section {
            PremiumHero(title: answer.isPremium ? String(localized: "Contrail Premium") : String(localized: "Free plan"),
                        subtitle: PlanCopy.status(answer), progress: answer.isPremium ? 0.68 : 0.12)
                .background { HeroBackground(style: .routes) }
                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            if !answer.isPremium {
                Button { paywall = true } label: {
                    HStack(spacing: 10) {
                        PremiumMark(size: 20, relativeTo: .body).accessibilityHidden(true)
                        Text("See Premium").font(.body.weight(.semibold)).foregroundStyle(Theme.gold)
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityIdentifier("premium.see")
            }
        } footer: {
            if !answer.isPremium {
                Text("Flight status, gates, delays, boarding and your passenger rights stay free.")
            }
        }
    }

    private func noticeSection(_ notice: PlanNotice) -> some View {
        Section {
            PlanNoticeView(notice: notice)
            if notice.action == .sendAgain {
                Button("Try again") { Task { await plans.sendAgain() } }.disabled(plans.phase.isBusy)
            }
        }
    }

    private func detailsSection(_ answer: PlanAnswer) -> some View {
        Section {
            if let period = answer.period { LabeledContent("Plan", value: period.title) }
            if let end = answer.expires {
                LabeledContent(answer.renews ? String(localized: "Next renewal") : String(localized: "Premium until"), value: PlanCopy.date(end))
            }
            if let source = answer.source, let shop = PlanCopy.boughtIn(source) { LabeledContent("Bought in", value: shop) }
            if answer.test { LabeledContent("Payments", value: String(localized: "Test mode")) }
            if answer.source == .apple {
                Button("Manage subscription") { Task { await plans.manageInAppStore() } }
                    .accessibilityHint(Text("Opens your App Store subscriptions"))
                    .accessibilityIdentifier("premium.manage")
            }
        } footer: {
            if let source = answer.source, let note = PlanCopy.managedElsewhere(source) { Text(note) }
        }
    }

    private func badgeSection(_ answer: PlanAnswer) -> some View {
        Section {
            Toggle(isOn: Binding(get: { answer.badge }, set: { show in Task { await plans.setBadge(show) } })) {
                HStack(spacing: 8) {
                    Text("Show my Premium mark in the feed")
                    PremiumMark().accessibilityHidden(true)
                }
            }
            .accessibilityIdentifier("premium.badge")
            if let failure = plans.badgeFailure {
                Text(failure).font(.footnote).foregroundStyle(Theme.bad)
            }
        } footer: {
            Text("The gold mark beside your name on your posts, comments and profile.")
        }
    }

    private var restoreSection: some View {
        Section {
            Button {
                Task { await plans.restore() }
            } label: {
                HStack {
                    Text("Restore purchases")
                    Spacer()
                    if plans.phase == .restoring { ProgressView() }
                }
            }
            .disabled(plans.phase.isBusy)
            .accessibilityIdentifier("premium.restore")
        } footer: {
            Text("Bought Premium in the App Store before, or on another Contrail account? This brings it to this one.")
        }
    }
}

// MARK: - Screenshots

/// `-contrail.shot.premium paywall|plan|settings` opens that screen over the app, with the sample plan and prices.
private struct PremiumShot: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var screen: String?

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { screen != nil }, set: { if !$0 { screen = nil } })) {
                Group {
                    switch screen {
                    case "plan": NavigationStack { PremiumPlanView() }
                    case "settings": NavigationStack { SettingsView() }
                    default: PaywallSheet()
                    }
                }
                .environmentObject(model)
                .task {
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    ScreenshotScenario.markReady()
                }
            }
            .task {
                guard let wanted = ScreenshotScenario.premiumScreen else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                screen = wanted
            }
    }
}

extension View {
    /// The Premium screens for screenshot runs (see `PremiumShot`).
    func premiumShot() -> some View { modifier(PremiumShot()) }
}
