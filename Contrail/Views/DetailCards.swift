import SwiftUI
import MapKit

// MARK: - Delay forecast

struct ForecastCard: View {
    var flight: Flight
    var forecast: DelayForecast
    @State var barsIn = false
    @Environment(\.dynamicTypeSize) var dynamicTypeSize

    var body: some View {
        let fo = forecast
        let dTZ = flight.departure.airport.timeZone
        Card(title: "Delay forecast", systemImage: "wand.and.stars") {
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
        return Label(fo.expectedMinutes < 10 ? "Likely on time" : "About \(fo.expectedMinutes) min late", systemImage: symbol)
            .font(.title3.bold())
            .foregroundStyle(tint)
            .contrailNumeric(value: fo.expectedMinutes)
    }

    private func confidence(_ fo: DelayForecast) -> some View {
        Text("\(fo.confidence.rawValue.capitalized) confidence").font(.caption).foregroundStyle(Theme.muted)
    }
}

extension ForecastCard {
    /// Symbol and fill that repeat the bar's meaning, so it never depends on colour.
    static func bucketStyle(_ label: String) -> (symbol: String, tint: Color) {
        switch label {
        case "On time": return ("checkmark.circle.fill", Theme.ok)
        case "Cancelled": return ("xmark.octagon.fill", Theme.bad)
        default: return ("clock.fill", Theme.warn)
        }
    }

    func bucketRow(index: Int, label: String, p: Double) -> some View {
        let style = Self.bucketStyle(label)
        let pct = Int((p * 100).rounded())
        let bar = GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.line)
                Capsule().fill(style.tint)
                    .overlay(
                        // Diagonal hatching on the non-green bars adds a pattern cue on top of the colour.
                        Capsule().stroke(Color.white.opacity(label == "On time" ? 0 : 0.5), style: StrokeStyle(lineWidth: 2, dash: [2, 3]))
                    )
                    .frame(width: barsIn ? max(2, g.size.width * p) : 2)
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

    var body: some View {
        Card(title: "Where's my plane", systemImage: "airplane.arrival") {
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
                    KeyValue(key: "Lands here", value: Fmt.timeWithZone(inb.arrival, tz: tz), mono: true)
                    KeyValue(key: "Time on the ground", value: slack > 0 ? Fmt.duration(Double(slack) * 60) : "None", mono: true)
                    KeyValue(key: "Ready to board by", value: Fmt.timeWithZone(ready, tz: tz), mono: true)
                }
                if ready > flight.departure.best {
                    Label("Your plane can't be ready before \(Fmt.timeWithZone(ready, tz: tz)). Expect a later departure.", systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Theme.warn)
                }
            } else if flight.departure.scheduled.timeIntervalSince(now) > 25 * 3600 {
                Text("Tracking starts 25 hours before departure, once the airline assigns an aircraft.").font(.footnote).foregroundStyle(Theme.muted)
            } else {
                EmptyValue(text: "Aircraft not assigned yet. The incoming plane usually appears once the airline assigns a tail number.")
            }
        }
    }

    func inboundStatus(_ inb: InboundLeg) -> String {
        if now >= inb.arrival { return "Landed \(Fmt.relative(inb.arrival, now: now))" }
        if now >= inb.departure { return "In the air, lands \(Fmt.relative(inb.arrival, now: now))\(inb.arrivalDelayMinutes >= 5 ? " (\(Fmt.delay(inb.arrivalDelayMinutes)))" : "")" }
        return "Departs \(inb.from.code) \(Fmt.relative(inb.departure, now: now))\(inb.arrivalDelayMinutes >= 5 ? ", \(Fmt.delay(inb.arrivalDelayMinutes))" : "")"
    }
}

// MARK: - Connection assistant

struct ConnectionCard: View {
    var plan: ConnectionPlan
    var now: Date
    var incoming: Bool

