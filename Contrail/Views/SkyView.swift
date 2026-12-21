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

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}

struct SkyView: View {
    /// Screenshot runs and previews: made-up planes over San Francisco, no location and no network.
    var sample: Bool

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @StateObject private var sensors = SkySensors()

    @State private var planes: [SkyPlane] = []
    @State private var loadedOnce = false
    @State private var failed = false
    @State private var updatedAt: Date?
    @State private var selectedID: String?
    // Plane details and the camera view (SkyPlaneDetailView, SkyARView).
    @State private var detail: SkySighting?
    @State private var showAR = false
    @State private var detailAfterAR: String?
    @State private var trackAfterDetail: UUID?

    init(sample: Bool = false) {
        self.sample = sample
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

    private var sightings: [SkySighting] {
        let now = Date()
        if sample { return SkySample.sightings(now: now) }
        guard let o = observer else { return [] }
        return SkyRoutes.attach(SkyGeometry.overhead(planes, from: o, observerAltitudeM: observerAltitudeM, now: now),
                                flights: model.flights, now: now)
    }

    /// Refetch when you move about a kilometre, or when adsb.fi is switched on or off.
    private var refreshKey: String {
        guard let o = observer else { return "none-\(model.settings.useADSBFi)" }
        return "\(Int((o.lat * 100).rounded()))-\(Int((o.lon * 100).rounded()))-\(model.settings.useADSBFi)"
    }

    var body: some View {
        NavigationStack {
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
            .navigationTitle(String(localized: "What's that plane?"))
            .navigationBarTitleDisplayMode(.inline)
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
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let want = SkyDetailSample.callsign {
                    detail = sightings.first { $0.plane.callsign == want }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
                ScreenshotScenario.markReady()
            } else {
                sensors.start()
            }
        }
        .onDisappear { if !sample { sensors.stop() } }
        .task(id: refreshKey) { await refreshLoop() }
        .sheet(item: $detail, onDismiss: openTrackedFlight) { d in
            SkyPlaneDetailView(sighting: sightings.first { $0.id == d.id } ?? d, observer: observer, miles: miles,
                               sample: sample) { id in
                trackAfterDetail = id
                detail = nil
            }
            .environmentObject(model)
        }
        .fullScreenCover(isPresented: $showAR, onDismiss: openDetailAfterAR) {
            SkyARView(sightings: sightings, miles: miles) { id in detailAfterAR = id }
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
        detail = sightings.first { $0.id == id }
    }

    // MARK: States

    @ViewBuilder private var content: some View {
        let list = sightings
        if !sample && !model.settings.useADSBFi {
            notice("antenna.radiowaves.left.and.right.slash",
                   String(localized: "Switch on “Live positions from adsb.fi” in Settings to see the planes over you."))
        } else if !sample && sensors.access == .denied {
            VStack(spacing: 12) {
                notice("location.slash", String(localized: "Contrail needs your location to find the planes over you. It's used only while this screen is open."))
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    Link(String(localized: "Open Settings"), destination: url)
                        .font(.body.weight(.semibold))
                }
            }
        } else if observer == nil || (!loadedOnce && !sample) {
            VStack(spacing: 10) {
                ProgressView()
                Text(observer == nil ? String(localized: "Finding where you are…") : String(localized: "Looking for planes near you…"))
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, minHeight: 220)
        } else if list.isEmpty {
            notice(failed ? "wifi.exclamationmark" : "cloud.sun",
                   failed ? String(localized: "Couldn't reach adsb.fi. Contrail tries again every few seconds.")
                          : String(localized: "No planes within 25 nm right now. Contrail keeps looking while this screen is open."))
        } else {
            sky(list)
        }
    }

    private func notice(_ symbol: String, _ text: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(Theme.sky)
                .accessibilityHidden(true)
            Text(text).font(.callout).multilineTextAlignment(.center).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
        .padding(.horizontal, 12)
    }

    @ViewBuilder private func sky(_ list: [SkySighting]) -> some View {
        // Heading up turns the chart with you; under Reduce Motion it stays north up and only the facing mark moves.
        let chartHeading = (heading != nil && !reduceMotion) ? (heading ?? 0) : 0
        let focus = list.first { $0.id == selectedID } ?? heading.flatMap { SkyGeometry.ahead(list, heading: $0) }
        SkyDome(sightings: list, chartHeading: chartHeading, facing: heading, focusID: focus?.id,
                reduceMotion: reduceMotion) { id in
            withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) {
                selectedID = selectedID == id ? nil : id
            }
            detail = list.first { $0.id == id }
        }
        .frame(maxWidth: 420)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Sky chart"))
        .accessibilityValue(String(localized: "\(list.count) planes. The list below reads them nearest first."))

        if let f = focus {
            SkyFocusCard(sighting: f, isAhead: selectedID == nil, miles: miles)
                .id(f.id)
                .transition(.opacity)
        } else if heading == nil {
            Text(String(localized: "This device has no compass, so the chart is drawn with north at the top."))
                .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        } else {
            Text(String(localized: "Turn to face a plane on the chart, or tap one, to see where it's going."))
                .font(.footnote).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }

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
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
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

    // MARK: Data

    private func refreshLoop() async {
        guard !sample, model.settings.useADSBFi, let o = observer else { return }
        while !Task.isCancelled {
            if let found = await SkyTraffic.planes(around: o) {
                planes = found
                failed = false
                updatedAt = .now
            } else {
                failed = true
            }
            loadedOnce = true
            try? await Task.sleep(nanoseconds: SkyTraffic.refreshSeconds * 1_000_000_000)
        }
    }
}

// MARK: - Sky chart

/// The round chart: rings at the horizon, 30° and 60° up; compass letters on the rim; each plane where it sits in
/// your sky, pointing along its track.
private struct SkyDome: View {
    var sightings: [SkySighting]
    var chartHeading: Double
    var facing: Double?
    var focusID: String?
    var reduceMotion: Bool
    var onTap: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            let r = side / 2 - 26
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ZStack {
                Circle().fill(
                    RadialGradient(colors: [Theme.sky.opacity(0.16), Theme.sky.opacity(0.04)], center: .center,
                                   startRadius: 0, endRadius: r))
                    .frame(width: r * 2, height: r * 2)
                    .position(c)
                ForEach([1.0, 2.0 / 3.0, 1.0 / 3.0], id: \.self) { f in
                    Circle()
                        .stroke(Theme.line, style: StrokeStyle(lineWidth: f == 1 ? 1.5 : 1, dash: f == 1 ? [] : [3, 5]))
                        .frame(width: r * 2 * f, height: r * 2 * f)
                        .position(c)
                }
                // Ring labels move round their ring to a spot no plane or callsign covers, or stay out.
                let markers = sightings.map {
                    SkyGeometry.chartPoint(bearingDeg: $0.bearingDeg, elevationDeg: $0.elevationDeg, heading: chartHeading, radius: r)
                }
                ForEach([60, 30], id: \.self) { deg in
                    if let p = SkyGeometry.ringLabelPoint(ringRadius: Double(r) * Double(90 - deg) / 90, markers: markers) {
                        Text(verbatim: "\(deg)°").font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                            .padding(.horizontal, 3)
                            .background(Theme.card.opacity(0.85), in: Capsule())
                            .position(x: c.x + p.x, y: c.y + p.y)
                    }
                }
                Circle().fill(Theme.muted).frame(width: 4, height: 4).position(c)

                ForEach(Array(cardinals.enumerated()), id: \.offset) { i, letter in
                    let p = SkyGeometry.chartPoint(bearingDeg: Double(i) * 90, elevationDeg: 0, heading: chartHeading, radius: r + 14)
                    Text(letter)
                        .font(.system(size: 13, weight: i == 0 ? .heavy : .semibold, design: .rounded))
                        .foregroundStyle(i == 0 ? Theme.route : Theme.muted)
                        .position(x: c.x + p.x, y: c.y + p.y)
                }

                if let h = facing {
                    // The way the top of the phone points: a cyan wedge on the rim.
                    let p = SkyGeometry.chartPoint(bearingDeg: h, elevationDeg: 0, heading: chartHeading, radius: r - 2)
                    Image(systemName: "arrowtriangle.up.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Theme.sky)
                        .rotationEffect(.degrees(SkyGeometry.relativeBearing(h, heading: chartHeading)))
                        .position(x: c.x + p.x, y: c.y + p.y)
                }

                ForEach(sightings) { s in
                    let p = SkyGeometry.chartPoint(bearingDeg: s.bearingDeg, elevationDeg: s.elevationDeg,
                                                   heading: chartHeading, radius: r)
                    SkyMarker(sighting: s, chartHeading: chartHeading, focused: s.id == focusID)
                        .position(x: c.x + p.x, y: c.y + p.y)
                        .onTapGesture { onTap(s.id) }
                }
            }
            .animation(reduceMotion ? nil : .linear(duration: 0.25), value: chartHeading)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var cardinals: [String] {
        [String(localized: "N", comment: "Compass letter: north"), String(localized: "E", comment: "Compass letter: east"),
         String(localized: "S", comment: "Compass letter: south"), String(localized: "W", comment: "Compass letter: west")]
    }
}

private struct SkyMarker: View {
    var sighting: SkySighting
    var chartHeading: Double
    var focused: Bool

