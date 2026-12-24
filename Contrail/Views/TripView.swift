import SwiftUI

// MARK: - Store

/// The user's trip names, splits and joins, saved in their own small file beside the flights.
@MainActor
final class TripStore: ObservableObject {
    static let shared = TripStore()

    @Published private(set) var overrides: TripOverrides
    /// Trips folded shut in My Flights, for this session.
    @Published var collapsed: Set<UUID> = []

    private let url: URL

    init(url: URL = TripStore.defaultURL) {
        self.url = url
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode(TripOverrides.self, from: data) {
            overrides = saved
        } else {
            overrides = TripOverrides()
        }
    }

    nonisolated static var defaultURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("trip-overrides.json")
    }

    func trips(_ flights: [Flight]) -> [TripGrouping.Trip] {
        TripGrouping.trips(flights, overrides: overrides)
    }

    func update(_ change: (inout TripOverrides) -> Void) {
        var next = overrides
        change(&next)
        guard next != overrides else { return }
        overrides = next
        save()
    }

    /// Drops entries for flights that were deleted.
    func prune(keeping ids: Set<UUID>) {
        let next = overrides.pruned(keeping: ids)
        guard next != overrides else { return }
        overrides = next
        save()
    }

    func toggleCollapsed(_ id: UUID) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if overrides.isEmpty {
            try? FileManager.default.removeItem(at: url)
        } else if let data = try? JSONEncoder().encode(overrides) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - Words

enum TripText {
    static func place(_ a: AirportRef) -> String { a.city.isEmpty ? a.code : a.city }

    /// The user's name for the trip, or "Trip to Tokyo".
    static func name(_ t: TripGrouping.Trip) -> String {
        if let n = t.customName { return n }
        return String(localized: "Trip to \(place(t.destination))", comment: "Automatic trip name, e.g. Trip to Tokyo")
    }

    /// "Fri 19 Dec – Sun 21 Dec", or one day.
    static func dates(_ t: TripGrouping.Trip) -> String {
        let a = Fmt.day(t.start, tz: t.legs[0].departure.airport.timeZone)
        let b = Fmt.day(t.end, tz: t.legs[t.legs.count - 1].arrival.airport.timeZone)
        return a == b ? a : "\(a) – \(b)"
    }

    /// "2 flights · 30h 10m door to door".
    static func summary(_ t: TripGrouping.Trip) -> String {
        String(localized: "\(Fmt.flights(t.legs.count)) · \(Fmt.duration(t.doorToDoor)) door to door",
               comment: "Trip summary: flight count and total time from first departure to last arrival")
    }

    /// "Stop in Chicago, 1h 35m", or "2 stops, longest 21h 05m in New York". Nil for a single flight.
    static func layovers(_ t: TripGrouping.Trip) -> String? {
        let stops = t.layovers
        guard let longest = stops.max(by: { $0.duration < $1.duration }) else { return nil }
        if stops.count == 1 {
            if longest.changesAirport {
                return String(localized: "Change airports, \(longest.airport.code) to \(longest.nextAirport.code), \(Fmt.duration(longest.duration))")
            }
            return String(localized: "Stop in \(place(longest.airport)), \(Fmt.duration(longest.duration))", comment: "One layover: where and how long")
        }
        return String(localized: "\(stops.count) stops, longest \(Fmt.duration(longest.duration)) in \(place(longest.airport))")
    }

    /// One leg as VoiceOver reads it: "VL 12, London to New York, Wed 20 Dec 10:00".
    static func spokenLeg(_ f: Flight) -> String {
        let tz = f.departure.airport.timeZone
        return String(localized: "\(f.number), \(place(f.departure.airport)) to \(place(f.arrival.airport)), \(Fmt.day(f.departure.best, tz: tz)) \(Fmt.time(f.departure.best, tz: tz))",
                      comment: "VoiceOver: one leg of a trip")
    }

