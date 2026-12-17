import SwiftUI

// MARK: - Style helpers

enum WatchStyle {
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)

    /// State colour plus a glyph, so state is never carried by colour alone.
    static func state(_ f: Flight, phase ph: FlightPhase) -> (color: Color, symbol: String) {
        switch ph {
        case .cancelled: return (.red, "xmark.octagon.fill")
        case .diverted: return (.red, "arrow.triangle.branch")
        case .arrived, .landed: return (.green, "checkmark.circle.fill")
        case .enRoute: return (Color(red: 0.31, green: 0.82, blue: 1.0), "airplane")
        case .taxiOut: return (Color(red: 0.31, green: 0.82, blue: 1.0), "airplane.departure")
        case .gateClosed: return (.orange, "lock.fill")
        case .boarding: return (.yellow, "figure.walk")
        default:
            return f.departure.delayMinutes >= 5 ? (.orange, "exclamationmark.triangle.fill") : (.green, "clock.fill")
        }
    }

    /// 0...1: the 3 h before departure fill the ring, then the air progress takes over.
    static func progress(_ f: Flight, phase ph: FlightPhase, now: Date) -> Double {
        if ph == .cancelled { return 0 }
        if ph == .arrived || ph == .landed { return 1 }
        if ph.hasDeparted { return min(1, max(0, FlightClock.gateProgress(f, at: now))) }
        let remaining = f.departure.best.timeIntervalSince(now)
        return 1 - min(1, max(0, remaining / (3 * 3600)))
    }

    /// The next thing that will happen, for the countdown row.
    static func nextMilestone(_ f: Flight, phase ph: FlightPhase, now: Date) -> (label: String, date: Date)? {
        if ph == .cancelled || ph == .diverted || ph == .arrived { return nil }
        let steps: [(String, Date)] = [
            (String(localized: "Boarding"), FlightClock.boardingStart(f)),
            (String(localized: "Doors close"), FlightClock.doorsClose(f)),
            (String(localized: "Departs"), f.departure.best),
            (String(localized: "Takeoff"), FlightClock.takeoff(f)),
            (String(localized: "Lands"), FlightClock.landing(f)),
            (String(localized: "At gate"), f.arrival.best),
        ]
        guard let s = steps.first(where: { $0.1 > now }) else { return nil }
        return (label: s.0, date: s.1)
    }

    static func cityOrCode(_ a: AirportRef) -> String { a.city.isEmpty ? a.code : a.city }

    static func flightSentence(_ f: Flight) -> String {
        let from = cityOrCode(f.departure.airport), to = cityOrCode(f.arrival.airport)
        return f.isFriend ? String(localized: "Friend's flight \(f.number), \(from) to \(to)")
                          : String(localized: "Flight \(f.number), \(from) to \(to)")
    }
}

extension View {
    /// Double-tap (Apple Watch Series 9 / Ultra 2, watchOS 11): runs the nearest primary-action button.
    @ViewBuilder func doubleTapPrimaryAction() -> some View {
        if #available(watchOS 11.0, *) { self.handGestureShortcut(.primaryAction) } else { self }
    }
}

/// Time-to-milestone: a self-advancing timer, or a static minute-resolution value in Always-On (no seconds).
struct WatchCountdown: View {
    var now: Date
    var target: Date
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        if dimmed || target.timeIntervalSince(now) >= 24 * 3600 {
            Text(target.timeIntervalSince(now) >= 24 * 3600 ? Fmt.day(target, tz: .current) : Fmt.duration(target.timeIntervalSince(now)))
                .monospacedDigit()
        } else {
            Text(timerInterval: now...max(now, target), countsDown: true, showsHours: true).monospacedDigit()
        }
    }
}

// MARK: - Endpoint column (code, best time, struck-through schedule)

struct WatchEndpointColumn: View {
    var e: FlightEndpoint
    var trailing = false
    @Environment(\.isLuminanceReduced) private var dimmed

    private var changed: Bool { abs(e.best.timeIntervalSince(e.scheduled)) >= 5 * 60 }
    private func t(_ d: Date) -> String { Fmt.time(d, tz: e.airport.timeZone) }

