import SwiftUI
import MapKit

extension Coord {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

struct FlightMapView: View {
    var flight: Flight
    var now: Date
    var interactive = true
    /// Set to a gate string to fly the camera to that gate. Which side: the departure gate, or the arrival gate once the
    /// flight has landed or arrived. The view always resets it to nil when it has handled the request (found or not),
    /// so asking for the same gate twice works.
    @Binding var focusGate: String?
    @State private var satellite = false
    @State private var showNight = true
    @State private var camera: MapCameraPosition
    @State private var showTraffic = false
    @State private var traffic: [NearbyAircraft] = []
    @State private var following = false
    @State private var followHeadingUp = false
    /// Set once the follow button or a gate request has moved the camera, so the intro fly-in doesn't override it.
    @State private var cameraTouched = false
    @State private var gatePin: GatePin?
    @State private var gateMessage: String?
    @State private var smoother = PlaneSmoother()
    @State private var onScreen = true
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private struct GatePin: Equatable {
        var label: String
        var coord: Coord
    }

    init(flight: Flight, now: Date, interactive: Bool = true, focusGate: Binding<String?> = .constant(nil)) {
        self.flight = flight
        self.now = now
        self.interactive = interactive
        _focusGate = focusGate
        // Intro: start close to the departure airport, tilted; `fitRoute` then pulls back and settles on the whole route.
        _camera = State(initialValue: .camera(MapCamera(centerCoordinate: flight.departure.airport.coordinate.cl, distance: 25_000, heading: 0, pitch: 55)))
    }

    /// Rectangle that fits the whole great-circle route with some breathing room.
    private var routeRect: MKMapRect {
        var pts = GeoMath.greatCircle(flight.departure.airport.coordinate, flight.arrival.airport.coordinate, segments: 32)
        if let div = flight.divertedTo { pts.append(div.coordinate) }
        var rect = MKMapRect.null
        for p in pts {
            let mp = MKMapPoint(p.cl)
            rect = rect.union(MKMapRect(origin: mp, size: MKMapSize(width: 0, height: 0)))
        }
        if rect.isNull { return MKMapRect.world }
        let padX = max(rect.size.width * 0.25, 400_000)
        let padY = max(rect.size.height * 0.45, 400_000)
        return rect.insetBy(dx: -padX, dy: -padY)
    }

    private func fitRoute(animated: Bool, duration: Double = 1.2) {
        let target = MapCameraPosition.rect(routeRect)
        if animated && !reduceMotion {
            withAnimation(.smooth(duration: duration)) { camera = target }
        } else {
            withAnimation(Theme.Motion.reduced) { camera = target }
        }
    }

    // MARK: Render cadence

    /// Fine cadence only while it is visible and worth it. 15 Hz (not 60) keeps the cost low: the map content is
    /// rebuilt 15 times a second, each frame animated linearly to the next so the eye still sees continuous motion.
    /// Falls back to the old once-a-second tick under Reduce Motion, Low Power Mode, a backgrounded app, an off-screen map,
    /// or a non-interactive (thumbnail) map.
    private var smoothMotion: Bool {
        interactive && onScreen && scenePhase == .active && !reduceMotion && !lowPower && planeIsMoving
    }

    private var schedule: PlaneTimelineSchedule {
        PlaneTimelineSchedule(smooth: smoothMotion, period: planeIsMoving ? 1 : 30)
    }