    /// The whole trip in one sentence for VoiceOver.
    static func spoken(_ t: TripGrouping.Trip, now: Date) -> String {
        var parts = [name(t), dates(t), Fmt.flights(t.legs.count),
                     String(localized: "\(Fmt.spokenDuration(t.doorToDoor)) door to door")]
        if let l = layovers(t) { parts.append(l) }
        if !t.isPast(now: now) {
            let cur = t.legs[t.currentIndex(now: now)]
            parts.append(String(localized: "Now: \(cur.number), \(FlightClock.phase(cur, at: now).label)", comment: "VoiceOver: the leg of a trip that matters now and its status"))
        }
        return parts.joined(separator: ", ")
    }

    /// How a neighbouring trip is named in "Join …" actions: a lone flight by number and route, a trip by name.
    static func neighbour(_ t: TripGrouping.Trip) -> String {
        t.isMultiLeg ? name(t) : "\(t.legs[0].number) \(t.legs[0].departure.airport.code)–\(t.legs[0].arrival.airport.code)"
    }
}

// MARK: - Actions

/// Rename, split, join and reset for one trip, shared by My Flights and Passport.
struct TripActions {
    var trip: TripGrouping.Trip
    var previous: TripGrouping.Trip?
    var next: TripGrouping.Trip?

    var joinPreviousAnchor: UUID? { previous.flatMap { TripGrouping.joinAnchor(earlier: $0, later: trip) } }
    var joinNextAnchor: UUID? { next.flatMap { TripGrouping.joinAnchor(earlier: trip, later: $0) } }

    /// Neighbours of `trip` in `all` (sorted by start, as `TripGrouping.trips` returns them).
    static func make(_ trip: TripGrouping.Trip, in all: [TripGrouping.Trip]) -> TripActions {
        let i = all.firstIndex { $0.id == trip.id }
        return TripActions(trip: trip,
                           previous: i.flatMap { $0 > 0 ? all[$0 - 1] : nil },
                           next: i.flatMap { $0 + 1 < all.count ? all[$0 + 1] : nil })
    }
}

struct TripMenuItems: View {
    var actions: TripActions
    var onRename: () -> Void
    @ObservedObject private var store = TripStore.shared

    var body: some View {
        let t = actions.trip
        Button { onRename() } label: { Label("Rename trip", systemImage: "pencil") }
        if t.isMultiLeg {
            Menu {
                ForEach(Array(t.legs.dropFirst())) { leg in
                    Button { store.update { $0.split(before: leg.id) } } label: {
                        Text("Before \(leg.number) from \(leg.departure.airport.code)")
                    }
                }
            } label: { Label("Split trip", systemImage: "scissors") }
        }
        if let prev = actions.previous, let anchor = actions.joinPreviousAnchor {
            Button { store.update { $0.join(t.legs[0].id, to: anchor) } } label: {
                Label("Join with \(TripText.neighbour(prev))", systemImage: "arrow.up.to.line")
            }
        }
        if let next = actions.next, let anchor = actions.joinNextAnchor {
            Button { store.update { $0.join(next.legs[0].id, to: anchor) } } label: {
                Label("Join with \(TripText.neighbour(next))", systemImage: "arrow.down.to.line")
            }
        }
        if store.overrides.touches(t) {
            Divider()
            Button(role: .destructive) { store.update { $0.reset(t) } } label: {
                Label("Undo my trip changes", systemImage: "arrow.uturn.backward")
            }
        }
    }
}

/// The same actions for VoiceOver, on a row that reads as one element.
private struct TripAccessibilityActions: ViewModifier {
    var actions: TripActions
    var onRename: () -> Void
    @ObservedObject private var store = TripStore.shared

    func body(content: Content) -> some View {
        let t = actions.trip
        var view = AnyView(content.accessibilityAction(named: Text("Rename trip")) { onRename() })
        for leg in t.legs.dropFirst() {
            view = AnyView(view.accessibilityAction(named: Text("Split before \(leg.number)")) { store.update { $0.split(before: leg.id) } })
        }
        if let prev = actions.previous, let anchor = actions.joinPreviousAnchor {
            view = AnyView(view.accessibilityAction(named: Text("Join with \(TripText.neighbour(prev))")) { store.update { $0.join(t.legs[0].id, to: anchor) } })
        }
        if let next = actions.next, let anchor = actions.joinNextAnchor {
            view = AnyView(view.accessibilityAction(named: Text("Join with \(TripText.neighbour(next))")) { store.update { $0.join(next.legs[0].id, to: anchor) } })
        }
        return view
    }
}

