import SwiftUI
import MapKit

// The plane detail sheet in "What's that plane?": who it is, where it's going, what it's doing and where it is from
// you. The header carries the airline's colour, the aircraft's outline, its type and registration. When the flight's
// route is known (one of the flights in Contrail), the map draws the whole route between the airports, solid where it
// has flown and dashed ahead, with the track seen coloured by height band. A plane on no flight in Contrail is looked
// up by callsign in a public route database (`SkyRouteLookup`), and the route it lists is drawn the same way, labelled
// with where it came from, when `SkyRouteCheck` finds the plane on it. Otherwise the map draws the path seen while you
// watched (coloured the same way) and a short arrow along its track, never a line running off the map. Below come the
// times at both ends, progress, landing and the weather there, height and speed seen this session, the plane's numbers
// (altitude and speed change units with a tap) and where it is from you.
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
    /// The route and aircraft looked up for this plane, and whether each lookup has finished.
    @State private var lookup = SkyLookupResult()

    var body: some View {
        let s = sighting
        let now = Date.now
        let flights: [Flight] = sample ? SkyDetailSample.flights(now: now) : model.flights
        let match = SkyPlaneInfo.flight(for: s, flights: flights, now: now)
        let history = sample ? SkyDetailSample.history(for: s.plane, flight: match, now: now)
                             : SkySessionLog.shared.history(for: s.plane.id)
        let known = SkyDetailRoute.make(sighting: s, flight: match, history: history,
                                        track: match.flatMap { trackStore.track($0.id) }, now: now)
        let listed: SkyLookedUpRoute? = (match == nil && s.route == nil) ? lookedUpRoute : nil
        let route: SkyDetailRoute? = known ?? Self.listedRoute(listed, sighting: s, history: history)
        let heights: [SkyHeightPoint] = route?.heights ?? SkyRouteMath.trailHeights(history, plane: s.plane)
        let weatherOn: Bool = sample || model.settings.useWeather
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        SkyDetailHeader(sighting: s, flight: match, identity: identity, identifying: identifying,
                                        listed: listed)
                        SkyDetailMap(plane: s.plane, isYours: s.route?.isYours ?? false, observer: observer,
                                     route: route, trail: SkyRouteMath.recentTrail(history), heights: heights,
                                     miles: miles, groundKm: s.groundKm)
                            // A route that arrives from a lookup reframes the map.
                            .id(Self.mapKey(s, route: route))
                        if let route {
                            SkyDetailRouteCard(route: route, miles: miles, now: now)
                            SkyArrivalRow(route: route, plane: s.plane, now: now, sample: sample, weatherOn: weatherOn)
                        } else {
                            SkyUnknownRouteNote(kind: unknownKind(listed: listed))
                        }
                        if let f = match {
                            trackButton(f)
                        }
                        SkyDetailHistory(points: history, plane: s.plane, miles: miles)
                            .id(SkyDetailSample.historyAnchor)
                        SkyDetailStats(sighting: s, miles: miles)
                        SkyDetailIdentity(plane: s.plane)
                        SkyDetailCredit(lookups: route?.source != nil || identity != nil)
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
            // A solid bar: scrolled cards don't show through the title half legible.
            .toolbarBackground(Theme.ground, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .task(id: lookupKey) { await runLookups() }
        .presentationDragIndicator(.visible)
    }

    // MARK: Lookups

    /// Route and aircraft lookups are on in Settings (screenshot runs use made-up answers and never ask).
    private var lookupsOn: Bool { sample || model.settings.skyRouteLookup }

    private var lookupKey: String {
        "\(sighting.plane.id)-\(sighting.plane.callsign ?? "")-\(lookupsOn)"
    }

    /// The route a database lists for the callsign, before the check that the plane is on it.
    private var lookedUpRoute: SkyLookedUpRoute? {
        if sample { return SkyDetailSample.lookedUpRoute(callsign: sighting.plane.callsign) }
        return lookup.key == lookupKey ? lookup.route : nil
    }

    private var identity: SkyAircraftIdentity? {
        if sample { return SkyDetailSample.identity(hex: sighting.plane.id) }
        return lookup.key == lookupKey ? lookup.identity : nil
    }

    /// True while the aircraft lookup is running.
    private var identifying: Bool {
        guard !sample, lookupsOn, SkyRouteParser.lookupHex(sighting.plane.id) != nil else { return false }
        return lookup.key != lookupKey || !lookup.identityDone
    }

    /// What the note says when no route is drawn.
    private func unknownKind(listed: SkyLookedUpRoute?) -> SkyUnknownRouteNote.Kind {
        guard lookupsOn, SkyRouteParser.lookupCallsign(sighting.plane.callsign) != nil else { return .notLookedUp }
        if let r = listed, let a = r.origin, let b = r.destination { return .notOnRoute(from: a.code, to: b.code) }
        if sample || (lookup.key == lookupKey && lookup.routeDone) { return .notListed }
        return .looking
    }

    /// The listed route as the leg the plane is on, or nil when there is none or it doesn't fit.
    static func listedRoute(_ listed: SkyLookedUpRoute?, sighting s: SkySighting, history: [SkyLogPoint]) -> SkyDetailRoute? {
        guard let listed else { return nil }
        return SkyDetailRoute.make(lookedUp: listed, sighting: s, history: history)
    }

    static func mapKey(_ s: SkySighting, route: SkyDetailRoute?) -> String {
        guard let r = route else { return s.id }
        return "\(s.id)-\(r.from.code)-\(r.to.code)"
    }

    /// Looks the plane up when the sheet opens: its aircraft by transponder address, and its route by callsign
    /// when it isn't on a flight in Contrail. Answers come in as they arrive; nothing waits on them.
    private func runLookups() async {
        let key = lookupKey
        guard !sample, lookupsOn else { return }
        let p = sighting.plane
        let needsRoute: Bool = sighting.route == nil
            && SkyPlaneInfo.flight(for: sighting, flights: model.flights, now: .now) == nil
        lookup = SkyLookupResult(key: key)
        async let foundIdentity: SkyAircraftIdentity? = SkyRouteLookup.shared.aircraft(hex: p.id)
        async let foundRoute: SkyLookedUpRoute? = SkyRouteLookup.shared.route(callsign: needsRoute ? p.callsign : nil)
        let i: SkyAircraftIdentity? = await foundIdentity
        guard !Task.isCancelled, lookup.key == key else { return }
        lookup.identity = i
        lookup.identityDone = true
        let r: SkyLookedUpRoute? = await foundRoute
        guard !Task.isCancelled, lookup.key == key else { return }
        lookup.route = r
        lookup.routeDone = true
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
            .tint(Theme.routeFill)
            Text(String(localized: "Opens \(f.number) with its live map."))
                .font(.footnote).foregroundStyle(Theme.muted)
                .multilineTextAlignment(.center)
        }
    }
}

