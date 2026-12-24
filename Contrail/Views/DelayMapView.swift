import SwiftUI
import MapKit

extension DelayLevel {
    var color: Color {
        switch self {
        case .unknown: Theme.muted
        case .normal: Theme.ok
        case .minor, .moderate: Theme.warn
        case .severe, .closed: Theme.bad
        }
    }
    /// Each level has its own glyph, so colour is never the only cue (minor and moderate share a colour).
    var glyph: String {
        switch self {
        case .unknown: "questionmark"
        case .normal: "checkmark"
        case .minor: "exclamationmark"
        case .moderate: "exclamationmark.2"
        case .severe: "exclamationmark.3"
        case .closed: "xmark"
        }
    }
}

/// A map pin: circle for delays, square for closed, hollow dashed circle for unknown.
struct DelayPin: View {
    var level: DelayLevel
    var size: CGFloat

    var body: some View {
        let shape = level == .closed ? AnyShape(RoundedRectangle(cornerRadius: 5, style: .continuous)) : AnyShape(Circle())
        ZStack {
            if level == .unknown {
                shape.fill(Theme.card.opacity(0.6))
                shape.stroke(Theme.muted, style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
            } else {
                shape.fill(level == .closed ? Color.primary : level.color)
                shape.stroke(level == .closed ? Theme.bad : Color(.systemBackground), lineWidth: level == .closed ? 3 : 2)
            }
            Image(systemName: level.glyph)
                .font(.system(size: size * 0.45, weight: .heavy))
                .foregroundStyle(level == .unknown ? Theme.muted : Color(.systemBackground))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
    }
}

/// The Airports tab's "Delay map": official programs, provider statistics and your own flights, with the source and age on every airport.
struct DelayMapView: View {
    @EnvironmentObject var model: AppModel
    var airports: [AirportRef]
    var onOpen: (AirportRef) -> Void

    private let store = AirportDelayStore.shared
    @State private var selected: AirportRef?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Rough hub list: bigger pins for the busiest airports. A size hint only, never a status.
    private static let hubs: Set<String> = ["ATL", "DFW", "DEN", "ORD", "LAX", "JFK", "LAS", "MCO", "MIA", "CLT", "SEA", "PHX", "EWR", "SFO", "IAH", "BOS", "FLL", "MSP", "LGA", "DTW", "PHL", "SLC", "DCA", "SAN", "BWI", "TPA", "HNL", "IAD", "MDW", "DAL", "PDX", "AUS", "LHR", "CDG", "AMS", "FRA", "IST", "DXB", "HND", "SIN", "HKG", "ICN", "PEK", "PVG", "DEL", "BOM", "SYD", "YYZ"]

    private struct Entry: Identifiable {
        var airport: AirportRef
        var status: AirportDelayStatus
        var id: String { airport.id }
    }

    private var entries: [Entry] {
        var seen = Set<String>(), out: [Entry] = []
        let extra = store.delayed.compactMap { AirportDatabase.shared.airport($0.code) }
        for a in airports + extra where !seen.contains(a.code) && (a.lat != 0 || a.lon != 0) {
            seen.insert(a.code)
            out.append(Entry(airport: a, status: store.status(for: a.code)))
        }
        return out
    }

    private func age(_ s: AirportDelayStatus) -> String {
        s.level == .unknown ? String(localized: "No live data") : Fmt.agoText(Date.now.timeIntervalSince(s.observedAt))
    }

    private func spoken(_ a: AirportRef, _ s: AirportDelayStatus) -> String {
        var t = "\(a.code), \(a.city): \(s.level.label)"
        if let m = s.avgDelayMinutes { t += ", " + String(localized: "about \(m) minutes") }
        if let r = s.reason { t += ", \(r)" }
        if s.level != .unknown { t += ", " + String(localized: "\(s.source), \(age(s))", comment: "VoiceOver: data source and age") }
        return t
    }

    var body: some View {
        let items = entries
        let delayed = items.filter { $0.status.level >= .minor }
        let unknownCount = items.filter { $0.status.level == .unknown }.count
        ScrollView {
            VStack(spacing: 12) {
                header
                Map(initialPosition: .automatic) {
                    ForEach(items) { item in
                        Annotation(item.airport.code, coordinate: item.airport.coordinate.cl) {
                            Button { selected = item.airport } label: {
                                DelayPin(level: item.status.level, size: Self.hubs.contains(item.airport.code) ? 32 : 26)
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(spoken(item.airport, item.status))
                            .accessibilityHint("Shows details")
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: typeSize.isAccessibilitySize ? 380 : 340)
                .overlay(alignment: .bottom) { legend.padding(8) }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "Airport delay map, \(delayed.count) airports with delays"))

                VStack(alignment: .leading, spacing: 8) {
                    Text(delayed.isEmpty ? String(localized: "No delays at the airports shown") : String(localized: "\(delayed.count) airports with delays"))
                        .font(.headline).accessibilityAddTraits(.isHeader)
                    ForEach(delayed.sorted { $0.status.level > $1.status.level }) { item in
                        Button { selected = item.airport } label: {
                            HStack(spacing: 10) {
                                DelayPin(level: item.status.level, size: 24)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(item.airport.code)  \(item.airport.city)").font(.subheadline.weight(.semibold))
                                    Text([item.status.level.label, item.status.reason].compactMap { $0 }.joined(separator: " · "))
                                        .font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spoken(item.airport, item.status))
                    }
                    if unknownCount > 0 {
                        Text("\(unknownCount) airports have no live data and are shown as unknown, not as normal.")
                            .font(.footnote).foregroundStyle(Theme.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .animation(reduceMotion ? nil : .snappy, value: delayed.count)
            }
            .padding(16)
        }
        .background(Theme.ground)
        .refreshable { await reload(force: true) }
        .task { await reload(force: false) }
        .sheet(item: $selected) { a in
            DelayCallout(airport: a, status: store.status(for: a.code), age: age(store.status(for: a.code))) {
                selected = nil
                onOpen(a)
            }
            .presentationDetents([.medium, .large])
        }
    }

    private func reload(force: Bool) async {
        await store.refresh(airports: airports, model: model, force: force)
        if force { AccessibilityNotification.Announcement(String(localized: "Delay map updated")).post() }
    }

    private var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.lastRefresh.map { String(localized: "Updated \(Fmt.time($0, tz: .current))") } ?? String(localized: "Not updated yet"))
                    .font(.footnote).foregroundStyle(Theme.muted)
                if !store.faaReachable && model.settings.useFAA {
                    Label("Couldn't reach FAA", systemImage: "wifi.exclamationmark").font(.caption).foregroundStyle(Theme.warn)
                }
            }
            Spacer(minLength: 0)
            Button { Task { await reload(force: true) } } label: {
                if store.isRefreshing { ProgressView() } else { Image(systemName: "arrow.clockwise") }
            }
            .frame(minWidth: 44, minHeight: 44)
            .disabled(store.isRefreshing)
            .accessibilityLabel("Refresh delays")
        }
    }

    private var legend: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 10))
        return ScrollView(.horizontal, showsIndicators: false) {
            layout {
                ForEach(DelayLevel.allCases.sorted { $0.rawValue > $1.rawValue }, id: \.self) { l in
                    HStack(spacing: 4) {
                        DelayPin(level: l, size: 16)
                        Text(l.label).font(.caption2).fixedSize()
                    }
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .contrailGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Legend: closed, severe, moderate, minor, normal, no data. Closed is a square, no data is a dashed outline, and each level has its own symbol.")
    }
}

/// Compact detail for one airport: level, reason, average delay, source and age.
struct DelayCallout: View {
    var airport: AirportRef
    var status: AirportDelayStatus
    var age: String
    var open: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                DelayPin(level: status.level, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(airport.code)  \(airport.city)").font(.title3.weight(.semibold))
                    Text(airport.name).font(.footnote).foregroundStyle(Theme.muted)
                }
            }
            .accessibilityElement(children: .combine)

            Label(status.level.label, systemImage: status.level.glyph).font(.headline).foregroundStyle(status.level.color)
            if status.level == .unknown {
                Text("No source has reported on this airport yet. That is not the same as running normally.").font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                if let m = status.avgDelayMinutes { KeyValue(key: String(localized: "Average delay"), value: String(localized: "\(m) min"), mono: true) }
                if let r = status.reason { Text(r).font(.subheadline) }
                Text("\(status.source) · \(age)").font(.footnote).foregroundStyle(Theme.muted)
                if status.source == DelayLogic.adbSource { AeroDataBoxCredit() }
            }
            Button(action: open) { Label("Open airport details", systemImage: "airplane.circle").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
            Spacer(minLength: 0)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.ground)
    }
}
