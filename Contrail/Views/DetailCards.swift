import SwiftUI
import MapKit

// MARK: - Card chrome

/// Premium card surface for the detail panel: Theme.card on the Theme.sheet panel, 20pt continuous corners,
/// hairline border, uppercase caption header with a symbol, optional status accent bar and soft glow.
struct DetailCard<Content: View>: View {
    var title: String?
    var systemImage: String?
    /// Status colour for a bar on the leading edge. The card's text always carries the status too.
    var accent: Color? = nil
    /// Soft corner glow for a "hero" moment (use sparingly).
    var glow: Color? = nil
    @ViewBuilder var content: Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label(title, systemImage: systemImage ?? "circle")
                    .textCase(.uppercase)
                    .font(.caption.weight(.semibold))
                    .kerning(0.8)
                    .foregroundStyle(Theme.muted)
                    .labelStyle(.titleAndIcon)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityHeading(.h2)
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 16)
        .padding(.trailing, 16)
        .padding(.leading, accent == nil ? 16 : 20)
        .background {
            ZStack {
                Theme.card
                if let glow, !reduceTransparency {
                    RadialGradient(colors: [glow.opacity(0.16), .clear], center: .topTrailing, startRadius: 0, endRadius: 220)
                }
            }
        }
        .overlay(alignment: .leading) {
            // Inset from the rounded corners so the bar stays straight instead of bending round them.
            if let accent {
                Capsule().fill(accent).frame(width: 4)
                    .padding(.vertical, 16).padding(.leading, 6)
                    .accessibilityHidden(true)
            }
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

// MARK: - Delay forecast

struct ForecastCard: View {
    var flight: Flight
    var forecast: DelayForecast
    @State var barsIn = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.accessibilityDifferentiateWithoutColor) var differentiateWithoutColor

    var body: some View {
        let fo = forecast
        let dTZ = flight.departure.airport.timeZone
        let accent = fo.expectedMinutes >= 30 ? Theme.bad : (fo.expectedMinutes >= 10 ? Theme.warn : Theme.ok)
        DetailCard(title: String(localized: "Delay forecast"), systemImage: "wand.and.stars", accent: accent, glow: Theme.Hero.delays.glow) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) { headline(fo); Spacer(minLength: 8); confidence(fo) }
                VStack(alignment: .leading, spacing: 2) { headline(fo); confidence(fo) }
            }
            if fo.expectedMinutes >= 10 {
                Text("Expected departure \(Fmt.timeWithZone(flight.departure.scheduled.addingTimeInterval(Double(fo.expectedMinutes) * 60), tz: dTZ)) (our forecast) · the airline shows \(Fmt.timeWithZone(flight.departure.best, tz: dTZ))")
                    .font(.footnote).foregroundStyle(Theme.muted)
            }
            VStack(spacing: 6) {
                ForEach(Array(zip(DelayForecast.bucketLabels, fo.buckets).enumerated()), id: \.offset) { index, pair in
                    bucketRow(index: index, label: pair.0, p: pair.1)
                }
            }
            // One element with every bucket in its value, and an Audio Graph of the five bars.
            .chartAudio(ChartAudio.forecast(fo))
            VStack(alignment: .leading, spacing: 6) {
                Text("Why").font(.caption.weight(.semibold)).foregroundStyle(Theme.muted)
                ForEach(fo.reasons, id: \.self) { r in
                    Label(r, systemImage: "circle.fill").font(.footnote).labelStyle(BulletLabel())
                }
            }
            Text("This is our own forecast, not an airline statement.").font(.caption2).foregroundStyle(Theme.muted)
        }
    }

    private func headline(_ fo: DelayForecast) -> some View {
        let tint = fo.expectedMinutes >= 30 ? Theme.bad : (fo.expectedMinutes >= 10 ? Theme.warn : Theme.ok)
        let symbol = fo.expectedMinutes >= 10 ? "clock.badge.exclamationmark" : "checkmark.circle"
        return Label(fo.expectedMinutes < 10 ? String(localized: "Likely on time") : String(localized: "About \(fo.expectedMinutes) min late"), systemImage: symbol)
            .font(.title3.bold())
            .foregroundStyle(tint)
            .contrailNumeric(value: fo.expectedMinutes)
    }

    private func confidenceText(_ c: DelayForecast.Confidence) -> String {
        switch c {
        case .low: return String(localized: "Low confidence")
        case .medium: return String(localized: "Medium confidence")
        case .high: return String(localized: "High confidence")
        }
    }

    private func confidence(_ fo: DelayForecast) -> some View {
        Text(confidenceText(fo.confidence)).font(.caption).foregroundStyle(Theme.muted)
    }
}

extension ForecastCard {
    /// Symbol and fill that repeat the bar's meaning, so it never depends on colour.
    static func bucketStyle(index: Int) -> (symbol: String, tint: Color) {
        switch index {
        case 0: return ("checkmark.circle.fill", Theme.ok)
        case 4: return ("xmark.octagon.fill", Theme.bad)
        default: return ("clock.fill", Theme.warn)
        }
    }

    /// The filled part of a bucket's bar: nothing at 0%, at least a round dot (the bar's height) for a small share.
    static func barWidth(_ p: Double, in width: CGFloat, height: CGFloat) -> CGFloat {
        guard Int((p * 100).rounded()) > 0, width > 0 else { return 0 }
        return min(width, max(height, width * CGFloat(p)))
    }

    func bucketRow(index: Int, label: String, p: Double) -> some View {
        let style = Self.bucketStyle(index: index)
        let pct = Int((p * 100).rounded())
        // The icon beside each row already says which bucket it is; with Differentiate Without Colour on, the late
        // and cancelled bars also get diagonal stripes.
        let hatched: Bool = differentiateWithoutColor && index != 0
        let bar = GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(style.tint)
                    .overlay { if hatched { ForecastBarHatching() } }
                    .clipShape(Capsule())
                    .frame(width: barsIn ? Self.barWidth(p, in: g.size.width, height: 8) : 0)
                    .opacity(pct > 0 ? 1 : 0)
            }
        }
        .frame(height: 8)
        .contrailAnimation(Theme.Motion.stagger(index), value: barsIn)
        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Label { Text("\(label) \(pct)%") } icon: { Image(systemName: style.symbol).foregroundStyle(style.tint) }.font(.caption)
                    bar
                }
            } else {
                HStack(spacing: 8) {
                    Label { Text(label) } icon: { Image(systemName: style.symbol).foregroundStyle(style.tint) }
                        .font(.caption)
                        .frame(width: 110, alignment: .leading)
                    bar
                    Text("\(pct)%").font(.caption.monospacedDigit()).frame(width: 40, alignment: .trailing)
                        .contrailNumeric(value: pct)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label)")
        .accessibilityValue("\(pct) percent")
        .onAppear { barsIn = true }
    }
}