// MARK: - Route

/// What has been looked up for the plane in the details: the route listed for its callsign and its aircraft, and
/// whether each lookup has finished. `key` names the plane and callsign they were asked for.
struct SkyLookupResult {
    var key = ""
    var route: SkyLookedUpRoute?
    var identity: SkyAircraftIdentity?
    var routeDone = false
    var identityDone = false
}

/// A known route for the details: its airports, the flight when Contrail has it, and the route split at the plane.
struct SkyDetailRoute {
    var from: AirportRef
    var to: AirportRef
    var flight: Flight?
    var split: SkyRouteSplit
    /// When the plane is expected to land: the flight's landing time when known.
    var expectedLanding: Date?
    /// The track flown with its heights (the recorded track and the positions seen), oldest first, ending at the
    /// plane, for colouring the flown line by height. Empty when nothing has been recorded or seen.
    var heights: [SkyHeightPoint]
    /// The public route database a route looked up by callsign came from; nil for a route Contrail knows.
    var source: SkyRouteSource? = nil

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
        return build(from: ends.0, to: ends.1, sighting: s, flight: flight, history: history, track: track, source: nil)
    }

    /// The route a database lists for the callsign, as the leg the plane is on; nil when `SkyRouteCheck` finds the
    /// plane on none of its legs. The flown part uses the positions seen this session.
    static func make(lookedUp r: SkyLookedUpRoute, sighting s: SkySighting, history: [SkyLogPoint]) -> SkyDetailRoute? {
        guard let leg = SkyRouteCheck.leg(stops: r.stops, plane: s.plane) else { return nil }
        return build(from: leg.from, to: leg.to, sighting: s, flight: nil, history: history, track: nil, source: r.source)
    }

    private static func build(from a: AirportRef, to b: AirportRef, sighting s: SkySighting, flight: Flight?,
                              history: [SkyLogPoint], track: FlightTrack?, source: SkyRouteSource?) -> SkyDetailRoute? {
        guard a.code != AirportRef.unknown.code, b.code != AirportRef.unknown.code,
              GeoMath.distanceKm(a.coordinate, b.coordinate) > 1 else { return nil }
        let recorded = (track?.points ?? []).filter { !$0.gnd }
            .map { SkyTimedCoord(at: $0.t, coord: $0.coord, altitudeFt: $0.alt) }
        let seen = history.map { SkyTimedCoord(at: $0.at, coord: $0.coordinate, altitudeFt: $0.altitudeFt) }
        let since = flight.map { min($0.departure.scheduled, $0.departure.best).addingTimeInterval(-3_600) }
        let timed = SkyRouteMath.mergedTimed([recorded, seen], since: since)
        let path = timed.map(\.coord)
        let split = SkyRouteMath.split(from: a.coordinate, to: b.coordinate, plane: s.plane.coordinate, recorded: path)
        var heights = timed.map { SkyHeightPoint(coord: $0.coord, altitudeFt: $0.altitudeFt) }
        if let last = timed.last, GeoMath.distanceKm(last.coord, s.plane.coordinate) > 0.05 {
            heights.append(SkyHeightPoint(coord: s.plane.coordinate, altitudeFt: s.plane.altitudeFt))
        }
        return SkyDetailRoute(from: a, to: b, flight: flight, split: split,
                              expectedLanding: flight.map(FlightClock.landing), heights: heights, source: source)
    }
}

// MARK: - Header

private struct SkyDetailHeader: View {
    var sighting: SkySighting
    var flight: Flight?
    /// The aircraft as a public database knows it, when looked up.
    var identity: SkyAircraftIdentity?
    /// True while the aircraft is being looked up.
    var identifying: Bool
    /// The route a database lists for the callsign, for the airline and flight number when Contrail has neither.
    var listed: SkyLookedUpRoute?

    var body: some View {
        let p = sighting.plane
        let airline = SkyRouteMath.airline(callsign: p.callsign, flight: flight)
        let isYours: Bool = sighting.route?.isYours ?? false
        let accent: Color = SkyDetailHeader.accent(code: airline?.code, isYours: isYours)
        let number: String? = flight?.number ?? sighting.route?.flightNumber ?? listed?.flightNumber
        let airlineName: String? = airline?.name ?? listed?.airlineName
        VStack(alignment: .leading, spacing: 14) {
            SkyHeaderTitle(plane: p, airlineCode: airline?.code, airlineName: airlineName, flightNumber: number)
            SkyHeaderAircraft(plane: p, tint: SkyPalette.tint(for: sighting), identity: identity, identifying: identifying,
                              shownAirline: airlineName)
            if let r = sighting.route {
                SkyHeaderRouteLine(route: r)
            }
            SkyHeaderChips(plane: p)
        }
        .padding(16)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { SkyHeaderBackground(accent: accent) }
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(isYours ? Theme.route.opacity(0.6) : Theme.line, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// The airline's colour when the airline is known, magenta for your own flight, else the live-data cyan.
    static func accent(code: String?, isYours: Bool) -> Color {
        if let code, !code.isEmpty { return AirlineBadge.color(for: code) }
        return isYours ? Theme.route : Theme.sky
    }
}

/// The card behind the header: a band of the airline's colour along the top, fading into the card.
private struct SkyHeaderBackground: View {
    var accent: Color

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        ZStack(alignment: .top) {
            shape.fill(Theme.card)
            shape.fill(LinearGradient(colors: [accent.opacity(0.18), accent.opacity(0)],
                                      startPoint: .top, endPoint: .center))
            Rectangle()
                .fill(accent)
                .frame(height: 4)
        }
        .clipShape(shape)
    }
}

/// The flight number people know ("DL 481") as the headline, with the airline's code tile, and the airline and the
/// radio callsign ("DAL481") small underneath. A plane with no known flight number leads with its callsign. The type
/// is not repeated here as a code: the line below names the model in words.
private struct SkyHeaderTitle: View {
    var plane: SkyPlane
    var airlineCode: String?
    var airlineName: String?
    var flightNumber: String?

