import SwiftUI
import UserNotifications

/// The welcome, shown once to someone new: what Keepsky does, then a first flight (by number, boarding pass or
/// booking email/PDF) or a demo trip. Alerts are asked for only after a flight is added, on a page of their own.
/// Skippable on every page.
struct OnboardingView: View {
    enum Outcome { case skipped, addedFlight, demoTrip }

    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var finish: (Outcome) -> Void

    @State private var page = 0
    @State private var adding: AddStart?
    @State private var idsBeforeAdd: Set<UUID> = []
    /// The flight just added from page 2; the alerts page asks about it.
    @State private var added: Flight?
    @State private var asking = false
    @State private var granted: Bool?
    @ScaledMetric(relativeTo: .largeTitle) private var bellSize: CGFloat = 56

    private struct AddStart: Identifiable {
        let id = UUID()
        var route: AddRoute?
    }

    private var pages: [Int] { added == nil ? [0, 1] : [0, 1, 2] }
    private var lastPage: Int { pages.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < 2 {
                    Button("Skip") { finish(.skipped) }
                        .font(.body.weight(.medium))
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityIdentifier("onboarding.skip")
                        .accessibilityHint("Closes the introduction")
                }
            }
            .frame(minHeight: 44)
            .padding(.horizontal, 16)

            TabView(selection: $page) {
                ForEach(pages, id: \.self) { p in
                    pageView(p).tag(p)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            bottomBar
        }
        .background(Theme.ground.ignoresSafeArea())
        .sensoryFeedback(.selection, trigger: page)
        .sensoryFeedback(trigger: granted) { _, new in
            switch new {
            case .some(true): return SensoryFeedback.success
            case .some(false): return SensoryFeedback.warning
            case .none: return nil
            }
        }
        .sheet(item: $adding, onDismiss: afterAdd) { start in
            AddFlightView(start: start.route)
        }
    }

    @ViewBuilder
    private func pageView(_ p: Int) -> some View {
        switch p {
        case 0: whatPage
        case 1: firstFlightPage
        default: alertsPage
        }
    }

    // MARK: Pages

    private var whatPage: some View {
        OnboardingPage {
            RouteArcDemo()
                .padding(.top, 8)
            Text("Your flights, followed gate to gate")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Keepsky watches each flight you add and tells you when the gate, time or aircraft changes, and where every fact came from.")
                .font(.title3).foregroundStyle(Theme.muted)
            PromiseRow(symbol: "person.crop.circle.badge.checkmark", title: "No sign-up for your flights",
                       detail: "Your flights stay on this iPhone. The feed is optional: posting there makes a profile with just a name, tied to this device.")
            PromiseRow(symbol: "clock.badge.checkmark", title: "Source and age on every time",
                       detail: "If we don't know, we say so. Never shown as on time.")
            PromiseRow(symbol: "key", title: "Live times with a free key",
                       detail: "Add a free flight-data key in Settings > Flight data for live times. Until then, flights use simulated times marked Demo.")
        }
    }

