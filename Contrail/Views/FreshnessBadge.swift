import SwiftUI

extension TrackedField {
    /// Plain-language name for the "Where this comes from" sheet.
    var provenanceTitle: String {
        switch self {
        case .depTime: return String(localized: "Departure time")
        case .arrTime: return String(localized: "Arrival time")
        case .depGate: return String(localized: "Departure gate")
        case .arrGate: return String(localized: "Arrival gate")
        case .depTerminal: return String(localized: "Departure terminal")
        case .arrTerminal: return String(localized: "Arrival terminal")
        case .belt: return String(localized: "Baggage belt")
        case .status: return String(localized: "Flight status")
        case .position: return String(localized: "Position")
        case .aircraft: return String(localized: "Aircraft")
        }
    }
}

extension Freshness {
    var symbol: String {
        switch self {
        case .fresh: return "circle.fill"
        case .aging: return "circle.lefthalf.filled"
        case .stale: return "clock"
        case .unknown: return "questionmark.circle"
        }
    }

    var tint: Color {
        switch self {
        case .fresh: return Theme.ok
        case .aging: return Theme.warn
        case .stale, .unknown: return Theme.muted
        }
    }

    /// Words always accompany the colour and shape.
    var word: String {
        switch self {
        case .fresh: return String(localized: "Up to date")
        case .aging: return String(localized: "Getting old")
        case .stale: return String(localized: "May be out of date")
        case .unknown: return String(localized: "No source recorded")
        }
    }
}

/// A tiny "as of 9:42 PST · AeroDataBox" caption with a freshness dot. Tap for where every value comes from.
struct FreshnessBadge: View {
    var flight: Flight
    var fields: [TrackedField]
    var now: Date = .now
    @State private var showSources = false

    private var newest: (field: TrackedField, stamp: FieldStamp)? {
        let all: [(field: TrackedField, stamp: FieldStamp)] = fields.compactMap { f in
            guard let s = flight.stamp(f) else { return nil }
            return (field: f, stamp: s)
        }
        return all.max { $0.stamp.observedAt < $1.stamp.observedAt }
    }

    private var level: Freshness {
        guard let n = newest else { return .unknown }
        return flight.freshness(n.field, now: now)
    }

    private var caption: String {
        guard let n = newest else {
            return flight.source == .manual ? String(localized: "Entered by you") : String(localized: "Source not recorded")
        }
        return String(localized: "as of \(Fmt.timeWithZone(n.stamp.observedAt, tz: .current)) · \(Fmt.sourceName(n.stamp.source))", comment: "Freshness caption: time with zone, then data source name")
    }

    /// "Sources disagree" when this badge covers the arrival time or the position and ADS-B and the schedule differ.
    private var disagreement: SourceDisagreement? {
        guard fields.contains(.arrTime) || fields.contains(.position) else { return nil }
        return ADSBMilestones.disagreement(flight, now: now)
    }

    var body: some View {
        let note = disagreement
        let arrivalTZ = (flight.divertedTo ?? flight.arrival.airport).timeZone
        let spokenNote: String = note?.text(tz: arrivalTZ) ?? ""
        Button { showSources = true } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: level.symbol)
                        .font(.caption2)
                        .foregroundStyle(level.tint)
                        .accessibilityHidden(true)
                    Text(caption)
                        .font(.caption)
                        .foregroundStyle(Theme.muted)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "info.circle")
                        .font(.caption2)
                        .foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
                if let note {
                    SourceDisagreementNote(disagreement: note, tz: arrivalTZ)
                }
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Data \(caption). \(level.word).")
        .accessibilityValue(spokenNote)
        .accessibilityHint("Shows where each value comes from")
        .sheet(isPresented: $showSources) {
            ProvenanceSheet(flight: flight, now: now)
                .presentationDetents([.medium, .large])
        }
    }
}