    var body: some View {
        let t = SkyDetailText.headerTitles(callsign: plane.callsign, id: plane.id, airlineName: airlineName, flightNumber: flightNumber)
        HStack(alignment: .center, spacing: 12) {
            if let code = airlineCode {
                AirlineBadge(iata: code, name: airlineName ?? code, size: 44)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: t.headline)
                    .scaledRoundedFont(32, weight: .heavy, relativeTo: .largeTitle)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let line = t.subtitle {
                    Text(verbatim: line)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// The aircraft's outline (sized by its type, in its height colour) beside the type in words, its size and
/// registration. When the aircraft has been looked up, the type line is its maker, model and the airline flying it
/// ("Boeing 737-8 MAX · Southwest Airlines"); while it is being looked up a quiet line says so.
private struct SkyHeaderAircraft: View {
    var plane: SkyPlane
    var tint: Color
    var identity: SkyAircraftIdentity?
    var identifying: Bool
    /// The airline the title above already names, so the type line doesn't say it again.
    var shownAirline: String? = nil

    @ScaledMetric(relativeTo: .title) private var side: CGFloat = 52

    var body: some View {
        let category = SkyAircraftCategory.of(typeCode: plane.typeCode)
        let glyph: CGFloat = side * 0.66
        HStack(spacing: 12) {
            SkyAircraftGlyph(category: category, tint: tint)
                .frame(width: glyph, height: glyph)
                // The outline points north; turn it to fly across the card.
                .rotationEffect(.degrees(90))
                .frame(width: side, height: side)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(typeLine)
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if let line = detailLine(category) {
                    Text(verbatim: line)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                if identifying && identity == nil {
                    SkyIdentifyingLine()
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The looked-up maker, model and airline when known, else the type designator in words.
    private var typeLine: String {
        identity?.summary(omittingAirline: shownAirline) ?? SkyDetailText.typeName(plane.typeCode)
    }

    /// "Twin-aisle · N812VL": the size when the type is sent, and the registration (the looked-up one when the plane
    /// doesn't send it).
    private func detailLine(_ category: SkyAircraftCategory) -> String? {
        var parts: [String] = []
        if let t = plane.typeCode, !t.isEmpty { parts.append(SkyText.category(category)) }
        let registration: String? = plane.registration ?? identity?.registration
        if let r = registration, !r.isEmpty { parts.append(r) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// "Identifying…" with a small spinner, under the type while the aircraft is looked up.
private struct SkyIdentifyingLine: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text(String(localized: "Identifying…"))
                .font(.caption)
                .foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct SkyHeaderRouteLine: View {
    var route: SkyRoute

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: "\(route.from) → \(route.to)")
                .font(.system(.title2, design: .rounded).weight(.heavy))
                .foregroundStyle(route.isYours ? Theme.route : Theme.sky)
            Text(SkyText.routeOwner(route)).font(.footnote).foregroundStyle(Theme.muted)
        }
    }
}

/// Climbing, descending or level, and an emergency squawk called out in red.
private struct SkyHeaderChips: View {
    var plane: SkyPlane

    var body: some View {
        // On one line when they fit, else stacked (large text sizes, or an emergency squawk beside the others).
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                chips
            }
            VStack(alignment: .leading, spacing: 6) {
                chips
            }
        }
    }

    @ViewBuilder private var chips: some View {
        if let sq = SkyRouteMath.squawk(plane.squawk) {
            SkyChip(text: SkyDetailText.squawk(sq), symbol: "exclamationmark.triangle.fill", tint: Theme.bad)
        }
        if let t = SkyPlaneInfo.trend(verticalRateFpm: plane.verticalRateFpm) {
            SkyChip(text: SkyDetailText.trend(t), symbol: SkyDetailText.trendSymbol(t),
                    tint: SkyDetailText.trendColor(t))
        }
        if let band = SkyRouteMath.band(plane.altitudeFt) {
            SkyChip(text: SkyText.band(band), symbol: "arrow.up.and.down", tint: SkyPalette.color(band))
        }
    }
}

private struct SkyChip: View {
    var text: String
    var symbol: String
    var tint: Color

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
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
    /// The track with its heights, oldest first, for colouring it by height band.
    var heights: [SkyHeightPoint]
    var miles: Bool
    var groundKm: Double

    @State private var focus: Focus
    @State private var camera: MapCameraPosition
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(plane: SkyPlane, isYours: Bool, observer: Coord?, route: SkyDetailRoute?, trail: [Coord],
         heights: [SkyHeightPoint], miles: Bool, groundKm: Double) {
        self.plane = plane
        self.isYours = isYours
        self.observer = observer
        self.route = route
        self.trail = trail
        self.heights = heights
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

    /// The stretches of track whose height is known, each in its band's colour.
    private var bandRuns: [SkyHeightRun] {
        SkyRouteMath.heightRuns(heights).filter { $0.band != nil }
    }

    var body: some View {
        let runs = bandRuns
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
            let routeKm: Double? = focus == .route ? route?.split.totalKm : nil
            let showsHeights = SkyRouteMath.showsHeightKey(runs: runs, routeKm: routeKm)
            mapView(runs: runs, showsHeights: showsHeights)
            legend(showsHeights: showsHeights)
        }
    }

    private func mapView(runs: [SkyHeightRun], showsHeights: Bool) -> some View {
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
                SkyHeightRunsContent(runs: runs)
                Annotation(r.from.code, coordinate: r.from.coordinate.cl) {
                    SkyAirportPin(code: r.from.code, city: r.from.city, isDestination: false)
                }
                .annotationTitles(.hidden)
                Annotation(r.to.code, coordinate: r.to.coordinate.cl) {
                    SkyAirportPin(code: r.to.code, city: r.to.city, isDestination: true)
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
                SkyHeightRunsContent(runs: runs)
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
                    .overlay(Circle().stroke(tint.opacity(0.5), lineWidth: 1))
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
        .accessibilityValue(mapValue(showsHeights: showsHeights))
    }

    private var mapLabel: String {
        guard let r = route else { return String(localized: "Map of the plane and where you are") }
        let from = r.from.city.isEmpty ? r.from.code : r.from.city
        let to = r.to.city.isEmpty ? r.to.code : r.to.city
        return String(localized: "Route map from \(from) to \(to)")
    }

    private func mapValue(showsHeights: Bool) -> String {
        var parts: [String] = []
        if let r = route {
            parts.append(String(localized: "The solid line is the part flown, the dashed line the part still to fly."))
            parts.append(SkyDetailText.progress(r.split.progress))
        } else {
            parts.append(String(localized: "The line shows where it flew while you watched; the arrow, where it's heading."))
        }
        if showsHeights {
            parts.append(String(localized: "The track is coloured by height: amber low down, cyan in the middle, violet at cruise."))
        }
        if observer != nil {
            parts.append(SkyDetailText.apart(km: groundKm, miles: miles))
        }
        return parts.joined(separator: " ")
    }

    private func legend(showsHeights: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                if let r = route {
                    // On the whole route, a plane just off the ground has no solid line to name yet.
                    if focus == .near || SkyRouteMath.showsFlown(r.split) {
                        SkyLegendSwatch(color: Theme.route, dashed: false, label: String(localized: "Flown"))
                    }
                    SkyLegendSwatch(color: Theme.route, dashed: true, label: String(localized: "To fly"))
                } else {
                    SkyLegendSwatch(color: tint, dashed: false, label: String(localized: "Seen while you watched"))
                    SkyLegendSwatch(color: tint, dashed: false, arrow: true, label: String(localized: "Next 2 minutes"))
                }
                Spacer(minLength: 0)
            }
            if showsHeights {
                SkyHeightKey()
            }
        }
        .font(.caption)
        .foregroundStyle(Theme.muted)
        .accessibilityHidden(true)
    }
}

/// The track in its height bands' colours, one line per run.
private struct SkyHeightRunsContent: MapContent {
    var runs: [SkyHeightRun]

    var body: some MapContent {
        ForEach(runs) { run in
            MapPolyline(coordinates: run.coords.map(\.cl), contourStyle: .geodesic)
                .stroke(SkyPalette.color(run.band), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// The height bands under the map, on one line when they fit.
private struct SkyHeightKey: View {
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                items
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 4) {
                items
            }
        }
    }

    private var items: some View {
        ForEach(SkyAltitudeBand.allCases, id: \.self) { b in
            SkyLegendSwatch(color: SkyPalette.color(b), dashed: false, label: SkyText.band(b))
        }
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
                // A plain line, inset by half its width so the round ends stay inside the frame and line up with
                // the map's edge; dashed like the map's line still to fly.
                Path { p in
                    p.move(to: CGPoint(x: 1.5, y: 1.5))
                    p.addLine(to: CGPoint(x: 20.5, y: 1.5))
                }
                .stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: dashed ? [2, 6] : []))
                .frame(width: 22, height: 3)
            }
            Text(label)
                .lineLimit(1)
        }
    }
}

/// An airport on the details map: its code on a small tag above a dot (a ring for the departure airport).
private struct SkyAirportPin: View {
    var code: String
    var city: String
    var isDestination: Bool

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 3) {
                Image(systemName: isDestination ? "airplane.arrival" : "airplane.departure")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Theme.route)
                Text(verbatim: code)
                    .font(.system(.caption, design: .rounded).weight(.heavy))
            }
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Theme.card.opacity(0.94), in: Capsule())
            .overlay(Capsule().stroke(Theme.route.opacity(0.7), lineWidth: 1))
            Circle()
                .fill(isDestination ? Theme.route : Theme.card)
                .frame(width: 10, height: 10)
                .overlay(Circle().stroke(isDestination ? Color.white : Theme.route, lineWidth: 2))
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
    var miles: Bool
    var now: Date