    private var tint: Color {
        if let r = sighting.route { return r.isYours ? Theme.route : Theme.sky }
        return focused ? Theme.sky : Color.primary
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                if focused {
                    Circle().stroke(tint, lineWidth: 2).frame(width: 34, height: 34)
                }
                Image(systemName: "airplane")
                    .font(.system(size: focused ? 18 : 15, weight: .semibold))
                    .foregroundStyle(tint)
                    // The symbol points east; turn it to the track as seen on the chart.
                    .rotationEffect(.degrees(SkyGeometry.screenTrack(sighting.plane.trackDeg ?? 90, heading: chartHeading) - 90))
            }
            .frame(width: 36, height: 36)
            Text(verbatim: sighting.plane.callsign ?? sighting.plane.id.uppercased())
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(focused ? tint : Theme.muted)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(Theme.card.opacity(0.85), in: Capsule())
        }
        .contentShape(Rectangle())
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
                if let t = p.typeCode {
                    Text(verbatim: t)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.sky.opacity(0.16), in: Capsule())
                        .foregroundStyle(Theme.sky)
                }
            }
            if let a = sighting.airlineName ?? p.registration {
                Text(verbatim: a).font(.subheadline).foregroundStyle(.secondary)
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
                stat(String(localized: "Altitude"), SkyText.altitude(p.altitudeFt))
                stat(String(localized: "Distance"), Fmt.walkDistance(meters: sighting.groundKm * 1_000, miles: miles))
                stat(String(localized: "Above horizon"), SkyText.elevation(sighting.elevationDeg))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke((sighting.route?.isYours ?? false) ? Theme.route.opacity(0.6) : Theme.line, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption2).foregroundStyle(Theme.muted)
            Text(value).font(.system(.callout, design: .rounded).weight(.semibold)).monospacedDigit()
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
        // The arrow points the way to look: relative to where you face when there's a compass, otherwise from north.
        let arrow = heading.map { SkyGeometry.relativeBearing(sighting.bearingDeg, heading: $0) } ?? sighting.bearingDeg
        HStack(spacing: 12) {
            Image(systemName: "location.north.fill")
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(selected ? Theme.sky : Theme.muted)
                .rotationEffect(.degrees(arrow))
                .frame(width: 28, height: 28)
                .background(Theme.sky.opacity(selected ? 0.18 : 0.08), in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: p.callsign ?? p.id.uppercased())
                        .font(.system(.body, design: .rounded).weight(.bold))
                    if let t = p.typeCode {
                        Text(verbatim: t).font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                    }
                }
                Text(subtitle).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(SkyText.altitude(p.altitudeFt)).font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(Fmt.walkDistance(meters: sighting.groundKm * 1_000, miles: miles))
                    .font(.caption).foregroundStyle(Theme.muted).monospacedDigit()
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(SkyText.spoken(sighting, miles: miles))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var subtitle: String {
        var parts: [String] = []
        if let r = sighting.route { parts.append("\(r.from) → \(r.to)") }
        if let a = sighting.airlineName { parts.append(a) }
        parts.append(SkyText.direction(sighting.bearingDeg))
        parts.append(SkyText.elevation(sighting.elevationDeg))
        return parts.joined(separator: " · ")
    }
}

