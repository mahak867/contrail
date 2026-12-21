import SwiftUI
import MapKit

// The plane detail sheet in "What's that plane?": who it is, what it's doing, where it is from you, and a small map
// with the plane, the line ahead of it and, when it's a flight Contrail knows, the whole route. No aircraft photos:
// none of the free photo sources found allows their use in an app.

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

    var body: some View {
        let s = sighting
        let match = SkyPlaneInfo.flight(for: s, flights: sample ? SkyDetailSample.flights(now: .now) : model.flights, now: .now)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    SkyDetailHeader(sighting: s)
                    SkyDetailMap(sighting: s, observer: observer, flight: match)
                    if let f = match {
                        trackButton(f)
                    }
                    SkyDetailStats(sighting: s, miles: miles)
                    SkyDetailIdentity(plane: s.plane)
                    Link(String(localized: "Aircraft positions: adsb.fi open data"), destination: ADSBNetwork.adsbFi.homepage)
                        .font(.footnote.weight(.semibold))
                        .accessibilityHint(String(localized: "Opens the adsb.fi website in your browser"))
                }
                .padding(16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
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

// MARK: - Header

private struct SkyDetailHeader: View {
    var sighting: SkySighting

    var body: some View {
        let p = sighting.plane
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
                }
            }
            if let a = sighting.airlineName {
                Text(verbatim: a).font(.headline).foregroundStyle(.secondary)
            }
            if let r = sighting.route {
                HStack(spacing: 8) {
                    Text(verbatim: "\(r.from) → \(r.to)")
                        .font(.system(.title2, design: .rounded).weight(.heavy))
                        .foregroundStyle(r.isYours ? Theme.route : Theme.sky)
                    Text(SkyText.routeOwner(r)).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            if let t = SkyPlaneInfo.trend(verticalRateFpm: p.verticalRateFpm) {
                Label(SkyDetailText.trend(t), systemImage: SkyDetailText.trendSymbol(t))
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(SkyDetailText.trendColor(t).opacity(0.14), in: Capsule())
                    .foregroundStyle(SkyDetailText.trendColor(t))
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
    var sighting: SkySighting
    var observer: Coord?
    var flight: Flight?

    var body: some View {
        let p = sighting.plane
        let line = SkyPlaneInfo.headingLine(p)
        let arc: [Coord]? = flight.map { f in
            GeoMath.greatCircle(f.departure.airport.coordinate, (f.divertedTo ?? f.arrival.airport).coordinate, segments: 96)
        }
        Map(initialPosition: camera(line: line)) {
            if let arc {
                MapPolyline(coordinates: arc.map(\.cl))
                    .stroke(Theme.route.opacity(0.85), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 6]))
            }
            if let line {
                MapPolyline(coordinates: line.map(\.cl))
                    .stroke(Theme.sky, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            }
            if let o = observer {
                Annotation(String(localized: "You"), coordinate: o.cl) {
                    Circle()
                        .fill(Theme.sky)
                        .frame(width: 14, height: 14)
                        .overlay(Circle().stroke(Color.white, lineWidth: 2.5))
                        .shadow(color: .black.opacity(0.25), radius: 2)
                }
                .annotationTitles(.hidden)
            }
            Annotation(p.callsign ?? p.id.uppercased(), coordinate: p.coordinate.cl) {
                Image(systemName: "airplane")
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle((sighting.route?.isYours ?? false) ? Theme.route : Theme.sky)
                    // The symbol points east; turn it to the plane's track.
                    .rotationEffect(.degrees((p.trackDeg ?? 90) - 90))
                    .padding(6)
                    .background(Theme.card.opacity(0.9), in: Circle())
            }
            .annotationTitles(.hidden)
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Theme.line, lineWidth: 1)
        }
        .id(sighting.id)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Map of the plane and where you are"))
        .accessibilityValue(flight == nil ? String(localized: "The line shows where it's heading.")
                                          : String(localized: "The line shows where it's heading; the dashed line is its route."))
    }

    private func camera(line: [Coord]?) -> MapCameraPosition {
        var fit = [sighting.plane.coordinate]
        if let o = observer { fit.append(o) }
        if let line { fit.append(contentsOf: line) }
        guard let r = SkyPlaneInfo.region(fitting: fit) else { return .automatic }
        return MapCameraPosition.region(MKCoordinateRegion(center: r.center.cl,
                                                           span: MKCoordinateSpan(latitudeDelta: r.latSpan, longitudeDelta: r.lonSpan)))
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
        VStack(alignment: .leading, spacing: 12) {
            Text(String(localized: "Aircraft"))
                .textCase(.uppercase)
                .font(.caption.weight(.semibold)).kerning(0.8)
                .foregroundStyle(Theme.muted)
                .accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 12) {
                KeyValue(key: String(localized: "Registration"), value: plane.registration ?? String(localized: "Not reported"))
                    .frame(maxWidth: .infinity, alignment: .leading)
                KeyValue(key: String(localized: "Aircraft type"), value: plane.typeCode ?? String(localized: "Not reported"))
                    .frame(maxWidth: .infinity, alignment: .leading)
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
}

// MARK: - Screenshot runs

/// `-contrail.shot.sky YES -contrail.shot.skydetail VLA12` opens the sky view with that sample plane's details.
enum SkyDetailSample {
    static var callsign: String? {
        guard ScreenshotScenario.isActive else { return nil }
        return UserDefaults.standard.string(forKey: "contrail.shot.skydetail")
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
}
