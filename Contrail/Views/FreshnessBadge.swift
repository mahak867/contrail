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

    var body: some View {
        Button { showSources = true } label: {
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
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Data \(caption). \(level.word).")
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
            }
            .navigationTitle("Where this comes from")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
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
