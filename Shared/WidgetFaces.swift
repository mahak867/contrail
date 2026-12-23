#if os(iOS)
import SwiftUI
import WidgetKit

// The faces of the trip widgets (Today's trip, the trip countdown and Latest print). They live here, beside their pure
// models, so the widget extension draws them and the app can show the same views in its widget preview (screenshot
// runs). Each face takes its data and the moment to draw; nothing here reads the store.

/// The widgets' colours (the navigation-display accents of DESIGN.md), for faces the app also draws.
enum WidgetPalette {
    static let route = Color(red: 0.95, green: 0.31, blue: 0.72)
    static let sky = Color(red: 0.31, green: 0.82, blue: 1.0)
    static let ok = Color(red: 0.24, green: 0.81, blue: 0.56)
    static let warn = Color(red: 1.0, green: 0.71, blue: 0.28)
    static let bad = Color(red: 1.0, green: 0.42, blue: 0.42)
    static let bg = Color(red: 0.03, green: 0.04, blue: 0.07)
    static let muted = Color.white.opacity(0.62)

    static func color(_ ph: FlightPhase, delay: Int) -> Color {
        switch ph {
        case .cancelled, .diverted: return bad
        case .enRoute, .taxiOut, .landed: return sky
        case .boarding, .gateClosed: return route
        case .arrived: return muted
        default: return delay >= 15 ? warn : ok
        }
    }

    static func color(_ r: TodayTrip.Rating) -> Color {
        switch r {
        case .risky: return bad
        case .tight: return warn
        case .ok: return ok
        }
    }

    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

// MARK: - Today's trip (large)

struct TodayTripFace: View {
    var day: TodayTrip.Day?
    var now: Date
    /// Leg rows that fit: 4 on a large widget.
    var rowLimit = 4

    @Environment(\.widgetRenderingMode) private var renderingMode

