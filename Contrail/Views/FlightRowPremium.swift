import SwiftUI

// MARK: - Shared pieces

/// "Dammam to Sharjah": city names, with the word "to" lighter and muted.
struct RouteCityTitle: View {
    var flight: Flight

    var body: some View {
        let from = flight.departure.airport.city.isEmpty ? flight.departure.airport.code : flight.departure.airport.city
        let to = flight.arrival.airport.city.isEmpty ? flight.arrival.airport.code : flight.arrival.airport.city
        (Text(verbatim: from)
            + Text(verbatim: " ")
            + Text("to").font(.title3.weight(.regular)).foregroundStyle(Theme.muted)
            + Text(verbatim: " ")
            + Text(verbatim: to))
            .font(.title3.weight(.semibold))
            .lineLimit(2)
            .minimumScaleFactor(0.8)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Small filled circle with a direction glyph, the airport code (muted) and the local time.
private struct TimeChip: View {
    var symbol: String
    var tint: Color
    var code: String
    var time: String
    var dayOffset: String?
    var changedSince: Date?
    var now: Date
    @ScaledMetric(relativeTo: .subheadline) private var dot: CGFloat = 18

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: dot / 2, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: dot, height: dot)
                .background(tint, in: Circle())
                .accessibilityHidden(true)
            Text(code).font(.footnote).foregroundStyle(Theme.muted)
            Text(time)
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .contrailNumeric(value: time)
                .changedHighlight(since: changedSince, now: now)
            if let dayOffset { DayOffsetBadge(offset: dayOffset) }
        }
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }
}

/// Departure and arrival chips on one line, stacking when the text is large.
struct FlightTimesLine: View {
    var flight: Flight
    var now: Date

    var body: some View {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        let offset = Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: f.arrival.best, bTZ: aTZ)
        let dep = TimeChip(symbol: "arrow.up.right", tint: Theme.route, code: f.departure.airport.code,
                           time: Fmt.time(f.departure.best, tz: dTZ), dayOffset: nil,
                           changedSince: f.lastTimeChange, now: now)
        let arr = TimeChip(symbol: "arrow.down.right", tint: Theme.sky, code: f.arrival.airport.code,
                           time: Fmt.time(f.arrival.best, tz: aTZ), dayOffset: offset,
                           changedSince: nil, now: now)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { dep; arr }
            VStack(alignment: .leading, spacing: 4) { dep; arr }
        }
    }
}

// MARK: - Upcoming row

/// A list row: countdown gutter on the left, airline, route, times and only the extras that matter on the right.
struct FlightRow: View {
    var flight: Flight
    var now: Date
    /// False where the section header already carries the DEMO badge for every row.
    var showsDemoBadge = true
    @Environment(\.dynamicTypeSize) private var typeSize
    @ObservedObject private var plans = PlanStore.shared

    /// Leading edge of the right column, for inset separators (gutter 64 + spacing 12).
    static let separatorInset: CGFloat = 76

    var body: some View {
        let f = flight
        let ph = FlightClock.phase(f, at: now)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            CountdownGutterView(flight: f, now: now)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AirlineBadge(iata: f.airlineIATA, name: f.airlineName, size: 20)
                    Text(f.number).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                    if f.source == .demo && showsDemoBadge { DemoBadge() }
                    Spacer(minLength: 8)
                    Text(Fmt.day(f.departure.scheduled, tz: f.departure.airport.timeZone))
                        .font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                RouteCityTitle(flight: f)
                FlightTimesLine(flight: f, now: now)
                extras(f, ph)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(f.spokenSummary(now: now))
    }

    private func isNormal(_ f: Flight, _ ph: FlightPhase) -> Bool {
        (ph == .scheduled || ph == .checkIn || ph == .unknown) && f.departure.delayMinutes < 5
    }