    var body: some View {
        let split = route.split
        let dep: SkyEndpointTimes? = route.flight.map { SkyEndpointTimes($0.departure, now: now) }
        let arr: SkyEndpointTimes? = route.flight.map { SkyEndpointTimes($0.arrival, now: now) }
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                SkyRouteEnd(airport: route.from, times: dep, kind: .departure, dayOffset: nil, now: now, trailing: false)
                Image(systemName: "airplane")
                    .font(.body.weight(.bold))
                    .foregroundStyle(Theme.route)
                    .padding(.top, 10)
                    .accessibilityHidden(true)
                SkyRouteEnd(airport: route.to, times: arr, kind: .arrival, dayOffset: Self.dayOffset(route), now: now,
                            trailing: true)
            }
            VStack(alignment: .leading, spacing: 6) {
                SkyRouteProgress(progress: split.progress, tint: Theme.route)
                HStack {
                    Text(SkyDetailText.flown(km: split.flownKm, miles: miles))
                    Spacer(minLength: 8)
                    Text(SkyDetailText.toGo(km: split.remainingKm, miles: miles))
                }
                .font(.footnote.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            }
            if let source = route.source {
                SkyRouteSourceNote(source: source)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    /// "+1" when the arrival falls on a later day at the arrival airport than the departure at its own.
    static func dayOffset(_ r: SkyDetailRoute) -> String? {
        guard let f = r.flight else { return nil }
        return Fmt.dayOffset(from: f.departure.best, aTZ: r.from.timeZone, to: f.arrival.best, bTZ: r.to.timeZone)
    }
}

/// One end of the route: the airport's code and city, the time it left or is due with how late it is and the
/// schedule when that differs, and the time there now.
private struct SkyRouteEnd: View {
    enum Kind { case departure, arrival }

    var airport: AirportRef
    var times: SkyEndpointTimes?
    var kind: Kind
    var dayOffset: String?
    var now: Date
    var trailing: Bool

    var body: some View {
        let tz = airport.timeZone
        let align: HorizontalAlignment = trailing ? .trailing : .leading
        let textAlign: TextAlignment = trailing ? .trailing : .leading
        VStack(alignment: align, spacing: 3) {
            Text(verbatim: airport.code)
                .scaledRoundedFont(30, weight: .heavy, relativeTo: .title)
            Text(verbatim: airport.city.isEmpty ? airport.name : airport.city)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
                .multilineTextAlignment(textAlign)
            if let times {
                let tone: Color = times.isLate ? Theme.warn : Theme.ok
                Text(mainLine(times, tz: tz))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .multilineTextAlignment(textAlign)
                Text(statusLine(times, tz: tz))
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(tone)
                    .multilineTextAlignment(textAlign)
            }
            Text(String(localized: "\(SkyDetailText.localTime(now, tz: tz)) there now"))
                .font(.caption).monospacedDigit()
                .foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: trailing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    /// "Left 13:12 PST", "Leaves 13:12 PST" or "Due 06:52 JST +1".
    private func mainLine(_ t: SkyEndpointTimes, tz: TimeZone) -> String {
        var clock = SkyDetailText.localTime(t.shown, tz: tz)
        if let dayOffset { clock += " " + dayOffset }
        switch kind {
        case .departure:
            return t.happened ? String(localized: "Left \(clock)") : String(localized: "Leaves \(clock)")
        case .arrival:
            return String(localized: "Due \(clock)")
        }
    }

    /// "8m late · scheduled 12:55", or just "On time".
    private func statusLine(_ t: SkyEndpointTimes, tz: TimeZone) -> String {
        let delay = Fmt.delay(t.delayMinutes)
        guard t.showsSchedule else { return delay }
        let scheduled = Fmt.time(t.scheduled, tz: tz)
        return String(localized: "\(delay) · scheduled \(scheduled)",
                      comment: "How late a departure or arrival is and its scheduled time, e.g. 8m late · scheduled 12:55")
    }
}

/// How far along the route the plane is: a track that fills to the plane, with the plane on it.
private struct SkyRouteProgress: View {
    var progress: Double
    var tint: Color

    @ScaledMetric(relativeTo: .footnote) private var badge: CGFloat = 26

    var body: some View {
        let p: Double = max(0, min(1, progress))
        GeometryReader { geo in
            let width: CGFloat = geo.size.width
            let filled: CGFloat = width * CGFloat(p)
            let x: CGFloat = min(max(0, filled - badge / 2), max(0, width - badge))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.line)
                    .frame(height: 6)
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.45), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(6, filled), height: 6)
                Image(systemName: "airplane")
                    .font(.system(size: badge * 0.5, weight: .bold))
                    .foregroundStyle(tint)
                    .frame(width: badge, height: badge)
                    .background(Theme.card, in: Circle())
                    .overlay(Circle().stroke(tint.opacity(0.55), lineWidth: 1.5))
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: badge + 2)
        .contrailAnimation(Theme.Motion.smooth, value: p)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Flight progress"))
        .accessibilityValue(SkyDetailText.progress(p))
    }
}

/// When it lands and the weather where it lands, as two tiles under the route. Shows nothing while neither is known.
private struct SkyArrivalRow: View {
    var route: SkyDetailRoute
    var plane: SkyPlane
    var now: Date
    var sample: Bool
    var weatherOn: Bool