    private var firstFlightPage: some View {
        OnboardingPage {
            Text("Add your first flight")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)
            Text("Pick whichever is handiest. You can add more any time with the search button.")
                .font(.body).foregroundStyle(Theme.muted)

            AddOptionRow(symbol: "magnifyingglass", title: "By flight number",
                         detail: "Type the number and pick the day.") { startAdd(nil) }
            AddOptionRow(symbol: "barcode.viewfinder", title: "Scan a boarding pass",
                         detail: "Point the camera at the barcode, on paper or on screen.") { startAdd(.scan) }
            AddOptionRow(symbol: "envelope.open", title: "From a booking email or PDF",
                         detail: "Paste the confirmation, or share the email or PDF to Keepsky from Mail or Files.") { startAdd(.paste) }

            VStack(spacing: 8) {
                Text("Just looking?")
                    .font(.headline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                Button { finish(.demoTrip) } label: {
                    Label("Try a demo trip", systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large).tint(Theme.route)
                .accessibilityIdentifier("onboarding.demoTrip")
                Text("Made-up flights, each marked Demo. Remove them in one tap.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 10)
        }
    }

    private var alertsPage: some View {
        OnboardingPage {
            Image(systemName: "bell.badge")
                .font(.system(size: bellSize, weight: .regular))
                .foregroundStyle(Theme.route)
                .symbolEffect(.bounce, value: added?.id)
                .padding(.top, 24)
                .accessibilityHidden(true)
            Text("Get alerts for \(added?.number ?? "")?")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Keepsky checks your flights in the background and tells you when the gate, time or aircraft changes, when boarding starts and when you land.")
                .font(.title3).foregroundStyle(Theme.muted)
            Text("iOS asks you next. You can change this any time in Settings.")
                .font(.footnote).foregroundStyle(Theme.muted)
            VStack(spacing: 12) {
                Button {
                    Task { await turnOnAlerts() }
                } label: { Text("Turn on alerts").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.routeFill)
                    .disabled(asking)
                Button {
                    model.settings.alertsAskDone = true
                    finish(.addedFlight)
                } label: { Text("Not now").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).tint(Theme.route)
            }
            .padding(.top, 8)
        }
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 12) {
            pageDots
            if page == 0 {
                Button {
                    withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { page = 1 }
                } label: { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.routeFill)
                    .accessibilityIdentifier("onboarding.continue")
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .padding(.top, 4)
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(pages, id: \.self) { i in
                Capsule()
                    .fill(i == page ? Theme.route : Theme.line)
                    .frame(width: i == page ? 22 : 8, height: 8)
            }
        }
        .keepskyAnimation(Theme.Motion.snappy, value: page)
        .frame(minHeight: 24)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Page \(page + 1) of \(lastPage + 1)")
        .accessibilityValue(page == lastPage ? "" : String(localized: "Swipe up or down to change page"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: page = min(lastPage, page + 1)
            case .decrement: page = max(0, page - 1)
            @unknown default: break
            }
        }
    }

    // MARK: Actions

    private func startAdd(_ route: AddRoute?) {
        idsBeforeAdd = Set(model.myFlights.map(\.id))
        adding = AddStart(route: route)
    }

    /// After the add sheet closes: nothing added stays here; a new flight goes on to the alerts page while iOS can
    /// still ask, and otherwise the welcome is done.
    private func afterAdd() {
        let new = model.myFlights.filter { !idsBeforeAdd.contains($0.id) }
        guard let first = new.min(by: { $0.departure.best < $1.departure.best }) else { return }
        Task {
            let status = await AlertsPermission.status()
            if FirstRun.welcomeAsksForAlerts(flightsBefore: idsBeforeAdd.count, flightsAfter: idsBeforeAdd.count + new.count, status: status),
               !model.settings.alertsAskDone {
                added = first
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { page = 2 }
            } else {
                finish(.addedFlight)
            }
        }
    }

    private func turnOnAlerts() async {
        asking = true
        let ok = await Notifier.requestAuthorization()
        granted = ok
        model.settings.alertsAskDone = true
        asking = false
        // Leave the haptic a moment to play before the cover closes.
        try? await Task.sleep(nanoseconds: 350_000_000)
        finish(.addedFlight)
    }
}

/// Reads notification permission as `FirstRun.AlertStatus`.
enum AlertsPermission {
    static func status() async -> FirstRun.AlertStatus {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: return .notDetermined
        case .denied: return .denied
        default: return .allowed
        }
    }
}

/// Recent features for someone who used Keepsky before, shown once per `FirstRun.whatsNewVersion`.
/// With `done` it is the launch sheet; without, a page in Settings.
struct WhatsNewView: View {
    var done: (() -> Void)? = nil
    /// The launch sheet shows the first few and a See all button; the Settings page shows everything.
    @State private var showsAll = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let all = FirstRun.whatsNew
        let shown = Array(all.prefix(FirstRun.whatsNewShownFirst(total: all.count, showsAll: done == nil || showsAll)))
        VStack(spacing: 0) {
            OnboardingPage {
                Text("New in Keepsky")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, done == nil ? 8 : 28)
                ForEach(shown) { item in
                    PromiseRow(symbol: item.symbol, localizedTitle: item.title, localizedDetail: item.detail)
                }
                if shown.count < all.count {
                    Button {
                        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { showsAll = true }
                    } label: {
                        Text("See all \(all.count)").font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered).tint(Theme.route)
                    .accessibilityIdentifier("whatsNew.seeAll")
                }
            }
            // Rows scrolling under the pinned button fade out instead of being cut mid-line.
            .overlay(alignment: .bottom) {
                if done != nil {
                    LinearGradient(colors: [Theme.ground.opacity(0), Theme.ground], startPoint: .top, endPoint: .bottom)
                        .frame(height: 28)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            if let done {
                Button { done() } label: { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.routeFill)
                    .accessibilityIdentifier("whatsNew.continue")
                    .padding(.horizontal, 24).padding(.vertical, 12)
            }
        }
        .background(Theme.ground.ignoresSafeArea())
        .navigationTitle(done == nil ? String(localized: "What's new") : "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Pieces

/// Scrollable page body so large Dynamic Type sizes never clip.
private struct OnboardingPage<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .frame(maxWidth: 560, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct PromiseRow: View {
    var symbol: String
    var title: Text
    var detail: Text
    @ScaledMetric(relativeTo: .title2) private var iconSize: CGFloat = 28

    init(symbol: String, title: LocalizedStringKey, detail: LocalizedStringKey) {
        self.symbol = symbol
        self.title = Text(title)
        self.detail = Text(detail)
    }

    /// Already-localized words (What's new items).
    init(symbol: String, localizedTitle: String, localizedDetail: String) {
        self.symbol = symbol
        self.title = Text(verbatim: localizedTitle)
        self.detail = Text(verbatim: localizedDetail)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2).foregroundStyle(Theme.route)
                .frame(width: iconSize + 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                title.font(.headline)
                detail.font(.subheadline).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One way to add the first flight: a tappable card with an icon, a title and a line of detail.
private struct AddOptionRow: View {
    var symbol: String
    var title: LocalizedStringKey
    var detail: LocalizedStringKey
    var action: () -> Void
    @ScaledMetric(relativeTo: .title3) private var iconSize: CGFloat = 30

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3).foregroundStyle(Theme.route)
                    .frame(width: iconSize)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.footnote).foregroundStyle(Theme.muted)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// An animated route arc with a plane flying it. Holds a still frame under Reduce Motion.
struct RouteArcDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if reduceMotion || ScreenshotScenario.calmMotion {
                    arc(progress: 0.6)
                } else {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in arc(progress: Self.progress(at: ctx.date)) }
                }
            }
            .frame(height: 150)
            HStack {
                Text("BLR").font(.headline.monospaced())
                Spacer()
                GateBadge(gate: "B12", size: .compact)
                Spacer()
                Text("DXB").font(.headline.monospaced())
            }
            Text("Sample data. Every real time shows its source and age.")
                .font(.caption).foregroundStyle(Theme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Illustration: a plane flying a route from Bengaluru to Dubai, with a gate badge")
    }

    private static func progress(at date: Date) -> CGFloat {
        let cycle = 7.0
        let t = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
        let p = min(max((t - 0.08) / 0.78, 0), 1)
        return CGFloat(p * p * (3 - 2 * p))
    }

    private func arc(progress: CGFloat) -> some View {
        Canvas { ctx, size in
            let p0 = CGPoint(x: 14, y: size.height - 14)
            let p2 = CGPoint(x: size.width - 14, y: size.height - 14)
            let c = CGPoint(x: size.width / 2, y: -size.height * 0.25)
            func point(_ t: CGFloat) -> CGPoint {
                let u = 1 - t
                return CGPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p2.x,
                               y: u * u * p0.y + 2 * u * t * c.y + t * t * p2.y)
            }
            var full = Path()
            full.move(to: p0)
            full.addQuadCurve(to: p2, control: c)
            ctx.stroke(full, with: .color(Theme.line), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [2, 6]))

            var trail = Path()
            trail.move(to: p0)
            let steps = max(1, Int(progress * 48))
            for i in 1...steps { trail.addLine(to: point(progress * CGFloat(i) / CGFloat(steps))) }
            ctx.stroke(trail, with: .color(Theme.route), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))

            for p in [p0, p2] {
                ctx.fill(Path(ellipseIn: CGRect(x: p.x - 5, y: p.y - 5, width: 10, height: 10)), with: .color(Theme.route))
            }

            let pos = point(progress)
            let tan = CGPoint(x: 2 * (1 - progress) * (c.x - p0.x) + 2 * progress * (p2.x - c.x),
                              y: 2 * (1 - progress) * (c.y - p0.y) + 2 * progress * (p2.y - c.y))
            if let plane = ctx.resolveSymbol(id: 0) {
                var layer = ctx
                layer.translateBy(x: pos.x, y: pos.y)
                layer.rotate(by: .radians(atan2(tan.y, tan.x)))
                layer.draw(plane, at: .zero)
            }
        } symbols: {
            Image(systemName: "airplane").font(.title2).foregroundStyle(Theme.route).tag(0)
        }
    }
}