/// Thin diagonal stripes for a forecast bar, drawn across its whole frame and clipped by the bar.
private struct ForecastBarHatching: View {
    var body: some View {
        Canvas { ctx, size in
            var p = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 5
            }
            ctx.stroke(p, with: .color(Color.white.opacity(0.55)), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BulletLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Theme.route).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] }
            configuration.title
        }
    }
}

// MARK: - Where's my plane

struct InboundCard: View {
    var flight: Flight
    var now: Date
    @ObservedObject private var plans = PlanStore.shared
    @State private var paywall = false

    var body: some View {
        DetailCard(title: String(localized: "Where's my plane"), systemImage: "airplane.arrival", accent: Theme.sky) {
            if let inb = flight.inbound {
                let tz = flight.departure.airport.timeZone
                let ready = inb.arrival.addingTimeInterval(DelayPredictor.minimumTurn(flight) * 60)
                let slack = Int(flight.departure.scheduled.timeIntervalSince(inb.arrival) / 60)
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(inb.number) from \(inb.from.city.isEmpty ? inb.from.code : inb.from.city)").font(.headline)
                        Text(inboundStatus(inb)).font(.subheadline).foregroundStyle(inb.arrivalDelayMinutes >= 15 ? Theme.warn : Theme.muted)
                    }
                    Spacer()
                    Text(inb.from.code + " → " + flight.departure.airport.code).font(.subheadline.monospaced().weight(.semibold))
                        .fixedSize()
                }
                AdaptiveRow {
                    KeyValue(key: String(localized: "Lands here"), value: Fmt.timeWithZone(inb.arrival, tz: tz, place: flight.departure.airport.city), mono: true,
                             spoken: Fmt.spokenTime(inb.arrival, tz: tz))
                    KeyValue(key: String(localized: "On the ground"), value: slack > 0 ? Fmt.duration(Double(slack) * 60) : String(localized: "None"), mono: true,
                             spoken: slack > 0 ? Fmt.spokenDuration(Double(slack) * 60) : nil)
                    KeyValue(key: String(localized: "Ready to board by"), value: Fmt.timeWithZone(ready, tz: tz, place: flight.departure.airport.city), mono: true,
                             spoken: Fmt.spokenTime(ready, tz: tz))
                }
                if ready > flight.departure.best {
                    Label("Your plane can't be ready before \(Fmt.timeWithZone(ready, tz: tz, place: flight.departure.airport.city)). Expect a later departure.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.warn)
                }
                let legs = PlaneDay.legs(inb, to: flight.departure.airport)
                if legs.count > 1 {
                    Divider()
                    Text("Your plane's day").font(.subheadline.weight(.semibold))
                    if plans.isLocked(.planeHistory) {
                        PremiumTeaser(text: String(localized: "See every flight your plane makes before yours, and whether it is running late.")) { paywall = true }
                    } else {
                        ForEach(Array(legs.enumerated()), id: \.offset) { _, leg in
                            PlaneLegRow(leg: leg, now: now)
                        }
                        let trend = PlaneDay.trend(legs)
                        if let sentence = PlaneDay.sentence(trend, legs: legs.count) {
                            Text(sentence).font(.footnote)
                                .foregroundStyle(trend == .slipping || trend == .steadyLate ? Theme.warn : Theme.muted)
                        }
                    }
                }
            } else if flight.departure.scheduled.timeIntervalSince(now) > 25 * 3600 {
                Text("Tracking starts 25 hours before departure, once the airline assigns an aircraft.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                EmptyValue(text: String(localized: "Aircraft not assigned yet. The incoming plane usually appears once the airline assigns a tail number."))
            }
        }
        .premiumPaywall($paywall)
    }

    func inboundStatus(_ inb: InboundLeg) -> String {
        let late = inb.arrivalDelayMinutes >= 5 ? Fmt.delay(inb.arrivalDelayMinutes) : nil
        if now >= inb.arrival { return String(localized: "Landed \(Fmt.relative(inb.arrival, now: now))") }
        if now >= inb.departure {
            let s = String(localized: "In the air, lands \(Fmt.relative(inb.arrival, now: now))")
            return late.map { "\(s) (\($0))" } ?? s
        }
        let s = String(localized: "Departs \(inb.from.code) \(Fmt.relative(inb.departure, now: now))")
        return late.map { "\(s), \($0)" } ?? s
    }
}

/// One earlier flight of your aircraft: route, number, when it lands and how late.
struct PlaneLegRow: View {
    var leg: PlaneLeg
    var now: Date

    var body: some View {
        let d = leg.arrivalDelayMinutes
        let landed = now >= leg.arrival
        let when = Fmt.time(leg.arrival, tz: leg.to.timeZone)
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(leg.from.code) → \(leg.to.code)").font(.subheadline.monospaced().weight(.semibold))
                Text("\(leg.number) · \(landed ? String(localized: "landed \(when)") : String(localized: "lands \(when)"))")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 0)
            Text(Fmt.delay(d)).font(.subheadline.monospacedDigit().weight(.semibold))
                .foregroundStyle(d >= 15 ? Theme.warn : Theme.ok)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Connection assistant

struct ConnectionCard: View {
    var plan: ConnectionPlan
    var now: Date
    var incoming: Bool
    /// Gate positions from OpenStreetMap, once both are found.
    @State private var gates: (from: Coord, to: Coord)?

    static func gatesSentence(_ c: ConnectionPlan) -> String {
        let a = c.first.arrival, d = c.next.departure
        let arrives = a.gate.map { String(localized: "\(c.first.number) arrives at gate \($0)") } ?? String(localized: "\(c.first.number) arrives at a gate not published yet")
        let leaves = d.gate.map { String(localized: "\(c.next.number) leaves from gate \($0)") } ?? String(localized: "\(c.next.number) leaves from a gate not published yet")
        let at = a.terminal.map { " (" + String(localized: "Terminal \($0)") + ")" } ?? ""
        let dt = d.terminal.map { " (" + String(localized: "Terminal \($0)") + ")" } ?? ""
        return "\(arrives)\(at). \(leaves)\(dt)."
    }

    private var walk: GateWalk.Estimate? {
        gates.map { GateWalk.estimate(from: $0.from, to: $0.to, terminalChange: GateWalk.terminalChange(plan)) }
    }

    private func loadGates() async {
        guard GateWalk.applies(to: plan), let g1 = plan.first.arrival.gate, let g2 = plan.next.departure.gate else { gates = nil; return }
        let hub = plan.first.arrival.airport
        async let a = GateLocator.shared.coordinate(forGate: g1, terminal: plan.first.arrival.terminal, airportCode: hub.code, near: hub.coordinate)
        async let b = GateLocator.shared.coordinate(forGate: g2, terminal: plan.next.departure.terminal, airportCode: hub.code, near: hub.coordinate)
        if let a = await a, let b = await b { gates = (a, b) } else { gates = nil }
    }