    var body: some View {
        let landing: Date? = SkyRouteMath.landingTime(remainingKm: route.split.remainingKm,
                                                      groundSpeedKt: plane.groundSpeedKt,
                                                      expectedLanding: route.expectedLanding, now: now)
        if let landing {
            HStack(alignment: .top, spacing: 12) {
                SkyStatTile(symbol: "airplane.arrival", label: String(localized: "Landing"),
                            value: SkyDetailText.localTime(landing, tz: route.to.timeZone),
                            detail: SkyDetailText.timeLeft(landing.timeIntervalSince(now)), tint: Theme.route)
                SkyArrivalWeatherTile(airport: route.to, landing: landing, sample: sample, enabled: weatherOn)
            }
        }
    }
}

/// The forecast at the arrival airport for the landing hour, from the same Open-Meteo forecast the flight's own
/// screen uses (cached for half an hour). Shows nothing until there is one.
private struct SkyArrivalWeatherTile: View {
    var airport: AirportRef
    var landing: Date
    var sample: Bool
    var enabled: Bool

    @State private var forecast: ArrivalWeather.Forecast?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let w = forecast {
                VStack(alignment: .leading, spacing: 4) {
                    SkyStatTile(symbol: w.symbol, label: SkyDetailText.weatherLabel(airport),
                                value: ArrivalWeatherStrip.temperature(w.tempC),
                                detail: SkyDetailText.weatherDetail(w), tint: Theme.sky)
                    OpenMeteoCredit()
                }
                .transition(.opacity)
            }
        }
        .task(id: taskKey) { await load() }
    }

    private var taskKey: String {
        "\(airport.code)-\(Int(landing.timeIntervalSince1970 / 1_800))"
    }

    private func load() async {
        guard enabled else { return }
        let found: ArrivalWeather.Forecast?
        if sample {
            found = SkyDetailSample.weather(landing: landing)
        } else {
            found = await ArrivalWeather.fetch(for: airport, at: landing)
        }
        withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { forecast = found }
    }
}

/// Under a route looked up by callsign: which public database listed it, and that it may be out of date.
private struct SkyRouteSourceNote: View {
    var source: SkyRouteSource

    var body: some View {
        let name: String = source.displayName
        Label {
            Text(String(localized: "Route from \(name), may be out of date",
                        comment: "Under a route looked up by callsign in a public database, e.g. Route from adsbdb, may be out of date"))
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "info.circle")
        }
        .font(.caption)
        .foregroundStyle(Theme.muted)
    }
}

/// Why the details show no route: still looking, no database lists one, the one listed doesn't fit where the plane
/// is, or it wasn't looked up (lookups off, or a callsign that isn't an airline's).
private struct SkyUnknownRouteNote: View {
    enum Kind: Equatable {
        case notLookedUp, looking, notListed
        case notOnRoute(from: String, to: String)
    }

    var kind: Kind

    var body: some View {
        Label {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if kind == .looking {
                    Spacer(minLength: 0)
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityHidden(true)
                }
            }
        } icon: {
            Image(systemName: kind == .looking ? "magnifyingglass" : "questionmark.circle").foregroundStyle(Theme.muted)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var text: String {
        switch kind {
        case .notLookedUp:
            return String(localized: "Route not known. Its callsign doesn't match a flight in Contrail, and adsb.fi doesn't send routes, so the map shows only where it has flown while you watched and where it's heading.")
        case .looking:
            return String(localized: "Looking up its route…")
        case .notListed:
            return String(localized: "Route not known. Its callsign doesn't match a flight in Contrail or a public route database, so the map shows only where it has flown while you watched and where it's heading.")
        case .notOnRoute(let from, let to):
            return String(localized: "A public route database lists \(from) to \(to) for this callsign, but the plane isn't on that route now, so the map shows only where it has flown while you watched and where it's heading.",
                          comment: "A route database's listed route doesn't fit the plane, e.g. lists PDX to ANC for this callsign")
        }
    }
}

// MARK: - Numbers

/// The plane's numbers in two groups: what it's doing in the air, and where it is from you. Altitude and speed change
/// units with a tap.
private struct SkyDetailStats: View {
    var sighting: SkySighting
    var miles: Bool

    @State private var altitudeUnit: SkyAltitudeUnit = .feet
    /// Starts in the unit the rest of the app uses (km/h, or mph with miles), with knots in small print under it.
    @State private var speedUnit: SkySpeedUnit

    init(sighting: SkySighting, miles: Bool) {
        self.sighting = sighting
        self.miles = miles
        _speedUnit = State(initialValue: miles ? .mph : .kmh)
    }

    private var columns: [GridItem] {
        [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 10) {
                SkySectionTitle(text: String(localized: "In the air"), symbol: "airplane")
                LazyVGrid(columns: columns, spacing: 12) {
                    altitudeTile
                    speedTile
                    rateTile
                    headingTile
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                SkySectionTitle(text: String(localized: "From where you are"), symbol: "person.fill")
                LazyVGrid(columns: columns, spacing: 12) {
                    distanceTile
                    directionTile
                    horizonTile
                    seenTile
                }
            }
        }
    }

    // MARK: In the air

    private var altitudeTile: some View {
        let p = sighting.plane
        let band = SkyRouteMath.band(p.altitudeFt)
        return Button {
            altitudeUnit = altitudeUnit.next
        } label: {
            SkyStatTile(symbol: "arrow.up.and.down", label: String(localized: "Altitude"),
                        value: SkyDetailText.altitude(p.altitudeFt, unit: altitudeUnit),
                        detail: band.map { SkyText.band($0) }, tint: SkyPalette.color(band), cycles: true)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: altitudeUnit)
        .contrailAnimation(Theme.Motion.snappy, value: altitudeUnit)
        .accessibilityHint(String(localized: "Switches the units"))
    }

