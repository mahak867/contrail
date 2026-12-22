import SwiftUI
import MapKit

// The plane detail sheet in "What's that plane?": who it is, where it's going, what it's doing and where it is from
// you. When the flight's route is known (one of the flights in Contrail), the map draws the whole route between the
// airports, solid where it has flown and dashed ahead; otherwise it draws the path seen while you watched and a short
// arrow along its track, never a line running off the map. Height and speed seen this session draw as sparklines.
// No aircraft photos or airline logos: none of the free photo sources allows their use in an app, and logos are
// other companies' trademarks.

struct SkyPlaneDetailView: View {
    var sighting: SkySighting
    /// Where you stand, for the map and the distance; nil hides your dot.
    var observer: Coord?
    var miles: Bool
    /// Screenshot runs: match against a made-up SFO to Tokyo flight instead of your own.
    var sample = false
    /// Opens the matching flight in Contrail and closes the sky view.
    var onTrack: (UUID) -> Void

    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    /// Recorded ADS-B tracks of your flights, for the line a known flight actually flew.
    @ObservedObject private var trackStore = TrackStore.shared

    var body: some View {
        let s = sighting
        let now = Date.now
        let match = SkyPlaneInfo.flight(for: s, flights: sample ? SkyDetailSample.flights(now: now) : model.flights, now: now)
        let history = sample ? SkyDetailSample.history(for: s.plane, flight: match, now: now)
                             : SkySessionLog.shared.history(for: s.plane.id)
        let route = SkyDetailRoute.make(sighting: s, flight: match, history: history,
                                        track: match.flatMap { trackStore.track($0.id) }, now: now)
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        SkyDetailHeader(sighting: s, flight: match)
                        SkyDetailMap(plane: s.plane, isYours: s.route?.isYours ?? false, observer: observer,
                                     route: route, trail: SkyRouteMath.recentTrail(history), miles: miles,
                                     groundKm: s.groundKm)
                            .id(s.id)
                        if let route {
                            SkyDetailRouteCard(route: route, plane: s.plane, miles: miles, now: now)
                        } else {
                            SkyUnknownRouteNote()
                        }
                        if let f = match {
                            trackButton(f)
                        }
                        SkyDetailHistory(points: history, plane: s.plane, miles: miles)
                            .id(SkyDetailSample.historyAnchor)
                        SkyDetailStats(sighting: s, miles: miles)
                        SkyDetailIdentity(plane: s.plane)
                        SkyDetailCredit()
                    }
                    .padding(16)
                    .frame(maxWidth: 720)
                    .frame(maxWidth: .infinity)
                }
                .task {
                    // Screenshot runs: `-contrail.shot.skydetailpart history` shows the lower half of the sheet.
                    guard sample, SkyDetailSample.part == SkyDetailSample.historyAnchor else { return }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    proxy.scrollTo(SkyDetailSample.historyAnchor, anchor: .top)
                }
            }
            .background(Theme.ground.ignoresSafeArea())
            .navigationTitle(String(localized: "Plane details"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private func trackButton(_ f: Flight) -> some View {
        VStack(spacing: 6) {
            Button {
                onTrack(f.id)
            } label: {
                Label(String(localized: "Track this flight"), systemImage: "scope")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.route)
            Text(String(localized: "Opens \(f.number) with its live map."))
                .font(.footnote).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Route

/// A known route for the details: its airports, the flight when Contrail has it, and the route split at the plane.
struct SkyDetailRoute {
    var from: AirportRef
    var to: AirportRef
    var flight: Flight?
    var split: SkyRouteSplit
    /// When the plane is expected to land: the flight's landing time when known.
    var expectedLanding: Date?

    /// The route for this sighting: from the matching flight, else from the airports on the sighting's route. The flown
    /// part uses the flight's recorded track and the positions seen this session; nil when the route isn't known.
    static func make(sighting s: SkySighting, flight: Flight?, history: [SkyLogPoint], track: FlightTrack?,
                     now: Date) -> SkyDetailRoute? {
        let db = AirportDatabase.shared
        let ends: (AirportRef, AirportRef)?
        if let f = flight {
            ends = (f.departure.airport, f.divertedTo ?? f.arrival.airport)
        } else if let r = s.route, let a = db.airport(r.from), let b = db.airport(r.to) {
            ends = (a, b)
        } else {
            ends = nil
        }
        guard let ends else { return nil }
        let a = ends.0, b = ends.1
        guard a.code != AirportRef.unknown.code, b.code != AirportRef.unknown.code,
              GeoMath.distanceKm(a.coordinate, b.coordinate) > 1 else { return nil }
        let recorded = (track?.points ?? []).filter { !$0.gnd }.map { SkyTimedCoord(at: $0.t, coord: $0.coord) }
        let seen = history.map { SkyTimedCoord(at: $0.at, coord: $0.coordinate) }
        let since = flight.map { min($0.departure.scheduled, $0.departure.best).addingTimeInterval(-3_600) }
        let path = SkyRouteMath.merged([recorded, seen], since: since)
        let split = SkyRouteMath.split(from: a.coordinate, to: b.coordinate, plane: s.plane.coordinate, recorded: path)
        return SkyDetailRoute(from: a, to: b, flight: flight, split: split, expectedLanding: flight.map(FlightClock.landing))
    }
}

// MARK: - Header

private struct SkyDetailHeader: View {
    var sighting: SkySighting
    var flight: Flight?

    var body: some View {
        let p = sighting.plane
        let airline = SkyRouteMath.airline(callsign: p.callsign, flight: flight)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: p.callsign ?? p.id.uppercased())
                    .font(.system(size: 34, weight: .heavy, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Spacer(minLength: 8)
                if let t = p.typeCode {
                    Text(verbatim: t)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Theme.sky.opacity(0.16), in: Capsule())
                        .foregroundStyle(Theme.sky)
                        .accessibilityLabel(AircraftTypeNames.name(for: t) ?? t)
                }
            }
            if let airline {
                HStack(spacing: 10) {
                    AirlineBadge(iata: airline.code, name: airline.name, size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: airline.name).font(.headline)
                        if let words = AircraftTypeNames.name(for: p.typeCode) {
                            Text(verbatim: words).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let words = AircraftTypeNames.name(for: p.typeCode) {
                Text(verbatim: words).font(.headline).foregroundStyle(.secondary)
            }
            if let r = sighting.route {
                HStack(spacing: 8) {
                    Text(verbatim: "\(r.from) → \(r.to)")
                        .font(.system(.title2, design: .rounded).weight(.heavy))
                        .foregroundStyle(r.isYours ? Theme.route : Theme.sky)
                    Text(SkyText.routeOwner(r)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            HStack(spacing: 8) {
                if let t = SkyPlaneInfo.trend(verticalRateFpm: p.verticalRateFpm) {
                    Label(SkyDetailText.trend(t), systemImage: SkyDetailText.trendSymbol(t))
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(SkyDetailText.trendColor(t).opacity(0.14), in: Capsule())
                        .foregroundStyle(SkyDetailText.trendColor(t))
                }
                if let sq = SkyRouteMath.squawk(p.squawk) {
                    Label(SkyDetailText.squawk(sq), systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Theme.bad.opacity(0.14), in: Capsule())
                        .foregroundStyle(Theme.bad)
                }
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
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Map

private struct SkyDetailMap: View {
    enum Focus: Hashable {
        case route, near
    }

    var plane: SkyPlane
    var isYours: Bool
    var observer: Coord?
    var route: SkyDetailRoute?
    /// Positions seen in the last few minutes, oldest first.
    var trail: [Coord]
    var miles: Bool
    var groundKm: Double

    @State private var focus: Focus
    @State private var camera: MapCameraPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(plane: SkyPlane, isYours: Bool, observer: Coord?, route: SkyDetailRoute?, trail: [Coord], miles: Bool,
         groundKm: Double) {
        self.plane = plane
        self.isYours = isYours
        self.observer = observer
        self.route = route
        self.trail = trail
        self.miles = miles
        self.groundKm = groundKm
        let start: Focus = route == nil ? .near : .route
        _focus = State(initialValue: start)
        _camera = State(initialValue: Self.position(Self.fitPoints(focus: start, plane: plane, observer: observer,
                                                                   route: route, trail: trail)))
    }

    /// The points the camera fits, in drawing order (so a route over the 180° meridian frames as one piece).
    static func fitPoints(focus: Focus, plane: SkyPlane, observer: Coord?, route: SkyDetailRoute?, trail: [Coord]) -> [Coord] {
        if let r = route, focus == .route {
            var pts = r.split.flown
            if let o = observer { pts.append(o) }
            pts.append(contentsOf: r.split.remaining)
            return pts
        }
        var pts: [Coord] = route == nil ? trail : []
        pts.append(plane.coordinate)
        if let a = SkyRouteMath.headingArrow(plane) { pts.append(contentsOf: a.shaft) }
        if let o = observer { pts.append(o) }
        return pts
    }

    static func position(_ pts: [Coord]) -> MapCameraPosition {
        guard let r = SkyRouteMath.frame(fitting: pts) else { return .automatic }
        let w = MKMapSize.world
        return .rect(MKMapRect(x: r.x * w.width, y: r.y * w.height, width: r.width * w.width, height: r.height * w.height))
    }

    private var tint: Color { isYours ? Theme.route : Theme.sky }

    var body: some View {
        VStack(spacing: 10) {
            if route != nil {
                Picker(String(localized: "Map view"), selection: $focus) {
                    Text(String(localized: "Whole route")).tag(Focus.route)
                    Text(String(localized: "Plane and you")).tag(Focus.near)
                }
                .pickerStyle(.segmented)
                .sensoryFeedback(.selection, trigger: focus)
                .onChange(of: focus) { _, new in
                    let target = Self.position(Self.fitPoints(focus: new, plane: plane, observer: observer, route: route,
                                                              trail: trail))
                    withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { camera = target }
                }
            }
            map
            legend
        }
    }

    private var map: some View {
        let arrow = route == nil ? SkyRouteMath.headingArrow(plane) : nil
        let showGap = observer != nil && (route == nil || focus == .near)
        return Map(position: $camera) {
            if let r = route {
                MapPolyline(coordinates: r.split.remaining.map(\.cl), contourStyle: .geodesic)
                    .stroke(Theme.route.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 6]))
                MapPolyline(coordinates: r.split.flown.map(\.cl), contourStyle: .geodesic)
                    .stroke(Theme.route.opacity(0.25), style: StrokeStyle(lineWidth: 10, lineCap: .round, lineJoin: .round))
                MapPolyline(coordinates: r.split.flown.map(\.cl), contourStyle: .geodesic)
                    .stroke(Theme.route, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                Annotation(r.from.code, coordinate: r.from.coordinate.cl) {
                    SkyAirportPin(code: r.from.code, city: r.from.city)
                }
                .annotationTitles(.hidden)
                Annotation(r.to.code, coordinate: r.to.coordinate.cl) {
                    SkyAirportPin(code: r.to.code, city: r.to.city)
                }
                .annotationTitles(.hidden)
            } else {
                let path = trail + [plane.coordinate]
                if path.count >= 2 {
                    MapPolyline(coordinates: path.map(\.cl))
                        .stroke(tint.opacity(0.22), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
                    MapPolyline(coordinates: path.map(\.cl))
                        .stroke(tint.opacity(0.8), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
                if let arrow {
                    MapPolyline(coordinates: arrow.shaft.map(\.cl))
                        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    MapPolyline(coordinates: arrow.head.map(\.cl))
                        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                }
            }
            if let o = observer {
                if showGap {
                    MapPolyline(coordinates: [o.cl, plane.coordinate.cl])
                        .stroke(Theme.muted, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [2, 4]))
                    Annotation(SkyDetailText.apart(km: groundKm, miles: miles),
                               coordinate: GeoMath.interpolate(o, plane.coordinate, 0.5).cl) {
                        Text(SkyDetailText.apart(km: groundKm, miles: miles))
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Theme.card.opacity(0.92), in: Capsule())
                            .overlay(Capsule().stroke(Theme.line, lineWidth: 1))
                    }
                    .annotationTitles(.hidden)
                }
                Annotation(String(localized: "You"), coordinate: o.cl) {
                    Circle()
                        .fill(Theme.sky)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.25), radius: 2)
                }
                .annotationTitles(.hidden)
            }
            Annotation(plane.callsign ?? plane.id.uppercased(), coordinate: plane.coordinate.cl) {
                Image(systemName: "airplane")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(tint)
                    // The symbol points east; turn it to the plane's track.
                    .rotationEffect(.degrees((plane.trackDeg ?? 90) - 90))
                    .padding(6)
                    .background(Theme.card.opacity(0.9), in: Circle())
            }
            .annotationTitles(.hidden)
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mapLabel)
        .accessibilityValue(mapValue)
    }

    private var mapLabel: String {
        guard let r = route else { return String(localized: "Map of the plane and where you are") }
        let from = r.from.city.isEmpty ? r.from.code : r.from.city
        let to = r.to.city.isEmpty ? r.to.code : r.to.city
        return String(localized: "Route map from \(from) to \(to)")
    }

    private var mapValue: String {
        var parts: [String] = []
        if let r = route {
            parts.append(String(localized: "The solid line is the part flown, the dashed line the part still to fly."))
            parts.append(SkyDetailText.progress(r.split.progress))
        } else {
            parts.append(String(localized: "The line shows where it flew while you watched; the arrow, where it's heading."))
        }
        if observer != nil {
            parts.append(SkyDetailText.apart(km: groundKm, miles: miles))
        }
        return parts.joined(separator: " ")
    }

    private var legend: some View {
        HStack(spacing: 14) {
            if route != nil {
                SkyLegendSwatch(color: Theme.route, dashed: false, label: String(localized: "Flown"))
                SkyLegendSwatch(color: Theme.route, dashed: true, label: String(localized: "To fly"))
            } else {
                SkyLegendSwatch(color: tint, dashed: false, label: String(localized: "Seen while you watched"))
                SkyLegendSwatch(color: tint, dashed: false, arrow: true, label: String(localized: "Next 2 minutes"))
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .foregroundStyle(Theme.muted)
        .accessibilityHidden(true)
    }
}

private struct SkyLegendSwatch: View {
    var color: Color
    var dashed: Bool
    var arrow = false
    var label: String

    var body: some View {
        HStack(spacing: 5) {
            if arrow {
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(color)
            } else {
                Capsule()
                    .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: dashed ? [4, 4] : []))
                    .frame(width: 22, height: 3)
            }
            Text(label)
        }
    }
}

/// An airport on the details map: its code on a small tag above a dot.
private struct SkyAirportPin: View {
    var code: String
    var city: String

    var body: some View {
        VStack(spacing: 3) {
            Text(verbatim: code)
                .font(.system(.caption, design: .rounded).weight(.heavy))
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(Theme.card.opacity(0.94), in: Capsule())
                .overlay(Capsule().stroke(Theme.route.opacity(0.7), lineWidth: 1))
            Circle()
                .fill(Theme.route)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(Color.white, lineWidth: 2))
        }
        // Sit the dot, not the tag, on the airport.
        .offset(y: -10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(city.isEmpty ? code : "\(code), \(city)")
    }
}

// MARK: - Route card

private struct SkyDetailRouteCard: View {
    var route: SkyDetailRoute
    var plane: SkyPlane
    var miles: Bool
    var now: Date

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let split = route.split
        let left = SkyRouteMath.timeRemaining(remainingKm: split.remainingKm, groundSpeedKt: plane.groundSpeedKt,
                                              expectedLanding: route.expectedLanding, now: now)
        let departed = route.flight.map { now >= $0.departure.best } ?? true
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                endpoint(route.from, time: route.flight.map { $0.departure.best },
                         verb: departed ? .left : .leaves, trailing: false)
                Image(systemName: "airplane")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Theme.route)
                    .padding(.top, 8)
                    .accessibilityHidden(true)
                endpoint(route.to, time: route.flight.map { $0.arrival.best }, verb: .due, trailing: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: split.progress)
                    .tint(Theme.route)
                    .contrailAnimation(Theme.Motion.smooth, value: split.progress)
                HStack {
                    Text(SkyDetailText.flown(km: split.flownKm, miles: miles))
                    Spacer(minLength: 8)
                    Text(SkyDetailText.toGo(km: split.remainingKm, miles: miles))
                }
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                if let left {
                    Label(SkyDetailText.timeLeft(left), systemImage: "clock")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(Theme.route)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private enum Verb { case left, leaves, due }

    private func endpoint(_ a: AirportRef, time: Date?, verb: Verb, trailing: Bool) -> some View {
        let tz = a.timeZone
        return VStack(alignment: trailing ? .trailing : .leading, spacing: 3) {
            Text(verbatim: a.code)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
            Text(verbatim: a.city.isEmpty ? a.name : a.city)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(trailing ? .trailing : .leading)
            if let time {
                let clock = SkyDetailText.localTime(time, tz: tz)
                Text(verb == .left ? String(localized: "Left \(clock)")
                     : verb == .leaves ? String(localized: "Leaves \(clock)") : String(localized: "Due \(clock)"))
                    .font(.footnote).monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(String(localized: "\(SkyDetailText.localTime(now, tz: tz)) there now"))
                .font(.caption).monospacedDigit()
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
    }
}

private struct SkyUnknownRouteNote: View {
    var body: some View {
        Label {
            Text(String(localized: "Route not known. Its callsign doesn't match a flight in Contrail, and adsb.fi doesn't send routes, so the map shows only where it has flown while you watched and where it's heading."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "questionmark.circle").foregroundStyle(Theme.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Height and speed this session

private struct SkyDetailHistory: View {
    var points: [SkyLogPoint]
    var plane: SkyPlane
    var miles: Bool

    var body: some View {
        let alt = SkyRouteMath.withCurrent(points.compactMap { p in p.altitudeFt.map { (at: p.at, value: $0) } },
                                           value: plane.altitudeFt, at: plane.reportedAt)
        let speed = SkyRouteMath.withCurrent(points.compactMap { p in p.speedKt.map { (at: p.at, value: $0) } },
                                             value: plane.groundSpeedKt, at: plane.reportedAt)
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Seen this session"))
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
            SkySparkRow(symbol: "arrow.up.and.down", label: String(localized: "Altitude"),
                        current: SkyText.altitude(plane.altitudeFt),
                        series: alt, minRange: 600, tint: Theme.sky,
                        format: { SkyText.altitude($0) })
            Divider().overlay(Theme.line)
            SkySparkRow(symbol: "speedometer", label: String(localized: "Ground speed"),
                        current: plane.groundSpeedKt.map { SkyDetailText.knots($0) } ?? String(localized: "Not reported"),
                        series: speed, minRange: 30, tint: Theme.route,
                        format: { SkyDetailText.knots($0) })
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

private struct SkySparkRow: View {
    var symbol: String
    var label: String
    var current: String
    var series: [(at: Date, value: Double)]
    var minRange: Double
    var tint: Color
    var format: (Double) -> String

    var body: some View {
        let pts = SkyRouteMath.sparkline(series, minRange: minRange)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Label(label, systemImage: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                Spacer(minLength: 8)
                Text(current)
                    .font(.system(.headline, design: .rounded).weight(.bold))
                    .monospacedDigit()
            }
            if let pts, let first = series.first, let last = series.last {
                SkySparkline(points: pts, tint: tint)
                    .frame(height: 44)
                    .accessibilityHidden(true)
                Text(SkyDetailText.range(from: format(first.value), to: format(last.value),
                                         over: last.at.timeIntervalSince(first.at)))
                    .font(.caption).monospacedDigit()
                    .foregroundStyle(.secondary)
            } else {
                Text(String(localized: "Draws here as more positions come in."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A line through the points in a unit square, with a soft fill under it and a dot at the newest end.
private struct SkySparkline: View {
    var points: [SkySparkPoint]
    var tint: Color

    var body: some View {
        Canvas { ctx, size in
            guard points.count >= 2 else { return }
            let inset: CGFloat = 4
            let w = size.width - inset * 2, h = size.height - inset * 2
            func at(_ p: SkySparkPoint) -> CGPoint {
                CGPoint(x: inset + CGFloat(p.x) * w, y: inset + CGFloat(1 - p.y) * h)
            }
            var line = Path()
            line.move(to: at(points[0]))
            for p in points.dropFirst() { line.addLine(to: at(p)) }
            var fill = line
            fill.addLine(to: CGPoint(x: at(points[points.count - 1]).x, y: size.height))
            fill.addLine(to: CGPoint(x: at(points[0]).x, y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .linearGradient(Gradient(colors: [tint.opacity(0.28), tint.opacity(0.02)]),
                                                 startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            ctx.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let end = at(points[points.count - 1])
            ctx.fill(Path(ellipseIn: CGRect(x: end.x - 3.5, y: end.y - 3.5, width: 7, height: 7)), with: .color(tint))
        }
    }
}

// MARK: - Numbers

private struct SkyDetailStats: View {
    var sighting: SkySighting
    var miles: Bool

    var body: some View {
        let p = sighting.plane
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
            SkyStatTile(symbol: "arrow.up.and.down", label: String(localized: "Altitude"),
                        value: SkyText.altitude(p.altitudeFt), detail: SkyDetailText.rate(p.verticalRateFpm))
            SkyStatTile(symbol: "speedometer", label: String(localized: "Ground speed"),
                        value: p.groundSpeedKt.map { SkyDetailText.knots($0) } ?? String(localized: "Not reported"),
                        detail: p.groundSpeedKt.map { SkyDetailText.speed(knots: $0, miles: miles) })
            SkyStatTile(symbol: "ruler", label: String(localized: "Distance"),
                        value: Fmt.walkDistance(meters: sighting.groundKm * 1_000, miles: miles),
                        detail: String(localized: "\(Fmt.walkDistance(meters: sighting.slantKm * 1_000, miles: miles)) in a straight line"))
            SkyStatTile(symbol: "location.north.line", label: String(localized: "Direction"),
                        value: SkyDetailText.degrees(sighting.bearingDeg), detail: SkyText.direction(sighting.bearingDeg))
            SkyStatTile(symbol: "angle", label: String(localized: "Above horizon"),
                        value: SkyText.elevation(sighting.elevationDeg), detail: nil)
            SkyStatTile(symbol: "safari", label: String(localized: "Heading"),
                        value: p.trackDeg.map { SkyDetailText.degrees($0) } ?? String(localized: "Not reported"),
                        detail: p.trackDeg.map { SkyDetailText.heading($0) })
        }
    }
}

private struct SkyStatTile: View {
    var symbol: String
    var label: String
    var value: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.muted)
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let detail {
                Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 86, alignment: .topLeading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct SkyDetailIdentity: View {
    var plane: SkyPlane

    var body: some View {
        let emergency = SkyRouteMath.squawk(plane.squawk)
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Aircraft"))
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
            KeyValue(key: String(localized: "Aircraft type"), value: SkyDetailText.typeLine(plane.typeCode))
            HStack(alignment: .top, spacing: 12) {
                KeyValue(key: String(localized: "Registration"), value: plane.registration ?? String(localized: "Not reported"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    KeyValue(key: String(localized: "Squawk"), value: plane.squawk ?? String(localized: "Not sent"), mono: true)
                    if let emergency {
                        Text(SkyDetailText.squawk(emergency))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.bad)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .top, spacing: 12) {
                KeyValue(key: String(localized: "Transponder"), value: plane.id.uppercased(), mono: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                KeyValue(key: String(localized: "Position seen"), value: Fmt.ago(plane.reportedAt))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// Where the positions come from, as adsb.fi asks to be credited.
private struct SkyDetailCredit: View {
    var body: some View {
        VStack(spacing: 4) {
            Label(String(localized: "Data from adsb.fi, community receivers"), systemImage: "antenna.radiowaves.left.and.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(String(localized: "Positions come from volunteers' receivers, so a plane can drop out where none hears it."))
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
            Link(String(localized: "Open adsb.fi"), destination: ADSBNetwork.adsbFi.homepage)
                .font(.footnote.weight(.semibold))
                .accessibilityHint(String(localized: "Opens the adsb.fi website in your browser"))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 4)
    }
}

/// Words for the plane detail sheet and the camera view.
enum SkyDetailText {
    static func trend(_ t: SkyTrend) -> String {
        switch t {
        case .climbing: return String(localized: "Climbing")
        case .descending: return String(localized: "Descending")
        case .level: return String(localized: "Level flight")
        }
    }

    static func trendSymbol(_ t: SkyTrend) -> String {
        switch t {
        case .climbing: return "arrow.up.right"
        case .descending: return "arrow.down.right"
        case .level: return "arrow.right"
        }
    }

    static func trendColor(_ t: SkyTrend) -> Color {
        switch t {
        case .climbing: return Theme.ok
        case .descending: return Theme.warn
        case .level: return Theme.sky
        }
    }

    /// "+1,800 ft/min" or "−900 ft/min"; nil when the rate isn't sent.
    static func rate(_ fpm: Double?) -> String? {
        guard let fpm, fpm.isFinite else { return nil }
        let rounded = (fpm / 100).rounded() * 100
        if abs(rounded) < 1 { return String(localized: "Holding height") }
        let n = Fmt.number(abs(rounded))
        return rounded > 0 ? String(localized: "Up \(n) ft a minute") : String(localized: "Down \(n) ft a minute")
    }

    static func knots(_ kt: Double) -> String {
        String(localized: "\(Fmt.number(kt.rounded())) kt", comment: "Speed in knots, e.g. 310 kt")
    }

    static func speed(knots kt: Double, miles: Bool) -> String {
        let s = SkyPlaneInfo.groundSpeed(knots: kt, miles: miles)
        let n = Fmt.number(s.value.rounded())
        return s.isMiles ? String(localized: "\(n) mph", comment: "Speed in miles per hour")
                         : String(localized: "\(n) km/h", comment: "Speed in kilometres per hour")
    }

    static func degrees(_ d: Double) -> String {
        let b = (d.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        let r = Int(b.rounded()) % 360
        return String(localized: "\(r)°", comment: "Compass bearing in degrees, e.g. 296°")
    }

    /// "Flying northwest" for a track.
    static func heading(_ track: Double) -> String {
        switch SkyGeometry.compassPoint(track) {
        case 0: return String(localized: "Flying north")
        case 1: return String(localized: "Flying northeast")
        case 2: return String(localized: "Flying east")
        case 3: return String(localized: "Flying southeast")
        case 4: return String(localized: "Flying south")
        case 5: return String(localized: "Flying southwest")
        case 6: return String(localized: "Flying west")
        default: return String(localized: "Flying northwest")
        }
    }

    /// "Boeing 787-9 (B789)", the bare designator when the table doesn't know it, or "Not reported".
    static func typeLine(_ code: String?) -> String {
        guard let c = code, !c.isEmpty else { return String(localized: "Not reported") }
        guard let words = AircraftTypeNames.name(for: c) else { return c }
        return "\(words) (\(c))"
    }

    /// Words for an emergency squawk.
    static func squawk(_ s: SkySquawk) -> String {
        switch s {
        case .hijack: return String(localized: "Squawking 7500: unlawful interference")
        case .radioFailure: return String(localized: "Squawking 7600: radio failure")
        case .emergency: return String(localized: "Squawking 7700: emergency")
        }
    }

    /// "9.0 km away" between you and the plane along the ground.
    static func apart(km: Double, miles: Bool) -> String {
        String(localized: "\(Fmt.walkDistance(meters: km * 1_000, miles: miles)) away")
    }

    /// "12% of the way there".
    static func progress(_ p: Double) -> String {
        let pct = max(0, min(1, p)).formatted(.percent.precision(.fractionLength(0)))
        return String(localized: "\(pct) of the way there")
    }

    static func flown(km: Double, miles: Bool) -> String {
        String(localized: "\(Fmt.distance(km, miles: miles)) flown")
    }

    static func toGo(km: Double, miles: Bool) -> String {
        String(localized: "\(Fmt.distance(km, miles: miles)) to go")
    }

    /// "About 9h 32m left", or "Landing now" at the end.
    static func timeLeft(_ seconds: TimeInterval) -> String {
        if seconds < 90 { return String(localized: "Landing now") }
        return String(localized: "About \(Fmt.duration(seconds)) left")
    }

    /// "10:35 PST": a time on the airport's clock, with its zone.
    static func localTime(_ d: Date, tz: TimeZone) -> String {
        "\(Fmt.time(d, tz: tz)) \(Fmt.tzAbbrev(d, tz: tz))"
    }

    /// "9,200 ft to 11,500 ft over 8m".
    static func range(from a: String, to b: String, over seconds: TimeInterval) -> String {
        String(localized: "\(a) to \(b) over \(Fmt.duration(seconds))")
    }
}

// MARK: - Screenshot runs

/// `-contrail.shot.sky YES -contrail.shot.skydetail VLA12` opens the sky view with that sample plane's details;
/// `-contrail.shot.skydetailpart history` scrolls them to the height and speed seen this session.
enum SkyDetailSample {
    /// The part of the sheet the history card starts, for scrolling to it.
    static let historyAnchor = "history"

    static var callsign: String? {
        guard ScreenshotScenario.isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.skydetail")
    }

    static var part: String? {
        guard ScreenshotScenario.isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.skydetailpart")
    }

    /// The flight the first sample plane flies (`SkySample.route`), so the route and Track this flight show.
    static func flights(now: Date) -> [Flight] {
        let r = SkySample.route
        guard let a = AirportDatabase.shared.airport(r.from), let b = AirportDatabase.shared.airport(r.to) else { return [] }
        var f = Flight(number: r.flightNumber, airlineName: "Vela Airlines", airlineIATA: "VL",
                       departure: FlightEndpoint(airport: a, scheduled: now.addingTimeInterval(-25 * 60)),
                       arrival: FlightEndpoint(airport: b, scheduled: now.addingTimeInterval(10 * 3_600)))
        f.phase = .enRoute
        return [f]
    }

    /// Made-up positions seen this session. A sample plane on a known flight climbs out of its departure airport and
    /// bends onto its track over nine minutes; any other has flown twelve minutes along a gentle turn, its height and
    /// speed worked back from its climb or descent.
    static func history(for p: SkyPlane, flight: Flight?, now: Date) -> [SkyLogPoint] {
        let track = p.trackDeg ?? 0
        let gs = p.groundSpeedKt ?? 250
        let alt = p.altitudeFt ?? 10_000
        if let f = flight {
            let a = f.departure.airport.coordinate, end = p.coordinate
            let d = GeoMath.distanceKm(a, end)
            let control = GeoMath.destination(from: end, bearingDeg: track + 180, distanceKm: d * 0.55)
            let n = 28
            let minutes = 9.0
            return (0..<n).map { i -> SkyLogPoint in
                let t = Double(i) / Double(n)
                let u = 1 - t
                let c = Coord(lat: u * u * a.lat + 2 * u * t * control.lat + t * t * end.lat,
                              lon: u * u * a.lon + 2 * u * t * control.lon + t * t * end.lon)
                return SkyLogPoint(coordinate: c, altitudeFt: max(0, alt * pow(t, 0.85)),
                                   speedKt: 150 + (gs - 150) * pow(t, 0.7), at: now.addingTimeInterval(-u * minutes * 60))
            }
        }
        let step = 20.0
        let steps = 36
        var out: [SkyLogPoint] = []
        var c = p.coordinate
        let vr = p.verticalRateFpm ?? 0
        for i in 1...steps {
            let back = Double(i) * step
            // Turned about 25 degrees over the twelve minutes.
            let heading = track - 25 * back / (step * Double(steps))
            c = GeoMath.destination(from: c, bearingDeg: heading + 180, distanceKm: gs * SkyGeometry.kmPerNm * step / 3_600)
            let h = min(45_000, max(500, alt - vr * back / 60 + 60 * sin(back / 90)))
            let s = gs + (vr < 0 ? 1.6 : -1.2) * back / 60 + 3 * sin(back / 70)
            out.append(SkyLogPoint(coordinate: c, altitudeFt: h, speedKt: s, at: now.addingTimeInterval(-back)))
        }
        return out.reversed()
    }
}