    var body: some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 0) {
            Text(e.airport.code)
                .font(.system(.title2, design: .rounded).weight(.heavy))
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(t(e.best)).font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            if changed && !dimmed {
                Text(t(e.scheduled)).font(.caption2).monospacedDigit().strikethrough().foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(e.airport.code), \(WatchStyle.cityOrCode(e.airport))")
        .accessibilityValue(changed
            ? String(localized: "\(t(e.best)) local, was scheduled \(t(e.scheduled))")
            : String(localized: "\(t(e.best)) local"))
    }
}

// MARK: - One flight page (vertical TabView)

struct WatchFlightPage: View {
    var flight: Flight
    var info: WatchFlightInfo? = nil
    var now: Date
    var localGateChange: Date?
    var alert: WatchAlertEvent? = nil
    var lastSync: Date? = nil
    var openDetails: () -> Void
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        let ph = FlightClock.phase(flight, at: now)
        let style = WatchStyle.state(flight, phase: ph)
        Group {
            if dimmed {
                // Always On: just the gate and the minutes to the next milestone, no seconds, no fills.
                WatchAlwaysOnPage(face: WatchFace.make(flight, info: info, localGateChange: localGateChange, at: now),
                                  status: flight.statusLine(now: now), now: now,
                                  offline: WatchFreshness.offlineText(lastSync: lastSync, now: now))
            } else {
                // Largest layout first; ViewThatFits falls through to a scrolling page at big text sizes / small cases.
                ViewThatFits(in: .vertical) {
                    content(ph, style, withMilestone: true)
                    content(ph, style, withMilestone: false)
                    ScrollView { content(ph, style, withMilestone: true) }
                }
            }
        }
        .overlay(alignment: .top) {
            if let a = recentAlert { WatchAlertBanner(kind: a.kind).transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: recentAlert)
        .containerBackground(style.color.opacity(dimmed ? 0 : 0.35).gradient, for: .tabView)
    }

    /// News shown as a banner for the first 8 seconds after it arrived (the minute timeline redraws it away).
    private var recentAlert: WatchAlertEvent? {
        guard !dimmed, let a = alert, Date().timeIntervalSince(a.at) < 8 else { return nil }
        return a
    }

