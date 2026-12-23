import SwiftUI
import UIKit
import UserNotifications

// MARK: - Layout helpers for large text

/// Departure | middle | arrival side by side, stacked vertically at accessibility text sizes.
struct AdaptiveRoute<Dep: View, Mid: View, Arr: View>: View {
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    var alignment: VerticalAlignment = .firstTextBaseline
    @ViewBuilder var dep: Dep
    @ViewBuilder var mid: Mid
    @ViewBuilder var arr: Arr

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                dep
                mid
                arr
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: alignment) {
                dep
                Spacer(minLength: 8)
                mid
                Spacer(minLength: 8)
                arr
            }
        }
    }
}

/// Columns of values (KeyValue and friends) that stack at accessibility text sizes instead of squeezing.
struct AdaptiveRow<Content: View>: View {
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @ViewBuilder var content: Content

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .top) { content }
        }
    }
}

// MARK: - Honest empty and predicted values

/// A value that does not exist yet, in words. Never a dash.
struct EmptyValue: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A predicted value. Dashed outline and the word "predicted", so it is never mistaken for a confirmed one.
struct PredictedChip: View {
    var value: String
    var kind = String(localized: "gate", comment: "Noun used in 'Likely gate B12': the thing being predicted")

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").font(.caption2).accessibilityHidden(true)
            Text("Likely \(value)").font(.subheadline.weight(.semibold))
            Text("predicted").font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
        }
        .foregroundStyle(Theme.sky)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Theme.sky, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        )
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Likely \(kind) \(value), predicted, not confirmed")
    }
}

/// "+1" or "−1" raised next to a time when the local date differs from the departure date.
struct DayOffsetBadge: View {
    var offset: String
    /// On a dark hero card: a dark backing keeps the amber readable over the card's glow.
    var onHero = false

    var body: some View {
        Text(Fmt.signedOffset(offset))
            .font(.caption2.weight(.bold))
            .foregroundStyle(Theme.warn)
            .padding(.horizontal, 4).padding(.vertical, 1)
            .background(Theme.warn.opacity(0.14), in: Capsule())
            .background(Color.black.opacity(onHero ? 0.35 : 0), in: Capsule())
            .offset(y: -5)
            .accessibilityLabel(Fmt.spokenOffset(offset))
    }
}

// MARK: - Time rows

/// Leaves the gate, Takeoff, Landing, At the gate: each labelled, with its zone, and Actual or Estimated.
struct TimesBlock: View {
    var flight: Flight
    var now: Date

    enum TimeState {
        case actual, estimated, scheduled
        var label: String {
            switch self { case .actual: return String(localized: "Actual"); case .estimated: return String(localized: "Estimated"); case .scheduled: return String(localized: "Scheduled") }
        }
        var tint: Color {
            switch self { case .actual: return Theme.ok; case .estimated: return Theme.warn; case .scheduled: return Theme.muted }
        }
        var symbol: String {
            switch self { case .actual: return "checkmark"; case .estimated: return "waveform.path"; case .scheduled: return "calendar" }
        }
    }

    struct Row: Identifiable {
        var id: String { label }
        var label: String
        var date: Date
        var tz: TimeZone
        var state: TimeState
        var scheduled: Date?
        var offset: String?
    }

    private func gateState(_ e: FlightEndpoint) -> TimeState {
        if e.actual != nil { return .actual }
        if let r = e.revised, r != e.scheduled { return .estimated }
        return .scheduled
    }

    var rows: [Row] {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        func off(_ d: Date) -> String? { Fmt.dayOffset(from: f.departure.best, aTZ: dTZ, to: d, bTZ: aTZ) }
        return [
            Row(label: String(localized: "Leaves the gate"), date: f.departure.best, tz: dTZ, state: gateState(f.departure), scheduled: f.departure.scheduled, offset: nil),
            Row(label: String(localized: "Takeoff"), date: FlightClock.takeoff(f), tz: dTZ, state: f.departure.runway != nil ? .actual : .estimated, scheduled: nil, offset: nil),
            Row(label: String(localized: "Landing"), date: FlightClock.landing(f), tz: aTZ, state: f.arrival.runway != nil ? .actual : .estimated, scheduled: nil, offset: off(FlightClock.landing(f))),
            Row(label: String(localized: "At the gate"), date: f.arrival.best, tz: aTZ, state: gateState(f.arrival), scheduled: f.arrival.scheduled, offset: off(f.arrival.best))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(rows) { r in rowView(r) }
        }
        .padding(.top, 4)
    }

    private func differs(_ r: Row) -> Bool {
        guard let s = r.scheduled else { return false }
        return abs(r.date.timeIntervalSince(s)) >= 60
    }

    private func rowView(_ r: Row) -> some View {
        let struck = differs(r)
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline) {
                Text(r.label).font(.subheadline).foregroundStyle(Theme.muted)
                Spacer(minLength: 8)
                values(r, struck: struck, trailing: true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(r.label).font(.subheadline).foregroundStyle(Theme.muted)
                values(r, struck: struck, trailing: false)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spoken(r, struck: struck))
    }