    private func ratingLabel(_ c: ConnectionPlan) -> some View {
        Label(c.rating.label, systemImage: c.rating == .risky ? "exclamationmark.triangle.fill" : (c.rating == .tight ? "exclamationmark.circle" : "checkmark.circle"))
            .font(.title3.bold()).foregroundStyle(Theme.rating(c.rating))
            .lineLimit(1).fixedSize()
    }

    private func layoverText(_ c: ConnectionPlan) -> some View {
        Text("\(Fmt.duration(Double(c.layoverMinutes) * 60)) layover").font(.subheadline)
    }

    private func minimumText(_ c: ConnectionPlan) -> some View {
        Text("Minimum \(c.minimumConnection) min").font(.caption).foregroundStyle(Theme.muted)
    }

    var body: some View {
        let c = walk.map(plan.withGateWalk) ?? plan
        let hub = c.first.arrival.airport
        DetailCard(title: incoming ? String(localized: "Arriving from \(c.first.number)") : String(localized: "Connection at \(hub.code)"), systemImage: "arrow.triangle.branch", accent: Theme.rating(c.rating), glow: Theme.Hero.routes.glow) {
            // One line when it fits; otherwise the minimum moves under the rating, so "Relaxed" never breaks mid-word.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline) {
                    ratingLabel(c)
                    layoverText(c)
                    Spacer(minLength: 8)
                    minimumText(c)
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        ratingLabel(c)
                        layoverText(c)
                    }
                    minimumText(c)
                }
                VStack(alignment: .leading, spacing: 2) {
                    ratingLabel(c)
                    layoverText(c)
                    minimumText(c)
                }
            }
            Text(Self.gatesSentence(c))
                .font(.footnote).foregroundStyle(Theme.muted)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(c.steps) { s in
                    HStack {
                        Image(systemName: s.icon).frame(width: 22).foregroundStyle(Theme.sky).accessibilityHidden(true)
                        Text(s.title).font(.subheadline)
                        Spacer()
                        Text("\(s.minutes) min").font(.subheadline.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let g = gates, let w = c.gateWalk {
                GateToGateMap(from: g.from, to: g.to, fromGate: c.first.arrival.gate ?? "", toGate: c.next.departure.gate ?? "")
                Text(GateToGateMap.summary(w))
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                OpenStreetMapCredit()
            }
            Divider()
            HStack {
                Text(c.marginMinutes >= 0 ? String(localized: "\(c.marginMinutes) min to spare") : String(localized: "\(-c.marginMinutes) min short")).font(.subheadline.weight(.semibold))
                    .foregroundStyle(c.marginMinutes >= 15 ? Theme.ok : (c.marginMinutes >= 0 ? Theme.warn : Theme.bad))
                Spacer()
                let doorsClose = FlightClock.doorsClose(c.next)
                if now < doorsClose && now > c.first.arrival.best.addingTimeInterval(-3600) {
                    Text("Doors close \(Fmt.relative(doorsClose, now: now))").font(.subheadline.monospacedDigit())
                }
            }
            if c.rating == .risky {
                Text("This connection is at risk. Ask the crew before landing about seating near the front, and check the airline app for later options.")
                    .font(.footnote).foregroundStyle(Theme.bad)
            }
            Button {
                let item = MKMapItem(placemark: MKPlacemark(coordinate: hub.coordinate.cl))
                item.name = "\(hub.name) " + String(localized: "Terminal \(c.next.departure.terminal ?? "")")
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
            } label: { Label("Open terminal map", systemImage: "map") }
                .accessibilityHint("Opens walking directions in Maps")
                .font(.footnote.weight(.semibold))
                .frame(minHeight: 44)
        }
        .task(id: "\(plan.id)-\(plan.first.arrival.gate ?? "")-\(plan.next.departure.gate ?? "")") { await loadGates() }
    }
}

/// The two gates of a connection on a small map, joined by a straight dashed line.
struct GateToGateMap: View {
    var from: Coord
    var to: Coord
    var fromGate: String
    var toGate: String

    /// "About 1.5 km on foot (1.1 km in a straight line). That's far enough that there is likely a train or walkway."
    static func summary(_ w: GateWalk.Estimate) -> String {
        let walk = Fmt.walkDistance(meters: Double(w.walkMeters), miles: SharedStore.usesMiles)
        let straight = Fmt.walkDistance(meters: Double(w.straightMeters), miles: SharedStore.usesMiles)
        var out = String(localized: "About \(walk) on foot between the gates (\(straight) in a straight line).")
        if w.likelyTrain {
            out += " " + String(localized: "That's far enough that the airport likely has a train or moving walkway for it, so follow the signs.")
        }
        out += " " + String(localized: "Gate positions from OpenStreetMap.")
        return out
    }

    var body: some View {
        let mid = Coord(lat: (from.lat + to.lat) / 2, lon: (from.lon + to.lon) / 2)
        let span = max(GeoMath.distanceKm(from, to) * 1000 * 1.8, 600)
        Map(initialPosition: .region(MKCoordinateRegion(center: mid.cl, latitudinalMeters: span, longitudinalMeters: span)), interactionModes: []) {
            MapPolyline(coordinates: [from.cl, to.cl])
                .stroke(Theme.sky, style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [6, 6]))
            Annotation(fromGate, coordinate: from.cl) { GateDot(icon: "airplane.arrival") }
            Annotation(toGate, coordinate: to.cl) { GateDot(icon: "airplane.departure") }
        }
        .mapStyle(.standard(pointsOfInterest: .excludingAll))
        .frame(height: 150)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement()
        .accessibilityLabel(Text("Map of gate \(fromGate) and gate \(toGate)"))
    }
}

private struct GateDot: View {
    var icon: String
    var body: some View {
        Image(systemName: icon)
            .font(.caption.weight(.bold))
            .foregroundStyle(.white)
            .padding(6)
            .background(Circle().fill(Theme.sky))
    }
}

// MARK: - Gates and bags

struct GateCard: View {
    var flight: Flight
    var history: [Flight]
    var now: Date = .now

    static func nonEmpty(_ s: String?) -> String? {
        guard let s, !s.isEmpty else { return nil }
        return s
    }

    private func field(_ key: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption).foregroundStyle(Theme.muted)
            Text(text).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// Two known values side by side; a row with neither is left out, and a lone value keeps to the first column.
    @ViewBuilder
    private func pair(_ a: (String, String?), _ b: (String, String?)) -> some View {
        let left: String? = Self.nonEmpty(a.1)
        let right: String? = Self.nonEmpty(b.1)
        if left != nil || right != nil {
            AdaptiveRow {
                if let left { field(a.0, left) }
                if let right { field(b.0, right) }
            }
        }
    }

