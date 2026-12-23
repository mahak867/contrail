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
    @AppStorage(ContrailMapStyle.storageKey) private var mapStyle: ContrailMapStyle = .satellite3D
    @AppStorage(ContrailMapStyle.trafficKey) private var roadTraffic = false
    /// Heading of the map camera, so the plane symbol keeps pointing the true way on a rotated map.
    @State private var mapHeading = 0.0
    /// Whether the flight was landed or arrived at the last look; nil until first seen. Drives the landing pull-in.
    @State private var wasLanded: Bool?
    @State private var showNight = true
    @State private var camera: MapCameraPosition
    @State private var showTraffic = false
    /// "What's that plane?": the planes over you, opened from the nearby-traffic button.
    @State private var showSky = false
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
    /// The hazard layer (SIGMETs, G-AIRMETs and pilot reports near the route) and how strongly it is drawn.
    @AppStorage("map.hazardLayer") private var showHazards = false
    @AppStorage("map.hazardOpacity") private var hazardOpacity = 0.8
    @State private var hazardOverlays: [HazardMapLayer.Overlay] = []
    @State private var hazardState: HazardLayerState = .loading
    @EnvironmentObject private var model: AppModel
    /// Recorded ADS-B tracks, for the line the plane actually flew.
    @ObservedObject private var trackStore = TrackStore.shared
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
        _camera = State(initialValue: GlobeFraming.airport(flight.departure.airport.coordinate, distance: 25_000, pitch: 45).position)
    }

    /// 3D camera that fits the whole route: high and flat for long routes (the globe curves), tilted and along the route for short ones.
    private var routeFrame: GlobeFraming.Frame {
        let a = flight.departure.airport.coordinate, b = flight.arrival.airport.coordinate
        var pts = [a, b, GeoMath.interpolate(a, b, 0.25), GeoMath.interpolate(a, b, 0.5), GeoMath.interpolate(a, b, 0.75)]
        if let div = flight.divertedTo { pts.append(div.coordinate) }
        return GlobeFraming.frame(fitting: pts, routeBearing: GeoMath.bearing(a, b))
            ?? GlobeFraming.airport(a)
    }

    private func fitRoute(animated: Bool, slow: Bool = false) {
        let target = routeFrame.position
        if animated {
            MapFly.move(reduceMotion: reduceMotion, slow: slow) { camera = target }
        } else {
            camera = target
        }
    }

    // MARK: Landing pull-in

    private var isLanded: Bool {
        let ph = FlightClock.phase(flight, at: now)
        return ph == .landed || ph == .arrived
    }

    /// When the flight lands while the screen is open, ease in to the arrival airport. Never takes the camera from a user who is panning.
    private func checkLanding(at t: Date) {
        let ph = FlightClock.phase(flight, at: t)
        let landed = ph == .landed || ph == .arrived
        defer { wasLanded = landed }
        guard let was = wasLanded, landed, !was else { return }
        guard !camera.positionedByUser, gatePin == nil else { return }
        stopFollowing(announce: false)
        cameraTouched = true
        let a = flight.departure.airport.coordinate, b = flight.arrival.airport.coordinate
        let target = GlobeFraming.airport(b, distance: 9_000, heading: GeoMath.bearing(a, b), pitch: 50).position
        MapFly.move(reduceMotion: reduceMotion) { camera = target }
        AccessibilityNotification.Announcement(String(localized: "Landed. Showing the arrival airport.")).post()
    }

    // MARK: Render cadence

    /// Fine cadence only while it is visible and worth it. 15 Hz (not 60) keeps the cost low: the map content is
    /// rebuilt 15 times a second, each frame animated linearly to the next so the eye still sees continuous motion.
    /// Falls back to the old once-a-second tick under Reduce Motion, Low Power Mode, a backgrounded app, an off-screen map,
    /// or a non-interactive (thumbnail) map.
    private var smoothMotion: Bool {
        interactive && onScreen && scenePhase == .active && !reduceMotion && !lowPower && planeIsMoving && !ScreenshotScenario.calmMotion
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
                .onChange(of: ctx.date) { _, d in
                    let t = max(now, d)
                    followTick(t)
                    checkLanding(at: t)
                }
        }
        .onAppear {
            onScreen = true
            if wasLanded == nil { wasLanded = isLanded }
            // Screenshot runs set the layer per shot, so one shot that turns it on doesn't leave it on for the next.
            if interactive && ScreenshotScenario.isActive { showHazards = ScreenshotScenario.showsHazardLayer }
        }
        // Loads the hazard layer while it is on, and again every 30 minutes (the feeds' own cache time).
        .task(id: hazardTaskID) {
            guard hazardsOn else { return }
            while !Task.isCancelled {
                await loadHazards()
                try? await Task.sleep(nanoseconds: UInt64(HazardFeed.ttl * 1_000_000_000))
            }
        }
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
            fitRoute(animated: true, slow: true)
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
                    MapStyleMenu(size: 44)
                    MapButton(icon: showNight ? "sun.max" : "moon.stars", label: showNight ? String(localized: "Hide night") : String(localized: "Show night")) { showNight.toggle() }
                    if HazardMapLayer.isAvailable(flight, now: now) {
                        MapButton(icon: "wind", label: String(localized: "Hazard layer"), active: showHazards) { toggleHazards() }
                    }
                    if model.settings.useOpenSky || model.settings.useADSBFi {
                        trafficMenu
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
        .sheet(isPresented: $showSky) {
            SkyView().environmentObject(model)
        }
        .overlay(alignment: .bottomLeading) {
            if hazardsOn {
                HazardLegend(overlays: hazardOverlays, state: hazardState, opacity: $hazardOpacity,
                             startsExpanded: ScreenshotScenario.showsHazardLegend)
                    .padding(10)
                    .transition(.opacity)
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
            } else if gatePin != nil {
                // The gate's position comes from OpenStreetMap, which asks for its credit beside the map.
                OpenStreetMapCredit()
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .contrailGlass(in: Capsule())
                    .padding(.bottom, 12)
                    .transition(.opacity)
            }
        }
    }

    // MARK: Nearby traffic

    /// The nearby-traffic button: traffic around this flight on the map (OpenSky), and the planes over you (adsb.fi).
    private var trafficMenu: some View {
        Menu {
            if model.settings.useOpenSky {
                Button {
                    showTraffic.toggle()
                    if !showTraffic { traffic = [] }
                } label: {
                    Label(showTraffic ? String(localized: "Hide traffic on the map") : String(localized: "Show traffic on the map"),
                          systemImage: "dot.radiowaves.left.and.right")
                }
            }
            if model.settings.useADSBFi {
                Button {
                    showSky = true
                } label: {
                    Label(String(localized: "What's flying over me?"), systemImage: "binoculars")
                }
            }
        } label: {
            Image(systemName: "dot.radiowaves.left.and.right").font(.body.weight(.semibold)).frame(width: 44, height: 44)
                .foregroundStyle(showTraffic ? Theme.sky : Color.primary)
                .contrailGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous), interactive: true,
                               tint: showTraffic ? Theme.sky.opacity(0.35) : nil)
        }
        .accessibilityLabel(String(localized: "Nearby traffic"))
        .accessibilityAddTraits(showTraffic ? .isSelected : [])
    }

    // MARK: Hazard layer

    /// The layer is drawn on an interactive map, while it is switched on and the flight is within 30 hours or in the air.
    private var hazardsOn: Bool { interactive && showHazards && HazardMapLayer.isAvailable(flight, now: now) }

    private var hazardTaskID: String { "\(flight.id)-\(hazardsOn)" }

    private func toggleHazards() {
        withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { showHazards.toggle() }
        if !showHazards { hazardOverlays = [] }
        AccessibilityNotification.Announcement(showHazards ? String(localized: "Hazard layer on") : String(localized: "Hazard layer off")).post()
    }

    private func loadHazards() async {
        // `-contrail.shot.hazards YES`: the same made-up reports the hazards card uses, for screenshots.
        let demo = ScreenshotScenario.isActive && UserDefaults.standard.bool(forKey: "contrail.shot.hazards")
        guard demo || model.settings.useWeather else {
            hazardOverlays = []
            hazardState = .weatherOff
            return
        }
        if hazardOverlays.isEmpty { hazardState = .loading }
        let at = Date.now
        var reports: [RouteHazards.Report] = []
        var failed = false
        if demo {
            reports = RouteHazards.demoReports(for: flight, now: at)
        } else {
            let r = await HazardFeed.load(for: flight, now: at)
            reports = r.reports
            failed = r.failed.contains(.sigmet)
        }
        guard !Task.isCancelled else { return }
        let list = HazardMapLayer.overlays(reports, for: flight, now: at)
        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { hazardOverlays = list }
        hazardState = failed && list.isEmpty ? .failed : .ready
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
            // Chase camera by default; turning with the plane is skipped under Reduce Motion.
            followHeadingUp = !reduceMotion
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
        let alt = FlightClock.estimatedTelemetry(flight, at: t).altitudeFt
        let target: MapCameraPosition
        if headingUp {
            // 3D chase camera: looks along the track from behind and above, centred a little ahead of the plane.
            target = GlobeFraming.chase(at: p.coord, trackDeg: p.heading, altitudeFt: alt, onGround: ground).position
        } else {
            let d: Double = ground ? 3_000 : min(160_000, max(40_000, 40_000 + alt * 0.3048 * 10))
            target = .camera(MapCamera(centerCoordinate: p.coord.cl, distance: d, heading: 0, pitch: ground ? 45 : 35))
        }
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
            if !flownLine(at: t).isEmpty { parts.append(String(localized: "The solid line is the path the plane actually flew, from ADS-B.")) }
            if following { parts.append(String(localized: "Camera is following the plane.")) }
        } else if ph.hasDeparted {
            parts.append(String(localized: "The flight has landed or finished."))
        } else {
            parts.append(String(localized: "The flight has not departed yet."))
        }
        if hazardsOn && hazardState == .ready { parts.append(HazardMapLayer.spokenSummary(hazardOverlays)) }
        return parts.joined(separator: " ")
    }

    /// The recorded ADS-B track to draw once the flight has left, or nothing when there are fewer than two points.
    private func flownLine(at t: Date) -> [Coord] {
        guard FlightClock.phase(flight, at: t).hasDeparted, let track = trackStore.track(flight.id) else { return [] }
        let pts = track.drawable()
        return pts.count >= 2 ? pts : []
    }

    private func mapContent(at t: Date) -> some View {
        let f = flight
        let a = f.departure.airport.coordinate, b = f.arrival.airport.coordinate
        let smooth = smoothMotion
        let frame = planeFrame(at: t, smoothing: smooth)
        let ph = FlightClock.phase(f, at: t)
        let estimated = isEstimated(at: t)
        // When the position is an estimate, the solid line stops at the last real fix and a dashed one runs on to the estimate.
        let fix: Coord? = estimated ? FlightClock.positionEstimate(f, at: t).lastFix : nil
        let progress: GlowRoute.Progress = ph == .landed || ph == .arrived ? .complete : (ph.hasDeparted ? .partial(fix ?? frame.coord) : .planned)
        let night = Date(timeIntervalSince1970: (t.timeIntervalSince1970 / 60).rounded(.down) * 60)
        let diverted = f.divertedTo
        let originCoord = fix ?? frame.coord
        let heading = frame.heading
        // With a recorded track, the flown part is the real path, not the great circle.
        let flown = flownLine(at: t)
        let flownEnd = flown.last ?? a
        let finished = ph == .landed || ph == .arrived
        let closesToArrival = finished && GeoMath.distanceKm(flownEnd, b) > 5
        let bridgesToPlane = !finished && GeoMath.distanceKm(flownEnd, frame.coord) > 2

        return Map(position: $camera, interactionModes: interactive ? .all : []) {
            if showNight {
                // Soft night: the terminator, then civil and nautical twilight stacked darker where they apply.
                ForEach(NightRegion.layers, id: \.self) { e in
                    if let pts = NightRegion.polygon(at: night, elevationDeg: e) {
                        MapPolygon(coordinates: pts.map(\.cl))
                            .foregroundStyle(Color.black.opacity(e == 0 ? 0.14 : 0.1))
                    }
                }
            }
            if hazardsOn {
                // Under the route, so the route stays readable through the layer.
                HazardLayerContent(overlays: hazardOverlays, opacity: HazardMapLayer.clampedOpacity(hazardOpacity))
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
            if flown.isEmpty {
                GlowRoute(from: a, to: b, progress: progress, dimmed: diverted != nil)
                if let fix, estimated {
                    MapPolyline(coordinates: GeoMath.greatCircle(fix, frame.coord, segments: 16).map(\.cl))
                        .stroke(Theme.muted, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 5]))
                }
            } else {
                FlownTrackLine(points: flown, dimmed: diverted != nil)
                if closesToArrival {
                    GlowRoute(from: flownEnd, to: b, progress: .complete, dimmed: diverted != nil)
                }
                if bridgesToPlane {
                    // From the last recorded fix to where the plane is drawn now (live or estimated).
                    MapPolyline(coordinates: GeoMath.greatCircle(flownEnd, frame.coord, segments: 16).map(\.cl))
                        .stroke(Theme.muted, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [3, 5]))
                }
                if !finished {
                    GlowRoute(from: frame.coord, to: b, progress: .planned, dimmed: diverted != nil)
                }
            }
            if let div = diverted {
                GlowRoute(from: originCoord, to: div.coordinate, progress: .complete, tint: Theme.warn)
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
                    AltitudePlaneMarker(heading: heading, mapHeading: mapHeading,
                                        altitudeFt: FlightClock.estimatedTelemetry(f, at: t).altitudeFt,
                                        isLive: frame.isLive, estimated: estimated, reduceMotion: reduceMotion)
                }
            }
        }
        .contrailMapStyle(mapStyle, traffic: roadTraffic)
        .onMapCameraChange { ctx in mapHeading = ctx.camera.heading }
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        // Linear easing to the next tick so the plane glides instead of hopping (one frame at 15 Hz, one second otherwise).
        // In UI tests the plane hops: a one-second glide started every second never ends, so the app would never be idle.
        .animation(reduceMotion || ScreenshotScenario.calmMotion ? nil : .linear(duration: smooth ? 1.0 / 15.0 : 1), value: frame.coord)
    }
}

