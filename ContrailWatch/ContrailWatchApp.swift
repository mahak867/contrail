import SwiftUI
import WatchConnectivity
import WidgetKit

@main
struct ContrailWatchApp: App {
    @StateObject private var store = WatchStore.shared

    var body: some Scene {
        WindowGroup {
            NavigationStack { WatchFlightList() }
                .environmentObject(store)
                .tint(Color(red: 0.95, green: 0.31, blue: 0.72))
        }
    }
}

/// Receives the phone's flight list over WatchConnectivity and keeps a copy for offline use.
final class WatchStore: NSObject, ObservableObject, WCSessionDelegate {
    static let shared = WatchStore()
    @Published var flights: [Flight] = []
    @Published var usesMiles = false

    /// Lives in the shared App Group container so the watch complications (ContrailWatchWidgets) can read it too.
    private var cacheURL: URL { SharedStore.flightsURL }
    private var legacyCacheURL: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("flights.json") }

    override init() {
        super.init()
        usesMiles = SharedStore.usesMiles
        // Prefer the shared container; fall back to the pre-App-Group copy in Documents and migrate it.
        if let d = try? Data(contentsOf: cacheURL), let f = try? SharedStore.decoder.decode([Flight].self, from: d) {
            flights = f
        } else if let d = try? Data(contentsOf: legacyCacheURL), let f = try? SharedStore.decoder.decode([Flight].self, from: d) {
            flights = f
            try? d.write(to: cacheURL, options: .atomic)
        }
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    private func apply(_ ctx: [String: Any]) {
        guard let data = ctx["flights"] as? Data, let f = try? SharedStore.decoder.decode([Flight].self, from: data) else { return }
        try? data.write(to: cacheURL, options: .atomic)
        let miles = ctx["miles"] as? Bool ?? false
        SharedStore.usesMiles = miles
        WidgetCenter.shared.reloadAllTimelines()
        DispatchQueue.main.async {
            self.flights = f
            self.usesMiles = miles
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        apply(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        apply(applicationContext)
    }
}

struct WatchFlightList: View {
    @EnvironmentObject var store: WatchStore

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let now = ctx.date
            let list = store.flights.filter { $0.arrival.best > now.addingTimeInterval(-6 * 3600) }.sorted { $0.departure.best < $1.departure.best }
            List {
                if list.isEmpty {
                    Label("Add flights in Contrail on your iPhone.", systemImage: "iphone").font(.footnote).foregroundStyle(.secondary)
                }
                ForEach(list) { f in
                    NavigationLink { WatchFlightDetail(flightID: f.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(f.number).font(.headline)
                                if f.isFriend { Image(systemName: "person.fill").font(.caption2).foregroundStyle(.cyan).accessibilityHidden(true) }
                            }
                            Text("\(f.departure.airport.code) → \(f.arrival.airport.code)").font(.subheadline)
                            Text(f.statusLine(now: now)).font(.caption2).foregroundStyle(.secondary).lineLimit(3)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(f.isFriend ? String(localized: "Friend's flight \(f.number), \(f.departure.airport.city) to \(f.arrival.airport.city)") : String(localized: "Flight \(f.number), \(f.departure.airport.city) to \(f.arrival.airport.city)"))
                        .accessibilityValue(f.statusLine(now: now))
                    }
                }
            }
        }
        .navigationTitle("Flights")
    }
}

struct WatchFlightDetail: View {
    @EnvironmentObject var store: WatchStore
    var flightID: UUID

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let now = ctx.date
            if let f = store.flights.first(where: { $0.id == flightID }) {
                let ph = FlightClock.phase(f, at: now)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(f.statusLine(now: now)).font(.footnote.weight(.semibold))
                        Gauge(value: FlightClock.gateProgress(f, at: now)) {
                            Text("Flight progress")
                        } currentValueLabel: { EmptyView() } minimumValueLabel: { Text(f.departure.airport.code) } maximumValueLabel: { Text(f.arrival.airport.code) }
                            .gaugeStyle(.accessoryLinear)
                            .accessibilityLabel("Flight progress from \(f.departure.airport.code) to \(f.arrival.airport.code)")
                            .accessibilityValue("\(Int((FlightClock.gateProgress(f, at: now) * 100).rounded())) percent")
                        row(f.departure.airport.code, f.departure)
                        if let g = f.departure.gate {
                            Text(f.departure.terminal.map { String(localized: "Gate \(g) · T\($0)") } ?? String(localized: "Gate \(g)")).font(.caption).foregroundStyle(.cyan)
                                .accessibilityLabel(f.departure.terminal.map { String(localized: "Gate \(g), terminal \($0)") } ?? String(localized: "Gate \(g)"))
                        }
                        row(f.arrival.airport.code, f.arrival)
                        if ph.hasDeparted && !ph.isFinished {
                            HStack { Text("Lands in"); Spacer(); Text(timerInterval: now...max(now, FlightClock.landing(f)), countsDown: true).monospacedDigit() }.font(.caption)
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(Text("Lands in ") + Text(timerInterval: now...max(now, FlightClock.landing(f)), countsDown: true))
                            let t = FlightClock.estimatedTelemetry(f, at: now)
                            Text("\(Fmt.number(t.altitudeFt)) ft · \(Fmt.number(t.speedKt)) kt").font(.caption2).foregroundStyle(.secondary)
                                .accessibilityLabel("Estimated altitude \(Fmt.number(t.altitudeFt)) feet, speed \(Fmt.number(t.speedKt)) knots")
                        }
                        if let b = f.arrival.baggageBelt { Text("Bags: belt \(b)").font(.caption).foregroundStyle(.cyan) }
                        if let s = f.seat { Text("Seat \(s)").font(.caption) }
                        Text(Fmt.distance(f.distanceKm, miles: store.usesMiles) + " · " + Fmt.duration(f.bestDuration)).font(.caption2).foregroundStyle(.secondary)
                    }
                }
                .navigationTitle(f.number)
            } else {
                Text("This flight is no longer on your list.")
            }
        }
    }

    func row(_ code: String, _ e: FlightEndpoint) -> some View {
        HStack {
            Text(code).font(.headline)
            Spacer()
            VStack(alignment: .trailing) {
                Text(Fmt.time(e.best, tz: e.airport.timeZone)).font(.headline.monospacedDigit())
                if e.delayMinutes >= 5 {
                    Label(Fmt.delay(e.delayMinutes), systemImage: "exclamationmark.triangle.fill").font(.caption2).foregroundStyle(.orange)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(code), \(e.airport.city)")
        .accessibilityValue("\(Fmt.time(e.best, tz: e.airport.timeZone)) local\(e.delayMinutes >= 5 ? ", \(Fmt.delay(e.delayMinutes))" : "")")
    }
}
