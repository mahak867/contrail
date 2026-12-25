import SwiftUI
import MapKit

/// Directions in Apple Maps and where the departure terminal is, kept pure so they can be unit tested.
enum AirportDirections {
    enum Mode: Hashable { case driving, transit }

    /// What Maps shows as the destination: "Terminal 5, Chicago O'Hare International Airport", or the airport's name.
    static func destinationName(_ a: AirportRef, terminal: String?) -> String {
        let name = a.name.isEmpty ? a.code : a.name
        guard let t = CalendarEvents.terminalLabel(terminal) else { return name }
        return "\(t), \(name)"
    }

    /// The short target on the card: "Terminal 5" when known, else the airport code.
    static func shortTarget(_ a: AirportRef, terminal: String?) -> String {
        CalendarEvents.terminalLabel(terminal) ?? a.code
    }

    static func launchOptions(_ mode: Mode) -> [String: String] {
        [MKLaunchOptionsDirectionsModeKey: mode == .transit ? MKLaunchOptionsDirectionsModeTransit : MKLaunchOptionsDirectionsModeDriving]
    }

    /// The way you said you travel (Settings › When to leave) comes first.
    static func modes(preferTransit: Bool) -> [Mode] { preferTransit ? [.transit, .driving] : [.driving, .transit] }

    /// The middle of the gates OpenStreetMap puts in the flight's terminal, a stand-in for the terminal building.
    /// Nil when the terminal isn't known or no gate there carries a terminal tag.
    static func terminalCoordinate(terminal: String?, gates: [GateRecord]) -> Coord? {
        guard let terminal, !terminal.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        let hits = gates.filter { TerminalName.same($0.terminal, terminal) }
        guard !hits.isEmpty else { return nil }
        let n = Double(hits.count)
        return Coord(lat: hits.reduce(0) { $0 + $1.lat } / n, lon: hits.reduce(0) { $0 + $1.lon } / n)
    }

    /// Where to look for a street-level scene: the terminal first, then the airport itself.
    static func lookAroundPoints(terminal: Coord?, airport: AirportRef) -> [Coord] {
        var out: [Coord] = []
        if let terminal { out.append(terminal) }
        if airport.lat != 0 || airport.lon != 0 { out.append(airport.coordinate) }
        return out
    }
}

/// Inside the When to leave card: a Look Around preview at the departure terminal (only when Apple has imagery there;
/// otherwise nothing is drawn) and one-tap directions in Apple Maps by car or public transport.
struct LeaveExtras: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var flight: Flight
    @State private var scene: MKLookAroundScene?
    @State private var terminalPoint: Coord?

    var body: some View {
        let dep = flight.departure
        let target = AirportDirections.shortTarget(dep.airport, terminal: dep.terminal)
        VStack(alignment: .leading, spacing: 10) {
            if let scene {
                LookAroundPreview(initialScene: scene)
                    .frame(height: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .accessibilityLabel(Text("Look Around near \(target)"))
                    .transition(.opacity)
            }
            Text("Directions to \(target)").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
            HStack {
                ForEach(AirportDirections.modes(preferTransit: model.settings.leaveByTransit), id: \.self) { mode in
                    Button { open(mode) } label: {
                        if mode == .transit {
                            Label("Transit", systemImage: "tram.fill")
                        } else {
                            Label("Drive", systemImage: "car.fill")
                        }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .task(id: flight.id.uuidString + (dep.terminal ?? "")) { await load() }
    }

    private func open(_ mode: AirportDirections.Mode) {
        let a = flight.departure.airport
        let c = terminalPoint ?? a.coordinate
        let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)))
        item.name = AirportDirections.destinationName(a, terminal: flight.departure.terminal)
        item.openInMaps(launchOptions: AirportDirections.launchOptions(mode))
    }

    private func load() async {
        let a = flight.departure.airport
        seedScreenshotPlan()
        var terminal: Coord?
        if flight.departure.terminal != nil, a.lat != 0 || a.lon != 0 {
            let gates = await GateLocator.shared.knownGates(airportCode: a.code, near: a.coordinate)
            terminal = AirportDirections.terminalCoordinate(terminal: flight.departure.terminal, gates: gates)
        }
        terminalPoint = terminal
        for p in AirportDirections.lookAroundPoints(terminal: terminal, airport: a) {
            let request = MKLookAroundSceneRequest(coordinate: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lon))
            if let found = try? await request.scene {
                withAnimation(Theme.Motion.resolve(Theme.Motion.smooth, reduceMotion: reduceMotion)) { scene = found }
                return
            }
        }
    }

    /// Screenshot runs have no location, so show a worked-out leave time for the card's picture.
    private func seedScreenshotPlan() {
        guard ScreenshotScenario.isActive, model.leavePlans[flight.id] == nil else { return }
        let buffer = FlightClock.isInternational(flight) ? model.settings.bufferInternational : model.settings.bufferDomestic
        let drive = 38
        let leave = flight.departure.best.addingTimeInterval(-Double(buffer + drive) * 60)
        model.leavePlans[flight.id] = LeavePlan(leaveAt: leave, driveMinutes: drive, bufferMinutes: buffer, computedAt: .now)
    }
}