/// Each leg as VoiceOver custom content ("More content" rotor), so the trip reads as one element.
private struct TripLegsContent: ViewModifier {
    var legs: [Flight]

    func body(content: Content) -> some View {
        var view = AnyView(content)
        for (i, leg) in legs.enumerated() {
            view = AnyView(view.accessibilityCustomContent(Text("Flight \(i + 1)"), Text(TripText.spokenLeg(leg))))
        }
        return view
    }
}

/// "Rename trip" alert with a text field. Empty goes back to the automatic name.
struct TripRenameAlert: ViewModifier {
    @Binding var trip: TripGrouping.Trip?
    @State private var draft = ""
    @ObservedObject private var store = TripStore.shared

    func body(content: Content) -> some View {
        content
            .alert("Rename trip", isPresented: Binding(get: { trip != nil }, set: { if !$0 { trip = nil } })) {
                TextField("Trip name", text: $draft)
                Button("Save") {
                    if let t = trip { store.update { $0.rename(t, to: draft) } }
                    trip = nil
                }
                Button("Cancel", role: .cancel) { trip = nil }
            } message: {
                Text("Leave it empty to use the automatic name.")
            }
            .onChange(of: trip?.id) { _, _ in draft = trip?.customName ?? "" }
    }
}

extension View {
    func tripRenameAlert(_ trip: Binding<TripGrouping.Trip?>) -> some View { modifier(TripRenameAlert(trip: trip)) }
}

// MARK: - My Flights header

