import SwiftUI
import MapKit

/// Airport intelligence: your airports' status, US air traffic programs, weather and flight boards.
struct AirportsView: View {
    @EnvironmentObject var model: AppModel
    @State private var query = ""
    @State private var mapSelection: AirportRef?

    /// Green when normal, amber for delays or weather, red for ground stops or severe disruption; grey when there's no data yet.
    func statusColor(_ a: AirportRef) -> Color {
        let programs = model.faaPrograms.filter { !a.iata.isEmpty && $0.airport == a.iata }
        let stats = model.airportStats[a.code], w = model.weather[a.code]
        if programs.contains(where: { $0.kind == "Ground stop" || $0.kind == "Airport closure" }) { return Theme.bad }
        let index = [stats?.departureIndex, stats?.arrivalIndex].compactMap { $0 }.max() ?? 0
        let median = stats?.departureMedianMin ?? 0
        if index >= 3 || median >= 45 || (w?.severity ?? 0) >= 0.5 { return Theme.bad }
        if !programs.isEmpty || index >= 1.5 || median >= 15 || !(w?.concerns.isEmpty ?? true) { return Theme.warn }
        if stats == nil && w == nil && programs.isEmpty { return Theme.muted }
        return Theme.ok
    }

    @ViewBuilder
    var statusMap: some View {
        let pins = tracked.filter { $0.lat != 0 || $0.lon != 0 }
        if !pins.isEmpty {
            Section {
                Map(initialPosition: .automatic) {
                    ForEach(pins) { a in
                        Annotation(a.code, coordinate: a.coordinate.cl) {
                            Button { mapSelection = a } label: {
                                Circle().fill(statusColor(a)).frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                    .shadow(color: .black.opacity(0.3), radius: 2)
                                    .padding(6)
                            }
                            .accessibilityLabel("\(a.code), \(a.city)")
                        }
                    }
                }
                .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
                .frame(height: 220)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
                .listRowBackground(Color.clear)
            } header: { Text("Status map") } footer: {
                HStack(spacing: 12) {
                    Label("Normal", systemImage: "circle.fill").foregroundStyle(Theme.ok)
                    Label("Delays", systemImage: "circle.fill").foregroundStyle(Theme.warn)
                    Label("Disrupted", systemImage: "circle.fill").foregroundStyle(Theme.bad)
                }
                .font(.caption2)
            }
        }
    }

    var tracked: [AirportRef] {
        var seen = Set<String>(), out: [AirportRef] = []
        let codes = model.settings.favoriteAirports + model.active().flatMap { [$0.departure.airport.code, $0.arrival.airport.code] }
        for c in codes where !seen.contains(c) {
            seen.insert(c)
            if let a = AirportDatabase.shared.airport(c) { out.append(a) }
        }
        return out
    }

    var body: some View {
        List {
            if !query.isEmpty {
                Section("Results") {
                    ForEach(AirportDatabase.shared.search(query)) { a in
                        NavigationLink { AirportDetailView(airport: a) } label: { AirportRow(airport: a) }
                    }
                }
            } else {
                statusMap
                Section {
                    if tracked.isEmpty {
                        Text("Your flights' airports and the ones you star appear here.").font(.footnote).foregroundStyle(Theme.muted)
                    }
                    ForEach(tracked) { a in
                        NavigationLink { AirportDetailView(airport: a) } label: { AirportRow(airport: a) }
                    }
                } header: { Text("Your airports") }
                Section {
                    if model.faaPrograms.isEmpty {
                        Label("No ground stops or delay programs right now", systemImage: "checkmark.circle").foregroundStyle(Theme.ok).font(.subheadline)
                    }
                    ForEach(model.faaPrograms) { p in
                        NavigationLink {
                            if let a = AirportDatabase.shared.airport(p.airport) { AirportDetailView(airport: a) } else { Text(p.plain).padding() }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(p.airport) · \(p.kind)").font(.subheadline.weight(.semibold)).foregroundStyle(p.kind == "Ground stop" || p.kind == "Airport closure" ? Theme.bad : Theme.warn)
                                if let r = p.reason { Text(r.capitalized).font(.caption).foregroundStyle(Theme.muted) }
                                if let d = p.detail { Text(d).font(.caption).foregroundStyle(Theme.muted) }
                            }
                        }
                    }
                } header: { Text("US air traffic control (FAA)") } footer: { Text("Live from the FAA National Airspace System status feed.") }
            }
        }
        .navigationTitle("Airports")
        .searchable(text: $query, prompt: "Search any airport")
        .navigationDestination(item: $mapSelection) { AirportDetailView(airport: $0) }
        .refreshable { await model.refreshAll(force: true) }
    }
}

