import SwiftUI
import MapKit

extension Coord {
    var cl: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: lat, longitude: lon) }
}

struct FlightMapView: View {
    var flight: Flight
    var now: Date
    var interactive = true
    @State private var satellite = false
    @State private var showNight = true
    @State private var camera: MapCameraPosition
    @State private var showTraffic = false
    @State private var traffic: [NearbyAircraft] = []
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(flight: Flight, now: Date, interactive: Bool = true) {
        self.flight = flight
        self.now = now
        self.interactive = interactive
        // Start framed tightly on the departure airport; `fitRoute` then moves out to the whole route.
        _camera = State(initialValue: .camera(MapCamera(centerCoordinate: flight.departure.airport.coordinate.cl, distance: 300_000)))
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

    private func fitRoute(animated: Bool) {
        let target = MapCameraPosition.rect(routeRect)
        if animated && !reduceMotion {
            withAnimation(.smooth(duration: 1.2)) { camera = target }
        } else {
            withAnimation(Theme.Motion.reduced) { camera = target }
        }
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: planeIsMoving ? 1 : 30)) { ctx in
            let t = max(now, ctx.date)
            mapContent(at: t)
                .overlay(alignment: .topLeading) { honestyBadges(at: t) }
                // The map itself can't be read by VoiceOver, so it speaks a summary instead.
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Flight map")
                .accessibilityValue(mapSummary(at: t))
                .accessibilityAddTraits(.updatesFrequently)
        }
        .task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            fitRoute(animated: true)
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
                    MapButton(icon: "scope", label: String(localized: "Re-center")) { fitRoute(animated: true) }
                }
                .padding(10)
            }
        }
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
                    .background(.thinMaterial, in: Capsule())
            }
            if isEstimated(at: t) {
                Label(estimateText(at: t), systemImage: "location.slash")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .background(.thinMaterial, in: Capsule())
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
        let progress = FlightClock.airProgress(f, at: t)
        let pos = FlightClock.position(f, at: t)
        let full = GeoMath.greatCircle(a, b)
        let ph = FlightClock.phase(f, at: t)
        let estimated = isEstimated(at: t)
        // When the position is an estimate, the solid line stops at the last real fix and a dashed one runs on to the estimate.
        let fix: Coord? = estimated ? FlightClock.positionEstimate(f, at: t).lastFix : nil
        let flown = GeoMath.greatCircle(a, fix ?? pos.coord, segments: 64)
        let diverted = f.divertedTo
        let originCoord = fix ?? pos.coord
        let heading: Double = {
            if pos.isLive, let tr = f.position?.trackDeg { return tr }
            let ahead = GeoMath.interpolate(a, b, min(1, progress + 0.01))
            return GeoMath.bearing(pos.coord, ahead)
        }()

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
                MapPolyline(coordinates: GeoMath.greatCircle(fix, pos.coord, segments: 16).map(\.cl))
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
            Annotation(f.departure.airport.code, coordinate: a.cl) { AirportDot() }
            Annotation(f.arrival.airport.code, coordinate: b.cl) { AirportDot(dimmed: diverted != nil) }
            if let div = diverted {
                Annotation(div.code, coordinate: div.coordinate.cl) { AirportDot(tint: Theme.warn) }
            }
            if ph == .enRoute || ph == .taxiOut || (ph == .diverted && f.position?.onGround == false) {
                Annotation(estimated ? String(localized: "Estimated") : (pos.isLive ? String(localized: "Live") : String(localized: "Estimated")), coordinate: pos.coord.cl) {
                    PlaneMarker(heading: heading, isLive: pos.isLive, estimated: estimated, reduceMotion: reduceMotion)
                }
            }
        }
        .mapStyle(satellite ? .hybrid(elevation: .realistic) : .standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapScaleView()
        }
        // Linear one-second easing between ticks so the plane glides instead of hopping.
        .animation(reduceMotion ? nil : .linear(duration: 1), value: pos.coord)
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

private struct MapButton: View {
    var icon: String
    var label: String
    var active = false
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: icon).font(.body.weight(.semibold)).frame(width: 44, height: 44)
                .foregroundStyle(active ? Theme.sky : Color.primary)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10))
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