    @ViewBuilder
    private func content(_ ph: FlightPhase, _ style: (color: Color, symbol: String), withMilestone: Bool) -> some View {
        let f = flight
        VStack(spacing: 6) {
            header
            HStack(alignment: .top, spacing: 4) {
                WatchEndpointColumn(e: f.departure)
                Spacer(minLength: 2)
                Image(systemName: "airplane").font(.footnote).foregroundStyle(WatchStyle.route)
                    .padding(.top, 8).accessibilityHidden(true)
                Spacer(minLength: 2)
                WatchEndpointColumn(e: f.arrival, trailing: true)
            }
            HStack(spacing: 8) {
                ring(ph, style.color)
                gateTile(ph)
            }
            if ph.hasDeparted && !ph.isFinished {
                WatchRouteTrack(progress: WatchStyle.progress(f, phase: ph, now: now), color: style.color)
            }
            if withMilestone && !dimmed, let m = WatchStyle.nextMilestone(f, phase: ph, now: now) {
                HStack {
                    Text(m.label).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    WatchCountdown(now: now, target: m.date)
                }
                .font(.caption.weight(.semibold))
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: style.symbol).accessibilityHidden(true)
                Text(f.statusLine(now: now)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(dimmed ? Color.white : style.color)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(f.statusLine(now: now))
            if let info, !info.isEmpty, !f.isFriend {
                WatchExtrasView(info: info)
            }
            WatchFreshnessLine(flight: f, now: now, lastSync: lastSync)
            Button(action: openDetails) { Text("Details").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .doubleTapPrimaryAction()
                .accessibilityHint(Text("Opens times, seat and baggage"))
        }
    }

    private var header: some View {
        HStack(spacing: 4) {
            Text(flight.number).font(.caption.weight(.semibold))
            if flight.isFriend { Image(systemName: "person.fill").font(.caption2).foregroundStyle(.cyan) }
            Spacer(minLength: 2)
            if let s = flight.seat, !dimmed { Text("Seat \(s)").font(.caption).foregroundStyle(.secondary) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(WatchStyle.flightSentence(flight))
        .accessibilityValue(flight.seat.map { String(localized: "Seat \($0)") } ?? "")
    }

    private func ring(_ ph: FlightPhase, _ color: Color) -> some View {
        let p = WatchStyle.progress(flight, phase: ph, now: now)
        let remaining = flight.departure.best.timeIntervalSince(now)
        let before = !ph.hasDeparted && remaining > 0
        return Gauge(value: p) {
            Text("Flight progress")
        } currentValueLabel: {
            if ph == .cancelled {
                Image(systemName: "xmark")
            } else if before {
                Text(Fmt.duration(remaining)).font(.system(.caption, design: .rounded).weight(.bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
            } else if ph == .arrived || ph == .landed {
                Image(systemName: "checkmark")
            } else {
                Text(p.formatted(.percent.precision(.fractionLength(0)))).font(.system(.caption, design: .rounded).weight(.bold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
            }
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(color)
        .animation(.easeInOut(duration: 0.8), value: p)
        .frame(width: 64, height: 64)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(before ? Text("Time until departure") : Text("Flight progress"))
        .accessibilityValue(before ? Fmt.duration(remaining) : p.formatted(.percent.precision(.fractionLength(0))))
    }

    @ViewBuilder
    private func gateTile(_ ph: FlightPhase) -> some View {
        let f = flight
        if !ph.hasDeparted {
            WatchGateTile(title: String(localized: "GATE"), gate: f.departure.gate, terminal: f.departure.terminal,
                          changed: WatchGate.recentlyChanged(f, local: localGateChange, now: now),
                          stale: WatchFreshness.gateIsStale(f, now: now))
        } else if let g = f.arrival.gate {
            WatchGateTile(title: String(localized: "ARR GATE"), gate: g, terminal: f.arrival.terminal)
        } else if let b = f.arrival.baggageBelt {
            WatchGateTile(title: String(localized: "BELT"), gate: b)
        }
    }
}

// MARK: - Connection and passenger rights (worked out on the iPhone)

extension WatchStyle {
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)

    /// The iPhone's connection colours: green relaxed, cyan normal, amber tight, red risky.
    static func color(_ r: WatchConnection.Risk) -> Color {
        switch r {
        case .relaxed: return .green
        case .normal: return sky
        case .tight: return .orange
        case .risky: return .red
        }
    }
}

/// The connection's risk with the time to spare and the gate-to-gate walk, then the passenger-rights headline.
/// One line each on the flight page; the detail adds the next flight and the rules the headline comes from.
struct WatchExtrasView: View {
    var info: WatchFlightInfo
    var detailed = false
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let c = info.connection { connection(c) }
            if let h = info.rightsHeadline { rights(h) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func connection(_ c: WatchConnection) -> some View {
        let facts = ([c.marginText, c.walkText] as [String?]).compactMap { $0 }
        let spoken = (facts + (detailed ? [c.nextText] : [])).joined(separator: ", ")
        return VStack(alignment: .leading, spacing: 1) {
            Label(c.risk.label, systemImage: c.risk.symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(dimmed ? Color.white : WatchStyle.color(c.risk))
                .fixedSize(horizontal: false, vertical: true)
            if detailed {
                Text(c.marginText).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                if let w = c.walkText {
                    Label(w, systemImage: c.walkSymbol).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(c.nextText).font(.caption2).foregroundStyle(.secondary)
            } else {
                Text(facts.joined(separator: " · ")).font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                    .lineLimit(2).minimumScaleFactor(0.8)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(c.risk.label)
        .accessibilityValue(spoken)
    }

    private func rights(_ headline: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(headline, systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(dimmed ? Color.white : WatchStyle.sky)
                .fixedSize(horizontal: false, vertical: true)
            if detailed {
                if let r = info.rightsRegime { Text(r).font(.caption2).foregroundStyle(.secondary) }
                Text("Claim details are in Contrail on your iPhone.").font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "Your rights"))
        .accessibilityValue(([headline, detailed ? info.rightsRegime : nil] as [String?]).compactMap { $0 }.joined(separator: ", "))
    }
}

// MARK: - Detail

struct WatchFlightDetail: View {
    @EnvironmentObject var store: WatchStore
    var flightID: UUID
    @Environment(\.isLuminanceReduced) private var dimmed

    var body: some View {
        TimelineView(.everyMinute) { ctx in
            let now = ctx.date
            if let f = store.flights.first(where: { $0.id == flightID }) {
                let ph = FlightClock.phase(f, at: now)
                let style = WatchStyle.state(f, phase: ph)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Image(systemName: style.symbol).accessibilityHidden(true)
                            Text(f.statusLine(now: now)).fixedSize(horizontal: false, vertical: true)
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(dimmed ? Color.white : style.color)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(f.statusLine(now: now))

                        if ph.hasDeparted && !ph.isFinished {
                            airBlock(f, now)
                        } else if !dimmed, let m = WatchStyle.nextMilestone(f, phase: ph, now: now) {
                            HStack {
                                Text(m.label).foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                WatchCountdown(now: now, target: m.date)
                            }
                            .font(.caption.weight(.semibold))
                            .accessibilityElement(children: .combine)
                        }

                        if let info = store.extras(for: f), !info.isEmpty, !f.isFriend {
                            WatchExtrasView(info: info, detailed: true)
                        }

                        endpoint(f.departure, label: String(localized: "Departure"), gate: f.departure.gate, gateTitle: String(localized: "GATE"),
                                 gateChanged: WatchGate.recentlyChanged(f, local: nil, now: now), tile: !ph.hasDeparted)
                        endpoint(f.arrival, label: String(localized: "Arrival"), gate: f.arrival.gate, gateTitle: String(localized: "ARR GATE"),
                                 gateChanged: false, tile: ph.hasDeparted && f.arrival.gate != nil)

                        if let b = f.arrival.baggageBelt {
                            Label("Bags: belt \(b)", systemImage: "suitcase.fill").font(.caption.weight(.semibold))
                        }
                        if let s = f.seat {
                            Label("Seat \(s)", systemImage: "person.fill").font(.caption.weight(.semibold))
                        }
                        Text(Fmt.distance(f.distanceKm, miles: store.usesMiles) + " · " + Fmt.duration(f.bestDuration))
                            .font(.caption2).foregroundStyle(.secondary)
                        WatchFreshnessLine(flight: f, now: now, lastSync: store.lastSync)
                        if !dimmed && !f.isFriend {
                            WatchRefreshButton()
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .navigationTitle(f.number)
            } else {
                Text("This flight is no longer on your list.")
            }
        }
    }

    @ViewBuilder
    private func airBlock(_ f: Flight, _ now: Date) -> some View {
        let land = FlightClock.landing(f)
        let t = FlightClock.estimatedTelemetry(f, at: now)
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Lands in").foregroundStyle(.secondary)
                Spacer(minLength: 4)
                WatchCountdown(now: now, target: land)
            }
            .font(.caption.weight(.semibold))
            .accessibilityElement(children: .combine)
            Text("\(Fmt.number(t.altitudeFt)) ft · \(Fmt.number(t.speedKt)) kt").font(.caption2).foregroundStyle(.secondary)
                .accessibilityLabel("Estimated altitude \(Fmt.number(t.altitudeFt)) feet, speed \(Fmt.number(t.speedKt)) knots")
        }
    }

    private func endpoint(_ e: FlightEndpoint, label: String, gate: String?, gateTitle: String, gateChanged: Bool, tile: Bool) -> some View {
        let changed = abs(e.best.timeIntervalSince(e.scheduled)) >= 5 * 60
        let best = Fmt.time(e.best, tz: e.airport.timeZone), sched = Fmt.time(e.scheduled, tz: e.airport.timeZone)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(e.airport.code).font(.system(.title3, design: .rounded).weight(.heavy))
                Text(WatchStyle.cityOrCode(e.airport)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(best).font(.headline).monospacedDigit()
                if changed && !dimmed { Text(sched).font(.caption).monospacedDigit().strikethrough().foregroundStyle(.secondary) }
            }
            if e.delayMinutes >= 5 || e.delayMinutes <= -5 {
                Label(Fmt.delay(e.delayMinutes), systemImage: e.delayMinutes > 0 ? "exclamationmark.triangle.fill" : "arrow.down.circle.fill")
                    .font(.caption2).foregroundStyle(e.delayMinutes > 0 ? Color.orange : Color.green)
            }
            if tile { WatchGateTile(title: gateTitle, gate: gate, terminal: e.terminal, changed: gateChanged) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(label), \(e.airport.code), \(WatchStyle.cityOrCode(e.airport))")
        .accessibilityValue(changed ? String(localized: "\(best) local, was scheduled \(sched)") : String(localized: "\(best) local"))
    }
}

// MARK: - Always On, news banner, route track, freshness, refresh

/// The flight page with the wrist down: the gate and the minutes to the next milestone, outlines only, no seconds.
struct WatchAlwaysOnPage: View {
    var face: WatchFace
    var status: String
    var now: Date
    var offline: String?

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 4) {
                Text(face.number).font(.caption.weight(.semibold))
                Spacer(minLength: 2)
                Text("\(face.from) → \(face.to)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if let label = face.gateLabel {
                WatchGateTile(title: label, gate: face.gate, changed: face.gateChanged, stale: face.gateStale)
            }
            if let l = face.nextLabel, let d = face.nextDate {
                HStack(alignment: .firstTextBaseline) {
                    Text(l).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Text(d.timeIntervalSince(now) >= 24 * 3600 ? Fmt.day(d, tz: .current) : Fmt.duration(d.timeIntervalSince(now)))
                        .monospacedDigit()
                }
                .font(.body.weight(.semibold))
                .accessibilityElement(children: .combine)
            } else {
                Label(status, systemImage: face.symbol).font(.footnote.weight(.semibold))
            }
            if let offline {
                Text(offline).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// A short banner for news that just arrived while the app is open, with the same glyph its tap pattern stands for.
struct WatchAlertBanner: View {
    var kind: WatchAlertKind
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = 0

    private var fill: Color {
        switch kind {
        case .cancelled, .diverted: return .red
        case .gateChange, .delayWorse: return .orange
        case .boarding: return .yellow
        case .landed, .delayBetter: return .green
        case .departed, .belt: return WatchStyle.sky
        }
    }

    var body: some View {
        Label(kind.title, systemImage: kind.symbol)
            .font(.caption.weight(.bold))
            .lineLimit(1).minimumScaleFactor(0.7)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .foregroundStyle(Color.black)
            .background(Capsule().fill(fill))
            .symbolEffect(.bounce, value: bounce)
            .onAppear { if !reduceMotion { bounce += 1 } }
            .accessibilityElement(children: .combine)
    }
}

/// A thin route line with the plane riding along it, for flights in the air. It glides to each new position.
struct WatchRouteTrack: View {
    var progress: Double
    var color: Color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width
            let x = max(0, min(1, progress)) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.18)).frame(height: 3)
                Capsule().fill(color).frame(width: x, height: 3)
                Image(systemName: "airplane")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(color)
                    .position(x: min(max(x, 6), max(6, w - 6)), y: g.size.height / 2)
            }
        }
        .frame(height: 14)
        .animation(.easeInOut(duration: 1.0), value: progress)
        .accessibilityHidden(true)
    }
}

/// "Checked 25m ago" when the flight's data is getting old, or "Last known · 14:05" when the iPhone has been out of
/// reach for a while. Nothing while everything is fresh.
struct WatchFreshnessLine: View {
    var flight: Flight
    var now: Date
    var lastSync: Date?

    var body: some View {
        if let t = WatchFreshness.offlineText(lastSync: lastSync, now: now) {
            Label(t, systemImage: "iphone.slash")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if let t = WatchFreshness.checkedText(flight, now: now) {
            Label(t, systemImage: "clock.arrow.circlepath")
                .font(.caption2).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Asks the iPhone to check the flights now. Double Tap (Series 9 / Ultra 2) presses it on the detail page.
struct WatchRefreshButton: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        Button {
            store.requestRefresh()
        } label: {
            Label {
                if store.refreshing { Text("Checking…") } else { Text("Refresh") }
            } icon: {
                Image(systemName: "arrow.clockwise")
                    .symbolEffect(.pulse, isActive: store.refreshing)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(store.refreshing || !store.canRefresh)
        .doubleTapPrimaryAction()
        .accessibilityHint(Text("Asks Contrail on your iPhone to check this flight now"))
    }
}