struct AirportRow: View {
    @EnvironmentObject var model: AppModel
    var airport: AirportRef

    var body: some View {
        let a = airport
        let programs = model.faaPrograms.filter { $0.airport == a.iata }
        let w = model.weather[a.code]
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(a.code)  \(a.city)").font(.headline)
                Text(a.name).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.time(.now, tz: a.timeZone)).font(.subheadline.monospacedDigit())
                if !programs.isEmpty {
                    Text(programs[0].kind).font(.caption.weight(.semibold)).foregroundStyle(Theme.bad)
                } else if let w, !w.concerns.isEmpty {
                    Text(w.concerns[0]).font(.caption.weight(.semibold)).foregroundStyle(Theme.warn)
                } else if let s = model.airportStats[a.code]?.departureMedianMin {
                    Text(s >= 15 ? "Delays ~\(s) min" : "Normal").font(.caption).foregroundStyle(s >= 15 ? Theme.warn : Theme.ok)
                }
            }
        }
    }
}

struct AirportDetailView: View {
    @EnvironmentObject var model: AppModel
    var airport: AirportRef
    @State private var board: AirportBoard?
    @State private var showArrivals = false
    @State private var boardError: String?
    @State private var loadingBoard = false

    var isFavorite: Bool { model.settings.favoriteAirports.contains(airport.code) }