    var body: some View {
        let c = plan
        let hub = c.first.arrival.airport
        Card(title: incoming ? "Arriving from \(c.first.number)" : "Connection at \(hub.code)", systemImage: "arrow.triangle.branch") {
            HStack(alignment: .firstTextBaseline) {
                Label(c.rating.rawValue, systemImage: c.rating == .risky ? "exclamationmark.triangle.fill" : (c.rating == .tight ? "exclamationmark.circle" : "checkmark.circle"))
                    .font(.title3.bold()).foregroundStyle(Theme.rating(c.rating))
                Text("\(Fmt.duration(Double(c.layoverMinutes) * 60)) layover").font(.subheadline)
                Spacer()
                Text("Minimum \(c.minimumConnection) min").font(.caption).foregroundStyle(Theme.muted)
            }
            Text("\(c.first.number) arrives \(c.first.arrival.gate.map { "at gate \($0)" } ?? "at a gate not published yet") \(c.first.arrival.terminal.map { "(Terminal \($0))" } ?? ""). \(c.next.number) leaves from \(c.next.departure.gate.map { "gate \($0)" } ?? "a gate not published yet") \(c.next.departure.terminal.map { "(Terminal \($0))" } ?? "").")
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
            Divider()
            HStack {
                Text(c.marginMinutes >= 0 ? "\(c.marginMinutes) min to spare" : "\(-c.marginMinutes) min short").font(.subheadline.weight(.semibold))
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
                item.name = "\(hub.name) Terminal \(c.next.departure.terminal ?? "")"
                item.openInMaps(launchOptions: [MKLaunchOptionsDirectionsModeKey: MKLaunchOptionsDirectionsModeWalking])
            } label: { Label("Open terminal map", systemImage: "map") }
                .accessibilityHint("Opens walking directions in Maps")
                .font(.footnote.weight(.semibold))
        }
    }
}

// MARK: - Gates and bags

struct GateCard: View {
    var flight: Flight
    var history: [Flight]
    var now: Date = .now

    private func value(_ text: String?, empty: String) -> some View {
        Group {
            if let text { Text(text).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true) }
            else { EmptyValue(text: empty) }
        }
    }

    private func field(_ key: String, _ text: String?, empty: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(key).font(.caption).foregroundStyle(Theme.muted)
            value(text, empty: empty)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    var body: some View {
        let f = flight
        let predicted = f.departure.gate == nil ? GatePredictor.likelyGate(f, history: history) : nil
        Card(title: "Gates and bags", systemImage: "door.right.hand.open") {
            AdaptiveRow {
                field("Departure terminal", f.departure.terminal, empty: "Terminal not published yet")
                if let g = f.departure.gate {
                    field("Departure gate", g, empty: "")
                } else if let p = predicted {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Departure gate").font(.caption).foregroundStyle(Theme.muted)
                        EmptyValue(text: "Gate not published yet")
                        PredictedChip(value: p.gate)
                        Text("Used \(p.count) of the last \(p.of) flights").font(.caption2).foregroundStyle(Theme.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                } else {
                    field("Departure gate", nil, empty: "Gate not published yet")
                }
            }
            AdaptiveRow {
                field("Arrival terminal", f.arrival.terminal, empty: "Terminal not published yet")
                field("Arrival gate", f.arrival.gate, empty: "Gate not published yet")
            }
            AdaptiveRow {
                field("Baggage belt", f.arrival.baggageBelt.map { "Belt \($0)" }, empty: "Belt not assigned yet")
                field("Check-in desk", f.departure.checkInDesk, empty: "Desk not announced yet")
            }
            FreshnessBadge(flight: f, fields: [.depGate, .arrGate, .depTerminal, .arrTerminal, .belt], now: now)
        }
    }
}

// MARK: - Airport conditions

struct ConditionsCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight

    var body: some View {
        let f = flight
        Card(title: "Airport conditions", systemImage: "cloud.sun") {
            ForEach([f.departure.airport, f.arrival.airport], id: \.code) { a in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(a.code).font(.headline)
                        Text(a.city).font(.subheadline).foregroundStyle(Theme.muted)
                        Spacer()
                        if let w = model.weather[a.code] {
                            Text([w.category, w.tempC.map { "\(Int($0))°C" }].compactMap { $0 }.joined(separator: " · ")).font(.caption.weight(.semibold))
                        }
                    }
                    let programs = model.faaPrograms.filter { $0.airport == a.iata }
                    ForEach(programs) { p in
                        Label(p.plain, systemImage: "exclamationmark.octagon.fill").font(.footnote).foregroundStyle(Theme.bad)
                    }
                    if let w = model.weather[a.code], !w.concerns.isEmpty {
                        Label(w.concerns.joined(separator: " · "), systemImage: "cloud.bolt.rain").font(.footnote).foregroundStyle(Theme.warn)
                    }
                    if let s = model.airportStats[a.code], let m = s.departureMedianMin {
                        Text("Departures running a median \(m) min late\(s.cancelledDepartures.map { $0 > 0 ? ", \($0) cancelled" : "" } ?? "")")
                            .font(.footnote).foregroundStyle(m >= 15 ? Theme.warn : Theme.muted)
                    }
                    if model.weather[a.code] == nil && programs.isEmpty && model.airportStats[a.code] == nil {
                        Text("Conditions load within 24 hours of departure.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    if let raw = model.weather[a.code]?.raw, !raw.isEmpty {
                        Text(raw).font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                }
            }
        }
        .task { await model.loadConditions(f.departure.airport); await model.loadConditions(f.arrival.airport) }
    }
}