    private var speedTile: some View {
        let kt: Double? = sighting.plane.groundSpeedKt
        let value: String = kt.map { SkyDetailText.speed($0, unit: speedUnit) } ?? String(localized: "Not reported")
        let detail: String? = kt.map { SkyDetailText.speed($0, unit: speedUnit.companion(miles: miles)) }
        return Button {
            speedUnit = speedUnit.next(miles: miles)
        } label: {
            SkyStatTile(symbol: "speedometer", label: String(localized: "Ground speed"), value: value, detail: detail,
                        tint: Theme.route, cycles: true)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.selection, trigger: speedUnit)
        .contrailAnimation(Theme.Motion.snappy, value: speedUnit)
        .accessibilityHint(String(localized: "Switches the units"))
    }

    private var rateTile: some View {
        let fpm: Double? = sighting.plane.verticalRateFpm
        let trend = SkyPlaneInfo.trend(verticalRateFpm: fpm)
        let symbol: String = trend.map { SkyDetailText.rateSymbol($0) } ?? "arrow.up.arrow.down"
        let tint: Color = trend.map { SkyDetailText.trendColor($0) } ?? Theme.muted
        return SkyStatTile(symbol: symbol, label: String(localized: "Vertical rate"),
                           value: SkyDetailText.verticalRate(fpm) ?? String(localized: "Not reported"),
                           detail: trend.map { SkyDetailText.trend($0) }, tint: tint,
                           spoken: SkyDetailText.rate(fpm))
    }

    private var headingTile: some View {
        let track: Double? = sighting.plane.trackDeg
        return SkyStatTile(symbol: "safari", label: String(localized: "Heading"),
                           value: track.map { SkyDetailText.degrees($0) } ?? String(localized: "Not reported"),
                           detail: track.map { SkyDetailText.heading($0) }, tint: Theme.sky)
    }

    // MARK: From where you are

    private var distanceTile: some View {
        let ground: String = Fmt.walkDistance(meters: sighting.groundKm * 1_000, miles: miles)
        let slant: String = Fmt.walkDistance(meters: sighting.slantKm * 1_000, miles: miles)
        return SkyStatTile(symbol: "ruler", label: String(localized: "Distance"), value: ground,
                           detail: String(localized: "\(slant) in a straight line"), tint: Theme.sky)
    }

    private var directionTile: some View {
        SkyStatTile(symbol: "location.north.line", label: String(localized: "Direction"),
                    value: SkyDetailText.degrees(sighting.bearingDeg), detail: SkyText.direction(sighting.bearingDeg),
                    tint: Theme.sky)
    }

    private var horizonTile: some View {
        SkyStatTile(symbol: "angle", label: String(localized: "Above horizon"),
                    value: SkyText.elevation(sighting.elevationDeg),
                    detail: SkyDetailText.lookUp(SkyLookUp.of(elevationDeg: sighting.elevationDeg)), tint: Theme.sky)
    }

    private var seenTile: some View {
        SkyStatTile(symbol: "dot.radiowaves.left.and.right", label: String(localized: "Position seen"),
                    value: Fmt.ago(sighting.plane.reportedAt), detail: String(localized: "From adsb.fi receivers"),
                    tint: Theme.sky)
    }
}

/// A small caps heading over a group of tiles, in the same style as the cards' titles.
private struct SkySectionTitle: View {
    var text: String
    var symbol: String

    var body: some View {
        Label(text, systemImage: symbol)
            .textCase(.uppercase)
            .font(.caption.weight(.semibold))
            .kerning(0.8)
            .foregroundStyle(Theme.muted)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One number: its symbol in a tinted dot, a label, the value and a line under it. A tile that changes units with a tap
/// shows a small swap mark. VoiceOver reads the label, then the value (or `spoken`) and the line under it.
private struct SkyStatTile: View {
    var symbol: String
    var label: String
    var value: String
    var detail: String?
    var tint: Color = Theme.sky
    var cycles = false
    /// What VoiceOver reads for the value when the shown text is short-hand ("+2,200 ft/min").
    var spoken: String? = nil

    @ScaledMetric(relativeTo: .caption) private var dot: CGFloat = 22

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: dot, height: dot)
                    .background(tint.opacity(0.14), in: Circle())
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if cycles {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(Theme.muted)
                }
            }
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
            if let detail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 96, alignment: .topLeading)
        .background(Theme.card, in: shape)
        .overlay(shape.stroke(Theme.line.opacity(0.7), lineWidth: 1))
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(spokenValue)
    }

    private var spokenValue: String {
        var parts: [String] = [spoken ?? value]
        if let detail { parts.append(detail) }
        return parts.joined(separator: ", ")
    }
}

private struct SkyDetailIdentity: View {
    var plane: SkyPlane

    var body: some View {
        let emergency = SkyRouteMath.squawk(plane.squawk)
        let hasType: Bool = !(plane.typeCode ?? "").isEmpty
        let size: String = hasType ? SkyText.category(SkyAircraftCategory.of(typeCode: plane.typeCode))
                                   : String(localized: "Not reported")
        Card(title: String(localized: "Aircraft"), systemImage: "airplane.circle") {
            KeyValue(key: String(localized: "Aircraft type"), value: SkyDetailText.typeLine(plane.typeCode))
            HStack(alignment: .top, spacing: 12) {
                KeyValue(key: String(localized: "Size"), value: size)
                KeyValue(key: String(localized: "Registration"), value: plane.registration ?? String(localized: "Not reported"))
            }
            HStack(alignment: .top, spacing: 12) {
                SkySquawkValue(code: plane.squawk, emergency: emergency)
                KeyValue(key: String(localized: "Aircraft address"), value: plane.id.uppercased(), mono: true)
            }
        }
    }
}

/// The squawk code; an emergency code sits on a red panel with its meaning.
private struct SkySquawkValue: View {
    var code: String?
    var emergency: SkySquawk?

