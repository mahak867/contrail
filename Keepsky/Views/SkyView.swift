import SwiftUI
import CoreLocation
import UIKit

// "What's that plane?": the aircraft over you on a round sky chart (straight up in the middle, the horizon on the rim,
// the way you face at the top), with the plane you're facing called out, and a list nearest first that VoiceOver reads.
// Location is asked for (When In Use) only when this screen opens. Positions: adsb.fi open data, credited at the foot.

/// Your position and the way the top of the phone points, only while the sky view is open.
@MainActor
final class SkySensors: NSObject, ObservableObject, CLLocationManagerDelegate {
    enum Access { case unknown, asking, allowed, denied }

    @Published private(set) var access: Access = .unknown
    @Published private(set) var location: CLLocation?
    /// True heading in degrees when known, otherwise magnetic; nil without a compass or before the first reading.
    @Published private(set) var heading: Double?
    /// False when only an approximate location was allowed, so planes can sit a few kilometres out of place.
    @Published private(set) var precise = true

    private let manager = CLLocationManager()
    private var running = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        manager.distanceFilter = 100
        manager.headingFilter = 2
    }

    func start() {
        running = true
        apply(manager.authorizationStatus)
    }

    func stop() {
        running = false
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
    }

    private func apply(_ status: CLAuthorizationStatus) {
        switch status {
        case .notDetermined:
            access = .asking
            if running { manager.requestWhenInUseAuthorization() }
        case .authorizedWhenInUse, .authorizedAlways:
            access = .allowed
            precise = manager.accuracyAuthorization == .fullAccuracy
            guard running else { return }
            manager.startUpdatingLocation()
            if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        default:
            access = .denied
            stop()
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in self.apply(s) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        Task { @MainActor in self.location = last }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.heading = h }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        // Location Services switched off for the whole phone arrives here as "denied", whatever the app's own setting
        // says. Any other error (no fix yet, a passing glitch) is left alone: Core Location keeps trying.
        guard let code = (error as? CLError)?.code, code == .denied else { return }
        Task { @MainActor in
            self.access = .denied
            self.stop()
        }
    }
}

struct SkyView: View {
    /// Screenshot runs and previews: made-up planes over San Francisco, no location and no network.
    var sample: Bool

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var sensors = SkySensors()

    @State private var planes: [SkyPlane] = []
    @State private var loadedOnce = false
    /// Why the last ask of adsb.fi brought no answer; nil once one comes.
    @State private var problem: SkyFeedProblem?
    /// Bumped by "Try again" to ask at once instead of waiting out the back-off.
    @State private var retries = 0
    /// When the screen opened, to tell when finding your position is taking a while.
    @State private var openedAt = Date()
    /// Failed requests in a row, for the back-off.
    @State private var failures = 0
    @State private var updatedAt: Date?
    @State private var selectedID: String?
    /// The last two minutes of positions seen for each plane, only while this screen is open.
    @State private var trails = SkyTrails()
    /// The clock the list, the card and the heads-up go by: ticks each second while the screen is in front.
    @State private var clock = Date()
    /// Sample runs stand still at the moment they opened, so screenshots are steady.
    @State private var sampleNow = SkyShot.day ?? Date()
    /// The plane about to pass over you, while its banner shows.
    @State private var headsUp: SkyPass?
    @State private var headsUpShownAt = Date.distantPast
    /// Planes already announced, so each gets one banner and one tap.
    @State private var announced: Set<String> = []
    // Plane details and the camera view (SkyPlaneDetailView, SkyARView).
    @State private var detail: SkySighting?
    @State private var showAR = false
    @State private var detailAfterAR: String?
    @State private var trackAfterDetail: UUID?
    /// The round sky chart or the map.
    @State private var mode: SkyMode
    /// Screenshot runs: scrolls the screen to this part once it's drawn.
    @State private var scrollTarget: String?
    /// The kind of plane picked in the chips over the chart; nil for all. Kept only while this screen is open.
    @State private var group: SkyPlaneGroup?

    init(sample: Bool = false) {
        self.sample = sample
        _mode = State(initialValue: sample ? (SkyShot.mode ?? .sky) : .sky)
        _group = State(initialValue: sample ? SkyShot.group : nil)
    }

    private var miles: Bool { model.settings.usesMiles }

    private var observer: Coord? {
        if sample { return SkySample.observer }
        guard let l = sensors.location else { return nil }
        return Coord(lat: l.coordinate.latitude, lon: l.coordinate.longitude)
    }

    private var observerAltitudeM: Double {
        guard !sample, let l = sensors.location, l.verticalAccuracy >= 0 else { return 0 }
        return max(0, l.altitude)
    }

    private var heading: Double? { sample ? SkySample.heading : sensors.heading }

    private var active: Bool { scenePhase == .active }

    /// The chart stops gliding planes when nobody can see it move.
    private var chartPaused: Bool { sample || reduceMotion || !active || detail != nil || showAR }

    /// The planes as the list shows them now (for the details sheet and the camera view).
    private var currentSightings: [SkySighting] { sightings(at: listTime) }

    /// The planes as seen at `time`, each moved on from its last report by dead reckoning.
    private func sightings(at time: Date) -> [SkySighting] {
        if sample { return SkySample.sightings(now: sampleNow) }
        guard let o = observer else { return [] }
        let moved = SkyMotion.project(planes, to: time)
        return SkyRoutes.attach(SkyGeometry.overhead(moved, from: o, observerAltitudeM: observerAltitudeM, now: time),
                                flights: model.flights, now: time)
    }