    var body: some View {
        TimelineView(schedule) { ctx in
            let t = max(now, ctx.date)
            mapContent(at: t)
                .overlay(alignment: .topLeading) { honestyBadges(at: t) }
                // The map itself can't be read by VoiceOver, so it speaks a summary instead.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Flight map")
                .accessibilityValue(mapSummary(at: t))
                .accessibilityAddTraits(.updatesFrequently)
                .onChange(of: ctx.date) { _, d in followTick(max(now, d)) }
        }
        .onAppear { onScreen = true }
        .onDisappear { onScreen = false }
        .onReceive(NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)) { _ in
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        // Any pan, zoom or rotate by the user hands the camera back.
        .onChange(of: camera.positionedByUser) { _, byUser in
            if byUser { stopFollowing(announce: true) }
        }
        .task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !cameraTouched, !camera.positionedByUser else { return }
            fitRoute(animated: true, duration: 1.8)
        }
        .task(id: focusGate) {
            if let g = focusGate { await focus(onGate: g) }
        }
        .task(id: gateMessage) {
            guard gateMessage != nil else { return }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { withAnimation(Theme.Motion.reduced) { gateMessage = nil } }
        }
        // Refresh every 20 s while the toggle is on and the map is on screen; the task is cancelled when it leaves.
        .task(id: trafficTaskID) {
            guard showTraffic, model.settings.useOpenSky else { return }
            let c = trafficCenter
            while !Task.isCancelled {
                await loadTraffic(around: c)
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
        .overlay(alignment: .topTrailing) {
            if interactive {
                VStack(spacing: 8) {
                    MapButton(icon: satellite ? "map" : "globe.americas.fill", label: satellite ? String(localized: "Map") : String(localized: "Satellite")) { satellite.toggle() }
                    MapButton(icon: showNight ? "sun.max" : "moon.stars", label: showNight ? String(localized: "Hide night") : String(localized: "Show night")) { showNight.toggle() }
                    if model.settings.useOpenSky {
                        MapButton(icon: "dot.radiowaves.left.and.right", label: String(localized: "Nearby traffic"), active: showTraffic) {
                            showTraffic.toggle()
                            if !showTraffic { traffic = [] }
                        }
                    }
                    if planeOnMap {
                        MapButton(icon: following ? "location.fill" : "location", label: String(localized: "Follow plane"), active: following) { toggleFollow() }
                        if following && !reduceMotion {
                            MapButton(icon: "location.north.line.fill", label: String(localized: "Heading up"), active: followHeadingUp) { toggleHeadingUp() }
                        }
                    }
                    MapButton(icon: "scope", label: String(localized: "Re-center")) {
                        stopFollowing(announce: true)
                        gatePin = nil
                        fitRoute(animated: true)
                    }
                }
                .padding(10)
            }
        }
        .overlay(alignment: .bottom) {
            if let m = gateMessage {
                Label(m, systemImage: "mappin.slash")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .contrailGlass(in: Capsule())
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Follow plane

    /// True while the plane marker is drawn (same condition as the marker itself).
    private var planeOnMap: Bool {
        let ph = FlightClock.phase(flight, at: now)
        return ph == .enRoute || ph == .taxiOut || (ph == .diverted && flight.position?.onGround == false)
    }

    private func toggleFollow() {
        if following {
            stopFollowing(announce: true)
        } else {
            following = true
            cameraTouched = true
            gatePin = nil
            followTick(max(now, .now), animated: true)
            AccessibilityNotification.Announcement(String(localized: "Following plane")).post()
        }
    }

    private func toggleHeadingUp() {
        followHeadingUp.toggle()
        followTick(max(now, .now), animated: true)
        AccessibilityNotification.Announcement(followHeadingUp ? String(localized: "Map turns with the plane") : String(localized: "North is up")).post()
    }

    private func stopFollowing(announce: Bool) {
        guard following else { return }
        following = false
        followHeadingUp = false
        if announce { AccessibilityNotification.Announcement(String(localized: "No longer following plane")).post() }
    }

    /// Keeps the camera on the displayed plane. Runs on every timeline tick while following.
    private func followTick(_ t: Date, animated: Bool = false) {
        guard following else { return }
        if camera.positionedByUser { stopFollowing(announce: true); return }
        guard planeOnMap else { return }
        let p = planeFrame(at: t, smoothing: smoothMotion)
        let ground = FlightClock.phase(flight, at: t) == .taxiOut
        let headingUp = followHeadingUp && !reduceMotion
        let distance: Double = ground ? 3_000 : (headingUp ? 70_000 : 150_000)
        let target = MapCameraPosition.camera(MapCamera(centerCoordinate: p.coord.cl, distance: distance,
                                                        heading: headingUp ? p.heading : 0, pitch: headingUp ? 55 : 0))
        if animated {
            withAnimation(reduceMotion ? Theme.Motion.reduced : .smooth(duration: 1.0)) { camera = target }
        } else if !smoothMotion && !reduceMotion {
            // One-second cadence: let the camera glide between ticks like the marker does.
            withAnimation(.linear(duration: 1)) { camera = target }
        } else {
            camera = target
        }
    }

    // MARK: Gate focus

    private func focus(onGate gate: String) async {
        defer { if focusGate == gate { focusGate = nil } }
        // Departure gate until the flight has landed; then the arrival gate. (A diverted flight has no gate we know of.)
        let ph = FlightClock.phase(flight, at: now)
        let end = (ph == .landed || ph == .arrived) ? flight.arrival : flight.departure
        let c = await GateLocator.shared.coordinate(forGate: gate, terminal: end.terminal, airportCode: end.airport.code, near: end.airport.coordinate)
        guard !Task.isCancelled else { return }
        guard let c else {
            withAnimation(Theme.Motion.reduced) { gateMessage = String(localized: "Gate location isn't in map data yet") }
            AccessibilityNotification.Announcement(String(localized: "Gate location isn't in map data yet")).post()
            return
        }
        stopFollowing(announce: false)
        cameraTouched = true
        gatePin = GatePin(label: gate, coord: c)
        let target = MapCameraPosition.camera(MapCamera(centerCoordinate: c.cl, distance: 500, heading: 0, pitch: 45))
        withAnimation(reduceMotion ? Theme.Motion.reduced : .smooth(duration: 1.6)) { camera = target }
        AccessibilityNotification.Announcement(String(localized: "Showing gate \(gate) on the map")).post()
    }

    /// Centre of the traffic box: the plane while it is moving, otherwise the departure airport.
    private var trafficCenter: Coord {
        planeIsMoving ? FlightClock.position(flight, at: .now).coord : flight.departure.airport.coordinate
    }

    /// Changes only when the centre moves about half a degree, so the refresh loop restarts on a new box and not on every tick.
    private var trafficTaskID: String {
        let c = trafficCenter
        return "\(showTraffic && model.settings.useOpenSky)-\(Int((c.lat * 2).rounded()))-\(Int((c.lon * 2).rounded()))"
    }

    private func loadTraffic(around c: Coord) async {
        let r = 1.5
        let found = await OpenSky.traffic(lamin: max(-90, c.lat - r), lomin: max(-180, c.lon - r),
                                          lamax: min(90, c.lat + r), lomax: min(180, c.lon + r))
        let own = flight.aircraft?.icao24?.lowercased()
        traffic = found.filter { $0.id.lowercased() != own }
    }

    private var planeIsMoving: Bool {
        let ph = FlightClock.phase(flight, at: now)
        return ph == .enRoute || ph == .taxiOut
    }

    // MARK: Smooth position

    private struct PlaneFrame {
        var coord: Coord
        var isLive: Bool
        var heading: Double
    }

    /// The position and heading to draw. With `smoothing`, a fresh fix is extrapolated along its track for up to 30 s so the
    /// marker keeps moving between fixes, and any jump when the next fix lands is blended away over 2.5 s.
    /// Estimates and the dashed line from the last real fix are computed exactly as before.
    private func planeFrame(at t: Date, smoothing: Bool) -> PlaneFrame {
        let f = flight
        let est = FlightClock.positionEstimate(f, at: t)
        var raw = est.coord
        if smoothing, est.isLive, let p = f.position, !p.onGround, let kt = p.groundSpeedKt, kt >= 60, let tr = p.trackDeg {
            let age = min(est.positionAge ?? 0, 30)
            raw = GeoMath.destination(from: p.coordinate, bearingDeg: tr, distanceKm: kt * 1.852 * age / 3600)
        }
        let rawHeading: Double = {
            if est.isLive, let tr = f.position?.trackDeg { return tr }
            let progress = FlightClock.airProgress(f, at: t)
            let ahead = GeoMath.interpolate(f.departure.airport.coordinate, f.arrival.airport.coordinate, min(1, progress + 0.01))
            return GeoMath.bearing(raw, ahead)
        }()
        guard smoothing else {
            smoother.reset()
            return PlaneFrame(coord: raw, isLive: est.isLive, heading: rawHeading)
        }
        let s = smoother.shown(raw: raw, heading: rawHeading, at: t)
        return PlaneFrame(coord: s.coord, isLive: est.isLive, heading: s.heading)
    }

    // MARK: Honesty about the position

    /// Seconds since the last real fix, when a position has ever been received.
    private func signalAge(at t: Date) -> TimeInterval? { AccuracyBridge.positionAge(flight, now: t) }

    /// True when the plane is drawn from an estimate or the last fix is older than five minutes.
    private func isEstimated(at t: Date) -> Bool {
        guard FlightClock.phase(flight, at: t) == .enRoute else { return false }
        return AccuracyBridge.isDeadReckoned(flight, now: t) || (signalAge(at: t) ?? .infinity) > 300
    }

    private func estimateText(at t: Date) -> String {
        if let age = signalAge(at: t) { return String(localized: "Estimated · last signal \(Fmt.agoText(age))") }
        return String(localized: "Estimated · no live signal")
    }

    @ViewBuilder
    private func honestyBadges(at t: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let d = flight.divertedTo {
                Label(String(localized: "Diverted to \(d.city.isEmpty ? d.code : d.city) (\(d.code))"), systemImage: "arrow.triangle.turn.up.right.diamond")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.bad)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contrailGlass(in: Capsule())
            }
            if isEstimated(at: t) {
                Label(estimateText(at: t), systemImage: "location.slash")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .contrailGlass(in: Capsule())
            }
        }
        .padding(10)
    }

    private func mapSummary(at t: Date) -> String {
        let f = flight
        let ph = FlightClock.phase(f, at: t)
        let from = f.departure.airport.city.isEmpty ? f.departure.airport.code : f.departure.airport.city
        let to = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
        var parts = [String(localized: "Route from \(from) to \(to).")]
        if let d = f.divertedTo {
            let dest = d.city.isEmpty ? d.code : d.city
            parts.append(String(localized: "Diverted to \(dest)."))
        }
        if ph == .enRoute || ph == .taxiOut {
            let pos = FlightClock.position(f, at: t)
            let pct = Int((FlightClock.airProgress(f, at: t) * 100).rounded())
            let left = GeoMath.distanceKm(pos.coord, f.arrival.airport.coordinate)
            let togo = Fmt.distance(left, miles: model.settings.usesMiles)
            parts.append(String(localized: "\(pct) percent of the way, about \(togo) to go."))
            parts.append(isEstimated(at: t) ? estimateText(at: t) + "." : String(localized: "Live position."))
            if following { parts.append(String(localized: "Camera is following the plane.")) }
        } else if ph.hasDeparted {
            parts.append(String(localized: "The flight has landed or finished."))
        } else {
            parts.append(String(localized: "The flight has not departed yet."))
        }
        return parts.joined(separator: " ")
    }

    private func mapContent(at t: Date) -> some View {
        let f = flight
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        let smooth = smoothMotion
        let frame = planeFrame(at: t, smoothing: smooth)
        let full = GeoMath.greatCircle(a, b)
        let ph = FlightClock.phase(f, at: t)
        let estimated = isEstimated(at: t)
        // When the position is an estimate, the solid line stops at the last real fix and a dashed one runs on to the estimate.
        let fix: Coord? = estimated ? FlightClock.positionEstimate(f, at: t).lastFix : nil
        let flown = GeoMath.greatCircle(a, fix ?? frame.coord, segments: 64)
        let diverted = f.divertedTo
        let originCoord = fix ?? frame.coord
        let heading = frame.heading

        return Map(position: $camera, interactionModes: interactive ? .all : []) {
            if showNight {
                MapPolygon(coordinates: NightRegion.polygon(at: t).map(\.cl))
                    .foregroundStyle(Color.black.opacity(0.22))
            }
            if let inb = f.inbound, !ph.hasDeparted {
                MapPolyline(coordinates: GeoMath.greatCircle(inb.from.coordinate, a, segments: 48).map(\.cl))
                    .stroke(Theme.muted, style: StrokeStyle(lineWidth: 2, dash: [4, 5]))
                if let p = inb.position {
                    Annotation(String(localized: "Your plane"), coordinate: p.coordinate.cl) {
                        Image(systemName: "airplane").font(.caption).foregroundStyle(Theme.muted)
                            .rotationEffect(.degrees((p.trackDeg ?? 90) - 90))
                            .accessibilityHidden(true)
                    }
                }
            }
            MapPolyline(coordinates: full.map(\.cl))
                .stroke(Theme.route.opacity(diverted == nil ? 0.55 : 0.2), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 6]))
            if ph.hasDeparted {
                MapPolyline(coordinates: flown.map(\.cl))
                    .stroke(diverted == nil ? Theme.route : Theme.route.opacity(0.5), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            if let fix, estimated {
                MapPolyline(coordinates: GeoMath.greatCircle(fix, frame.coord, segments: 16).map(\.cl))
                    .stroke(Theme.muted, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 5]))
            }
            if let div = diverted {
                MapPolyline(coordinates: GeoMath.greatCircle(originCoord, div.coordinate, segments: 48).map(\.cl))
                    .stroke(Theme.warn, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
            }
            if showTraffic {
                ForEach(traffic) { t in
                    Annotation(t.callsign, coordinate: t.coordinate.cl) {
                        Image(systemName: "airplane").font(.caption2).foregroundStyle(Color.gray)
                            .rotationEffect(.degrees((t.trackDeg ?? 90) - 90))
                            .accessibilityHidden(true)
                    }
                }
            }
            if let pin = gatePin {
                Annotation(String(localized: "Gate \(pin.label)"), coordinate: pin.coord.cl) { GatePinView(label: pin.label) }
            }
            Annotation(f.departure.airport.code, coordinate: a.cl) { AirportDot() }
            Annotation(f.arrival.airport.code, coordinate: b.cl) { AirportDot(dimmed: diverted != nil) }
            if let div = diverted {
                Annotation(div.code, coordinate: div.coordinate.cl) { AirportDot(tint: Theme.warn) }
            }
            if ph == .enRoute || ph == .taxiOut || (ph == .diverted && f.position?.onGround == false) {
                Annotation(estimated ? String(localized: "Estimated") : (frame.isLive ? String(localized: "Live") : String(localized: "Estimated")), coordinate: frame.coord.cl) {
                    PlaneMarker(heading: heading, isLive: frame.isLive, estimated: estimated, reduceMotion: reduceMotion)
                }
            }
        }
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        // Linear easing to the next tick so the plane glides instead of hopping (one frame at 15 Hz, one second otherwise).
        .animation(reduceMotion ? nil : .linear(duration: smooth ? 1.0 / 15.0 : 1), value: frame.coord)
    }
}

/// The aircraft with a cyan ring that pulses outward. The ring stays still under Reduce Motion,
/// and the whole marker goes grey with no ring when the position is only an estimate.
private struct PlaneMarker: View {
    var heading: Double
    var isLive: Bool
    var estimated: Bool
    var reduceMotion: Bool

