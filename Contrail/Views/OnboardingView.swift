import SwiftUI
import UserNotifications

/// First-run flow: value, honesty promise, optional permissions. Three pages, skippable on each.
struct OnboardingView: View {
    enum Outcome { case skipped, addedFlight, sample }

    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var finish: (Outcome) -> Void

    @State private var page = 0
    @State private var showAdd = false
    @State private var showCalendar = false
    @State private var flightsBeforeAdd = 0
    @State private var notifications: PermissionState = .idle

    enum PermissionState { case idle, granted, denied }
    private let lastPage = 2

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("Skip") { finish(.skipped) }
                    .font(.body.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHint("Closes the introduction")
            }
            .padding(.horizontal, 16)

            TabView(selection: $page) {
                valuePage.tag(0)
                promisePage.tag(1)
                permissionsPage.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))

            bottomBar
        }
        .background(Theme.ground.ignoresSafeArea())
        .sensoryFeedback(.selection, trigger: page)
        .sensoryFeedback(trigger: notifications) { _, new in
            switch new {
            case .granted: return SensoryFeedback.success
            case .denied: return SensoryFeedback.warning
            case .idle: return nil
            }
        }
        .task { await refreshNotificationState() }
        .sheet(isPresented: $showAdd, onDismiss: {
            if model.myFlights.count > flightsBeforeAdd { finish(.addedFlight) }
        }) { AddFlightView() }
        .sheet(isPresented: $showCalendar) { CalendarImportSheet() }
    }

    // MARK: Pages

    private var valuePage: some View {
        OnboardingPage {
            RouteArcDemo()
                .padding(.top, 8)
            Text("Your flight, followed gate to gate")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Add a flight and Contrail tells you the moment the gate, time or aircraft changes, and where each fact came from.")
                .font(.title3).foregroundStyle(Theme.muted)
        }
    }

    private var promisePage: some View {
        OnboardingPage {
            Text("Honest by design")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            PromiseRow(symbol: "clock.badge.checkmark", title: "Source and age on every time",
                       detail: "You always see who reported it and how long ago.")
            PromiseRow(symbol: "questionmark.circle", title: "Unknown stays unknown",
                       detail: "If we don't know, we say so. Never shown as on time.")
            PromiseRow(symbol: "lock.open", title: "No paywall",
                       detail: "Every feature is free. No account needed.")
        }
    }

    private var permissionsPage: some View {
        OnboardingPage {
            Text("Set up, if you like")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Everything here is optional. Nothing is asked until you tap.")
                .font(.body).foregroundStyle(Theme.muted)

            PermissionRow(symbol: "bell.badge", title: "Alerts",
                          detail: "Gate changes, delays and boarding, even when the app is closed.") {
                switch notifications {
                case .granted:
                    Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok)
                case .denied:
                    Text("Off. Change it in Settings.").font(.footnote).foregroundStyle(Theme.muted)
                case .idle:
                    Button("Turn on") { Task { await requestNotifications() } }
                        .buttonStyle(.bordered)
                }
            }
            PermissionRow(symbol: "lock.rectangle.stack", title: "Live Activities",
                          detail: "A countdown on your Lock Screen for flights you track. Nothing to allow here; you can switch them off in Settings.") {
                EmptyView()
            }
            PermissionRow(symbol: "calendar", title: "Calendar import",
                          detail: "Finds flight numbers in your events. Read on this device only.") {
                Button("Import") { showCalendar = true }
                    .buttonStyle(.bordered)
            }

            VStack(spacing: 12) {
                Button {
                    flightsBeforeAdd = model.myFlights.count
                    showAdd = true
                } label: { Text("Add your first flight").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.route)
                Button {
                    finish(.sample)
                } label: { Text("Try a sample flight").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large).tint(Theme.route)
                Text("Sample flights are clearly marked Demo.")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            .padding(.top, 8)
        }
    }

    // MARK: Bottom bar

    private var bottomBar: some View {
        VStack(spacing: 12) {
            pageDots
            if page < lastPage {
                Button {
                    withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { page += 1 }
                } label: { Text("Continue").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).controlSize(.large).tint(Theme.route)
            }
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 12)
        .padding(.top, 4)
    }

    private var pageDots: some View {
        HStack(spacing: 8) {
            ForEach(0...lastPage, id: \.self) { i in
                Capsule()
                    .fill(i == page ? Theme.route : Theme.line)
                    .frame(width: i == page ? 22 : 8, height: 8)
            }
        }
        .contrailAnimation(Theme.Motion.snappy, value: page)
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

    // MARK: Permissions

    private func requestNotifications() async {
        let ok = await Notifier.requestAuthorization()
        notifications = ok ? .granted : .denied
    }

    private func refreshNotificationState() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        switch s.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifications = .granted
        case .denied: notifications = .denied
        default: notifications = .idle
        }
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
    var title: LocalizedStringKey
    var detail: LocalizedStringKey
    @ScaledMetric(relativeTo: .title2) private var iconSize: CGFloat = 28

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2).foregroundStyle(Theme.route)
                .frame(width: iconSize + 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct PermissionRow<Trailing: View>: View {
    var symbol: String
    var title: LocalizedStringKey
    var detail: LocalizedStringKey
    @ViewBuilder var trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.title3).foregroundStyle(Theme.route)
                    .frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    Text(detail).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            trailing
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// An animated route arc with a plane flying it. Holds a still frame under Reduce Motion.
struct RouteArcDemo: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if reduceMotion {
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

/// Calendar import in a sheet. The permission prompt appears only when the user taps "Find flights".
struct CalendarImportSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CalendarImport()
                .navigationTitle("Import from Calendar")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// Adds one clearly-marked demo flight (the one in the air or next to leave) without touching existing flights.
@MainActor
enum SampleFlight {
    static func load(into model: AppModel) -> UUID? {
        let now = Date.now
        guard let f = DemoProvider.sampleFlights(now: now)
            .filter({ $0.arrival.best > now })
            .min(by: { $0.departure.best < $1.departure.best }) else { return nil }
        model.add(f)
        return model.flights.first { $0.sharesNumber(with: f) && $0.departure.airport.code == f.departure.airport.code }?.id
    }
}