/// The path the plane actually flew, from its recorded ADS-B track, drawn in the route's solid style with its glow.
private struct FlownTrackLine: MapContent {
    var points: [Coord]
    var dimmed = false

    private var coordinates: [CLLocationCoordinate2D] { points.map(\.cl) }

    var body: some MapContent {
        MapPolyline(coordinates: coordinates)
            .stroke(Theme.route.opacity(dimmed ? 0.10 : 0.25), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
        MapPolyline(coordinates: coordinates)
            .stroke(Theme.route.opacity(dimmed ? 0.5 : 1), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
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
                .background(Theme.routeFill, in: Capsule())
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 9))
                .foregroundStyle(Theme.routeFill)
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

/// Polygons covering the part of the Earth where the sun is below a given elevation.
enum NightRegion {
    /// Sun elevations drawn, shallowest first: night starts at 0, civil twilight ends at -6, nautical at -12.
    static let layers: [Double] = [0, -6, -12]

    /// Region where the sun is below `elevationDeg`, closed through the pole in darkness. Nil when that region does not
    /// reach the pole (a deep-twilight band near the equinox or in polar summer), as the line-by-longitude shape needs it.
    static func polygon(at date: Date, elevationDeg: Double = 0) -> [Coord]? {
        let s = SunMath.subsolarPoint(date)
        let dec = GeoMath.rad(s.lat == 0 ? 0.01 : s.lat)
        let sinE = sin(GeoMath.rad(elevationDeg))
        if elevationDeg < 0 && abs(sin(dec)) <= abs(sinE) { return nil }
        let poleLat = s.lat > 0 ? -85.0 : 85.0
        var pts: [Coord] = []
        for lonInt in stride(from: -179.5, through: 179.5, by: 3.0) {
            let h = GeoMath.rad(lonInt - s.lon)
            // Elevation = R sin(lat + psi); solve for the latitude on the night-pole side.
            let a = sin(dec), b = cos(dec) * cos(h)
            let r = (a * a + b * b).squareRoot()
            let psi = atan2(b, a)
            var lat = poleLat
            if r > 1e-9, abs(sinE / r) <= 1 {
                let k = asin(sinE / r)
                var roots: [Double] = []
                for x in [k - psi, Double.pi - k - psi] {
                    let w = (x + .pi).truncatingRemainder(dividingBy: 2 * .pi)
                    let n = (w < 0 ? w + 2 * .pi : w) - .pi
                    if abs(n) <= .pi / 2 + 1e-9 { roots.append(GeoMath.deg(n)) }
                }
                if let m = (s.lat > 0 ? roots.min() : roots.max()) { lat = m }
            }
            pts.append(Coord(lat: lat, lon: lonInt))
        }
        pts.append(Coord(lat: poleLat, lon: 179.5))
        pts.append(Coord(lat: poleLat, lon: -179.5))
        return pts
    }
}