    /// The time the list and card show. Under Reduce Motion planes stay where adsb.fi last put them and jump with each
    /// answer, instead of gliding.
    private var listTime: Date {
        if sample { return sampleNow }
        return reduceMotion ? (updatedAt ?? clock) : clock
    }

    /// The time a chart frame shows: the frame's own time while planes glide, else the list's.
    private func frameTime(_ date: Date) -> Date {
        if sample || reduceMotion { return listTime }
        return date
    }

    private var shownTrails: SkyTrails { sample ? SkySample.trails(now: sampleNow) : trails }

    /// Refetch when you move about a kilometre, when adsb.fi is switched on or off, and when the app comes back to the
    /// front (nothing is asked while it's in the background).
    private var refreshKey: String {
        guard let o = observer else { return "none-\(model.settings.useADSBFi)-\(active)" }
        return "\(Int((o.lat * 100).rounded()))-\(Int((o.lon * 100).rounded()))-\(model.settings.useADSBFi)-\(active)-\(retries)"
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        content
                        credit
                    }
                    .padding(16)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .background(Theme.ground.ignoresSafeArea())
                // Pinned above the scroll, so it shows wherever you are on the screen and covers nothing.
                .safeAreaInset(edge: .top, spacing: 0) { headsUpBanner }
                .sensoryFeedback(.impact(weight: .light), trigger: headsUp?.planeID) { _, new in new != nil && !sample }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    proxy.scrollTo(target, anchor: .top)
                }
            }
            .navigationTitle(String(localized: "What's that plane?"))
            .navigationBarTitleDisplayMode(.inline)
            // A solid bar: the list scrolling up doesn't show through the title half legible.
            .toolbarBackground(Theme.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button { showAR = true } label: {
                        Label(String(localized: "Camera view"), systemImage: "camera.viewfinder")
                    }
                    .accessibilityHint(String(localized: "Shows the planes over the live camera picture"))
                }
            }
        }
        .task {
            if sample {
                if model.settings.skyHeadsUp, let p = SkySample.headsUp(now: sampleNow) {
                    headsUp = p
                    headsUpShownAt = sampleNow
                }
                try? await Task.sleep(nanoseconds: 800_000_000)
                if SkyShot.showList {
                    scrollTarget = SkyShot.listAnchor
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }
                if let want = SkyDetailSample.callsign {
                    detail = currentSightings.first { $0.plane.callsign == want }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                ScreenshotScenario.markReady()
            } else {
                sensors.start()
            }
        }
        .onDisappear { if !sample { sensors.stop() } }
        // Location and compass rest while the app is in the background, and pick up again when it's back in front.
        .onChange(of: scenePhase) { _, phase in
            guard !sample else { return }
            if phase == .background {
                sensors.stop()
            } else if phase == .active {
                sensors.start()
            }
        }
        .task(id: refreshKey) { await refreshLoop() }
        .task(id: active) { await tickLoop() }
        .sheet(item: $detail, onDismiss: openTrackedFlight) { d in
            SkyPlaneDetailView(sighting: currentSightings.first { $0.id == d.id } ?? d, observer: observer, miles: miles,
                               sample: sample) { id in
                trackAfterDetail = id
                detail = nil
            }
            .environmentObject(model)
        }
        .fullScreenCover(isPresented: $showAR, onDismiss: openDetailAfterAR) {
            SkyARView(sightings: currentSightings, miles: miles) { id in detailAfterAR = id }
        }
    }

    /// "Track this flight" in the details: open that flight and close the sky view.
    private func openTrackedFlight() {
        guard let id = trackAfterDetail else { return }
        trackAfterDetail = nil
        model.selectedFlightID = id
        dismiss()
    }

    /// A plane tapped in the camera view: show its details once the camera view has closed.
    private func openDetailAfterAR() {
        guard let id = detailAfterAR else { return }
        detailAfterAR = nil
        selectedID = id
        detail = currentSightings.first { $0.id == id }
    }

    // MARK: States

    @ViewBuilder private var content: some View {
        let list = sightings(at: listTime)
        if !sample && !model.settings.useADSBFi {
            notice("antenna.radiowaves.left.and.right.slash",
                   String(localized: "Live positions are switched off, so Keepsky can't see the planes over you. Turning them on asks adsb.fi, a free community service, for the planes around where you are."),
                   button: String(localized: "Turn on live positions")) {
                model.settings.useADSBFi = true
            }
        } else if !sample && sensors.access == .denied {
            notice("location.slash", String(localized: "Keepsky needs your location to find the planes over you. It's used only while this screen is open."),
                   settingsLink: true)
        } else if observer == nil || (!loadedOnce && !sample) {
            waiting
        } else if list.isEmpty {
            emptySky
        } else {
            sky(list)
        }
    }

    /// Finding your position, then asking for the planes around it. When the first fix is slow (indoors, say), a
    /// second line says what helps.
    private var waiting: some View {
        let slow: Bool = observer == nil && !sample && sensors.access == .allowed
            && SkyFeed.fixIsSlow(openedAt: openedAt, now: clock, hasFix: false)
        return VStack(spacing: 10) {
            ProgressView()
            Text(observer == nil ? String(localized: "Finding where you are…") : String(localized: "Looking for planes near you…"))
                .font(.footnote).foregroundStyle(Theme.muted)
            if slow {
                Text(String(localized: "Still finding where you are. Near a window or outside, this goes faster."))
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .multilineTextAlignment(.center)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.horizontal, 12)
        .keepskyAnimation(Theme.Motion.smooth, value: slow)
    }

    /// No planes to show: an empty sky, or no answer from adsb.fi, each with what happens next.
    @ViewBuilder private var emptySky: some View {
        switch problem {
        case .unreachable?:
            notice("wifi.exclamationmark",
                   String(localized: "Can't reach the live plane data right now. Check your connection, or try again."),
                   button: String(localized: "Try again")) { retryNow(showWaiting: true) }
        case .busy?:
            notice("hourglass", String(localized: "The live plane data is busy right now. Keepsky will ask again shortly."))
        case nil:
            notice("cloud.sun", SkyText.noPlanes(miles: miles))
        }
    }

    /// Asks adsb.fi again at once, instead of waiting out the back-off. From the empty sky, the spinner shows until
    /// the answer comes, so the tap visibly does something; over the chart, the planes stay put meanwhile.
    private func retryNow(showWaiting: Bool = false) {
        if showWaiting { loadedOnce = false }
        failures = 0
        retries += 1
    }

    private func notice(_ symbol: String, _ text: String, button: String? = nil, settingsLink: Bool = false,
                        action: @escaping () -> Void = {}) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(Theme.sky)
                .accessibilityHidden(true)
            Text(text).font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let button {
                Button(action: action) {
                    Text(button).font(.body.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .tint(Theme.sky)
            }
            if settingsLink, let url = URL(string: UIApplication.openSettingsURLString) {
                Link(String(localized: "Open Settings"), destination: url)
                    .font(.body.weight(.semibold))
            }
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.horizontal, 12)
    }

    /// Notes over the chart: the planes shown are only where they were last seen, or only a rough location was
    /// allowed. Neither shows in sample runs.
    @ViewBuilder private var statusNotes: some View {
        if !sample, let p = problem, SkyFeed.showsStaleNote(problem: p, lastAnswer: updatedAt, now: clock) {
            SkyStatusNote(symbol: p == .busy ? "hourglass" : "wifi.exclamationmark",
                          text: p == .busy
                            ? String(localized: "The live plane data is busy. The planes shown are where they were last seen.")
                            : String(localized: "Can't reach the live plane data. The planes shown are where they were last seen."),
                          tint: Theme.warn,
                          actionTitle: p == .unreachable ? String(localized: "Try again") : nil,
                          action: { retryNow() })
        }
        if !sample && !sensors.precise {
            SkyStatusNote(symbol: "location.circle",
                          text: String(localized: "Precise location is off, so planes can sit a little out of place on the chart and the map."),
                          tint: Theme.muted,
                          settingsLink: true)
        }
    }

    @ViewBuilder private func sky(_ all: [SkySighting]) -> some View {
        // The chips count every plane about; the chart, map, card and list show the kind picked.
        let counts: [SkyPlaneGroup: Int] = SkyPlaneFilter.counts(all.map(\.plane))
        let chips: [SkyPlaneGroup] = SkyPlaneFilter.chips(counts)
        let shownGroup: SkyPlaneGroup? = SkyPlaneFilter.effective(group, counts: counts)
        let list: [SkySighting] = SkyPlaneFilter.apply(all, group: shownGroup)
        // Heading up turns the chart with you; under Reduce Motion it stays north up and only the facing mark moves.
        let chartHeading = (heading != nil && !reduceMotion) ? (heading ?? 0) : 0
        let focus = list.first { $0.id == selectedID } ?? heading.flatMap { SkyGeometry.ahead(list, heading: $0) }
        let phase = observer.map { SkyPhase.of(sunElevationDeg: SkyChart.sun(observer: $0, date: listTime).elevationDeg) }

        Picker(String(localized: "Sky or map"), selection: $mode) {
            Text(String(localized: "Sky", comment: "Sky view mode: the round chart of the sky over you")).tag(SkyMode.sky)
            Text(String(localized: "Map")).tag(SkyMode.map)
        }
        .pickerStyle(.segmented)
        .frame(maxWidth: 420)
        .sensoryFeedback(.selection, trigger: mode)
        .accessibilityHint(String(localized: "Shows the planes on the sky chart or on a map around you"))

        if !chips.isEmpty {
            SkyFilterBar(groups: chips, counts: counts, selected: shownGroup) { g in
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                    group = g
                }
            }
            .sensoryFeedback(.selection, trigger: group)
        }

        statusNotes

        if mode == .map, let o = observer {
            SkyMapView(sightings: list, trails: shownTrails, observer: o, facing: heading, now: listTime, miles: miles,
                       focusID: focus?.id) { id in
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                    selectedID = id
                }
                detail = list.first { $0.id == id }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Map of the planes around you"))
            .accessibilityValue(SkyText.chartValue(count: list.count, miles: miles, phase: nil))
        } else {
            // Planes glide between answers, about 20 frames a second; paused under Reduce Motion, in sample runs, in
            // the background and while the plane details or the camera view cover the chart.
            TimelineView(.animation(minimumInterval: 1.0 / 20, paused: chartPaused)) { ctx in
                let t = frameTime(ctx.date)
                let shown: [SkySighting] = SkyPlaneFilter.apply(sightings(at: t), group: shownGroup)
                if let o = observer {
                    SkyWorldView(sightings: shown, trails: shownTrails, observer: o, facing: heading, now: t, focusID: focus?.id) { id in
                        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                            selectedID = selectedID == id ? nil : id
                        }
                        detail = list.first { $0.id == id }
                    }
                } else {
                SkyDome(sightings: shown, trails: shownTrails, observer: observer,
                        observerAltitudeM: observerAltitudeM, now: t,
                        chartHeading: chartHeading, facing: heading, focusID: focus?.id, miles: miles) { id in
                    withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                        selectedID = selectedID == id ? nil : id
                    }
                    detail = list.first { $0.id == id }
                }
                }
            }
            .frame(maxWidth: 560)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Sky chart"))
            .accessibilityValue(SkyText.chartValue(count: list.count, miles: miles, phase: phase))
        }

        SkyLegend(showsMilitary: counts[.military] != nil)

        // Picking or turning to another plane swaps the card with a short spring (a fade under Reduce Motion).
        Group {
            if let f = focus {
                SkyFocusCard(sighting: f, isAhead: selectedID == nil, miles: miles)
                    .id(f.id)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            } else if heading == nil {
                Text(String(localized: "This device has no compass, so the chart is drawn with north at the top."))
                    .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            } else {
                Text(String(localized: "Turn to face a plane on the chart, or tap one, to see where it's going."))
                    .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
        }
        .keepskyAnimation(Theme.Motion.snappy, value: focus?.id)

        VStack(alignment: .leading, spacing: 0) {
            Text(String(localized: "Nearest first"))
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 8)
            ForEach(list) { s in
                Button {
                    withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                        selectedID = selectedID == s.id ? nil : s.id
                    }
                    detail = s
                } label: {
                    SkyRow(sighting: s, heading: heading, selected: s.id == focus?.id, miles: miles)
                }
                .buttonStyle(.plain)
                if s.id != list.last?.id { Divider().overlay(Theme.line) }
            }
        }
        .padding(16)
        .skyCard()
        .id(SkyShot.listAnchor)
    }

    private var credit: some View {
        VStack(spacing: 4) {
            Link(String(localized: "Aircraft positions: adsb.fi open data"), destination: ADSBNetwork.adsbFi.homepage)
                .font(.footnote.weight(.semibold))
                .accessibilityHint(String(localized: "Opens the adsb.fi website in your browser"))
            if let t = updatedAt {
                Text(String(localized: "Updated \(Fmt.ago(t))"))
                    .font(.caption2).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Heads-up

    @ViewBuilder private var headsUpBanner: some View {
        if let p = headsUp {
            let left = max(0, p.inSeconds - (sample ? sampleNow : clock).timeIntervalSince(headsUpShownAt))
            SkyHeadsUpBanner(text: SkyText.headsUp(callsign(of: p.planeID), seconds: left)) {
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { headsUp = nil }
            } onSelect: {
                withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                    selectedID = p.planeID
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(Theme.ground)
            .transition(reduceMotion ? AnyTransition.opacity : AnyTransition.move(edge: .top).combined(with: .opacity))
        }
    }

    /// Shows the banner for the next plane about to pass over you, and takes it down once the plane has gone by.
    private func checkHeadsUp(now: Date) {
        if let p = headsUp, now.timeIntervalSince(headsUpShownAt) > min(20, p.inSeconds + 6) {
            withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { headsUp = nil }
        }
        guard headsUp == nil, model.settings.skyHeadsUp, let o = observer,
              let next = SkyMotion.nextHeadsUp(planes, observer: o, observerAltitudeM: observerAltitudeM, now: now,
                                               announced: announced) else { return }
        announced.insert(next.planeID)
        headsUpShownAt = now
        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { headsUp = next }
        UIAccessibility.post(notification: .announcement,
                             argument: SkyText.headsUp(callsign(of: next.planeID), seconds: next.inSeconds))
    }

    /// The callsign to name a plane by, or its address when it sends none.
    private func callsign(of id: String) -> String {
        let pool = sample ? SkySample.planes(now: sampleNow) : planes
        let match = pool.first(where: { $0.id == id })
        return match?.callsign ?? id.uppercased()
    }

    // MARK: Data

    /// Asks adsb.fi about every 5 s while the screen is open and in front, backing off after failures. The shared
    /// spacer still keeps every adsb.fi request at least a second apart.
    private func refreshLoop() async {
        guard !sample, active, model.settings.useADSBFi, let o = observer else { return }
        while !Task.isCancelled {
            switch await SkyTraffic.fetch(around: o) {
            case .planes(let found):
                planes = found
                problem = nil
                failures = 0
                updatedAt = .now
                trails.record(found, now: .now)
            case .failed(let why):
                problem = why
                failures += 1
            }
            if Task.isCancelled { return }
            loadedOnce = true
            let wait = SkyTraffic.nextDelay(failures: failures)
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        }
    }

    /// Moves the list's clock on each second and checks for a plane about to pass over you.
    private func tickLoop() async {
        guard !sample, active else { return }
        while !Task.isCancelled {
            let now = Date()
            clock = now
            checkHeadsUp(now: now)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }
}

// MARK: - Sky chart

// The chart, the map and the plane outlines are in SkyChartViews.swift.

/// Colours for the sky chart. Each height band also has its own shape (`SkyBandShape`) and a key in words.
enum SkyPalette {
    /// Violet for planes up at cruise, apart from the magenta kept for your own flights.
    static let high = Theme.dyn(0x5B3FC4, 0xB4A2FF)

    static func color(_ band: SkyAltitudeBand?) -> Color {
        switch band {
        case .low?: return Theme.warn
        case .mid?: return Theme.sky
        case .high?: return high
        case nil: return Color.primary
        }
    }

    /// Your own flight stays magenta; every other plane takes its height band's colour.
    static func tint(for s: SkySighting) -> Color {
        if s.route?.isYours == true { return Theme.route }
        return color(SkyAltitudeBand.of(s.plane.altitudeFt))
    }
}

/// The shape for a height band: a circle low down, a square in the middle, a diamond up high.
struct SkyBandShape: Shape {
    var band: SkyAltitudeBand?

    func path(in rect: CGRect) -> Path {
        switch band {
        case .mid?:
            let inset = rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
            return RoundedRectangle(cornerRadius: inset.width * 0.2, style: .continuous).path(in: inset)
        case .high?:
            var p = Path()
            p.move(to: CGPoint(x: rect.midX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            p.closeSubpath()
            return p
        case .low?, nil:
            return Circle().path(in: rect)
        }
    }
}

/// The key under the chart or map, as one compact card: the height bands (colour and shape) with what the small
/// arrows mean on one side, the outlines by size on the other. Stacks into one column when the two don't fit side by
/// side, as at the larger text sizes.
private struct SkyLegend: View {
    /// Adds the shield that marks military planes, while any are about.
    var showsMilitary = false

    /// The column the swatches and outlines sit in, so every name lines up.
    private static let iconWidth: CGFloat = 20

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 24) {
                heights
                sizes
            }
            VStack(alignment: .leading, spacing: 16) {
                heights
                sizes
            }
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SkyText.legendSpoken(military: showsMilitary))
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .textCase(.uppercase)
            .font(.caption2.weight(.semibold))
            .kerning(0.8)
            .foregroundStyle(Theme.muted)
    }

    private var heights: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading(String(localized: "Height"))
            ForEach(SkyAltitudeBand.allCases, id: \.self) { b in
                HStack(spacing: 8) {
                    ZStack {
                        SkyBandShape(band: b).fill(SkyPalette.color(b).opacity(0.22))
                        SkyBandShape(band: b).stroke(SkyPalette.color(b), lineWidth: 1.5)
                    }
                    .frame(width: 11, height: 11)
                    .frame(width: Self.iconWidth)
                    Text(SkyText.band(b)).monospacedDigit().fixedSize()
                }
            }
            HStack(spacing: 8) {
                HStack(spacing: 1) {
                    Image(systemName: "arrow.up")
                    Image(systemName: "arrow.down")
                }
                .font(.system(size: 9, weight: .heavy))
                .frame(width: Self.iconWidth)
                Text(String(localized: "Climbing, descending")).fixedSize()
            }
        }
    }

    /// Each outline and the size of plane it stands for.
    private var sizes: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading(String(localized: "Size"))
            ForEach(SkyAircraftCategory.allCases, id: \.self) { c in
                HStack(spacing: 8) {
                    SkyAircraftGlyph(category: c, tint: Theme.muted)
                        .frame(width: 6 + CGFloat(c.markerSize) / 3, height: 6 + CGFloat(c.markerSize) / 3)
                        .frame(width: Self.iconWidth)
                    Text(SkyText.category(c)).fixedSize()
                }
            }
            if showsMilitary {
                HStack(spacing: 8) {
                    Image(systemName: "shield.fill")
                        .font(.system(size: 10, weight: .bold))
                        .frame(width: Self.iconWidth)
                    Text(SkyText.group(.military)).fixedSize()
                }
            }
        }
    }
}