// MARK: - When to leave

struct LeaveCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    @State private var working = false
    @State private var failed = false

    var body: some View {
        Card(title: "When to leave", systemImage: "car") {
            if let plan = model.leavePlans[flight.id] {
                Text("Leave at \(Fmt.timeWithZone(plan.leaveAt, tz: .current))").font(.title3.bold()).foregroundStyle(Theme.route)
                Text("\(plan.driveMinutes) min \(model.settings.leaveByTransit ? "by transit" : "drive") in expected traffic, then \(plan.bufferMinutes) min at the airport before departure. You'll get a reminder.")
                    .font(.footnote).foregroundStyle(Theme.muted)
                if let r = plan.routine { RoutineSteps(routine: r) }
                if let h = plan.holidayName {
                    Label("\(h) is near your departure day, so Contrail added \(plan.holidayExtraMinutes) min for busier roads and queues.", systemImage: "calendar.badge.exclamationmark")
                        .font(.footnote).foregroundStyle(Theme.warn)
                }
                if Calendar.current.isDateInWeekend(plan.leaveAt) == false, let h = Calendar.current.dateComponents([.hour], from: plan.leaveAt).hour, (7...9).contains(h) || (16...18).contains(h) {
                    Label("Rush hour. Traffic can change; check again before you go.", systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn)
                }
            } else {
                Text("Uses your location and live traffic to work out when to set off, with a \(model.settings.useRoutine ? model.settings.routine.total : (FlightClock.isInternational(flight) ? model.settings.bufferInternational : model.settings.bufferDomestic)) min airport \(model.settings.useRoutine ? "routine" : "buffer") (change it in Settings).")
                    .font(.footnote).foregroundStyle(Theme.muted)
                if model.settings.useRoutine { RoutineSteps(routine: model.settings.routine) }
                if failed { Text("Couldn't get a route. Check location access in Settings.").font(.footnote).foregroundStyle(Theme.warn) }
            }
            Button {
                working = true
                Task { await model.planLeave(for: flight); failed = model.leavePlans[flight.id] == nil; working = false }
            } label: {
                if working { ProgressView() } else { Label(model.leavePlans[flight.id] == nil ? "Work out my leave time" : "Update with current traffic", systemImage: "location") }
            }
            .buttonStyle(.bordered)
        }
    }
}

/// The steps between the kerb and the gate, one per line, skipping any set to 0 minutes.
struct RoutineSteps: View {
    var routine: AirportRoutine