    var body: some View {
        if let day {
            VStack(alignment: .leading, spacing: 8) {
                header(day)
                if let leave = day.leaveBy { leaveRow(leave, tz: day.leaveTimeZone) }
                let shown = TripOverview.visibleLegs(count: day.legs.count, current: day.currentIndex, limit: rowLimit)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(shown, id: \.self) { i in
                        TodayTripLegRow(flight: day.legs[i], now: now, isCurrent: i == day.currentIndex)
                        if i + 1 < day.legs.count, shown.contains(i + 1) {
                            connectionRow(day.connections[i])
                        }
                    }
                }
                Spacer(minLength: 0)
                if shown.count < day.legs.count {
                    Text("\(day.legs.count - shown.count) more legs in Contrail").font(.caption2).foregroundStyle(WidgetPalette.muted)
                }
            }
            .foregroundStyle(.white)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "suitcase.rolling").font(.title2).foregroundStyle(WidgetPalette.route).widgetAccentable()
                Text("No trip coming up").font(.headline)
                Text("Add a flight in Contrail and today's legs, connections and leave time show here.")
                    .font(.caption).foregroundStyle(WidgetPalette.muted)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func header(_ day: TodayTrip.Day) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(day.isToday ? String(localized: "Today's trip")
                                 : String(localized: "Next trip · \(Fmt.day(day.legs[0].departure.best, tz: day.legs[0].departure.airport.timeZone))"))
                    .font(.caption.weight(.semibold)).textCase(.uppercase).foregroundStyle(WidgetPalette.muted)
                Spacer()
                Text(Fmt.flights(day.legs.count)).font(.caption2).foregroundStyle(WidgetPalette.muted)
            }
            Text(day.route)
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.6)
                .widgetAccentable()
        }
    }

    private func leaveRow(_ leave: Date, tz: TimeZone) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "car.fill").foregroundStyle(WidgetPalette.sky)
            Text(LockScreenLines.leaveBy(leave, tz: tz)).font(.subheadline.weight(.semibold).monospacedDigit())
                .widgetAccentable()
            Spacer(minLength: 4)
            if leave > now {
                Text(leave, style: .relative).font(.caption.monospacedDigit()).foregroundStyle(WidgetPalette.muted)
                    .multilineTextAlignment(.trailing).lineLimit(1)
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(renderingMode == .fullColor ? 0.08 : 0.16)))
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text("Your airport buffer plus 45 minutes to get there."))
    }

    private func connectionRow(_ c: TodayTrip.Connection) -> some View {
        HStack(spacing: 6) {
            Image(systemName: c.rating == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(WidgetPalette.color(c.rating))
            Text(TodayTrip.summary(c)).font(.caption.weight(.medium)).foregroundStyle(WidgetPalette.color(c.rating))
                .lineLimit(1).minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .padding(.leading, 6)
        .accessibilityElement(children: .combine)
    }
}

/// One leg: number and route, local departure time, status and gate.
struct TodayTripLegRow: View {
    var flight: Flight
    var now: Date
    var isCurrent: Bool

    var body: some View {
        let f = flight
        let ph = FlightClock.phase(f, at: now)
        let delay = ph.hasDeparted ? f.arrival.delayMinutes : f.departure.delayMinutes
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(isCurrent ? WidgetPalette.route : Color.white.opacity(0.2)).frame(width: 3, height: 34)
                .widgetAccentable()
            VStack(alignment: .leading, spacing: 1) {
                Text("\(f.departure.airport.code) → \(f.arrival.airport.code)")
                    .font(.system(.headline, design: .rounded).weight(.bold))
                Text(f.number).font(.caption2).foregroundStyle(WidgetPalette.muted)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 1) {
                Text(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone))
                    .font(.subheadline.monospacedDigit().weight(.semibold))
                    .foregroundStyle(f.departure.delayMinutes >= 15 ? WidgetPalette.warn : .white)
                Text(status(f, ph: ph, delay: delay)).font(.caption2.weight(.semibold))
                    .foregroundStyle(WidgetPalette.color(ph, delay: delay)).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func status(_ f: Flight, ph: FlightPhase, delay: Int) -> String {
        if !ph.hasDeparted, ph != .cancelled, let g = f.departure.gate { return String(localized: "Gate \(g)") }
        switch ph {
        case .scheduled, .checkIn: return delay >= 5 ? Fmt.delay(delay) : String(localized: "On time")
        default: return ph.label
        }
    }
}

// MARK: - Trip countdown (small, medium)

struct CountdownFace: View {
    var state: TripCountdown.State
    var days: Int
    var wide: Bool

    var body: some View {
        let f = state.flight
        let when = Fmt.day(f.departure.best, tz: f.departure.airport.timeZone)
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 0) {
                Image(systemName: "airplane.departure").font(.caption).foregroundStyle(WidgetPalette.route)
                Spacer(minLength: 0)
                Text("\(days)")
                    .font(.system(size: wide ? 64 : 56, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .contentTransition(.numericText(countsDown: true))
                    .widgetAccentable()
                Text(TripCountdown.caption(days: days, destination: state.destination))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2).minimumScaleFactor(0.7)
                if !wide {
                    Text("\(f.number) · \(when)").font(.caption2).foregroundStyle(WidgetPalette.muted).lineLimit(1)
                }
            }
            if wide {
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(f.departure.airport.code) → \(state.destinationCode)")
                        .font(.system(.title3, design: .rounded).weight(.bold))
                        .widgetAccentable()
                    Text(f.number).font(.caption.weight(.semibold))
                    Text(when).font(.caption).foregroundStyle(WidgetPalette.muted)
                    Text(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)).font(.caption.monospacedDigit())
                        .foregroundStyle(WidgetPalette.sky)
                    if state.legs > 1 {
                        Text(Fmt.flights(state.legs)).font(.caption2).foregroundStyle(WidgetPalette.muted)
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripCountdown.spoken(days: days, destination: state.destination, flight: f))
    }
}

// MARK: - Latest print (small, medium)

/// The route's trail on the print's projection.
struct PrintSketchTrail: Shape {
    var points: [PrintSketch.Point]

    func path(in r: CGRect) -> Path {
        var p = Path()
        guard let first = points.first else { return p }
        func pt(_ q: PrintSketch.Point) -> CGPoint { CGPoint(x: r.minX + q.x * r.width, y: r.minY + q.y * r.height) }
        p.move(to: pt(first))
        for q in points.dropFirst() { p.addLine(to: pt(q)) }
        return p
    }
}

struct PrintSketchFace: View {
    var sketch: PrintSketch?
    var wide: Bool

    @Environment(\.widgetRenderingMode) private var renderingMode

    /// The sky along the flight, left to right. The widget sets it as its container background, so tinted and
    /// clear Home Screens drop it and keep the trail.
    static func background(_ sketch: PrintSketch?) -> some View {
        let skies = sketch?.skies ?? [.night]
        let colors = (skies.count > 1 ? skies : skies + skies).map { WidgetPalette.hex($0.hex) }
        return LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)
    }

    var body: some View {
        if let s = sketch {
            VStack(alignment: .leading, spacing: 4) {
                // Each corner takes its ink from the sky under it (the route and number from takeoff, the logbook
                // number and date from landing), on a small tag of that sky so text that crosses into the next
                // band stays readable.
                HStack(alignment: .firstTextBaseline) {
                    onSky(Text("\(s.fromCode) → \(s.toCode)").font(.system(.subheadline, design: .rounded).weight(.bold))
                            .widgetAccentable(), s.departureSky)
                    Spacer(minLength: 2)
                    onSky(Text("No. \(s.sealLabel)").font(.caption2.monospacedDigit().weight(.semibold)), s.landingSky)
                }
                GeometryReader { g in
                    let side = min(g.size.width, g.size.height * (wide ? 2.4 : 1.3))
                    let rect = CGRect(x: (g.size.width - side) / 2, y: 0, width: side, height: g.size.height)
                    ZStack {
                        PrintSketchTrail(points: s.points)
                            .stroke(trailStyle(s, rect: rect, width: g.size.width, opacity: 0.35),
                                    style: StrokeStyle(lineWidth: 7, lineCap: .round, lineJoin: .round))
                            .blur(radius: 3)
                        PrintSketchTrail(points: s.points)
                            .stroke(trailStyle(s, rect: rect, width: g.size.width, opacity: 1),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round, dash: s.diverted ? [5, 4] : []))
                            .widgetAccentable()
                        ForEach(0..<s.loops, id: \.self) { i in
                            if let q = loopPoint(s, i) {
                                let x = rect.minX + q.x * rect.width
                                Circle().stroke(ink(s.sky(at: g.size.width > 0 ? Double(x / g.size.width) : 0)).opacity(0.8), lineWidth: 1.2)
                                    .frame(width: 9, height: 9)
                                    .position(x: x - rect.minX, y: rect.minY + q.y * rect.height - 7)
                            }
                        }
                    }
                    .frame(width: rect.width, height: rect.height)
                    .position(x: g.size.width / 2, y: g.size.height / 2)
                }
                HStack {
                    onSky(Text(s.number).font(.caption2.weight(.semibold)), s.departureSky)
                    Spacer(minLength: 2)
                    onSky(Text(Fmt.dayYear(s.date, tz: s.timeZone)).font(.caption2), s.landingSky)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Contrail Print number \(s.sealLabel): \(s.number) from \(s.fromCode) to \(s.toCode), \(Fmt.dayYear(s.date, tz: s.timeZone))."))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Image(systemName: "photo.artframe").font(.title3).foregroundStyle(WidgetPalette.route).widgetAccentable()
                Text("No prints yet").font(.headline)
                Text("Each flight you finish becomes a print.").font(.caption).foregroundStyle(WidgetPalette.muted)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Navy on the pale day sky, white on the rest; white everywhere on tinted and clear Home Screens, which drop
    /// the sky behind.
    private func ink(_ sky: PrintSketch.Sky) -> Color {
        renderingMode == .fullColor && sky.inkIsDark ? WidgetPalette.hex(0x0B1220) : .white
    }

    /// A label in its corner's ink, on a tag of that corner's sky (only in full colour, where the sky is drawn).
    private func onSky<V: View>(_ label: V, _ sky: PrintSketch.Sky) -> some View {
        label
            .foregroundStyle(ink(sky))
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(WidgetPalette.hex(sky.hex).opacity(renderingMode == .fullColor ? 0.95 : 0), in: Capsule())
            .padding(.horizontal, -5)
    }

    /// The trail's ink follows the skies under it, so it shows on the night half as well as the day half. The gradient
    /// spans the whole widget width (`width`), as the background does, though the trail is drawn in `rect`.
    private func trailStyle(_ s: PrintSketch, rect: CGRect, width: CGFloat, opacity: Double) -> AnyShapeStyle {
        guard renderingMode == .fullColor, s.skies.count > 1, rect.width > 0 else {
            return AnyShapeStyle(ink(s.landingSky).opacity(opacity))
        }
        let colors: [Color] = s.skies.map { ink($0).opacity(opacity) }
        let start = UnitPoint(x: -rect.minX / rect.width, y: 0.5)
        let end = UnitPoint(x: (width - rect.minX) / rect.width, y: 0.5)
        return AnyShapeStyle(LinearGradient(colors: colors, startPoint: start, endPoint: end))
    }

    /// Where the i-th holding loop sits on the trail: near the start, as on the print.
    private func loopPoint(_ s: PrintSketch, _ i: Int) -> PrintSketch.Point? {
        guard !s.points.isEmpty else { return nil }
        let f = 0.14 + 0.08 * Double(i)
        return s.points[min(s.points.count - 1, Int(f * Double(s.points.count - 1)))]
    }
}
// MARK: - Lock Screen (accessory) faces

// The Lock Screen draws accessory widgets in one colour (vibrant, from the wallpaper), so these faces use the primary
// and secondary styles rather than the palette, and mark the key text `widgetAccentable()`. The widget adds
// `AccessoryWidgetBackground()` behind the circular countdown; the app's preview draws its own.

/// Trip countdown, circular: the day count under a small plane, with a ring that fills over the last week.
struct CountdownCircularFace: View {
    var state: TripCountdown.State
    var days: Int

    var body: some View {
        ZStack {
            if let fill = LockScreenLines.weekRing(days: days) {
                Circle().stroke(lineWidth: 3).opacity(0.25)
                Circle().trim(from: 0, to: CGFloat(fill))
                    .stroke(style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .widgetAccentable()
            }
            VStack(spacing: -1) {
                Image(systemName: "airplane").font(.system(size: 10, weight: .semibold))
                Text(LockScreenLines.circularNumber(days: days))
                    .font(.system(size: 22, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .widgetAccentable()
                Text(LockScreenLines.dayUnit(days: days))
                    .font(.system(size: 9, weight: .semibold))
                    .textCase(.uppercase)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(7)
        }
        .padding(1.5)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripCountdown.spoken(days: days, destination: state.destination, flight: state.flight))
    }
}

/// Trip countdown, rectangular: "1 day to Tokyo", the first flight and its day, then the route and time.
struct CountdownRectangularFace: View {
    var state: TripCountdown.State
    var days: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Image(systemName: "airplane.departure").font(.caption.weight(.semibold))
                ViewThatFits(in: .horizontal) {
                    Text(LockScreenLines.countdown(days: days, destination: state.destination))
                    Text(LockScreenLines.countdown(days: days, destination: state.destinationCode))
                }
                .font(.headline)
            }
            .widgetAccentable()
            Text(LockScreenLines.countdownDetail(state)).font(.caption)
            Text(LockScreenLines.countdownRoute(state)).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TripCountdown.spoken(days: days, destination: state.destination, flight: state.flight))
    }
}

/// Trip countdown, inline: "1 day to Tokyo", or with the airport code when the city doesn't fit.
struct CountdownInlineFace: View {
    var state: TripCountdown.State
    var days: Int

    var body: some View {
        ViewThatFits {
            Label(LockScreenLines.countdown(days: days, destination: state.destination), systemImage: "airplane.departure")
            Label(LockScreenLines.countdown(days: days, destination: state.destinationCode), systemImage: "airplane.departure")
        }
    }
}

/// Today's trip, rectangular: the current leg, its time and gate (or landing time), then when to leave or how the
/// next connection looks.
struct TodayTripRectangularFace: View {
    var day: TodayTrip.Day
    var now: Date

    var body: some View {
        let f = day.legs[day.currentIndex]
        VStack(alignment: .leading, spacing: 1) {
            Text(LockScreenLines.legTitle(f)).font(.headline).widgetAccentable()
            Text(LockScreenLines.legDetail(f, now: now)).font(.caption.monospacedDigit())
            if let note = LockScreenLines.note(day, now: now) {
                noteLine(note).font(.caption)
            } else if day.legs.count > 1 {
                Text(day.route).font(.caption).foregroundStyle(.secondary).minimumScaleFactor(0.8)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func noteLine(_ note: LockScreenLines.TripNote) -> some View {
        switch note {
        case .leaveBy(let leave):
            HStack(spacing: 3) {
                Image(systemName: "car.fill")
                Text(LockScreenLines.leaveBy(leave, tz: day.leaveTimeZone)).monospacedDigit()
            }
            .widgetAccentable()
        case .connection(let c):
            HStack(spacing: 3) {
                Image(systemName: c.rating == .ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                ViewThatFits(in: .horizontal) {
                    Text(TodayTrip.summary(c))
                    Text(LockScreenLines.connectionShort(c))
                }
            }
            .widgetAccentable(c.rating != .ok)
        }
    }
}

/// Today's trip, inline: "HY 431 · Gate D14 · 2:30 AM".
struct TodayTripInlineFace: View {
    var day: TodayTrip.Day
    var now: Date

    var body: some View {
        ViewThatFits {
            Label(LockScreenLines.inline(day, now: now), systemImage: "airplane")
            Label(LockScreenLines.inline(day, now: now, compact: true), systemImage: "airplane")
        }
    }
}

/// Today's trip, circular: how much of the day's journey is done, with the leg you're on ("1/2").
struct TodayTripCircularFace: View {
    var day: TodayTrip.Day
    var now: Date

    var body: some View {
        Gauge(value: LockScreenLines.tripProgress(day, now: now)) {
            Image(systemName: "airplane")
        } currentValueLabel: {
            Text(LockScreenLines.legCounter(day)).font(.system(.body, design: .rounded).weight(.bold)).monospacedDigit()
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(LockScreenLines.legCounterSpoken(day))
    }
}
#endif