/// A short note over the chart: the live data is stuck, or only a rough location was allowed. Calm rather than
/// alarming, with the one thing to do about it.
private struct SkyStatusNote: View {
    var symbol: String
    var text: String
    var tint: Color
    var actionTitle: String? = nil
    var action: () -> Void = {}
    var settingsLink = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let actionTitle {
                    Button(action: action) {
                        Text(actionTitle).font(.footnote.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.sky)
                }
                if settingsLink, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(String(localized: "Open Settings"), destination: url)
                        .font(.footnote.weight(.semibold))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard(radius: 14)
        .accessibilityElement(children: .contain)
    }
}

/// "Look up": a plane is about to pass nearly over you. Tap it to pick that plane; the cross puts it away.
private struct SkyHeadsUpBanner: View {
    var text: String
    var onClose: () -> Void
    var onSelect: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onSelect) {
                HStack(spacing: 10) {
                    Image(systemName: "binoculars.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.sky)
                        .accessibilityHidden(true)
                    Text(text)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Shows this plane on the card below the chart"))
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Dismiss"))
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: 520)
        .skyCard(stroke: Theme.sky.opacity(0.7))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
    }
}

// MARK: - Card and rows

/// The plane you face (or tapped): callsign, airline and type, height, distance and where it's going.
private struct SkyFocusCard: View {
    var sighting: SkySighting
    var isAhead: Bool
    var miles: Bool