    private func predictedField(_ p: (gate: String, count: Int, of: Int)) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Departure gate").font(.caption).foregroundStyle(Theme.muted)
            PredictedChip(value: p.gate)
            Text("Used \(p.count) of the last \(p.of) flights").font(.caption2).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let f = flight
        let predicted = f.departure.gate == nil ? GatePredictor.likelyGate(f, history: history) : nil
        let departed = FlightClock.phase(f, at: now).hasDeparted
        DetailCard(title: String(localized: "Gates and bags"), systemImage: "door.right.hand.open") {
            // No gate tile here: the strip pinned at the top already shows the next gate as one.
            // Only what is known; the strip at the top already says when the gate isn't published yet.
            if let p = predicted, !departed {
                AdaptiveRow {
                    if let t = f.departure.terminal, !t.isEmpty { field(String(localized: "Departure terminal"), t) }
                    predictedField(p)
                }
            } else {
                pair((String(localized: "Departure terminal"), f.departure.terminal), (String(localized: "Departure gate"), f.departure.gate))
            }
            pair((String(localized: "Arrival terminal"), f.arrival.terminal), (String(localized: "Arrival gate"), f.arrival.gate))
            pair((String(localized: "Baggage belt"), f.arrival.baggageBelt.map { String(localized: "Belt \($0)") }),
                 (String(localized: "Check-in desk"), departed ? nil : f.departure.checkInDesk))
            FreshnessBadge(flight: f, fields: [.depGate, .arrGate, .depTerminal, .arrTerminal, .belt], now: now)
            if DataCredits.showsAeroDataBox(f) { AeroDataBoxCredit() }
        }
    }
}

// MARK: - Airport conditions

struct ConditionsCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    /// False until the first look at both airports finishes, so "nothing reported" never flashes up while loading.
    @State private var checked = false

    static func medianText(_ m: Int, cancelled: Int?) -> String {
        let base = String(localized: "Departures running a median \(m) min late")
        if let c = cancelled, c > 0 { return base + ", " + String(localized: "\(c) cancelled") }
        return base
    }

    /// The pilots' flight category (VFR, MVFR, IFR, LIFR) in everyday words.
    static func skyText(_ category: String?) -> String? {
        switch category?.uppercased() {
        case "VFR": return String(localized: "Good visibility")
        case "MVFR": return String(localized: "Some low cloud")
        case "IFR": return String(localized: "Low cloud or poor visibility")
        case "LIFR": return String(localized: "Fog or very low cloud")
        default: return nil
        }
    }

    /// "Good visibility · 12°C", with the temperature in the unit people use where they live.
    static func weatherLine(_ w: AirportWeather) -> String? {
        var parts: [String] = []
        if let sky = skyText(w.category) { parts.append(sky) }
        if let c = w.tempC {
            let temp = Measurement(value: c, unit: UnitTemperature.celsius)
                .formatted(.measurement(width: .narrow, usage: .weather, numberFormatStyle: .number.precision(.fractionLength(0))))
            parts.append(temp)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// NOTAMs are shown when in force at some point from 3 hours before departure to 3 hours after arrival.
    static func noticeWindow(_ f: Flight) -> DateInterval {
        let start = f.departure.best.addingTimeInterval(-3 * 3600)
        return DateInterval(start: start, end: max(start, f.arrival.best.addingTimeInterval(3 * 3600)))
    }

    /// When a NOTAM applies, in the airport's time zone: "Until Sat 13 Dec 6:00 AM", "From … to …", "Until further notice".
    /// nil when it is already in force and has no end date.
    static func noticeTimes(_ n: PlainNOTAM, tz: TimeZone, now: Date = .now) -> String? {
        func stamp(_ d: Date) -> String { "\(Fmt.day(d, tz: tz)) \(Fmt.time(d, tz: tz))" }
        let upcoming = n.start.map { $0 > now } ?? false
        if n.permanent {
            if upcoming, let s = n.start { return String(localized: "From \(stamp(s)) until further notice") }
            return String(localized: "Until further notice")
        }
        switch (upcoming ? n.start : nil, n.end) {
        case let (s?, e?):
            return n.estimatedEnd ? String(localized: "From \(stamp(s)) to about \(stamp(e))") : String(localized: "From \(stamp(s)) to \(stamp(e))")
        case let (s?, nil):
            return String(localized: "From \(stamp(s))")
        case let (nil, e?):
            return n.estimatedEnd ? String(localized: "Until about \(stamp(e))") : String(localized: "Until \(stamp(e))")
        case (nil, nil):
            return nil
        }
    }

    var body: some View {
        let f = flight
        DetailCard(title: String(localized: "Airport conditions"), systemImage: "cloud.sun") {
            ForEach([f.departure.airport, f.arrival.airport], id: \.code) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.code).font(.headline)
                        Text(a.city).font(.subheadline).foregroundStyle(Theme.muted)
                        Spacer()
                        if let w = model.weather[a.code], let line = Self.weatherLine(w) {
                            Text(line).font(.caption.weight(.semibold)).multilineTextAlignment(.trailing)
                        }
                    }
                    let programs = model.faaPrograms.filter { $0.airport == a.iata }
                    ForEach(programs) { p in
                        Label(p.plain, systemImage: "exclamationmark.octagon.fill").font(.footnote).foregroundStyle(Theme.bad)
                    }
                    let notices = NOTAMDecoder.rank(model.notams[a.code] ?? [], during: Self.noticeWindow(f))
                    ForEach(notices) { n in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(n.text)
                                if let when = Self.noticeTimes(n, tz: a.timeZone) {
                                    Text(when).font(.caption2).foregroundStyle(Theme.muted)
                                }
                            }
                        } icon: {
                            Image(systemName: n.systemImage)
                        }
                        .font(.footnote)
                        .foregroundStyle(n.severity == .closure ? Theme.bad : Theme.warn)
                        .accessibilityElement(children: .combine)
                    }
                    if let w = model.weather[a.code], !w.concerns.isEmpty {
                        Label(w.concerns.joined(separator: " · "), systemImage: "cloud.bolt.rain").font(.footnote).foregroundStyle(Theme.warn)
                    }
                    if let s = model.airportStats[a.code], let m = s.departureMedianMin {
                        Text(Self.medianText(m, cancelled: s.cancelledDepartures))
                            .font(.footnote).foregroundStyle(m >= 15 ? Theme.warn : Theme.muted)
                        if !model.provider.isDemo { AeroDataBoxCredit() }
                    }
                    if model.weather[a.code] == nil && programs.isEmpty && notices.isEmpty && model.airportStats[a.code] == nil {
                        Text(checked ? String(localized: "No source has reported on this airport yet. That is not the same as running normally.")
                                     : String(localized: "Loading weather…"))
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                    // The coded report is for pilots; keep it a tap away for those who read it.
                    if let raw = model.weather[a.code]?.raw, !raw.isEmpty {
                        DisclosureGroup {
                            Text(raw).font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } label: {
                            Text("Original weather report").font(.caption).foregroundStyle(Theme.muted)
                        }
                        .tint(Theme.muted)
                    }
                }
            }
        }
        .task {
            await model.loadConditions(f.departure.airport)
            await model.loadConditions(f.arrival.airport)
            checked = true
        }
    }
}