    var body: some View {
        let pad: CGFloat = emergency == nil ? 0 : 8
        let fill: Color = emergency == nil ? Color.clear : Theme.bad.opacity(0.12)
        VStack(alignment: .leading, spacing: 4) {
            KeyValue(key: String(localized: "Transponder code"), value: code ?? String(localized: "Not sent"), mono: true)
            if let emergency {
                Label(SkyDetailText.squawk(emergency), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.bad)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(pad)
        .background(fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Where the positions come from, as adsb.fi asks to be credited, and the route databases when they were used.
private struct SkyDetailCredit: View {
    /// True when a route or the aircraft shown came from adsbdb or hexdb.io.
    var lookups = false

    var body: some View {
        VStack(spacing: 4) {
            Label(String(localized: "Data from adsb.fi, community receivers"), systemImage: "antenna.radiowaves.left.and.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if lookups {
                Text(String(localized: "Routes and aircraft details from adsbdb and hexdb.io"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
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
    /// The header's big line and small line: the flight number with "Airline · CALLSIGN" under it, or, with no flight
    /// number, the callsign (else the transponder id) with the airline under it. The callsign is left out of the small
    /// line when it is only the flight number without its space.
    static func headerTitles(callsign: String?, id: String, airlineName: String?, flightNumber: String?) -> (headline: String, subtitle: String?) {
        let sign = callsign?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        let airline = airlineName?.trimmingCharacters(in: .whitespaces) ?? ""
        let number = flightNumber?.trimmingCharacters(in: .whitespaces) ?? ""
        if !number.isEmpty {
            var parts: [String] = []
            if !airline.isEmpty { parts.append(airline) }
            let squashed = number.replacingOccurrences(of: " ", with: "").uppercased()
            if !sign.isEmpty && sign != squashed { parts.append(sign) }
            return (number, parts.isEmpty ? nil : parts.joined(separator: " · "))
        }
        let headline = sign.isEmpty ? id.uppercased() : sign
        return (headline, airline.isEmpty ? nil : airline)
    }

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

    /// Straight up or down for the vertical rate tile.
    static func rateSymbol(_ t: SkyTrend) -> String {
        switch t {
        case .climbing: return "arrow.up"
        case .descending: return "arrow.down"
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

    /// "+2,200 ft/min", "−900 ft/min" or "0 ft/min", to the nearest 100; nil when the rate isn't sent.
    static func verticalRate(_ fpm: Double?) -> String? {
        guard let fpm, fpm.isFinite else { return nil }
        let rounded: Double = (fpm / 100).rounded() * 100
        let size: String = Fmt.number(abs(rounded))
        let sign: String
        if rounded > 0 {
            sign = "+"
        } else if rounded < 0 {
            sign = "\u{2212}"
        } else {
            sign = ""
        }
        let n: String = sign + size
        return String(localized: "\(n) ft/min", comment: "Climb or descent rate in feet a minute, e.g. +2,200 ft/min")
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

    /// A ground speed in the given unit: "310 kt", "574 km/h" or "357 mph".
    static func speed(_ kt: Double, unit: SkySpeedUnit) -> String {
        switch unit {
        case .knots:
            return knots(kt)
        case .kmh:
            let n = Fmt.number(unit.value(knots: kt).rounded())
            return String(localized: "\(n) km/h", comment: "Speed in kilometres per hour")
        case .mph:
            let n = Fmt.number(unit.value(knots: kt).rounded())
            return String(localized: "\(n) mph", comment: "Speed in miles per hour")
        }
    }

    /// An altitude in the given unit: "11,500 ft" or "3,510 m".
    static func altitude(_ ft: Double?, unit: SkyAltitudeUnit) -> String {
        guard let ft, ft.isFinite else { return SkyText.altitude(nil) }
        switch unit {
        case .feet:
            return SkyText.altitude(ft)
        case .meters:
            let n = Fmt.number(unit.rounded(feet: ft))
            return String(localized: "\(n) m", comment: "Altitude in metres, e.g. 3,510 m")
        }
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

    /// Where the plane sits in your sky, in words.
    static func lookUp(_ l: SkyLookUp) -> String {
        switch l {
        case .belowHorizon: return String(localized: "Out of sight from here")
        case .low: return String(localized: "Low over the horizon")
        case .partWay: return String(localized: "Part way up the sky")
        case .high: return String(localized: "High in the sky")
        case .overhead: return String(localized: "Nearly overhead")
        }
    }

    /// "Boeing 787-9 (B789)", the bare designator when the table doesn't know it, or "Not reported".
    static func typeLine(_ code: String?) -> String {
        guard let c = code, !c.isEmpty else { return String(localized: "Not reported") }
        guard let words = AircraftTypeNames.name(for: c) else { return c }
        return "\(words) (\(c))"
    }

    /// "Boeing 787-9", the bare designator when the table doesn't know it, or "Type not reported".
    static func typeName(_ code: String?) -> String {
        guard let c = code?.trimmingCharacters(in: .whitespaces), !c.isEmpty else {
            return String(localized: "Type not reported")
        }
        return AircraftTypeNames.name(for: c) ?? c
    }

    /// Words for an emergency squawk.
    static func squawk(_ s: SkySquawk) -> String {
        switch s {
        case .hijack: return String(localized: "Code 7500: hijacking reported")
        case .radioFailure: return String(localized: "Code 7600: lost radio contact")
        case .emergency: return String(localized: "Code 7700: emergency")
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

    /// "Weather at NRT", over the forecast for landing.
    static func weatherLabel(_ a: AirportRef) -> String {
        String(localized: "Weather at \(a.code)", comment: "Title of the forecast at the arrival airport, e.g. Weather at NRT")
    }

    /// "Partly cloudy", or "Rain, 60% chance" when rain or snow is likely.
    static func weatherDetail(_ w: ArrivalWeather.Forecast) -> String {
        if let p = w.precipitationChance, p >= 30 {
            return String(localized: "\(w.summary), \(p)% chance")
        }
        return w.summary
    }
}

// MARK: - Screenshot runs

/// `-contrail.shot.sky YES -contrail.shot.skydetail VLA12` opens the sky view with that sample plane's details;
/// `-contrail.shot.skydetailpart history` scrolls them to the height and speed seen this session. DAL481 shows a
/// route looked up by callsign, ASA331 a listed route that doesn't fit, and SWA2210 the unknown-route note.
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

    /// The flight the first sample plane flies (`SkySample.route`), so the route and Track this flight show. It
    /// pushed back eight minutes late and took off nine minutes ago; the arrival is expected six minutes late.
    static func flights(now: Date) -> [Flight] {
        let r = SkySample.route
        guard let a = AirportDatabase.shared.airport(r.from), let b = AirportDatabase.shared.airport(r.to) else { return [] }
        let depScheduled = now.addingTimeInterval(-25 * 60)
        let arrScheduled = now.addingTimeInterval(10 * 3_600)
        var dep = FlightEndpoint(airport: a, scheduled: depScheduled, revised: depScheduled.addingTimeInterval(8 * 60))
        dep.actual = depScheduled.addingTimeInterval(8 * 60)
        dep.runway = now.addingTimeInterval(-9 * 60)
        let arr = FlightEndpoint(airport: b, scheduled: arrScheduled, revised: arrScheduled.addingTimeInterval(6 * 60))
        var f = Flight(number: r.flightNumber, airlineName: "Vela Airlines", airlineIATA: "VL", departure: dep, arrival: arr)
        f.phase = .enRoute
        return [f]
    }

    /// A made-up forecast for landing in screenshot runs: no network.
    static func weather(landing: Date) -> ArrivalWeather.Forecast {
        ArrivalWeather.Forecast(time: landing, tempC: 7.6, precipitationChance: 10, code: 2)
    }

    /// Made-up answers from the route databases in screenshot runs: no network. DAL481, east of the city heading
    /// west at cruise height, is listed from Salt Lake City to Honolulu, which fits where it is, so its route is drawn.
    /// ASA331 is listed from Portland to Anchorage, which doesn't, so its details say so. Any other plane is listed
    /// nowhere and keeps the unknown-route note.
    static func lookedUpRoute(callsign: String?) -> SkyLookedUpRoute? {
        let db = AirportDatabase.shared
        switch callsign {
        case "DAL481":
            guard let a = db.airport("SLC"), let b = db.airport("HNL") else { return nil }
            return SkyLookedUpRoute(callsign: "DAL481", stops: [a, b], airlineName: "Delta Air Lines",
                                    flightNumber: "DL 481", source: .adsbdb)
        case "ASA331":
            guard let a = db.airport("PDX"), let b = db.airport("ANC") else { return nil }
            return SkyLookedUpRoute(callsign: "ASA331", stops: [a, b], airlineName: nil, flightNumber: nil, source: .hexdb)
        default:
            return nil
        }
    }

    /// Made-up aircraft records for the sample planes in screenshot runs: no network. The fictional airline's plane
    /// has none, so its header keeps the type in words.
    static func identity(hex: String) -> SkyAircraftIdentity? {
        switch hex {
        case "a4d5e6":
            return SkyAircraftIdentity(manufacturer: "Airbus", model: "A321-211", icaoType: "A321", registration: "N381DN",
                                       owner: "Delta Air Lines", operatorCode: "DAL")
        case "a7f001":
            return SkyAircraftIdentity(manufacturer: "Boeing", model: "737-8 MAX", icaoType: "B38M", registration: "N8710M",
                                       owner: "Southwest Airlines", operatorCode: "SWA")
        case "a2b3c4":
            return SkyAircraftIdentity(manufacturer: "Boeing", model: "737-8 MAX", icaoType: "B38M", registration: "N37502",
                                       owner: "United Airlines", operatorCode: "UAL")
        case "ab12ef":
            return SkyAircraftIdentity(manufacturer: "Boeing", model: "737-990ER", icaoType: "B739", registration: "N928AK",
                                       owner: "Alaska Airlines", operatorCode: "ASA")
        case "a5e7f2":
            return SkyAircraftIdentity(manufacturer: "Embraer", model: "ERJ 170-200 LR", icaoType: "E75L",
                                       registration: "N621SK", owner: "SkyWest Airlines", operatorCode: "SKW")
        case "a0c9e2":
            return SkyAircraftIdentity(manufacturer: "Cessna", model: "172S Skyhawk", icaoType: "C172", registration: "N172SF",
                                       owner: nil, operatorCode: nil)
        default:
            return nil
        }
    }

    /// Made-up positions seen this session, ending just before the plane's own reading, which the charts add last. A
    /// sample plane on a known flight climbs out of its departure airport and bends onto its track over nine minutes:
    /// a climb, a minute and a half level at about 5,000 ft, then on up to its current height, its ground speed
    /// growing with height. Any other has flown twelve minutes along a gentle turn, its height and speed worked back
    /// from its climb or descent.
    static func history(for p: SkyPlane, flight: Flight?, now: Date) -> [SkyLogPoint] {
        let track = p.trackDeg ?? 0
        let gs = p.groundSpeedKt ?? 250
        let alt = p.altitudeFt ?? 10_000
        let last = min(now, p.reportedAt)
        if let f = flight {
            let a = f.departure.airport.coordinate, end = p.coordinate
            let d = GeoMath.distanceKm(a, end)
            let control = GeoMath.destination(from: end, bearingDeg: track + 180, distanceKm: d * 0.55)
            let n = 54
            let minutes = 9.0
            return (0..<n).map { i -> SkyLogPoint in
                let t = Double(i) / Double(n)
                let u = 1 - t
                let c = Coord(lat: u * u * a.lat + 2 * u * t * control.lat + t * t * end.lat,
                              lon: u * u * a.lon + 2 * u * t * control.lon + t * t * end.lon)
                let ft: Double = sampleClimbFt(t, top: alt)
                // adsb.fi reports height in 25 ft steps, and speed wanders by a knot or two.
                let wobble: Double = 1.5 * sin(Double(i) * 1.7) * u
                let kt: Double = sampleClimbKt(t, ft: ft, top: alt, endKt: gs) + wobble
                return SkyLogPoint(coordinate: c, altitudeFt: (ft / 25).rounded() * 25, speedKt: kt,
                                   at: last.addingTimeInterval(-u * minutes * 60))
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
            out.append(SkyLogPoint(coordinate: c, altitudeFt: h, speedKt: s, at: last.addingTimeInterval(-back)))
        }
        return out.reversed()
    }

    /// Height on the sample climb at `t`, 0 at takeoff and 1 at the plane's reading: up to a level-off at about
    /// 43% of `top`, level from `t` 0.3 to 0.45, then on up to `top`, a little faster towards the end.
    static func sampleClimbFt(_ t: Double, top: Double) -> Double {
        let level: Double = (top * 0.435 / 100).rounded() * 100
        if t <= 0.3 {
            let u: Double = t / 0.3
            return level * (1 - pow(1 - u, 1.6))
        }
        if t <= 0.45 { return level }
        let u: Double = (t - 0.45) / 0.55
        return level + (top - level) * pow(u, 1.25)
    }

    /// Ground speed on the sample climb: 160 kt at takeoff building to 250 kt by the level-off, then held, with the
    /// speed over the ground growing about 2% for each 1,000 ft as the air thins; scaled to end on `endKt` at `top`.
    static func sampleClimbKt(_ t: Double, ft: Double, top: Double, endKt: Double) -> Double {
        let built: Double = t <= 0.3 ? 1 - pow(1 - t / 0.3, 2) : 1
        let indicated: Double = 160 + 90 * built
        let thin: Double = 1 + 0.02 * ft / 1_000
        let scale: Double = endKt / (250 * (1 + 0.02 * top / 1_000))
        return indicated * thin * scale
    }
}
