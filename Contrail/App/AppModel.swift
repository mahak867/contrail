import Foundation
import SwiftUI

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var flights: [Flight] = []
    @Published var settings: AppSettings { didSet { if settings != oldValue { settings.save(); objectWillChange.send() } } }
    @Published var isRefreshing = false
    @Published var lastError: String?
    @Published var selectedFlightID: UUID?
    @Published var pendingFriendImport: Flight?

    // Caches for airport conditions.
    @Published var weather: [String: AirportWeather] = [:]
    @Published var airportStats: [String: AirportDelayStats] = [:]
    @Published var faaPrograms: [FAAProgram] = []
    @Published var leavePlans: [UUID: LeavePlan] = [:]
    @Published var histories: [UUID: [Flight]] = [:]
    private var faaFetchedAt: Date?
    private var weatherFetchedAt: [String: Date] = [:]
    private var statsFetchedAt: [String: Date] = [:]

    var apiKey: String? {
        get { Keychain.get("aerodatabox.key") }
        set { Keychain.set(newValue, for: "aerodatabox.key"); objectWillChange.send() }
    }

    var provider: FlightDataProvider {
        if !settings.useDemoData, let k = apiKey, !k.isEmpty { return AeroDataBoxProvider(apiKey: k) }
        return DemoProvider()
    }

    private init() {
        settings = AppSettings.load()
        flights = SharedStore.loadFlights()
        if flights.isEmpty && !SharedStore.defaults.bool(forKey: "seeded") {
            flights = DemoProvider.sampleFlights()
            SharedStore.defaults.set(true, forKey: "seeded")
            persist()
        }
    }

    // MARK: Collections

    var myFlights: [Flight] { flights.filter { !$0.isFriend } }
    var friendFlights: [Flight] { flights.filter(\.isFriend) }

    func active(now: Date = .now) -> [Flight] {
        myFlights.filter { $0.arrival.best > now.addingTimeInterval(-3 * 3600) }.sorted { $0.departure.best < $1.departure.best }
    }

    func past(now: Date = .now) -> [Flight] {
        myFlights.filter { $0.arrival.best <= now.addingTimeInterval(-3 * 3600) }.sorted { $0.departure.best > $1.departure.best }
    }

    func flight(_ id: UUID) -> Flight? { flights.first { $0.id == id } }

    var connections: [ConnectionPlan] { ConnectionAnalyzer.plans(for: active(), citizenship: settings.citizenship) }

    func connection(after f: Flight) -> ConnectionPlan? { connections.first { $0.first.id == f.id } }
    func connection(before f: Flight) -> ConnectionPlan? { connections.first { $0.next.id == f.id } }

    // MARK: Mutations

    func add(_ f: Flight) {
        var f = f
        if f.events.isEmpty { f.events.append(FlightEvent(date: .now, kind: .added, message: f.isFriend ? "Shared by \(f.friendName ?? "a friend")" : "Added to your flights")) }
        if let i = flights.firstIndex(where: { FlightNumber.compact($0.number) == FlightNumber.compact(f.number) && Calendar.current.isDate($0.departure.scheduled, inSameDayAs: f.departure.scheduled) && $0.isFriend == f.isFriend }) {
            f.id = flights[i].id
            flights[i] = merge(old: flights[i], new: f)
        } else {
            flights.append(f)
        }
        persist()
        Task { await refresh(id: f.id, force: true) }
    }

    func update(_ f: Flight) {
        guard let i = flights.firstIndex(where: { $0.id == f.id }) else { return }
        flights[i] = f
        persist()
    }

    func delete(_ f: Flight) {
        flights.removeAll { $0.id == f.id }
        Notifier.cancelAll(for: f)
        Task { await LiveActivities.stop(f) }
        persist()
    }

    func persist() {
        SharedStore.saveFlights(flights)
        Widgets.reload()
        Spotlight.index(flights)
        WatchBridge.shared.send(flights)
    }

    func resetToSamples() {
        flights = DemoProvider.sampleFlights()
        persist()
    }

    // MARK: Refresh

    /// Refresh everything that's live or coming up. Past flights are left alone.
    func refreshAll(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastError = nil
        let now = Date()
        let due = flights.filter { f in
            let start = f.departure.best.addingTimeInterval(-3 * 24 * 3600), end = f.arrival.best.addingTimeInterval(2 * 3600)
            guard now >= start && now <= end else { return false }
            guard !force, let u = f.lastUpdated else { return true }
            // Poll faster near and during the flight.
            let near = abs(f.departure.best.timeIntervalSince(now)) < 3 * 3600 || FlightClock.phase(f, at: now) == .enRoute
            return now.timeIntervalSince(u) > (near ? 120 : 15 * 60)
        }
        if settings.useFAA, faaFetchedAt.map({ now.timeIntervalSince($0) > 600 }) ?? true {
            faaPrograms = await FAAStatus.current()
            faaFetchedAt = now
        }
        for f in due { await refresh(id: f.id, force: true) }
        if settings.alertAirportDisruptions {
            for code in settings.favoriteAirports.prefix(8) {
                if let a = AirportDatabase.shared.airport(code) { await loadConditions(a) }
            }
            checkAirportDisruptions()
        }
        await LiveActivities.autoManage(flights, enabled: settings.autoLiveActivities)
        persist()
    }

    func refresh(id: UUID, force: Bool = false) async {
        guard let old = flight(id) else { return }
        var f = old
        let p = provider
        do {
            if old.source == .live || old.source == .demo || p.isDemo == false {
                let fresh = try await p.refresh(old)
                f = merge(old: old, new: fresh)
            }
        } catch NetError.notFound {
            // Keep what we have; manual and imported flights often aren't in the data source.
        } catch {
            lastError = error.localizedDescription
        }

        let hoursToDep = f.departure.best.timeIntervalSinceNow / 3600

        // Aircraft details (age, first flight) once per registration.
        if let reg = f.aircraft?.registration, f.aircraft?.ageYears == nil, !p.isDemo,
           let info = try? await p.aircraft(registration: reg) {
            f.aircraft = mergeAircraft(f.aircraft, info)
        }
        // Where's my plane: 25 hours before departure until we leave.
        if hoursToDep < 25 && !FlightClock.phase(f).hasDeparted {
            if let inb = try? await p.inbound(for: f) {
                var inb = inb
                if inb.position == nil, settings.useOpenSky, let hex = f.aircraft?.icao24 { inb.position = await OpenSky.position(icao24: hex) }
                f.inbound = inb
            }
        }
        // Live position from ADS-B while airborne.
        if settings.useOpenSky, FlightClock.phase(f) == .enRoute || FlightClock.phase(f) == .taxiOut, let hex = f.aircraft?.icao24,
           let pos = await OpenSky.position(icao24: hex) {
            f.position = pos
        }
        // Airport conditions for the next 24 hours.
        if hoursToDep < 24 && !FlightClock.phase(f).isFinished {
            await loadConditions(f.departure.airport)
            await loadConditions(f.arrival.airport)
        }
        // Forecast.
        if !FlightClock.phase(f).hasDeparted && f.phase != .cancelled {
            let inputs = DelayPredictor.Inputs(inbound: f.inbound, departureStats: airportStats[f.departure.airport.code],
                                               arrivalStats: airportStats[f.arrival.airport.code], faa: faaPrograms,
                                               departureWeather: weather[f.departure.airport.code], arrivalWeather: weather[f.arrival.airport.code],
                                               history: histories[f.id] ?? [])
            f.forecast = DelayPredictor.forecast(f, inputs)
        }

        let events = diff(old: old, new: f)
        f.events.append(contentsOf: events)
        if let i = flights.firstIndex(where: { $0.id == id }) { flights[i] = f }
        notify(events, for: f, previous: old)
        Notifier.scheduleReminders(for: f, settings: settings, leaveAt: leavePlans[f.id]?.leaveAt, plan: leavePlans[f.id])
        await LiveActivities.update(f)
        persist()
    }

    func loadConditions(_ a: AirportRef) async {
        let now = Date()
        if settings.useWeather, weatherFetchedAt[a.code].map({ now.timeIntervalSince($0) > 900 }) ?? true {
            if let w = await AviationWeather.weather(for: a) { weather[a.code] = w }
            weatherFetchedAt[a.code] = now
        }
        if statsFetchedAt[a.code].map({ now.timeIntervalSince($0) > 900 }) ?? true {
            if let s = try? await provider.airportDelays(a) { airportStats[a.code] = s }
            statsFetchedAt[a.code] = now
        }
    }

    func loadHistory(for f: Flight, days: Int = 7) async {
        histories[f.id] = await provider.history(of: f, days: days)
        await refresh(id: f.id)
    }

    func planLeave(for f: Flight) async {
        if let plan = await WhenToLeave.plan(for: f, settings: settings) {
            leavePlans[f.id] = plan
            Notifier.scheduleReminders(for: f, settings: settings, leaveAt: plan.leaveAt, plan: plan)
        }
    }

    // MARK: Merging and change detection

    func merge(old: Flight, new: Flight) -> Flight {
        var m = new
        m.id = old.id
        m.seat = old.seat ?? new.seat
        m.cabin = old.cabin ?? new.cabin
        m.bookingCode = old.bookingCode ?? new.bookingCode
        m.notes = old.notes ?? new.notes
        m.travelReason = old.travelReason ?? new.travelReason
        m.friendName = old.friendName
        m.events = old.events
        m.forecast = old.forecast
        m.inbound = new.inbound ?? old.inbound
        if m.position == nil { m.position = old.position }
        m.aircraft = mergeAircraft(old.aircraft?.registration == new.aircraft?.registration ? old.aircraft : nil, new.aircraft) ?? old.aircraft
        // Data sources sometimes drop a gate or belt they reported earlier; keep the last known value.
        m.departure.gate = new.departure.gate ?? old.departure.gate
        m.departure.terminal = new.departure.terminal ?? old.departure.terminal
        m.arrival.gate = new.arrival.gate ?? old.arrival.gate
        m.arrival.terminal = new.arrival.terminal ?? old.arrival.terminal
        m.arrival.baggageBelt = new.arrival.baggageBelt ?? old.arrival.baggageBelt
        if old.source == .imported || old.source == .manual, new.source == .demo { m.source = old.source }
        return m
    }

    private func mergeAircraft(_ a: AircraftInfo?, _ b: AircraftInfo?) -> AircraftInfo? {
        guard var x = a ?? b else { return nil }
        guard let y = b else { return x }
        x.registration = y.registration ?? x.registration
        x.icao24 = y.icao24 ?? x.icao24
        x.model = y.model ?? x.model
        x.typeCode = y.typeCode ?? x.typeCode
        x.ageYears = y.ageYears ?? x.ageYears
        x.firstFlight = y.firstFlight ?? x.firstFlight
        x.deliveryDate = y.deliveryDate ?? x.deliveryDate
        x.seats = y.seats ?? x.seats
        x.engines = y.engines ?? x.engines
        x.operatorName = y.operatorName ?? x.operatorName
        x.photoURL = y.photoURL ?? x.photoURL
        x.photoCredit = y.photoCredit ?? x.photoCredit
        return x
    }

    func diff(old o: Flight, new n: Flight) -> [FlightEvent] {
        var e: [FlightEvent] = []
        let now = Date()
        let dTZ = n.departure.airport.timeZone
        if o.departure.gate != n.departure.gate, let g = n.departure.gate {
            e.append(.init(date: now, kind: .gateChange, message: o.departure.gate == nil ? "Departure gate assigned: \(g)" : "Gate changed from \(o.departure.gate!) to \(g)"))
        }
        if o.departure.terminal != n.departure.terminal, o.departure.terminal != nil, let t = n.departure.terminal {
            e.append(.init(date: now, kind: .terminalChange, message: "Departure terminal changed to \(t)"))
        }
        let dd = n.departure.best.timeIntervalSince(o.departure.best) / 60
        if dd >= 10 { e.append(.init(date: now, kind: .delay, message: "Departure moved \(Int(dd)) min later, now \(Fmt.time(n.departure.best, tz: dTZ))")) }
        if dd <= -10 { e.append(.init(date: now, kind: .earlier, message: "Departure moved \(Int(-dd)) min earlier, now \(Fmt.time(n.departure.best, tz: dTZ))")) }
        if o.phase != .cancelled && n.phase == .cancelled { e.append(.init(date: now, kind: .cancelled, message: "\(n.number) is cancelled")) }
        if o.phase != .diverted && n.phase == .diverted { e.append(.init(date: now, kind: .diverted, message: "\(n.number) diverted")) }
        if let a = o.aircraft?.registration, let b = n.aircraft?.registration, a != b {
            e.append(.init(date: now, kind: .aircraftChange, message: "Aircraft swapped: \(b)\(n.aircraft?.model.map { " (\($0))" } ?? "")"))
        }
        if let reg = n.aircraft?.registration, !reg.isEmpty, reg != o.aircraft?.registration {
            var detail = [n.aircraft?.model, n.aircraft?.ageYears.map { "\(Fmt.number($0, digits: 1)) yrs" }].compactMap { $0 }.joined(separator: ", ")
            if !detail.isEmpty { detail = " (\(detail))" }
            var msg = "Aircraft \(reg)\(detail) assigned"
            let times = flights.filter {
                !$0.isFriend && $0.id != n.id && $0.arrival.best < now && $0.aircraft?.registration?.uppercased() == reg.uppercased()
            }.count
            if times > 0 { msg += ". You've flown this plane before (\(times) time\(times == 1 ? "" : "s"))" }
            e.append(.init(date: now, kind: .tailAssigned, message: msg))
        }
        if o.arrival.baggageBelt == nil, let b = n.arrival.baggageBelt, FlightClock.phase(n).hasDeparted {
            e.append(.init(date: now, kind: .baggageBelt, message: "Bags on belt \(b)"))
        }
        let po = FlightClock.phase(o, at: o.lastUpdated ?? now), pn = FlightClock.phase(n, at: now)
        if po != pn {
            switch pn {
            case .taxiOut: e.append(.init(date: now, kind: .departed, message: "Left the gate\(FlightClock.taxiOutMinutes(n).map { ", \($0) min taxi" } ?? "")"))
            case .enRoute: e.append(.init(date: now, kind: .takeoff, message: "Took off from \(n.departure.airport.code)"))
            case .landed: e.append(.init(date: now, kind: .landed, message: "Landed at \(n.arrival.airport.code)"))
            case .arrived: e.append(.init(date: now, kind: .arrived, message: "Arrived at the gate\(n.arrival.gate.map { " \($0)" } ?? "")"))
            default: break
            }
        }
        if let ni = n.inbound, ni.arrivalDelayMinutes >= 20, (o.inbound?.arrivalDelayMinutes ?? 0) < 20 {
            e.append(.init(date: now, kind: .inboundLate, message: "Your plane is coming from \(ni.from.code) \(ni.arrivalDelayMinutes) min late"))
        }
        if let fo = n.forecast, fo.expectedMinutes >= 20, (o.forecast?.expectedMinutes ?? 0) < 20, n.departure.delayMinutes < 15 {
            e.append(.init(date: now, kind: .delay, message: "Likely delay of about \(fo.expectedMinutes) min before the airline says so"))
        }
        return e
    }

    /// Whether a friend's alert level lets this event through.
    private func friendAllows(_ ev: FlightEvent, for f: Flight) -> Bool {
        let level = settings.friends.first { $0.name == f.friendName }?.alertLevel ?? .basics
        switch level {
        case .none: return false
        case .everything: return true
        case .justLanded: return ev.kind == .landed || ev.kind == .arrived
        case .basics:
            switch ev.kind {
            case .departed, .takeoff, .landed, .arrived, .cancelled, .diverted: return true
            case .delay: return f.departure.delayMinutes >= 30 || f.arrival.delayMinutes >= 30
            default: return false
            }
        }
    }

    private func notify(_ events: [FlightEvent], for f: Flight, previous: Flight) {
        let s = settings
        if f.isFriend && !s.alertFriends { return }
        // Crew (global or per flight) don't need passenger-only alerts such as baggage.
        let crew = s.crewMode || f.travelReason == .crew
        let hasTail = events.contains { $0.kind == .tailAssigned }
        for ev in events {
            if f.isFriend && !friendAllows(ev, for: f) { continue }
            let allowed: Bool
            switch ev.kind {
            case .gateChange, .terminalChange: allowed = s.alertGates
            case .delay, .earlier: allowed = s.alertDelays
            case .cancelled, .diverted: allowed = true
            // A swap also produces a tail event that says more, so only one of the two is shown.
            case .aircraftChange: allowed = s.alertAircraftSwap && !hasTail
            case .tailAssigned: allowed = s.alertAircraftSwap
            case .baggageBelt: allowed = s.alertBaggage && !crew
            case .departed, .takeoff, .landed, .arrived: allowed = s.alertTakeoffLanding
            case .inboundLate: allowed = s.alertInbound
            case .checkInOpen: allowed = s.alertCheckIn && !crew
            case .boarding: allowed = s.alertBoarding && !crew
            default: allowed = false
            }
            guard allowed else { continue }
            let who = f.friendName.map { "\($0)'s flight " } ?? ""
            Notifier.post("\(who)\(f.number) \(f.departure.airport.code) → \(f.arrival.airport.code)", ev.message, flight: f)
        }
        if !f.isFriend, s.alertConnections, let c = connection(after: f), c.rating == .risky || c.rating == .tight,
           let old = ConnectionAnalyzer.plans(for: active().map { $0.id == f.id ? previous : $0 }, citizenship: s.citizenship).first(where: { $0.first.id == f.id }),
           old.rating != c.rating {
            Notifier.post("Connection now \(c.rating.rawValue.lowercased())", "\(c.layoverMinutes) min at \(c.first.arrival.airport.code) to make \(c.next.number). You need about \(c.neededMinutes) min.", flight: f)
        }
    }

    // MARK: Favorite airport disruptions

    /// Posts one notification per favorite airport, day and kind of disruption (ground stop, ground delay program, high disruption index).
    func checkAirportDisruptions(now: Date = .now) {
        guard settings.alertAirportDisruptions else { return }
        let defaults = SharedStore.defaults
        for code in settings.favoriteAirports {
            guard let a = AirportDatabase.shared.airport(code) else { continue }
            let day = DateParse.localDay(now, tz: a.timeZone)
            var found: [(kind: String, text: String)] = []
            for p in faaPrograms where !a.iata.isEmpty && p.airport == a.iata {
                if p.kind == "Ground stop" { found.append(("groundStop", p.plain)) }
                else if p.kind == "Ground delay program" { found.append(("groundDelay", p.plain)) }
            }
            if let st = airportStats[a.code], let idx = [st.departureIndex, st.arrivalIndex].compactMap({ $0 }).max(), idx >= 3 {
                found.append(("highDisruption", "Disruption index \(Fmt.number(idx, digits: 1)) out of 5. Expect delays and cancellations."))
            }
            for item in found {
                let key = "airportDisruption.\(a.code).\(day).\(item.kind)"
                guard !defaults.bool(forKey: key) else { continue }
                defaults.set(true, forKey: key)
                let title = item.kind == "groundStop" ? "Ground stop at \(a.code)" : (item.kind == "groundDelay" ? "Ground delay program at \(a.code)" : "Heavy disruption at \(a.code)")
                Notifier.postGeneral(title, item.text, thread: "airport-\(a.code)")
                for i in flights.indices where !flights[i].isFriend && flights[i].arrival.best > now
                    && (flights[i].departure.airport.code == a.code || flights[i].arrival.airport.code == a.code) {
                    flights[i].events.append(FlightEvent(date: now, kind: .airportDisruption, message: "\(title). \(item.text)"))
                }
                persist()
            }
        }
    }

    // MARK: Friends (share links)

    func shareURL(for f: Flight, from name: String) -> URL {
        var c = URLComponents()
        c.scheme = "contrail"
        c.host = "flight"
        c.queryItems = [
            .init(name: "n", value: f.number), .init(name: "from", value: f.departure.airport.code), .init(name: "to", value: f.arrival.airport.code),
            .init(name: "dep", value: "\(Int(f.departure.scheduled.timeIntervalSince1970))"), .init(name: "arr", value: "\(Int(f.arrival.scheduled.timeIntervalSince1970))"),
            .init(name: "by", value: name.isEmpty ? "A friend" : name)
        ]
        return c.url!
    }

    func handle(url: URL) {
        guard url.scheme == "contrail", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if c.host == "open" {
            if let id = q["id"].flatMap(UUID.init(uuidString:)), flight(id) != nil { selectedFlightID = id }
            return
        }
        guard let n = q["n"], let a = q["from"].flatMap(AirportDatabase.shared.airport), let b = q["to"].flatMap(AirportDatabase.shared.airport),
              let dep = q["dep"].flatMap(Double.init), let arr = q["arr"].flatMap(Double.init) else { return }
        var f = Flight(number: n, airlineName: "", airlineIATA: FlightNumber.parse(n)?.airline ?? "",
                       departure: FlightEndpoint(airport: a, scheduled: Date(timeIntervalSince1970: dep)),
                       arrival: FlightEndpoint(airport: b, scheduled: Date(timeIntervalSince1970: arr)))
        f.friendName = q["by"] ?? "A friend"
        f.source = provider.isDemo ? .manual : .live
        pendingFriendImport = f
    }

    // MARK: Import

    func flight(from c: ImportCandidate) -> Flight? {
        guard let a = c.from, let b = c.to else { return nil }
        let dep = c.departureTime ?? c.date ?? .now
        let km = GeoMath.distanceKm(a.coordinate, b.coordinate)
        let arr = c.arrivalTime ?? dep.addingTimeInterval(Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60)
        var f = Flight(number: c.number, airlineName: c.airlineName ?? "", airlineIATA: FlightNumber.parse(c.number)?.airline ?? "",
                       departure: FlightEndpoint(airport: a, scheduled: dep), arrival: FlightEndpoint(airport: b, scheduled: arr))
        f.seat = c.seat; f.cabin = c.cabin; f.bookingCode = c.bookingCode; f.notes = c.notes
        if c.aircraft != nil || c.registration != nil { f.aircraft = AircraftInfo(registration: c.registration, model: c.aircraft) }
        f.source = c.source == "CSV import" ? .imported : .manual
        return f
    }

    /// Look the candidate up in the live source; fall back to what we parsed.
    func resolve(_ c: ImportCandidate) async -> Flight? {
        if c.number != "—", let d = c.date ?? c.departureTime {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = c.from?.timeZone ?? .current
            let day = cal.dateComponents([.year, .month, .day], from: d)
            if let hits = try? await provider.flights(number: c.number, day: day), !provider.isDemo || c.from == nil {
                var best = hits.first { $0.departure.airport.code == c.from?.code } ?? hits.first
                best?.seat = c.seat; best?.cabin = c.cabin; best?.bookingCode = c.bookingCode; best?.notes = c.notes
                if let best { return best }
            }
        }
        return flight(from: c)
    }
}