    var body: some View {
        let p = sighting.plane
        VStack(alignment: .leading, spacing: 12) {
            Label(isAhead ? String(localized: "Ahead of you") : String(localized: "Selected plane"),
                  systemImage: isAhead ? "location.north.line.fill" : "hand.tap")
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: p.callsign ?? p.id.uppercased())
                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                Spacer()
            }
            if let who = whoLine {
                Text(verbatim: who).font(.subheadline).foregroundStyle(.secondary)
            }
            if let r = sighting.route {
                HStack(spacing: 8) {
                    Text(verbatim: "\(r.from) → \(r.to)")
                        .font(.system(.title3, design: .rounded).weight(.heavy))
                        .foregroundStyle(r.isYours ? Theme.route : Theme.sky)
                    Text(SkyText.routeOwner(r)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            HStack(spacing: 0) {
                stat(String(localized: "Altitude"), SkyText.altitude(p.altitudeFt),
                     symbol: SkyTrend.of(p.verticalRateFpm).map { $0 == .climbing ? "arrow.up" : "arrow.down" })
                stat(String(localized: "Distance"), Fmt.walkDistance(meters: sighting.groundKm * 1_000, miles: miles))
                stat(String(localized: "Above horizon"), SkyText.elevation(sighting.elevationDeg))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .skyCard(stroke: (sighting.route?.isYours ?? false) ? Theme.route.opacity(0.6) : Theme.line)
        .accessibilityElement(children: .combine)
    }

    /// Who flies it and what it is in words, e.g. "United Airlines · Boeing 737-800" (never the type code "B738").
    private var whoLine: String? {
        var parts: [String] = []
        if let a = sighting.airlineName ?? sighting.plane.registration { parts.append(a) }
        if let words = AircraftTypeNames.name(for: sighting.plane.typeCode) { parts.append(words) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func stat(_ label: String, _ value: String, symbol: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
            HStack(spacing: 3) {
                Text(value).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 11, weight: .heavy)).foregroundStyle(Theme.sky)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SkyRow: View {
    var sighting: SkySighting
    var heading: Double?
    var selected: Bool
    var miles: Bool

    var body: some View {
        let p = sighting.plane
        let tint = SkyPalette.tint(for: sighting)
        let category = SkyAircraftCategory.of(typeCode: p.typeCode)
        // Outlines and the arrow turn the way the chart does: from where you face when there's a compass, else north up.
        let track = heading.map { SkyGeometry.screenTrack(p.trackDeg ?? 0, heading: $0) } ?? (p.trackDeg ?? 0)
        let arrow = heading.map { SkyGeometry.relativeBearing(sighting.bearingDeg, heading: $0) } ?? sighting.bearingDeg
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tint.opacity(selected ? 0.22 : 0.11))
                SkyAircraftGlyph(category: category, tint: tint)
                    .frame(width: min(32, CGFloat(category.markerSize)), height: min(32, CGFloat(category.markerSize)))
                    .rotationEffect(.degrees(track))
            }
            .frame(width: 46, height: 46)
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(tint, lineWidth: 1.5)
                }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(verbatim: p.callsign ?? p.id.uppercased())
                        .font(.system(.body, design: .rounded).weight(.bold))
                        .lineLimit(1)
                    if isMilitary {
                        Image(systemName: "shield.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    HStack(spacing: 2) {
                        Text(SkyText.altitude(p.altitudeFt))
                            .font(.system(.subheadline, design: .rounded).weight(.semibold)).monospacedDigit()
                            .foregroundStyle(tint)
                        if let t = SkyTrend.of(p.verticalRateFpm) {
                            Image(systemName: t == .climbing ? "arrow.up" : "arrow.down")
                                .font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(tint)
                        }
                    }
                    .fixedSize()
                }
                HStack(spacing: 6) {
                    Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    if let kt = p.groundSpeedKt {
                        Text(SkyDetailText.speed(knots: kt, miles: miles))
                            .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                            .fixedSize()
                    }
                }
                HStack(spacing: 6) {
                    SkySideBar(sighting: sighting, tint: tint)
                        .frame(width: 58, height: 16)
                    Image(systemName: "location.north.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(selected ? Theme.sky : Theme.muted)
                        .rotationEffect(.degrees(arrow))
                    Text(SkyText.distanceBearing(groundKm: sighting.groundKm, bearingDeg: sighting.bearingDeg, miles: miles))
                        .font(.caption).monospacedDigit()
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(SkyText.elevation(sighting.elevationDeg))
                        .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
                        .fixedSize()
                }
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SkyText.spoken(sighting, miles: miles))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var isMilitary: Bool { SkyPlaneGroup.of(sighting.plane) == .military }

    /// Where it's going when known, the model in words, and who flies it.
    private var subtitle: String {
        SkyText.rowSubtitle(route: sighting.route.map { "\($0.from) → \($0.to)" }, airline: sighting.airlineName,
                            registration: sighting.plane.registration, callsign: sighting.plane.callsign,
                            typeCode: sighting.plane.typeCode)
    }
}

/// Words for the sky view.
enum SkyText {
    /// A list row's second line: "SFO → NRT · Boeing 787-9 · Vela Airlines", "United Airlines · Boeing 737 MAX 8",
    /// or the plane's size ("Light aircraft") when nothing else is known. The model in words stands in for the ICAO
    /// type code ("B789"), which means nothing to most people.
    static func rowSubtitle(route: String?, airline: String?, registration: String?, callsign: String?, typeCode: String?) -> String {
        var parts: [String] = []
        if let r = route, !r.isEmpty { parts.append(r) }
        if let words = AircraftTypeNames.name(for: typeCode) { parts.append(words) }
        if let a = airline, !a.isEmpty { parts.append(a) } else if let reg = registration, !reg.isEmpty, reg != callsign { parts.append(reg) }
        if parts.isEmpty { parts.append(category(SkyAircraftCategory.of(typeCode: typeCode))) }
        return parts.joined(separator: " · ")
    }

    static func altitude(_ ft: Double?) -> String {
        guard let ft else { return String(localized: "Altitude unknown") }
        return String(localized: "\(Fmt.number((ft / 100).rounded() * 100)) ft", comment: "Altitude in feet, e.g. 11,500 ft")
    }

    static func elevation(_ deg: Double) -> String {
        if deg < 0 { return String(localized: "Below the horizon") }
        return String(localized: "\(Fmt.number(deg.rounded()))° up", comment: "Angle above the horizon, e.g. 25° up")
    }

    static func direction(_ bearing: Double) -> String {
        switch SkyGeometry.compassPoint(bearing) {
        case 0: return String(localized: "To the north")
        case 1: return String(localized: "To the northeast")
        case 2: return String(localized: "To the east")
        case 3: return String(localized: "To the southeast")
        case 4: return String(localized: "To the south")
        case 5: return String(localized: "To the southwest")
        case 6: return String(localized: "To the west")
        default: return String(localized: "To the northwest")
        }
    }

    static func routeOwner(_ r: SkyRoute) -> String {
        if let name = r.friendName { return String(localized: "\(name)'s flight \(r.flightNumber)") }
        return String(localized: "Your flight \(r.flightNumber)")
    }

    static func trend(_ t: SkyTrend) -> String {
        switch t {
        case .climbing: return String(localized: "Climbing")
        case .descending: return String(localized: "Descending")
        case .level: return String(localized: "Level flight")
        }
    }

    /// The words for a height band in the chart's key.
    static func band(_ b: SkyAltitudeBand) -> String {
        let mid = Fmt.number(SkyAltitudeBand.midFloorFt)
        let high = Fmt.number(SkyAltitudeBand.highFloorFt)
        switch b {
        case .low: return String(localized: "Under \(mid) ft", comment: "Height band in the sky chart's key, e.g. Under 10,000 ft")
        case .mid: return String(localized: "\(mid)–\(high) ft", comment: "Height band in the sky chart's key, e.g. 10,000–25,000 ft")
        case .high: return String(localized: "Over \(high) ft", comment: "Height band in the sky chart's key, e.g. Over 25,000 ft")
        }
    }

    /// What VoiceOver reads for the chart's key, with the military shield while any military planes are about.
    static func legendSpoken(military: Bool) -> String {
        let shield: String = military ? " " + String(localized: "A shield marks military planes.") : ""
        return legendBase + shield
    }

    private static var legendBase: String {
        let shapes = [String(localized: "circle"), String(localized: "square"), String(localized: "diamond")]
        let bands = zip(SkyAltitudeBand.allCases, shapes).map { b, shape in
            String(localized: "\(shape): \(band(b))", comment: "One entry of the sky chart's key, e.g. circle: Under 10,000 ft")
        }
        let sizes: String = ListFormatter.localizedString(byJoining: SkyAircraftCategory.allCases.map { category($0) })
        return String(localized: "Height key") + ". " + bands.joined(separator: ", ") + ". "
            + String(localized: "Arrows mark planes climbing or descending.") + " "
            + String(localized: "Outlines by size: \(sizes).", comment: "Sky chart key, e.g. Outlines by size: Light aircraft, Regional or business, Single-aisle and Twin-aisle.")
    }

    /// A kind of plane, on its filter chip.
    static func group(_ g: SkyPlaneGroup) -> String {
        switch g {
        case .airliner: return String(localized: "Airliners", comment: "Sky view filter chip: passenger and cargo airliners")
        case .business: return String(localized: "Business jets", comment: "Sky view filter chip: private business jets")
        case .privateLight: return String(localized: "Private", comment: "Sky view filter chip: private and light planes")
        case .helicopter: return String(localized: "Helicopters", comment: "Sky view filter chip")
        case .military: return String(localized: "Military", comment: "Sky view filter chip, and the mark on military planes")
        case .other: return String(localized: "Other planes", comment: "Sky view: planes of no known kind")
        }
    }

    /// What VoiceOver reads for a filter chip, e.g. "Helicopters, 2 planes".
    static func filterSpoken(_ title: String, count: Int) -> String {
        String(localized: "\(title), \(count) planes", comment: "Sky view filter chip read aloud, e.g. Helicopters, 2 planes")
    }

    /// The size of plane an outline stands for.
    static func category(_ c: SkyAircraftCategory) -> String {
        switch c {
        case .light: return String(localized: "Light aircraft")
        case .regional: return String(localized: "Regional or business")
        case .narrowbody: return String(localized: "Single-aisle")
        case .widebody: return String(localized: "Twin-aisle")
        }
    }

    /// How light the sky is, in the chart's corner.
    static func phase(_ p: SkyPhase) -> String {
        switch p {
        case .day: return String(localized: "Daylight")
        case .lowSun: return String(localized: "Low sun")
        case .twilight: return String(localized: "Twilight")
        case .night: return String(localized: "Night sky")
        }
    }

    static func phaseSymbol(_ p: SkyPhase) -> String {
        switch p {
        case .day: return "sun.max"
        case .lowSun: return "sunset"
        case .twilight: return "moon"
        case .night: return "moon.stars"
        }
    }

    /// The area shown: 25 nm in your units.
    static func range(miles: Bool) -> String {
        String(localized: "Within \(Fmt.distance(SkyChart.rangeKm, miles: miles))",
               comment: "How far out the sky chart and map look for planes, e.g. Within 46 km")
    }

    /// The empty sky, with the range in your units.
    static func noPlanes(miles: Bool) -> String {
        let d = Fmt.distance(SkyChart.rangeKm, miles: miles)
        return String(localized: "No planes within \(d) right now. Keepsky keeps looking while this screen is open.",
                      comment: "Sky view with no planes about, e.g. No planes within 46 km right now")
    }

    /// How far along the ground and which way, e.g. 9.0 km at 296°.
    static func distanceBearing(groundKm: Double, bearingDeg: Double, miles: Bool) -> String {
        let d = Fmt.walkDistance(meters: groundKm * 1_000, miles: miles)
        let b = Int(bearingDeg.rounded()) % 360
        return String(localized: "\(d) at \(b)°", comment: "Distance and compass bearing to a plane, e.g. 9.0 km at 296°")
    }

    /// What VoiceOver reads for the chart or map as a whole.
    static func chartValue(count: Int, miles: Bool, phase: SkyPhase?) -> String {
        var parts = [String(localized: "\(count) planes. The list below reads them nearest first."), range(miles: miles)]
        if let phase { parts.append(self.phase(phase)) }
        return parts.joined(separator: ". ")
    }

    /// The heads-up banner: a plane about to pass nearly over you.
    static func headsUp(_ name: String, seconds: Double) -> String {
        let s = Int(seconds.rounded())
        if s <= 2 { return String(localized: "Look up: \(name) is passing nearly overhead now") }
        return String(localized: "Look up: \(name) passes nearly overhead in about \(s) s",
                      comment: "Heads-up banner, e.g. Look up: UAL1544 passes nearly overhead in about 20 s")
    }

    /// What VoiceOver reads for a row.
    static func spoken(_ s: SkySighting, miles: Bool) -> String {
        var parts = [s.plane.callsign ?? s.plane.id.uppercased()]
        if let r = s.route { parts.append(String(localized: "from \(r.from) to \(r.to)")); parts.append(routeOwner(r)) }
        if let a = s.airlineName { parts.append(a) }
        if let t = s.plane.typeCode { parts.append(AircraftTypeNames.name(for: t) ?? t) }
        if SkyPlaneGroup.of(s.plane) == .military { parts.append(group(.military)) }
        parts.append(category(SkyAircraftCategory.of(typeCode: s.plane.typeCode)))
        parts.append(altitude(s.plane.altitudeFt))
        if let t = SkyTrend.of(s.plane.verticalRateFpm) { parts.append(trend(t)) }
        if let kt = s.plane.groundSpeedKt { parts.append(SkyDetailText.speed(knots: kt, miles: miles)) }
        parts.append(Fmt.walkDistance(meters: s.groundKm * 1_000, miles: miles))
        parts.append(direction(s.bearingDeg))
        parts.append(elevation(s.elevationDeg))
        return parts.joined(separator: ", ")
    }
}

/// The sky view's two ways of showing the planes.
enum SkyMode: String, CaseIterable, Hashable {
    case sky, map
}

// MARK: - Screenshot runs

/// `-keepsky.shot.skymode map` opens the sky view on the map; `-keepsky.shot.skylist YES` scrolls to the list;
/// `-keepsky.shot.skygroup` picks a filter chip.
enum SkyShot {
    static let listAnchor = "sky-list"

    static var mode: SkyMode? {
        guard ScreenshotScenario.isActive else { return nil }
        return UserDefaults.standard.string(forKey: "keepsky.shot.skymode").flatMap(SkyMode.init(rawValue:))
    }

    static var showList: Bool {
        ScreenshotScenario.isActive && UserDefaults.standard.bool(forKey: "keepsky.shot.skylist")
    }

    /// `-keepsky.shot.skyday YES` puts the sample sky in the middle of the local afternoon, whatever the time is.
    static var day: Date? {
        guard ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "keepsky.shot.skyday") else { return nil }
        let start = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 86_400).rounded(.down) * 86_400)
        return (0..<48).map { start.addingTimeInterval(Double($0) * 1_800) }.last { SkyChart.sun(observer: SkySample.observer, date: $0).elevationDeg > 21 }
    }

    /// `-keepsky.shot.skygroup military` (or airliner, business, private, helicopter) picks that filter chip.
    static var group: SkyPlaneGroup? {
        guard ScreenshotScenario.isActive, let raw = UserDefaults.standard.string(forKey: "keepsky.shot.skygroup") else {
            return nil
        }
        switch raw.lowercased() {
        case "airliner": return .airliner
        case "business": return .business
        case "private": return .privateLight
        case "helicopter": return .helicopter
        case "military": return .military
        default: return nil
        }
    }
}

/// `-keepsky.shot.sky YES` opens the sky view over the app with the sample planes.
private struct SkyViewShot: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $open) { SkyView(sample: true).environmentObject(model) }
            .task {
                guard ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "keepsky.shot.sky") else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                open = true
            }
    }
}

extension View {
    /// The sky view with sample planes, for screenshot runs (see `SkyViewShot`).
    func skyViewShot() -> some View { modifier(SkyViewShot()) }
}

// MARK: - Cards

/// The card surface used across the sky screens: the app's card colour with a hairline edge, so cards hold their
/// shape on the pale ground in light appearance as well as in dark.
private struct SkyCardModifier: ViewModifier {
    var radius: CGFloat
    var stroke: Color

    func body(content: Content) -> some View {
        content
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(stroke, lineWidth: 1)
            }
    }
}

extension View {
    /// A sky screen card: `Theme.card`, an 18-point continuous corner and a 1-point edge (`Theme.line` unless given).
    func skyCard(radius: CGFloat = 18, stroke: Color = Theme.line) -> some View {
        modifier(SkyCardModifier(radius: radius, stroke: stroke))
    }
}