    var steps: [(String, Int, String)] {
        [("Parking", routine.parking, "parkingsign"), ("Bag drop", routine.bagDrop, "suitcase"), ("Security", routine.security, "person.badge.shield.checkmark"),
         ("Lounge", routine.lounge, "cup.and.saucer"), ("Walk to gate", routine.walkToGate, "figure.walk")].filter { $0.1 > 0 }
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
            Step(title: "Gate out", time: out, tz: dTZ, duration: nil),
            Step(title: "Taxi out", time: nil, tz: dTZ, duration: "\(Int((taxiOut / 60).rounded())) min"),
            Step(title: "Takeoff", time: takeoff, tz: dTZ, duration: nil),
            Step(title: "Air time", time: nil, tz: aTZ, duration: Fmt.duration(air)),
            Step(title: "Landing", time: landing, tz: aTZ, duration: nil),
            Step(title: "Taxi in", time: nil, tz: aTZ, duration: "\(Int((taxiIn / 60).rounded())) min"),
            Step(title: "Gate in", time: gate, tz: aTZ, duration: nil)
        ]
        Card(title: "Arrival forecast", systemImage: "airplane.arrival") {
            Text(diff <= -5 ? "Arrives \(-diff) min early" : (diff >= 5 ? "Arrives \(diff) min late" : "Arrives on time"))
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
            Text("Estimated from the airline's times, our delay forecast and typical taxi times. It updates as the flight progresses.")
                .font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Pickup (friends' flights)

struct PickupCard: View {
    var flight: Flight
    @State private var eta: TimeInterval?

    var body: some View {
        let f = flight
        let meetAt = f.arrival.best.addingTimeInterval(FlightClock.isInternational(f) ? 45 * 60 : 25 * 60)
        Card(title: "Picking them up", systemImage: "figure.wave") {
            Text("Meet around \(Fmt.timeWithZone(meetAt, tz: f.arrival.airport.timeZone)) at \(f.arrival.terminal.map { "Terminal \($0)" } ?? f.arrival.airport.code)")
                .font(.headline)
            Text("That allows time to reach the gate\(FlightClock.isInternational(f) ? ", clear passport control" : "") and collect bags\(f.arrival.baggageBelt.map { " from belt \($0)" } ?? "").")
                .font(.footnote).foregroundStyle(Theme.muted)
            if let eta {
                Text("Leave at \(Fmt.timeWithZone(meetAt.addingTimeInterval(-eta), tz: .current)) (\(Int(eta / 60)) min drive now)").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.route)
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

    var body: some View {
        let a = flight.aircraft
        Card(title: "Aircraft", systemImage: "airplane.circle") {
            if let url = a?.photoURL {
                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Theme.line }
                    .frame(height: 160).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityLabel("Photo of \(a?.model ?? "the aircraft")")
                if let c = a?.photoCredit { Text("Photo: \(c)").font(.caption2).foregroundStyle(Theme.muted) }
            }
            if let m = a?.model {
                Text(m).font(.headline)
            } else {
                Text("Aircraft not assigned yet").font(.headline)
                EmptyValue(text: "Airlines usually assign the plane and tail number a day or less before departure.")
            }
            AdaptiveRow {
                KeyValue(key: "Tail number", value: a?.registration ?? "Not assigned yet", mono: a?.registration != nil)
                KeyValue(key: "Age", value: a?.ageYears.map { "\(Fmt.number($0, digits: 1)) years" } ?? "Not available")
            }
            AdaptiveRow {
                KeyValue(key: "First flight", value: a?.firstFlight.map { Fmt.dayYear($0) } ?? "Not available")
                KeyValue(key: "Seats", value: a?.seats.map(String.init) ?? "Not available")
            }
            if let perf = a?.performance {
                AdaptiveRow {
                    KeyValue(key: "Cruise speed", value: "\(perf.cruiseKt) kt", mono: true)
                    KeyValue(key: "Range", value: "\(Fmt.number(Double(perf.rangeKm))) km", mono: true)
                }
            }
            if let e = a?.engines { Text("Engines: \(e)").font(.footnote).foregroundStyle(Theme.muted) }
            FreshnessBadge(flight: flight, fields: [.aircraft], now: now)
        }
    }
}

// MARK: - On-time history

struct HistoryCard: View {
    @EnvironmentObject var model: AppModel
    var flight: Flight
    @State private var loading = false

    var body: some View {
        let h = (model.histories[flight.id] ?? []).sorted { $0.departure.scheduled < $1.departure.scheduled }
        Card(title: "On-time record", systemImage: "chart.bar") {
            if h.isEmpty {
                Text("See how \(flight.number) did on each of the last 7 days. This uses 7 data requests.").font(.footnote).foregroundStyle(Theme.muted)
                Button {
                    loading = true
                    Task { await model.loadHistory(for: flight); loading = false }
                } label: { if loading { ProgressView() } else { Label("Load last 7 days", systemImage: "arrow.down.circle") } }
                    .buttonStyle(.bordered)
            } else {
                let onTime = h.filter { $0.arrival.delayMinutes < 15 }.count
                Text("On time \(onTime) of \(h.count) days").font(.headline)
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
                        .accessibilityLabel("\(Fmt.day(x.departure.scheduled, tz: x.departure.airport.timeZone)): \(x.phase == .cancelled ? "cancelled" : (d >= 5 ? Fmt.spokenDuration(Double(d) * 60) + " late" : "on time"))")
                    }
                }
                .frame(height: 130)
                Text("Bar height is minutes late on arrival. Check: on time. Clock with dashes: 15 min or more late. Cross: cancelled.").font(.caption2).foregroundStyle(Theme.muted)
            }
        }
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
        Card(title: "On arrival", systemImage: daylight ? "sun.max" : "moon.stars") {
            Text(daylight ? "You land in daylight" : "You land in the dark").font(.headline)
            if let next { Text("\(daylight ? "Sunset" : "Sunrise") at \(f.arrival.airport.city.isEmpty ? f.arrival.airport.code : f.arrival.airport.city): \(Fmt.timeWithZone(next, tz: tz))").font(.subheadline).foregroundStyle(Theme.muted) }
            Divider()
            HStack(alignment: .firstTextBaseline) {
                Text("Jet lag").font(.subheadline.weight(.semibold))
                Spacer()
                Text(abs(plan.shiftHours) < 0.5 ? "Same time zone" : "\(plan.shiftHours > 0 ? "+" : "")\(Fmt.number(plan.shiftHours, digits: plan.shiftHours.truncatingRemainder(dividingBy: 1) == 0 ? 0 : 1)) h · \(plan.direction)")
                    .font(.subheadline.monospacedDigit())
                    .multilineTextAlignment(.trailing)
            }
            if plan.recoveryDays > 0 { Text("Expect about \(plan.recoveryDays) day\(plan.recoveryDays == 1 ? "" : "s") to adjust.").font(.footnote).foregroundStyle(Theme.muted) }
            ForEach(plan.tips, id: \.self) { t in Label(t, systemImage: "circle.fill").labelStyle(BulletLabel()).font(.footnote) }
        }
    }
}

// MARK: - Distance and emissions

struct FootprintCard: View {
    var flight: Flight
    var miles: Bool

    var body: some View {
        let f = flight
        let co2 = Emissions.kgCO2(distanceKm: f.distanceKm, cabin: f.cabin)
        Card(title: "Distance and footprint", systemImage: "leaf") {
            AdaptiveRow {
                KeyValue(key: "Great-circle distance", value: Fmt.distance(f.distanceKm, miles: miles), mono: true)
                KeyValue(key: "CO₂ per passenger", value: "≈ \(Fmt.number(co2)) kg", mono: true)
            }
            Text("Estimate for \(f.cabin ?? "economy") using typical per-km factors; your airline's own figure may differ.").font(.caption2).foregroundStyle(Theme.muted)
        }
    }
}

// MARK: - Alert history

struct EventsCard: View {
    var flight: Flight

    var body: some View {
        Card(title: "Alert history", systemImage: "bell.badge") {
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
                }
            }
        }
    }
}

// MARK: - Personal details

struct PersonalCard: View {
    var flight: Flight
    var onEdit: () -> Void

    var body: some View {
        Card(title: "Your booking", systemImage: "person.text.rectangle") {
            AdaptiveRow {
                KeyValue(key: "Seat", value: flight.seat ?? "Not set", mono: flight.seat != nil)
                KeyValue(key: "Cabin", value: flight.cabin ?? "Not set")
                KeyValue(key: "Booking code", value: flight.bookingCode ?? "Not set", mono: flight.bookingCode != nil)
            }
            if let n = flight.notes, !n.isEmpty { Text(n).font(.footnote) }
            Button("Edit", action: onEdit).font(.footnote.weight(.semibold))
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
                        ForEach(["Economy", "Premium economy", "Business", "First"], id: \.self) { Text($0) }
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