    var body: some View {
        let a = airport
        ScrollView {
            VStack(spacing: 14) {
                Map(initialPosition: .region(MKCoordinateRegion(center: a.coordinate.cl, latitudinalMeters: 9000, longitudinalMeters: 9000))) {
                    Marker(a.code, systemImage: "airplane", coordinate: a.coordinate.cl).tint(Theme.route)
                }
                .mapStyle(.hybrid)
                .frame(height: 200)
                .clipShape(RoundedRectangle(cornerRadius: 18))

                Card(title: "Status", systemImage: "gauge.with.dots.needle.33percent") {
                    let programs = model.faaPrograms.filter { $0.airport == a.iata }
                    if programs.isEmpty, model.weather[a.code]?.concerns.isEmpty ?? true, (model.airportStats[a.code]?.departureMedianMin ?? 0) < 15 {
                        Label("Running normally", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.headline)
                    }
                    ForEach(programs) { p in Label(p.plain, systemImage: "exclamationmark.octagon.fill").foregroundStyle(Theme.bad).font(.subheadline) }
                    if let s = model.airportStats[a.code] {
                        HStack {
                            KeyValue(key: "Departures, median delay", value: s.departureMedianMin.map { "\($0) min" } ?? "—", mono: true)
                            KeyValue(key: "Arrivals, median delay", value: s.arrivalMedianMin.map { "\($0) min" } ?? "—", mono: true)
                        }
                        if let i = s.departureIndex {
                            DelayIndexBar(value: i)
                        }
                        if let c = s.cancelledDepartures, c > 0 { Text("\(c) departures cancelled today").font(.footnote).foregroundStyle(Theme.warn) }
                    }
                    HStack {
                        KeyValue(key: "Local time", value: "\(Fmt.time(.now, tz: a.timeZone)) \(Fmt.tzAbbrev(.now, tz: a.timeZone))", mono: true)
                        KeyValue(key: "Daylight", value: SunMath.isDaylight(at: a.coordinate, date: .now) ? "Day" : "Night")
                    }
                }

                Card(title: "Weather (METAR / TAF)", systemImage: "cloud.sun.rain") {
                    if let w = model.weather[a.code] {
                        HStack {
                            KeyValue(key: "Flight category", value: w.category ?? "—")
                            KeyValue(key: "Temperature", value: w.tempC.map { "\(Int($0))°C" } ?? "—", mono: true)
                        }
                        HStack {
                            KeyValue(key: "Wind", value: w.windKt.map { "\(w.windDir.map { "\(Int($0))° " } ?? "")\(Int($0)) kt\(w.gustKt.map { " gusting \(Int($0))" } ?? "")" } ?? "—", mono: true)
                            KeyValue(key: "Visibility", value: w.visibilitySM.map { "\(Fmt.number($0, digits: 0)) mi" } ?? "—", mono: true)
                        }
                        if !w.concerns.isEmpty { Label(w.concerns.joined(separator: " · "), systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Theme.warn) }
                        Text(w.raw).font(.caption.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled)
                        if let taf = w.taf { Text(taf).font(.caption2.monospaced()).foregroundStyle(Theme.muted).textSelection(.enabled) }
                    } else {
                        Text(a.icao.isEmpty ? "No weather station code for this airport." : "Loading weather…").font(.footnote).foregroundStyle(Theme.muted)
                    }
                }

                Card(title: "Flight board", systemImage: "list.bullet.rectangle") {
                    Picker("", selection: $showArrivals) { Text("Departures").tag(false); Text("Arrivals").tag(true) }.pickerStyle(.segmented)
                        .sensoryFeedback(.selection, trigger: showArrivals)
                    if let board {
                        let rows = showArrivals ? board.arrivals : board.departures
                        if rows.isEmpty { Text("Nothing in the next few hours.").font(.footnote).foregroundStyle(Theme.muted) }
                        ForEach(rows.sorted { $0.scheduled < $1.scheduled }) { r in
                            HStack {
                                Text(Fmt.time(r.best, tz: a.timeZone)).font(.subheadline.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(r.revised.map { $0.timeIntervalSince(r.scheduled) >= 900 } == true ? Theme.warn : .primary)
                                    .frame(width: 64, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(r.other.city.isEmpty ? r.other.code : r.other.city) (\(r.other.code))").font(.subheadline)
                                    Text("\(r.number) · \(r.airline)").font(.caption).foregroundStyle(Theme.muted)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(r.status).font(.caption.weight(.semibold))
                                    if let g = r.gate { Text("Gate \(g)").font(.caption).foregroundStyle(Theme.muted) }
                                }
                            }
                        }
                    } else if let boardError {
                        Text(boardError).font(.footnote).foregroundStyle(Theme.warn)
                    } else {
                        Button {
                            loadingBoard = true
                            Task {
                                do { board = try await model.provider.board(a, from: .now.addingTimeInterval(-1800), hours: 6) }
                                catch { boardError = error.localizedDescription }
                                loadingBoard = false
                            }
                        } label: { if loadingBoard { ProgressView() } else { Label("Load the next 6 hours", systemImage: "arrow.down.circle") } }
                        .buttonStyle(.bordered)
                    }
                }

                Button {
                    let item = MKMapItem(placemark: MKPlacemark(coordinate: a.coordinate.cl))
                    item.name = a.name
                    item.openInMaps()
                } label: { Label("Open in Maps (terminal maps and directions)", systemImage: "map").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
            }
            .padding(16)
        }
        .background(Theme.ground)
        .navigationTitle("\(a.code) · \(a.city)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button {
                if isFavorite { model.settings.favoriteAirports.removeAll { $0 == a.code } } else { model.settings.favoriteAirports.append(a.code) }
            } label: { Image(systemName: isFavorite ? "star.fill" : "star") }
            .accessibilityLabel(isFavorite ? "Remove from your airports" : "Add to your airports")
        }
        .task { await model.loadConditions(a) }
    }
}

struct DelayIndexBar: View {
    var value: Double   // 0…5

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Disruption index").font(.caption).foregroundStyle(Theme.muted)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    LinearGradient(colors: [Theme.ok, Theme.warn, Theme.bad], startPoint: .leading, endPoint: .trailing).clipShape(Capsule()).opacity(0.35)
                    Circle().fill(Theme.route).frame(width: 14, height: 14).offset(x: max(0, min(g.size.width - 14, g.size.width * value / 5 - 7)))
                }
            }.frame(height: 14)
            HStack { Text("Normal"); Spacer(); Text("Severe") }.font(.caption2).foregroundStyle(Theme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disruption index \(Fmt.number(value, digits: 1)) out of 5")
    }
}