// MARK: - When to leave

struct LeaveCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    @State private var working = false
    @State private var failed = false

    static func leaveExplanation(_ s: AppSettings, _ flight: Flight) -> String {
        if s.useRoutine { return String(localized: "Uses your location and live traffic to work out when to set off, with a \(s.routine.total) min airport routine (change it in Settings).") }
        let buffer = FlightClock.isInternational(flight) ? s.bufferInternational : s.bufferDomestic
        return String(localized: "Uses your location and live traffic to work out when to set off, with a \(buffer) min airport buffer (change it in Settings).")
    }

    /// "3:52 AM", or "3:52 AM Amsterdam time" when the departure airport's clock differs from the phone's.
    static func leaveTime(_ d: Date, _ flight: Flight, device: TimeZone = .current) -> String {
        Fmt.timeNamingZoneIfAway(d, tz: flight.departure.airport.timeZone, place: flight.departure.airport.city, device: device)
    }

    /// "38 min drive in expected traffic, then 2h 30m at the airport before departure. You'll get a reminder."
    static func planSentence(drive: Int, buffer: Int, transit: Bool) -> String {
        let trip = Fmt.minutes(drive), wait = Fmt.minutes(buffer)
        return transit
            ? String(localized: "\(trip) by transit in expected traffic, then \(wait) at the airport before departure. You'll get a reminder.", comment: "Leave plan; arguments are durations such as 38 min and 2h 30m")
            : String(localized: "\(trip) drive in expected traffic, then \(wait) at the airport before departure. You'll get a reminder.", comment: "Leave plan; arguments are durations such as 38 min and 2h 30m")
    }

    /// Weekday rush hours (7 to 10 AM, 4 to 7 PM) on the clock where you set off.
    static func isRushHour(_ d: Date, tz: TimeZone) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        guard !cal.isDateInWeekend(d) else { return false }
        let h = cal.component(.hour, from: d)
        return (7...9).contains(h) || (16...18).contains(h)
    }

    var body: some View {
        DetailCard(title: String(localized: "When to leave"), systemImage: "car") {
            if let plan = model.leavePlans[flight.id] {
                // You set off from near the departure airport, so the time is that airport's, like every other time on
                // the card; the zone is named only when it differs from the phone's.
                Text("Leave at \(Self.leaveTime(plan.leaveAt, flight))").font(.title3.bold()).foregroundStyle(Theme.route)
                Text(Self.planSentence(drive: plan.driveMinutes, buffer: plan.bufferMinutes, transit: model.settings.leaveByTransit))
                    .font(.footnote).foregroundStyle(Theme.muted)
                if let r = plan.routine { RoutineSteps(routine: r) }
                if let h = plan.holidayName {
                    Label("\(h) is near your departure day, so Contrail added \(plan.holidayExtraMinutes) min for busier roads and queues.", systemImage: "calendar.badge.exclamationmark")
                        .font(.footnote).foregroundStyle(Theme.warn)
                }
                if Self.isRushHour(plan.leaveAt, tz: flight.departure.airport.timeZone) {
                    Label("Rush hour. Traffic can change; check again before you go.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn)
                }
            } else {
                Text(Self.leaveExplanation(model.settings, flight))
                    .font(.footnote).foregroundStyle(Theme.muted)
                if model.settings.useRoutine { RoutineSteps(routine: model.settings.routine) }
                if failed { Text("Couldn't get a route. Check location access in Settings.").font(.footnote).foregroundStyle(Theme.warn) }
            }
            Button {
                working = true
                Task { await model.planLeave(for: flight); failed = model.leavePlans[flight.id] == nil; working = false }
            } label: {
                if working { ProgressView() } else { Label(model.leavePlans[flight.id] == nil ? String(localized: "Work out my leave time") : String(localized: "Update with current traffic"), systemImage: "location") }
            }
            .buttonStyle(.bordered)
            .disabled(working)
            LeaveExtras(flight: flight)
        }
    }
}

/// The steps between the kerb and the gate, one per line, skipping any set to 0 minutes.
struct RoutineSteps: View {
    var routine: AirportRoutine