/// Words for the sky view.
enum SkyText {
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

    /// What VoiceOver reads for a row.
    static func spoken(_ s: SkySighting, miles: Bool) -> String {
        var parts = [s.plane.callsign ?? s.plane.id.uppercased()]
        if let r = s.route { parts.append(String(localized: "from \(r.from) to \(r.to)")); parts.append(routeOwner(r)) }
        if let a = s.airlineName { parts.append(a) }
        if let t = s.plane.typeCode { parts.append(t) }
        parts.append(altitude(s.plane.altitudeFt))
        parts.append(Fmt.walkDistance(meters: s.groundKm * 1_000, miles: miles))
        parts.append(direction(s.bearingDeg))
        parts.append(elevation(s.elevationDeg))
        return parts.joined(separator: ", ")
    }
}

// MARK: - Screenshot runs

/// `-contrail.shot.sky YES` opens the sky view over the app with the sample planes.
private struct SkyViewShot: ViewModifier {
    @EnvironmentObject var model: AppModel
    @State private var open = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $open) { SkyView(sample: true).environmentObject(model) }
            .task {
                guard ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "contrail.shot.sky") else { return }
                try? await Task.sleep(nanoseconds: 700_000_000)
                open = true
            }
    }
}

extension View {
    /// The sky view with sample planes, for screenshot runs (see `SkyViewShot`).
    func skyViewShot() -> some View { modifier(SkyViewShot()) }
}