    var body: some View {
        ZStack {
            PulseRing(color: Theme.sky, active: !reduceMotion && !estimated).frame(width: 30, height: 30)
                .opacity(estimated ? 0 : 1)
            Image(systemName: "airplane")
                .font(.title2.weight(.bold))
                .foregroundStyle(estimated ? Theme.muted : Theme.route)
                .shadow(color: .black.opacity(0.35), radius: 2)
                .rotationEffect(.degrees(heading - 90))
        }
        .accessibilityHidden(true)
    }
}

private struct AirportDot: View {
    var dimmed = false
    var tint: Color = Theme.route

    var body: some View {
        Circle().fill(Theme.card).frame(width: 12, height: 12)
            .overlay(Circle().stroke(dimmed ? Theme.muted.opacity(0.6) : tint, lineWidth: 3))
            .opacity(dimmed ? 0.7 : 1)
            .accessibilityHidden(true)
    }
}

/// Pin for a focused gate: a magenta route-coloured disc with the gate text, pointing at the spot.
private struct GatePinView: View {
    var label: String

    var body: some View {
        VStack(spacing: 0) {
            Text(label)
                .font(.caption.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 8).padding(.vertical, 4)
                .background(Theme.route, in: Capsule())
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(Theme.route)
                .offset(y: -1)
        }
        .accessibilityHidden(true)
    }
}

private struct MapButton: View {
    var icon: String
    var label: String
    var active = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.semibold)).frame(width: 44, height: 44)
                .foregroundStyle(active ? Theme.sky : Color.primary)
                .contrailGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), interactive: true, tint: active ? Theme.sky.opacity(0.35) : nil)
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// Polygon covering the part of the Earth where the sun is down.
enum NightRegion {
    static func polygon(at date: Date) -> [Coord] {
        let s = SunMath.subsolarPoint(date)
        let dec = GeoMath.rad(s.lat == 0 ? 0.01 : s.lat)
        var pts: [Coord] = []
        for lonInt in stride(from: -179.5, through: 179.5, by: 3.0) {
            let h = GeoMath.rad(lonInt - s.lon)
            let lat = GeoMath.deg(atan(-cos(h) / tan(dec)))
            pts.append(Coord(lat: lat, lon: lonInt))
        }
        // Close through the pole that is in darkness.
        let pole = s.lat > 0 ? -85.0 : 85.0
        pts.append(Coord(lat: pole, lon: 179.5))
        pts.append(Coord(lat: pole, lon: -179.5))
        return pts
    }
}