    @ViewBuilder
    private func extras(_ f: Flight, _ ph: FlightPhase) -> some View {
        if ph.hasDeparted && !ph.isFinished {
            RouteProgressBar(flight: f, now: now, compact: true)
        }
        let normal = isNormal(f, ph)
        let showGate = f.departure.gate != nil && !ph.hasDeparted
        if !normal || showGate {
            HStack(alignment: .center, spacing: 8) {
                if !normal { StatusPill(flight: f, now: now) }
                if showGate {
                    GateBadge(gate: f.departure.gate, terminal: f.departure.terminal, size: .compact,
                              changed: GateBadge.isRecent(f.lastGateChange, now: now))
                }
            }
        }
        if !normal {
            Text(f.statusLine(now: now)).font(.footnote).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let fo = plans.visible(f).forecast, fo.expectedMinutes >= 15, !ph.hasDeparted, f.departure.delayMinutes < 15 {
            Label("Forecast: about \(fo.expectedMinutes) min late", systemImage: "wand.and.stars")
                .font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
        }
        if let r = f.rowFreshness(now: now), r.level != .fresh {
            StaleLine(level: r.level, age: r.age)
        }
    }
}

// MARK: - Connection row

/// Slim row between two legs: "1h 55m at SHJ" and a tinted "Connection check" with the rating.
struct ConnectionRow: View {
    var plan: ConnectionPlan
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let tint = Theme.rating(plan.rating)
        let duration = Fmt.duration(Double(plan.layoverMinutes) * 60)
        let airport = plan.first.arrival.airport.code
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        HStack(spacing: 0) {
            if !typeSize.isAccessibilitySize { Color.clear.frame(width: FlightRow.separatorInset, height: 1) }
            layout {
                (Text(duration).fontWeight(.bold) + Text(" at \(airport)"))
                    .font(.subheadline)
                    .lineLimit(1).minimumScaleFactor(0.8)
                if !typeSize.isAccessibilitySize { Spacer(minLength: 8) }
                Label {
                    Text("Connection check")
                } icon: {
                    Image(systemName: plan.rating == .risky ? "exclamationmark.triangle.fill" : "arrow.triangle.branch")
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .lineLimit(1).minimumScaleFactor(0.8)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(duration) at \(airport). Connection check: \(plan.rating.connectionLabel)"))
        .accessibilityHint(String(localized: "Opens the next flight"))
    }
}

// MARK: - Past row

/// A past flight: month and day in the gutter, then the same airline, route and times layout.
struct PastFlightRow: View {
    var flight: Flight
    var miles: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let f = flight
        let tz = f.departure.airport.timeZone
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        layout {
            VStack(spacing: 2) {
                Text(Self.dayNumber(f.departure.scheduled, tz: tz))
                    .monospacedDigit()
                    .scaledRoundedFont(34, weight: .semibold)
                    .foregroundStyle(Theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                Text(Self.monthShort(f.departure.scheduled, tz: tz))
                    .font(.caption.weight(.medium)).kerning(0.4).foregroundStyle(Theme.muted)
                    .lineLimit(1).minimumScaleFactor(0.7)
            }
            // A fixed gutter beside the row; above the accessibility sizes the row stacks, so let it size itself.
            .frame(width: typeSize.isAccessibilitySize ? nil : 64)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    AirlineBadge(iata: f.airlineIATA, name: f.airlineName, size: 20)
                    Text(f.number).font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted).lineLimit(1)
                    Spacer(minLength: 8)
                    Text(Fmt.distance(f.distanceKm, miles: miles))
                        .font(.footnote).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                RouteCityTitle(flight: f)
                FlightTimesLine(flight: f, now: f.arrival.best)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(f.spokenSummary(now: f.arrival.best))
    }

    private static func dayNumber(_ d: Date, tz: TimeZone) -> String {
        // Past-flight rows in Passport call this once per row; reuse the formatter.
        FormatterCache.shared.date(template: "d", tz: tz).string(from: d)
    }

    private static func monthShort(_ d: Date, tz: TimeZone) -> String {
        FormatterCache.shared.date(template: "MMM", tz: tz).string(from: d).uppercased()
    }
}