/// The row above a trip's legs in My Flights: name, route, door-to-door time, layovers and the status of the leg that
/// matters now. Tapping it folds the legs away.
struct TripHeaderRow: View {
    var trip: TripGrouping.Trip
    var actions: TripActions
    var collapsed: Bool
    var now: Date
    var onToggle: () -> Void
    var onRename: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let t = trip
        let current = t.legs[t.currentIndex(now: now)]
        HStack(alignment: .top, spacing: 12) {
            Button(action: onToggle) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "suitcase.rolling.fill")
                        .font(.title3)
                        .foregroundStyle(Theme.route)
                        .frame(width: 32, height: 32)
                        .background(Theme.route.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(TripText.name(t)).font(.headline).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                        Text(t.route).font(.caption.monospaced()).foregroundStyle(Theme.muted).lineLimit(2)
                        Text(TripText.summary(t)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        if let l = TripText.layovers(t) {
                            Text(l).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer(minLength: 4)
                    VStack(alignment: .trailing, spacing: 8) {
                        if !t.isPast(now: now) { StatusPill(flight: current, now: now) }
                        Image(systemName: "chevron.down")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(Theme.muted)
                            .rotationEffect(.degrees(collapsed ? -90 : 0))
                            .contrailAnimation(Theme.Motion.snappy, value: collapsed)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Menu {
                TripMenuItems(actions: actions, onRename: onRename)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripText.spoken(t, now: now))
        .accessibilityValue(collapsed ? Text("Flights hidden") : Text("Flights shown"))
        .accessibilityHint(Text("Double-tap to show or hide its flights"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onToggle() }
        .modifier(TripLegsContent(legs: t.legs))
        .modifier(TripAccessibilityActions(actions: actions, onRename: onRename))
    }
}

// MARK: - Route sketch

/// A trip's legs drawn as great-circle lines in a box, keeping the map's proportions. Pure, so it is easy to test.
enum TripSketch {
    struct Stop: Equatable {
        var code: String
        var point: CGPoint
    }

    struct Layout: Equatable {
        /// One polyline per leg.
        var legs: [[CGPoint]]
        /// Each airport once, in the order the trip reaches it.
        var stops: [Stop]
    }

    /// Wraps a longitude difference into -180...180.
    static func wrap(_ d: Double) -> Double {
        var x = d.truncatingRemainder(dividingBy: 360)
        if x > 180 { x -= 360 }
        if x < -180 { x += 360 }
        return x
    }

    static func layout(_ legs: [Flight], in size: CGSize, inset: CGFloat = 12, segments: Int = 24) -> Layout {
        guard !legs.isEmpty, size.width > 0, size.height > 0 else { return Layout(legs: [], stops: []) }
        // Longitudes unwrapped point to point, so a route over the date line stays in one piece.
        var lastLon: Double?
        var paths: [[(lat: Double, lon: Double)]] = []
        var stopCoords: [(code: String, lat: Double, lon: Double)] = []
        func unwrap(_ lon: Double) -> Double {
            let v = lastLon.map { $0 + wrap(lon - $0) } ?? lon
            lastLon = v
            return v
        }
        for leg in legs {
            let pts = GeoMath.greatCircle(leg.departure.airport.coordinate, leg.arrival.airport.coordinate, segments: segments)
            let path = pts.map { (lat: $0.lat, lon: unwrap($0.lon)) }
            paths.append(path)
            for (code, p) in [(leg.departure.airport.code, path.first), (leg.arrival.airport.code, path.last)] {
                if let p, !stopCoords.contains(where: { $0.code == code }) { stopCoords.append((code, p.lat, p.lon)) }
            }
        }
        let all = paths.flatMap { $0 }
        let lats = all.map { $0.lat }, lons = all.map { $0.lon }
        let minLat = lats.min() ?? 0, maxLat = lats.max() ?? 0
        let minLon = lons.min() ?? 0, maxLon = lons.max() ?? 0
        let k = cos(GeoMath.rad((minLat + maxLat) / 2))
        let spanX = max((maxLon - minLon) * k, 0.5), spanY = max(maxLat - minLat, 0.5)
        let w = Double(size.width - 2 * inset), h = Double(size.height - 2 * inset)
        let scale = min(w / spanX, h / spanY)
        let ox = Double(inset) + (w - (maxLon - minLon) * k * scale) / 2
        let oy = Double(inset) + (h - (maxLat - minLat) * scale) / 2
        func point(_ lat: Double, _ lon: Double) -> CGPoint {
            CGPoint(x: ox + (lon - minLon) * k * scale, y: oy + (maxLat - lat) * scale)
        }
        return Layout(legs: paths.map { $0.map { point($0.lat, $0.lon) } },
                      stops: stopCoords.map { Stop(code: $0.code, point: point($0.lat, $0.lon)) })
    }

    /// How many points along a leg to look when judging which way the line leaves a stop.
    static let neighbourStep = 3

    /// Whether a stop's code goes below its dot: when every leg at the stop comes in from above (a valley between two
    /// arcs, or the end of an arc coming down), since a code above would sit on the line there.
    static func labelBelow(_ stop: CGPoint, legs: [[CGPoint]], tolerance: CGFloat = 1) -> Bool {
        var neighbours: [CGPoint] = []
        for path in legs where path.count >= 2 {
            let step = min(neighbourStep, path.count - 1)
            if let f = path.first, abs(f.x - stop.x) < 0.5, abs(f.y - stop.y) < 0.5 { neighbours.append(path[step]) }
            if let l = path.last, abs(l.x - stop.x) < 0.5, abs(l.y - stop.y) < 0.5 { neighbours.append(path[path.count - 1 - step]) }
        }
        guard !neighbours.isEmpty else { return false }
        return neighbours.allSatisfy { $0.y < stop.y - tolerance }
    }

    /// A small arrowhead (tip first) just short of the last stop, pointing the way the last leg flies, so a trip drawn
    /// right to left still reads the right way.
    static func arrowhead(_ legs: [[CGPoint]], size: CGFloat = 7, gap: CGFloat = 6) -> [CGPoint]? {
        guard let path = legs.last, path.count >= 2, let end = path.last else { return nil }
        let from: CGPoint = path[max(0, path.count - 3)]
        let dx: CGFloat = end.x - from.x, dy: CGFloat = end.y - from.y
        let len: CGFloat = (dx * dx + dy * dy).squareRoot()
        guard len > 0.01 else { return nil }
        let ux: CGFloat = dx / len, uy: CGFloat = dy / len
        let tip = CGPoint(x: end.x - ux * gap, y: end.y - uy * gap)
        let baseX: CGFloat = tip.x - ux * size, baseY: CGFloat = tip.y - uy * size
        let half: CGFloat = size * 0.55
        return [tip, CGPoint(x: baseX - uy * half, y: baseY + ux * half), CGPoint(x: baseX + uy * half, y: baseY - ux * half)]
    }
}

/// The trip's legs as magenta arcs with the airports marked. Decorative: the card says the route in words.
struct TripRouteSketch: View {
    var legs: [Flight]
    var tint: Color = Theme.route
    var ink: Color = .white

    var body: some View {
        Canvas { ctx, size in
            // A little more room than the line needs, for a code drawn below the lowest stop.
            let l = TripSketch.layout(legs, in: size, inset: 20)
            for path in l.legs {
                var p = Path()
                p.addLines(path)
                ctx.stroke(p, with: .color(tint.opacity(0.35)), style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
                ctx.stroke(p, with: .color(tint), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            if let head = TripSketch.arrowhead(l.legs) {
                var p = Path()
                p.addLines(head)
                p.closeSubpath()
                ctx.fill(p, with: .color(tint))
            }
            for s in l.stops {
                let r: CGFloat = 4
                ctx.fill(Path(ellipseIn: CGRect(x: s.point.x - r, y: s.point.y - r, width: 2 * r, height: 2 * r)), with: .color(ink))
                let below: Bool = TripSketch.labelBelow(s.point, legs: l.legs)
                ctx.draw(Text(s.code).font(.caption2.weight(.bold)).foregroundStyle(ink.opacity(0.85)),
                         at: CGPoint(x: s.point.x, y: below ? s.point.y + 8 : s.point.y - 12), anchor: below ? .top : .bottom)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Passport

/// The way into the Trips page from Passport.
struct TripsEntryCard: View {
    var count: Int

    static func countText(_ n: Int) -> String {
        switch n {
        case 0: return String(localized: "Flights close together become a trip")
        case 1: return String(localized: "1 trip")
        default: return String(localized: "\(n) trips")
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "suitcase.rolling.fill")
                .font(.title2)
                .foregroundStyle(Theme.route)
                .frame(width: 44, height: 44)
                .background(Theme.route.opacity(0.14), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Trips").font(.headline)
                Text(Self.countText(count))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Trips"))
        .accessibilityValue(Text(count == 0 ? String(localized: "None yet") : Self.countText(count)))
        .accessibilityAddTraits(.isLink)
    }
}

/// Every trip of two or more flights, coming up first and then by year.
struct TripsPage: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = TripStore.shared
    @State private var renaming: TripGrouping.Trip?
    @State private var introDone = false

    private struct TripSection: Identifiable {
        var id: String
        var title: String
        var trips: [TripGrouping.Trip]
    }

    private func groups(_ trips: [TripGrouping.Trip], now: Date) -> [TripSection] {
        let multi = trips.filter(\.isMultiLeg)
        var out: [TripSection] = []
        let ahead = multi.filter { !$0.isPast(now: now) }
        if !ahead.isEmpty { out.append(TripSection(id: "ahead", title: String(localized: "Coming up"), trips: ahead)) }
        let past = multi.filter { $0.isPast(now: now) }
        let byYear = Dictionary(grouping: past) { Calendar.current.component(.year, from: $0.start) }
        for y in byYear.keys.sorted(by: >) {
            out.append(TripSection(id: "y\(y)", title: String(y), trips: (byYear[y] ?? []).sorted { $0.start > $1.start }))
        }
        return out
    }

    var body: some View {
        let now = Date.now
        let all = store.trips(model.flights)
        let shown = groups(all, now: now)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Flights that leave within two days of the last landing, from the same airport or one nearby, are grouped into a trip. Rename, split or join trips from each card's menu.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                if shown.isEmpty {
                    EmptyStateView(symbol: "suitcase.rolling", title: String(localized: "No trips yet"),
                                   message: String(localized: "When you add a connection or a return flight, the flights show up here together as one trip."))
                        .padding(.vertical, 32)
                }
                ForEach(shown) { g in
                    Text(g.title).font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                        .padding(.top, 6)
                    ForEach(Array(g.trips.enumerated()), id: \.element.id) { i, t in
                        TripCard(trip: t, actions: TripActions.make(t, in: all), now: now, miles: model.settings.usesMiles) { renaming = t }
                            .staggeredAppear(i, active: !introDone)
                    }
                }
            }
            .padding(16)
            .readableWidth()
        }
        .background(Theme.ground)
        .navigationTitle("Trips")
        .tripRenameAlert($renaming)
        .onAppear { store.prune(keeping: Set(model.flights.map(\.id))) }
        .task {
            try? await Task.sleep(nanoseconds: UInt64(MotionPlan.introWindow * 1_000_000_000))
            introDone = true
        }
    }
}

/// One trip in Passport: name, dates, a small route map, the numbers and each leg.
struct TripCard: View {
    var trip: TripGrouping.Trip
    var actions: TripActions
    var now: Date
    var miles: Bool
    var onRename: () -> Void
    @ScaledMetric(relativeTo: .title) private var nameSize: CGFloat = 26

    var body: some View {
        let t = trip
        let style = Theme.Hero.routes
        VStack(spacing: 10) {
            HeroCard(style: style, shareTitle: TripText.name(t)) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(TripText.dates(t).uppercased())
                        .font(.caption.weight(.semibold)).kerning(0.8)
                        .foregroundStyle(style.secondaryInk)
                    Text(TripText.name(t))
                        .font(.system(size: nameSize, weight: .bold, design: .rounded))
                        .lineLimit(2).minimumScaleFactor(0.7)
                    Text(t.route).font(.subheadline.monospaced()).foregroundStyle(style.secondaryInk)
                    TripRouteSketch(legs: t.legs, tint: style.glow, ink: style.ink)
                        .frame(height: 120)
                    HStack(alignment: .top, spacing: 16) {
                        stat("\(t.legs.count)", String(localized: "Flights"))
                        stat(Fmt.distance(t.totalKm, miles: miles), String(localized: "Distance"))
                        stat(Fmt.duration(t.doorToDoor), String(localized: "Door to door"))
                    }
                    if let l = TripText.layovers(t) {
                        Text(l).font(.footnote.monospacedDigit()).foregroundStyle(style.secondaryInk)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(TripText.spoken(t, now: now))
                .modifier(TripLegsContent(legs: t.legs))
            }
            VStack(spacing: 0) {
                ForEach(Array(t.legs.enumerated()), id: \.element.id) { i, leg in
                    if i > 0 { Divider().overlay(Theme.hairline) }
                    NavigationLink { FlightDetailView(flightID: leg.id) } label: { legRow(leg) }
                        .buttonStyle(.plain)
                }
                Divider().overlay(Theme.hairline)
                Menu {
                    TripMenuItems(actions: actions, onRename: onRename)
                } label: {
                    Label("Edit trip", systemImage: "slider.horizontal.3")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Theme.route)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.system(.title3, design: .rounded).weight(.bold)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).foregroundStyle(Theme.Hero.routes.secondaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func legRow(_ f: Flight) -> some View {
        let tz = f.departure.airport.timeZone
        return HStack(spacing: 10) {
            Text(f.number).font(.subheadline.weight(.semibold)).frame(minWidth: 64, alignment: .leading)
            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.subheadline.monospaced())
            Spacer(minLength: 6)
            Text(Fmt.day(f.departure.best, tz: tz)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                .accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripText.spokenLeg(f))
        .accessibilityAddTraits(.isLink)
    }
}

/// Passport's way into Trips. Screenshot runs (`-contrail.shot.trips YES`) open the page straight away.
struct TripsEntryLink: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var store = TripStore.shared
    @State private var open = false

    var body: some View {
        let count = store.trips(model.flights).filter(\.isMultiLeg).count
        Button { open = true } label: { TripsEntryCard(count: count) }
            .buttonStyle(.plain)
            .navigationDestination(isPresented: $open) { TripsPage() }
            .onAppear {
                if ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "contrail.shot.trips") { open = true }
            }
    }
}