    var steps: [(String, Int, String)] {
        [(String(localized: "Parking"), routine.parking, "parkingsign"), (String(localized: "Bag drop"), routine.bagDrop, "suitcase"), (String(localized: "Security"), routine.security, "person.badge.shield.checkmark"),
         (String(localized: "Lounge"), routine.lounge, "cup.and.saucer"), (String(localized: "Walk to gate"), routine.walkToGate, "figure.walk")].filter { $0.1 > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(steps, id: \.0) { step in
                HStack {
                    Label(step.0, systemImage: step.2).font(.footnote)
                    Spacer()
                    Text("\(step.1) min").font(.footnote.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            HStack {
                Text("Airport routine").font(.footnote.weight(.semibold))
                Spacer()
                Text("\(routine.total) min").font(.footnote.monospacedDigit().weight(.semibold))
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Arrival forecast

/// Our own gate-to-gate estimate, compared with the airline's scheduled arrival.
struct ArrivalForecastCard: View {
    var flight: Flight
    /// False while our delay forecast is locked: `flight` then comes without one, and the card doesn't claim it.
    var usesDelayForecast = true

    /// A milestone has a clock time; the legs between them show a duration instead.
    struct Step: Identifiable { var id: String { title }; var title: String; var time: Date?; var tz: TimeZone; var duration: String? }

    /// Estimated gate-out: the later of the airline's estimate and our forecast while the plane is still at the gate.
    static func estimatedOut(_ f: Flight) -> Date {
        let out = f.departure.best
        guard !FlightClock.phase(f).hasDeparted, let fo = f.forecast else { return out }
        return max(out, f.departure.scheduled.addingTimeInterval(Double(fo.expectedMinutes) * 60))
    }

    var body: some View {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        let departed = FlightClock.phase(f).hasDeparted
        let out = Self.estimatedOut(f)
        let taxiOut = FlightClock.taxiOutMinutes(f).map { Double($0) * 60 } ?? FlightClock.typicalTaxiOut
        let takeoff = departed ? FlightClock.takeoff(f) : out.addingTimeInterval(taxiOut)
        let rawAir = FlightClock.landing(f).timeIntervalSince(FlightClock.takeoff(f))
        let air = rawAir > 600 ? rawAir : max(600, f.scheduledDuration - FlightClock.typicalTaxiOut - FlightClock.typicalTaxiIn)
        let landing = departed ? FlightClock.landing(f) : takeoff.addingTimeInterval(air)
        let rawIn = f.arrival.best.timeIntervalSince(FlightClock.landing(f))
        let taxiIn = rawIn > 60 ? rawIn : FlightClock.typicalTaxiIn
        let gate = departed ? f.arrival.best : landing.addingTimeInterval(taxiIn)
        let diff = Int((gate.timeIntervalSince(f.arrival.scheduled) / 60).rounded())
        let steps = [
            Step(title: String(localized: "Leaves the gate"), time: out, tz: dTZ, duration: nil),
            Step(title: String(localized: "Taxi out"), time: nil, tz: dTZ, duration: String(localized: "\(Int((taxiOut / 60).rounded())) min")),
            Step(title: String(localized: "Takeoff"), time: takeoff, tz: dTZ, duration: nil),
            Step(title: String(localized: "Air time"), time: nil, tz: aTZ, duration: Fmt.duration(air)),
            Step(title: String(localized: "Landing"), time: landing, tz: aTZ, duration: nil),
            Step(title: String(localized: "Taxi in"), time: nil, tz: aTZ, duration: String(localized: "\(Int((taxiIn / 60).rounded())) min")),
            Step(title: String(localized: "At the gate"), time: gate, tz: aTZ, duration: nil)
        ]
        DetailCard(title: String(localized: "Arrival forecast"), systemImage: "airplane.arrival") {
            Text(diff <= -5 ? String(localized: "Arrives \(-diff) min early") : (diff >= 5 ? String(localized: "Arrives \(diff) min late") : String(localized: "Arrives on time")))
                .font(.title3.bold())
                .foregroundStyle(diff >= 15 ? Theme.warn : (diff <= -5 ? Theme.ok : Color.primary))
                .contrailNumeric(value: diff)
            Text("Against the scheduled \(Fmt.timeWithZone(f.arrival.scheduled, tz: aTZ)). This is our own estimate, not the airline's.").font(.footnote).foregroundStyle(Theme.muted)
            ForEach(steps) { st in
                HStack {
                    Text(st.title).font(st.time == nil ? .footnote : .subheadline).foregroundStyle(st.time == nil ? Theme.muted : Color.primary)
                    Spacer()
                    if let t = st.time {
                        Text(Fmt.timeWithZone(t, tz: st.tz)).font(.subheadline.monospacedDigit().weight(.semibold))
                    } else if let d = st.duration {
                        Text(d).font(.footnote.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            // A second signal from the plane itself, once ADS-B has it in the air.
            ADSBArrivalSignal(flight: f, now: Date())
            // Holding, a go-around or a slow stretch near the arrival, from the recorded track.
            ArrivalPatternsNote(flight: f, now: Date())
            Text(usesDelayForecast
                 ? String(localized: "Estimated from the airline's times, our delay forecast and typical taxi times. It updates as the flight progresses.")
                 : String(localized: "Estimated from the airline's times and typical taxi times. It updates as the flight progresses."))
                .font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Pickup (friends' flights)

struct PickupCard: View {
    var flight: Flight
    @State private var eta: TimeInterval?

    static func pickupAdvice(_ f: Flight) -> String {
        let intl = FlightClock.isInternational(f)
        if let b = f.arrival.baggageBelt {
            return intl ? String(localized: "That allows time to reach the gate, clear passport control and collect bags from belt \(b).")
                        : String(localized: "That allows time to reach the gate and collect bags from belt \(b).")
        }
        return intl ? String(localized: "That allows time to reach the gate, clear passport control and collect bags.")
                    : String(localized: "That allows time to reach the gate and collect bags.")
    }

    var body: some View {
        let f = flight
        let meetAt = f.arrival.best.addingTimeInterval(FlightClock.isInternational(f) ? 45 * 60 : 25 * 60)
        let meetTime = Fmt.timeWithZone(meetAt, tz: f.arrival.airport.timeZone)
        let meetPlace = f.arrival.terminal.map { String(localized: "Terminal \($0)") } ?? f.arrival.airport.code
        DetailCard(title: String(localized: "Picking them up"), systemImage: "figure.wave") {
            Text("Meet around \(meetTime) at \(meetPlace)")
                .font(.headline)
            Text(Self.pickupAdvice(f))
                .font(.footnote).foregroundStyle(Theme.muted)
            if let eta {
                Text("Leave at \(Fmt.timeNamingZoneIfAway(meetAt.addingTimeInterval(-eta), tz: f.arrival.airport.timeZone, place: f.arrival.airport.city)) (\(Int(eta / 60)) min drive now)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.route)
            }
            Button {
                Task {
                    guard await LocationGate.shared.requestWhenInUse() else { return }
                    let r = MKDirections.Request()
                    r.source = .forCurrentLocation()
                    r.destination = MKMapItem(placemark: MKPlacemark(coordinate: f.arrival.airport.coordinate.cl))
                    r.arrivalDate = meetAt
                    eta = try? await MKDirections(request: r).calculateETA().expectedTravelTime
                }
            } label: { Label("When should I leave?", systemImage: "car") }.buttonStyle(.bordered)
        }
    }
}

// MARK: - Aircraft

struct AircraftCard: View {
    var flight: Flight
    var now: Date = .now
    var miles: Bool = SharedStore.usesMiles

    struct Fact: Hashable {
        var key: String
        var value: String
        var mono = false
    }

    /// The known facts, in reading order; anything the data doesn't have is left out rather than shown as "not available".
    static func facts(_ a: AircraftInfo, miles: Bool) -> [Fact] {
        var out: [Fact] = []
        if let r = GateCard.nonEmpty(a.registration) { out.append(Fact(key: String(localized: "Tail number"), value: r, mono: true)) }
        if let age = a.ageYears { out.append(Fact(key: String(localized: "Age"), value: String(localized: "\(Fmt.number(age, digits: 1)) years"))) }
        if let first = a.firstFlight { out.append(Fact(key: String(localized: "First flight"), value: Fmt.dayYear(first))) }
        if let seats = a.seats { out.append(Fact(key: String(localized: "Seats"), value: Fmt.number(Double(seats)), mono: true)) }
        if let perf = a.performance {
            out.append(Fact(key: String(localized: "Cruise speed"), value: SkyDetailText.speed(knots: Double(perf.cruiseKt), miles: miles), mono: true))
            out.append(Fact(key: String(localized: "Range"), value: Fmt.distance(Double(perf.rangeKm), miles: miles), mono: true))
        }
        return out
    }

    var body: some View {
        let a = flight.aircraft
        let facts: [Fact] = a.map { Self.facts($0, miles: miles) } ?? []
        DetailCard(title: String(localized: "Aircraft"), systemImage: "airplane.circle") {
            if let url = a?.photoURL {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Theme.line }
                    .frame(height: 160).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel(String(localized: "Photo of \(a?.model ?? String(localized: "the aircraft"))"))
                if let c = a?.photoCredit { Text("Photo: \(c)").font(.caption2).foregroundStyle(Theme.muted) }
            }
            if let m = GateCard.nonEmpty(a?.model) {
                Text(m).font(.headline)
            }
            ForEach(Array(stride(from: 0, to: facts.count, by: 2)), id: \.self) { i in
                AdaptiveRow {
                    KeyValue(key: facts[i].key, value: facts[i].value, mono: facts[i].mono)
                    if i + 1 < facts.count {
                        KeyValue(key: facts[i + 1].key, value: facts[i + 1].value, mono: facts[i + 1].mono)
                    }
                }
            }
            if let e = GateCard.nonEmpty(a?.engines) { Text("Engines: \(e)").font(.footnote).foregroundStyle(Theme.muted) }
            FreshnessBadge(flight: flight, fields: [.aircraft], now: now)
            if DataCredits.showsAeroDataBox(flight) { AeroDataBoxCredit() }
        }
    }
}

// MARK: - On-time history

struct HistoryCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    @ObservedObject private var plans = PlanStore.shared
    @State private var paywall = false
    @State private var loading = false
    /// The bars plus their day and minute captions; grows with the text so the captions are never cut off.
    @ScaledMetric(relativeTo: .caption2) private var chartHeight: CGFloat = 130

    /// "Your own trips on BLR–DEL: 3 flights, 2 on time, 1 cancelled."
    static func yoursText(_ y: OnTimeSummary, route: String) -> String {
        let base = String(localized: "Your own trips on \(route): \(y.total) flights, \(y.onTime) on time")
        return y.cancelled > 0 ? base + ", " + String(localized: "\(y.cancelled) cancelled") + "." : base + "."
    }

    static func spokenDay(_ x: Flight) -> String { ChartAudio.spokenDay(x) }

    var body: some View {
        let h = (model.histories[flight.id] ?? []).sorted { $0.departure.scheduled < $1.departure.scheduled }
        let yours = OnTimeSummary.yours(model.flights, like: flight)
        DetailCard(title: String(localized: "On-time record"), systemImage: "chart.bar") {
            if let yours {
                Label(Self.yoursText(yours, route: "\(flight.departure.airport.code)–\(flight.arrival.airport.code)"), systemImage: "person.crop.circle")
                    .font(.footnote)
            }
            if plans.isLocked(.planeHistory) {
                PremiumTeaser(text: String(localized: "See how often \(flight.number) ran on time over the last 7 days, and how late it was.")) { paywall = true }
            } else if h.isEmpty {
                Text("See how \(flight.number) did on each of the last 7 days. Uses 7 of your monthly flight lookups.").font(.footnote).foregroundStyle(Theme.muted)
                Button {
                    loading = true
                    Task { await model.loadHistory(for: flight); loading = false }
                } label: { if loading { ProgressView() } else { Label("Load last 7 days", systemImage: "arrow.down.circle") } }
                    .buttonStyle(.bordered)
            } else {
                let summary = OnTimeSummary(h)
                Text("On time \(summary.onTime) of \(h.count) days").font(.headline)
                AdaptiveRow {
                    KeyValue(key: String(localized: "Average delay"), value: Fmt.duration(Double(summary.averageDelay) * 60), mono: true,
                             spoken: Fmt.spokenDuration(Double(summary.averageDelay) * 60))
                    KeyValue(key: String(localized: "Worst"), value: Fmt.duration(Double(summary.worstDelay) * 60), mono: true,
                             spoken: Fmt.spokenDuration(Double(summary.worstDelay) * 60))
                    KeyValue(key: String(localized: "Cancelled"), value: "\(summary.cancelled)", mono: true)
                }
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(h) { x in
                        let d = max(0, x.arrival.delayMinutes)
                        VStack(spacing: 4) {
                            Text(d >= 5 ? "\(d)" : "").font(.caption2.monospacedDigit()).foregroundStyle(Theme.muted)
                            Image(systemName: x.phase == .cancelled ? "xmark.octagon.fill" : (d >= 15 ? "clock.fill" : "checkmark.circle.fill"))
                                .font(.caption2)
                                .foregroundStyle(x.phase == .cancelled ? Theme.bad : (d >= 15 ? Theme.warn : Theme.ok))
                                .accessibilityHidden(true)
                            RoundedRectangle(cornerRadius: 3)
                                .fill(x.phase == .cancelled ? Theme.bad : (d >= 15 ? Theme.warn : Theme.ok))
                                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.white.opacity(d >= 15 || x.phase == .cancelled ? 0.5 : 0), style: StrokeStyle(lineWidth: 1.5, dash: [2, 2])))
                                .frame(height: max(6, min(90, CGFloat(d) * 1.2 + 6)))
                            Text(Fmt.day(x.departure.scheduled, tz: x.departure.airport.timeZone).prefix(3)).font(.caption2).foregroundStyle(Theme.muted)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel(Self.spokenDay(x))
                    }
                }
                .frame(height: chartHeight)
                // One element that reads every day, plus an Audio Graph of the minutes late.
                .chartAudio(ChartAudio.history(h),
                            label: String(localized: "Arrival delay on each of the last \(h.count) days", comment: "VoiceOver: the on-time record bar chart"))
                Text("Bar height is minutes late on arrival. Check: on time. Clock with dashes: 15 min or more late. Cross: cancelled.").font(.caption2).foregroundStyle(Theme.muted)
            }
        }
        .task {
            // Screenshot runs show the loaded record (demo data costs no requests).
            if ScreenshotScenario.isActive && ScreenshotScenario.card == .history && (model.histories[flight.id] ?? []).isEmpty {
                await model.loadHistory(for: flight)
            }
        }
        .premiumPaywall($paywall)
        .printSlot(flight, host: .history)
    }
}

// MARK: - Arrival and jet lag

struct ArrivalCard: View {
    var flight: Flight

    var body: some View {
        let f = flight
        let c = f.arrival.airport.coordinate
        let tz = f.arrival.airport.timeZone
        let landing = FlightClock.landing(f)
        let daylight = SunMath.isDaylight(at: c, date: landing)
        let next = SunMath.nextTransition(at: c, after: landing, rising: !daylight)
        let plan = JetLagPlan.make(for: f)
        let place = f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city
        let shiftText: String = {
            if abs(plan.shiftHours) < 0.5 { return String(localized: "Same time zone") }
            let sign = plan.shiftHours > 0 ? "+" : ""
            let digits = plan.shiftHours.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1
            let amount = sign + Fmt.number(plan.shiftHours, digits: digits)
            return String(localized: "\(amount) h · \(plan.direction)")
        }()
        DetailCard(title: String(localized: "On arrival"), systemImage: daylight ? "sun.max" : "moon.stars") {
            Text(daylight ? String(localized: "You land in daylight") : String(localized: "You land in the dark")).font(.headline)
            if let next {
                let when = Fmt.timeWithZone(next, tz: tz)
                Text(daylight ? String(localized: "Sunset at \(place): \(when)") : String(localized: "Sunrise at \(place): \(when)"))
                    .font(.subheadline).foregroundStyle(Theme.muted)
            }
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Jet lag").font(.subheadline.weight(.semibold))
                Spacer()
                Text(shiftText)
                    .font(.subheadline.monospacedDigit())
                    .multilineTextAlignment(.trailing)
            }
            if plan.recoveryDays > 0 { Text("Expect about \(plan.recoveryDays) days to adjust.").font(.footnote).foregroundStyle(Theme.muted) }
            ForEach(plan.tips, id: \.self) { t in Label(t, systemImage: "circle.fill").labelStyle(BulletLabel()).font(.footnote) }
            ArrivalWeatherStrip(flight: f)
        }
        .printSlot(f, host: .arrival)
    }
}

// MARK: - Distance and emissions

struct FootprintCard: View {
    var flight: Flight
    var miles: Bool

    var body: some View {
        let f = flight
        let co2 = Emissions.kgCO2(distanceKm: f.distanceKm, cabin: f.cabin)
        DetailCard(title: String(localized: "Distance and footprint"), systemImage: "leaf") {
            AdaptiveRow {
                KeyValue(key: String(localized: "Distance"), value: Fmt.distance(f.distanceKm, miles: miles), mono: true)
                KeyValue(key: String(localized: "CO₂ per passenger"), value: "≈ \(Fmt.number(co2)) kg", mono: true)
            }
            Text("Estimate for \(Fmt.cabinName(f.cabin ?? "Economy")) using typical per-km factors; your airline's own figure may differ.").font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Alert history

struct EventsCard: View {
    var flight: Flight
    /// Where the panel's Alerts rotor finds each alert.
    var rotorSpace: Namespace.ID? = nil

    var body: some View {
        DetailCard(title: String(localized: "Alert history"), systemImage: "bell.badge") {
            if flight.events.isEmpty {
                Text("Changes to this flight will be listed here, even if you missed the notification.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                ForEach(flight.events.sorted { $0.date > $1.date }) { e in
                    HStack(alignment: .firstTextBaseline) {
                        Text(e.message).font(.subheadline)
                        Spacer()
                        Text(Fmt.relative(e.date)).font(.caption).foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .rotorEntry(AccessibilityRotors.alertID(e), in: rotorSpace)
                }
            }
        }
    }
}

// MARK: - Personal details

struct PersonalCard: View {
    var flight: Flight
    var onEdit: () -> Void

    /// What you've entered, in reading order; nothing is shown for what you haven't.
    static func facts(_ f: Flight) -> [AircraftCard.Fact] {
        var out: [AircraftCard.Fact] = []
        if let seat = GateCard.nonEmpty(f.seat) { out.append(AircraftCard.Fact(key: String(localized: "Seat"), value: seat, mono: true)) }
        if let cabin = GateCard.nonEmpty(f.cabin) { out.append(AircraftCard.Fact(key: String(localized: "Cabin"), value: Fmt.cabinName(cabin))) }
        if let code = GateCard.nonEmpty(f.bookingCode) { out.append(AircraftCard.Fact(key: String(localized: "Booking code"), value: code, mono: true)) }
        return out
    }

    var body: some View {
        let facts: [AircraftCard.Fact] = Self.facts(flight)
        let notes: String? = GateCard.nonEmpty(flight.notes)
        DetailCard(title: String(localized: "Your booking"), systemImage: "person.text.rectangle") {
            if facts.isEmpty && notes == nil {
                Text("Add your seat and booking code so they're to hand at the airport.").font(.footnote).foregroundStyle(Theme.muted)
            } else if !facts.isEmpty {
                AdaptiveRow {
                    ForEach(facts, id: \.self) { fact in
                        KeyValue(key: fact.key, value: fact.value, mono: fact.mono)
                    }
                }
            }
            if let n = notes { Text(n).font(.footnote).offersTranslation(n) }
            Button(facts.isEmpty && notes == nil ? String(localized: "Add seat and booking code") : String(localized: "Edit"), action: onEdit)
                .font(.footnote.weight(.semibold)).frame(minHeight: 44)
            Text("Seat and booking code stay on this device and are never included when you share.").font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

struct EditFlightSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var flight: Flight

    var body: some View {
        NavigationStack {
            Form {
                Section("Booking") {
                    TextField("Seat", text: Binding($flight.seat, default: ""))
                    Picker("Cabin", selection: Binding($flight.cabin, default: "Economy")) {
                        ForEach(["Economy", "Premium economy", "Business", "First"], id: \.self) { Text(Fmt.cabinName($0)) }
                    }
                    TextField("Booking code", text: Binding($flight.bookingCode, default: "")).textInputAutocapitalization(.characters)
                }
                Section("Why you're flying") {
                    Picker("Travel reason", selection: Binding<TravelReason>(get: { flight.travelReason ?? .personal }, set: { flight.travelReason = $0 })) {
                        ForEach(TravelReason.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .sensoryFeedback(.selection, trigger: flight.travelReason)
                    if flight.travelReason == .crew {
                        Text("Crew flights skip check-in, boarding and baggage alerts.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                Section("Gates") {
                    TextField("Departure terminal", text: Binding($flight.departure.terminal, default: ""))
                    TextField("Departure gate", text: Binding($flight.departure.gate, default: ""))
                    TextField("Arrival terminal", text: Binding($flight.arrival.terminal, default: ""))
                    TextField("Baggage belt", text: Binding($flight.arrival.baggageBelt, default: ""))
                }
                Section("Times (shown in your time zone)") {
                    DatePicker("Scheduled departure", selection: $flight.departure.scheduled)
                    DatePicker("Scheduled arrival", selection: $flight.arrival.scheduled)
                    Toggle("Cancelled", isOn: Binding(get: { flight.phase == .cancelled }, set: { flight.phase = $0 ? .cancelled : .scheduled; flight.phaseIsReported = $0 }))
                }
                Section("Notes") {
                    TextField("Notes", text: Binding($flight.notes, default: ""), axis: .vertical).lineLimit(3...8)
                }
            }
            .navigationTitle("Edit \(flight.number)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { model.update(flight); dismiss() }
                }
            }
        }
    }
}

extension Binding where Value == String {
    /// Bridges an optional String to a TextField; empty text stores nil.
    init(_ source: Binding<String?>, default d: String) {
        self.init(get: { source.wrappedValue ?? d }, set: { source.wrappedValue = $0.isEmpty ? nil : $0 })
    }
}