/// "Where this comes from": every tracked field with its source, last confirmation and last change.
struct ProvenanceSheet: View {
    var flight: Flight
    var now: Date
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var trackStore = TrackStore.shared

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Each value shows which source reported it and when it was last confirmed. A value can be confirmed again without changing.")
                        .font(.footnote).foregroundStyle(Theme.muted)
                }
                Section {
                    ForEach(TrackedField.allCases, id: \.rawValue) { field in
                        row(field)
                    }
                } header: {
                    Text("Sources").accessibilityAddTraits(.isHeader)
                } footer: {
                    Text("Up to date: confirmed in the last 15 minutes. Getting old: under an hour. Position is judged on 2 and 5 minutes.")
                }
                if let net = positionNetwork {
                    Section {
                        Link(String(localized: "Positions from \(net.sourceLabel)", comment: "Credit link to the ADS-B network the position came from"), destination: net.homepage)
                    } footer: {
                        Text("Community ADS-B receivers, shared as open data for personal, non-commercial use.")
                    }
                }
                adsbSection
            }
            .navigationTitle("Where this comes from")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    /// The ADS-B network (other than OpenSky, credited in About) the last position came from, for its credit link.
    private var positionNetwork: ADSBNetwork? {
        guard let src = flight.stamp(.position)?.source ?? flight.position?.source else { return nil }
        return ADSBNetwork.allCases.first { $0.sourceLabel == src && $0 != .openSky }
    }

    /// What the recorded ADS-B track says on its own, next to what the airline reported.
    @ViewBuilder
    private var adsbSection: some View {
        let f = flight
        let obs = ADSBMilestones.observe(trackStore.track(f.id), flight: f)
        let est = ADSBMilestones.arrivalEstimate(f, now: now)
        if !obs.isEmpty || est != nil {
            Section {
                if let off = obs.takeoff {
                    ADSBMilestoneRow(title: String(localized: "Takeoff"), observed: off, airline: f.departure.runway,
                                     airlineIsADSB: FlightReconciler.runwayIsADSB(f.departure, observed: off),
                                     tz: f.departure.airport.timeZone)
                }
                if let down = obs.landing {
                    let place = [f.arrival.airport, f.divertedTo].compactMap { $0 }.first { $0.code == down.airportCode } ?? f.arrival.airport
                    ADSBMilestoneRow(title: String(localized: "Landing"), observed: down,
                                     airline: place.code == f.arrival.airport.code ? f.arrival.runway : nil,
                                     airlineIsADSB: FlightReconciler.runwayIsADSB(f.arrival, observed: down),
                                     tz: place.timeZone)
                }
                if est != nil {
                    ADSBArrivalSignal(flight: f, now: now)
                }
            } header: {
                Text("Seen by ADS-B receivers").accessibilityAddTraits(.isHeader)
            } footer: {
                Text("Takeoff is the first fix in the air after a takeoff roll of 60 kt or more. Landing is the first fix on the ground within 5 km of the airport. Each time is as exact as the gap between two fixes. The landing estimate is the distance left at the current ground speed, plus time to slow down for the approach.")
            }
        }
    }

    @ViewBuilder
    private func row(_ field: TrackedField) -> some View {
        let level = flight.freshness(field, now: now)
        let stamp = flight.stamp(field)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(field.provenanceTitle).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Label(level.word, systemImage: level.symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(level.tint)
                    .labelStyle(.titleAndIcon)
            }
            Text(currentValue(field)).font(.subheadline)
            if let s = stamp {
                Text("Source: \(Fmt.sourceName(s.source))").font(.caption).foregroundStyle(Theme.muted)
                Text("Last confirmed \(Fmt.timeWithZone(s.observedAt, tz: .current)) (\(Fmt.agoText(now.timeIntervalSince(s.observedAt))))")
                    .font(.caption).foregroundStyle(Theme.muted)
                if let c = s.changedAt {
                    Text("Last changed \(Fmt.timeWithZone(c, tz: .current)) (\(Fmt.agoText(now.timeIntervalSince(c))))")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
            } else {
                Text("No source has reported this yet.").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private func currentValue(_ field: TrackedField) -> String {
        let f = flight
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        switch field {
        case .depTime: return Fmt.timeWithZone(f.departure.best, tz: dTZ)
        case .arrTime: return Fmt.timeWithZone(f.arrival.best, tz: aTZ)
        case .depGate: return f.departure.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not published yet")
        case .arrGate: return f.arrival.gate.map { String(localized: "Gate \($0)") } ?? String(localized: "Gate not published yet")
        case .depTerminal: return f.departure.terminal.map { String(localized: "Terminal \($0)") } ?? String(localized: "Terminal not published yet")
        case .arrTerminal: return f.arrival.terminal.map { String(localized: "Terminal \($0)") } ?? String(localized: "Terminal not published yet")
        case .belt: return f.arrival.baggageBelt.map { String(localized: "Belt \($0)") } ?? String(localized: "Belt not assigned yet")
        case .status: return f.statusLine(now: now)
        case .position:
            guard let p = f.position else { return String(localized: "No live position. Any dot on the map is an estimate.") }
            return String(localized: "Last fix \(Fmt.agoText(now.timeIntervalSince(p.reportedAt)))", comment: "Argument is a relative time like 3 min ago")
        case .aircraft: return f.aircraft?.model ?? f.aircraft?.registration ?? String(localized: "Aircraft not assigned yet")
        }
    }
}

// MARK: - ADS-B observed values

extension SourceDisagreement {
    /// "Sources disagree: ADS-B points to landing at 10:52 PST, 14 min later than the schedule's 10:38 PST. The ADS-B
    /// estimate is newer."
    func text(tz: TimeZone) -> String {
        let a = Fmt.timeWithZone(adsbLanding, tz: tz), s = Fmt.timeWithZone(scheduleLanding, tz: tz)
        let gap = abs(minutes)
        let first = minutes > 0
            ? String(localized: "Sources disagree: ADS-B points to landing at \(a), \(gap) min later than the schedule's \(s).",
                     comment: "ADS-B landing time, minutes apart, schedule landing time")
            : String(localized: "Sources disagree: ADS-B points to landing at \(a), \(gap) min earlier than the schedule's \(s).",
                     comment: "ADS-B landing time, minutes apart, schedule landing time")
        let second = newer == .adsb ? String(localized: "The ADS-B estimate is newer.") : String(localized: "The schedule is newer.")
        return first + " " + second
    }
}

/// The "Sources disagree" note: a symbol and words, never colour alone.
struct SourceDisagreementNote: View {
    var disagreement: SourceDisagreement
    var tz: TimeZone

    var body: some View {
        Label {
            Text(disagreement.text(tz: tz))
                .font(.caption)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn)
        }
        .foregroundStyle(Color.primary)
    }
}

/// The independent ADS-B landing estimate, a second signal next to the airline's arrival time, with the
/// "Sources disagree" note when the two are more than 10 minutes apart.
struct ADSBArrivalSignal: View {
    var flight: Flight
    var now: Date

    var body: some View {
        if let est = ADSBMilestones.arrivalEstimate(flight, now: now) {
            let tz = (flight.divertedTo ?? flight.arrival.airport).timeZone
            let togo = Fmt.distance(est.remainingKm, miles: SharedStore.usesMiles)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Label("ADS-B landing estimate", systemImage: "dot.radiowaves.left.and.right")
                        .font(.subheadline)
                    Spacer(minLength: 8)
                    Text(Fmt.timeWithZone(est.landing, tz: tz))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                }
                Text("From \(Int(est.groundSpeedKt.rounded())) kt ground speed with \(togo) to go · \(Fmt.sourceName(est.source))",
                     comment: "Ground speed in knots, distance left, data source")
                    .font(.caption2)
                    .foregroundStyle(Theme.muted)
                if let d = ADSBMilestones.disagreement(flight, now: now) {
                    SourceDisagreementNote(disagreement: d, tz: tz)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A takeoff or landing time seen by ADS-B, with the airline's own time beside it when there is one.
struct ADSBMilestoneRow: View {
    var title: String
    var observed: ADSBMilestone
    /// The runway time the flight holds. When `airlineIsADSB`, it is the ADS-B time itself (filled because no source gave one).
    var airline: Date?
    var airlineIsADSB: Bool
    var tz: TimeZone

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Label(Provenance.adsbObserved, systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.sky)
                    .labelStyle(.titleAndIcon)
            }
            Text(Fmt.timeWithZone(observed.time, tz: tz)).font(.subheadline.monospacedDigit())
            if observed.bracket > 60 {
                Text("Within \(Int((observed.bracket / 60).rounded(.up))) min", comment: "How exact an ADS-B observed time is")
                    .font(.caption).foregroundStyle(Theme.muted)
            }
            if let r = airline, !airlineIsADSB {
                Text("Airline: \(Fmt.timeWithZone(r, tz: tz))", comment: "The airline's own takeoff or landing time")
                    .font(.caption).foregroundStyle(Theme.muted)
            } else {
                Text("The airline hasn't reported this time yet.").font(.caption).foregroundStyle(Theme.muted)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