    private func values(_ r: Row, struck: Bool, trailing: Bool) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if struck, let s = r.scheduled {
                    Text(Fmt.time(s, tz: r.tz)).font(.caption.monospacedDigit()).strikethrough().foregroundStyle(Theme.muted)
                }
                Text(Fmt.timeWithZone(r.date, tz: r.tz)).font(.subheadline.monospacedDigit().weight(.semibold))
                if let o = r.offset { DayOffsetBadge(offset: o) }
            }
            Label(r.state.label, systemImage: r.state.symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(r.state.tint)
        }
    }

    private func spoken(_ r: Row, struck: Bool) -> String {
        var s = String(localized: "\(r.label), \(r.state.label) \(Fmt.timeWithZone(r.date, tz: r.tz))", comment: "VoiceOver: row name, Actual or Estimated, time")
        if let o = r.offset { s += ", \(Fmt.spokenOffset(o))" }
        if struck, let sc = r.scheduled { s += ", " + String(localized: "originally scheduled \(Fmt.time(sc, tz: r.tz))") }
        return s
    }
}

/// Note shown when a clock change falls inside the flight window.
enum DSTNote {
    static func text(for f: Flight) -> String? {
        let t0 = f.departure.best, t1 = f.arrival.best
        var places: [String] = []
        var seen = Set<String>()
        for a in [f.departure.airport, f.arrival.airport] {
            let tz = a.timeZone
            guard seen.insert(tz.identifier).inserted else { continue }
            if tz.isDaylightSavingTime(for: t0) != tz.isDaylightSavingTime(for: t1) {
                places.append(a.city.isEmpty ? a.code : a.city)
            }
        }
        guard !places.isEmpty else { return nil }
        let list = ListFormatter.localizedString(byJoining: places)
        return String(localized: "Clocks change in \(list) during this trip. The flight time is real elapsed time, so it may not match the difference between the two local times.", comment: "Argument is a list of cities")
    }
}

struct DSTNoteView: View {
    var flight: Flight
    var body: some View {
        if let t = DSTNote.text(for: flight) {
            Label(t, systemImage: "clock.arrow.2.circlepath")
                .font(.caption)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Header extras

/// "Operated by X as BA 117" and "Also sold as …".
struct CodeshareLine: View {
    var flight: Flight

    private func compact(_ s: String) -> String { s.filter { !$0.isWhitespace }.uppercased() }

    private var operated: String? {
        guard let op = flight.operatingNumber, compact(op) != compact(flight.number) else { return nil }
        if let name = flight.aircraft?.operatorName, !name.isEmpty { return String(localized: "Operated by \(name) as \(op)", comment: "Codeshare: airline name, then flight number") }
        return String(localized: "Operated as \(op)", comment: "Codeshare: flight number")
    }

    private var alsoSold: String? {
        let skip = Set([compact(flight.number), compact(flight.operatingNumber ?? "")])
        let others = (flight.marketingNumbers ?? []).filter { !skip.contains(compact($0)) }
        return others.isEmpty ? nil : String(localized: "Also sold as \(others.joined(separator: ", "))", comment: "Codeshare: list of flight numbers")
    }

    var body: some View {
        if operated != nil || alsoSold != nil {
            VStack(alignment: .leading, spacing: 2) {
                if let o = operated { Text(o).font(.footnote.weight(.semibold)) }
                if let s = alsoSold { Text(s).font(.footnote).foregroundStyle(Theme.muted) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityElement(children: .combine)
        }
    }
}

/// Calm amber notice when the airline has gone quiet.
struct UnconfirmedBanner: View {
    var minutes: Int

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(Theme.warn)
                .accessibilityHidden(true)
            Text("No update from the airline in \(minutes) min. Times shown may be out of date.")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.warn.opacity(0.14), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.warn.opacity(0.4), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Alerts armed

/// "Alerts on · last checked 9:42 AM · next check by ~10:10 AM", or a way to fix blocked notifications.
struct AlertsArmedLine: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var auth: UNAuthorizationStatus?

    private var anyAlertOn: Bool {
        let s = model.settings
        return s.alertDelays || s.alertGates || s.alertCheckIn || s.alertBoarding || s.alertTakeoffLanding || s.alertBaggage
            || s.alertInbound || s.alertConnections || s.alertAircraftSwap || s.alertWhenToLeave || s.alertAirportDisruptions || s.alertFriends
    }

    private var armedText: (visual: String, spoken: String) {
        let last = model.lastCheck ?? AccuracyBridge.lastCheck(flights: model.flights)
        let next = model.nextCheckAfter ?? AccuracyBridge.nextCheck(after: last)
        var visual = String(localized: "Alerts on")
        var spoken = visual
        if let last {
            let t = Fmt.time(last, tz: .current)
            visual += " · " + String(localized: "last checked \(t)")
            spoken += ". " + String(localized: "Last checked \(t)")
        } else {
            visual += " · " + String(localized: "not checked yet")
            spoken += ". " + String(localized: "Not checked yet")
        }
        if let next {
            let t = Fmt.time(max(next, .now), tz: .current)
            visual += " · " + String(localized: "next check by ~\(t)")
            spoken += ". " + String(localized: "Next check by about \(t)")
        }
        return (visual, spoken)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if auth == .denied {
                Label("Alerts are off because notifications are blocked for Contrail.", systemImage: "bell.slash")
                    .font(.footnote).foregroundStyle(Theme.warn)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) }
                } label: { Label("Open Settings", systemImage: "gearshape") }
                    .buttonStyle(.bordered)
                    .font(.footnote.weight(.semibold))
            } else if !anyAlertOn {
                Label("Alerts off · you can turn them on in Settings", systemImage: "bell.slash")
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                let t = armedText
                Label(t.visual, systemImage: "bell.badge")
                    .font(.footnote).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(t.spoken)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await refreshAuth() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
            Task { await refreshAuth() }
        }
    }

    private func refreshAuth() async {
        auth = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
