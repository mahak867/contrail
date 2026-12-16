import Foundation

// The Mac app's decisions as pure functions, so ContrailMacTests can check them without a window or a network.

// MARK: - Menu bar

enum MacMenuBar {
    /// Short text beside the menu bar icon: "UA 841 · Gate G12 · 1h 05m", "UA 841 · Lands in 3h 10m". Empty with nothing coming up.
    static func title(for f: Flight?, now: Date) -> String {
        guard let f else { return "" }
        let ph = FlightClock.phase(f, at: now)
        switch ph {
        case .cancelled, .diverted, .landed, .arrived:
            return "\(f.number) · \(ph.label)"
        case .enRoute, .taxiOut:
            return "\(f.number) · " + String(localized: "Lands \(Fmt.relative(FlightClock.landing(f), now: now))", comment: "Status line; argument is a relative time like in 2h 05m")
        default:
            var parts = [f.number]
            if let g = f.departure.gate, !g.isEmpty { parts.append(String(localized: "Gate \(g)")) }
            let delay = f.departure.delayMinutes
            if delay >= 15 { parts.append(Fmt.delay(delay)) }
            parts.append(countdown(to: f.departure.best, tz: f.departure.airport.timeZone, now: now))
            return parts.joined(separator: " · ")
        }
    }

    /// "1h 05m" up to a day ahead, then the departure day ("Fri 20 Dec"), so the menu bar never shows "73h 10m".
    static func countdown(to d: Date, tz: TimeZone, now: Date) -> String {
        let s = d.timeIntervalSince(now)
        if s < 60 { return String(localized: "now", comment: "Relative time: right now") }
        if s >= 24 * 3600 { return Fmt.day(d, tz: tz) }
        return Fmt.duration(s)
    }
}

// MARK: - Lists

enum MacUpcoming {
    /// Your own flights not yet finished (or landed in the last 6 hours), earliest first, then friends' flights.
    static func list(_ flights: [Flight], now: Date) -> [Flight] {
        let live = flights.filter { $0.arrival.best.addingTimeInterval(6 * 3600) > now }
        let mine = live.filter { !$0.isFriend }.sorted { $0.departure.best < $1.departure.best }
        let friends = live.filter(\.isFriend).sorted { $0.departure.best < $1.departure.best }
        return mine + friends
    }

    /// Flights already flown, newest first.
    static func past(_ flights: [Flight], now: Date) -> [Flight] {
        flights.filter { $0.arrival.best.addingTimeInterval(6 * 3600) <= now }.sorted { $0.departure.best > $1.departure.best }
    }

    /// The synced list plus flights added on this Mac. A Mac flight that the synced list already has (same number,
    /// same departure day) is left out, so a flight added on both devices shows once.
    static func combined(synced: [Flight], local: [Flight]) -> [Flight] {
        synced + local.filter { l in
            !synced.contains { s in
                s.sharesNumber(with: l) && abs(s.departure.scheduled.timeIntervalSince(l.departure.scheduled)) < 12 * 3600
            }
        }
    }
}

// MARK: - Alerts

struct MacAlert: Equatable {
    enum Kind: String { case gate, delay, boarding }
    var flightID: UUID
    var kind: Kind
    var title: String
    var body: String
    /// The same key never notifies twice: a gate change keys on the new gate, a delay on its 15-minute step.
    var key: String
}

enum MacAlerts {
    /// What changed between two readings of the flight list that is worth a notification: a new departure gate, a
    /// departure delay that grew by 15 minutes or more (and is at least 15), and boarding starting. Your own flights
    /// only, and only before they leave the gate.
    static func changes(old: [Flight], new: [Flight], previousCheck: Date, now: Date) -> [MacAlert] {
        var out: [MacAlert] = []
        for f in new where !f.isFriend {
            guard let o = old.first(where: { $0.id == f.id }) else { continue }
            let ph = FlightClock.phase(f, at: now)
            guard !ph.hasDeparted, !ph.isFinished else { continue }
            let tz = f.departure.airport.timeZone

            let og = GateNormalizer.normalize(gate: o.departure.gate, terminal: o.departure.terminal)
            let ng = GateNormalizer.normalize(gate: f.departure.gate, terminal: f.departure.terminal)
            if !ng.isEmpty, og != ng, let gate = f.departure.gate {
                let body: String
                if let was = o.departure.gate, !og.isEmpty {
                    body = String(localized: "Gate changed from \(was) to \(gate)")
                } else {
                    body = String(localized: "Gate \(gate) assigned")
                }
                out.append(MacAlert(flightID: f.id, kind: .gate, title: String(localized: "\(f.number) gate changed"),
                                    body: body, key: "\(f.id.uuidString)|gate|\(ng)"))
            }

            let od = o.departure.delayMinutes, nd = f.departure.delayMinutes
            if nd >= 15, nd - od >= 15 {
                let body = String(localized: "Departs \(Fmt.time(f.departure.best, tz: tz)) \(Fmt.tzAbbrev(f.departure.best, tz: tz)) \(Fmt.day(f.departure.best, tz: tz))", comment: "Share text: time, zone abbreviation, date")
                out.append(MacAlert(flightID: f.id, kind: .delay, title: String(localized: "\(f.number) delayed \(nd) min"),
                                    body: body, key: "\(f.id.uuidString)|delay|\(nd / 15)"))
            }

            let was = FlightClock.phase(o, at: previousCheck)
            if ph == .boarding, was != .boarding, was != .gateClosed {
                var body = f.statusLine(now: now)
                if let g = f.departure.gate, !g.isEmpty { body = String(localized: "Gate \(g)") + " · " + body }
                out.append(MacAlert(flightID: f.id, kind: .boarding, title: String(localized: "\(f.number) boarding now"),
                                    body: body, key: "\(f.id.uuidString)|boarding|\(Int(f.departure.scheduled.timeIntervalSince1970))"))
            }
        }
        return out
    }
}

// MARK: - Merging fresh data

enum MacFlightMerge {
    /// A fresh reading laid over the flight we hold: live fields come from `fresh`; the id, the number you added it
    /// by, your seat, cabin, booking code, notes and reason stay. A gate or terminal the fresh reading doesn't carry
    /// keeps the one we had. A reading for a different day's flight is ignored.
    static func apply(_ fresh: Flight, onto old: Flight) -> Flight {
        if abs(fresh.departure.scheduled.timeIntervalSince(old.departure.scheduled)) > FlightSanity.maxScheduleShift { return old }
        var m = fresh
        m.id = old.id
        m.number = old.number
        m.seat = old.seat
        m.cabin = old.cabin
        m.bookingCode = old.bookingCode
        m.notes = old.notes
        m.travelReason = old.travelReason
        m.friendName = old.friendName
        m.events = old.events
        m.forecast = old.forecast
        m.gateLog = old.gateLog
        m.inbound = fresh.inbound ?? old.inbound
        m.operatingNumber = fresh.operatingNumber ?? old.operatingNumber
        m.marketingNumbers = fresh.marketingNumbers ?? old.marketingNumbers
        if m.aircraft == nil { m.aircraft = old.aircraft }
        func keep(_ new: inout String?, _ was: String?) { if (new ?? "").isEmpty { new = was } }
        keep(&m.departure.gate, old.departure.gate)
        keep(&m.departure.terminal, old.departure.terminal)
        keep(&m.arrival.gate, old.arrival.gate)
        keep(&m.arrival.terminal, old.arrival.terminal)
        keep(&m.arrival.baggageBelt, old.arrival.baggageBelt)
        return m
    }

    /// A newly synced list against what the Mac holds: a flight the Mac has fresher data for (from the server's
    /// flight checks or its own lookup) keeps that data on top of the synced record.
    static func combine(remote: [Flight], current: [Flight]) -> [Flight] {
        remote.map { r in
            guard let c = current.first(where: { $0.id == r.id }), let cu = c.lastUpdated else { return r }
            guard r.lastUpdated.map({ cu > $0 }) ?? true else { return r }
            return apply(c, onto: r)
        }
    }
}

// MARK: - The server's flight checks

enum MacFeedPick {
    /// "UA841|2030-03-17": the operating number when the flight is a codeshare, and the local departure day. The same
    /// key the iPhone registers with the server (BackendClient.watchKey).
    static func watchKey(for f: Flight) -> String {
        "\(FlightNumber.compact(f.operatingNumber ?? f.number))|\(DateParse.localDay(f.departure.scheduled, tz: f.departure.airport.timeZone))"
    }

    /// The leg in the server's cached AeroDataBox answer that is this flight: same origin, then closest departure.
    static func pick(statusJSON: String, for flight: Flight, fetchedAt: Date) -> Flight? {
        guard let data = statusJSON.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        let items = (json as? [JSONDict]) ?? ((json as? JSONDict).map { [$0] } ?? [])
        let legs = items.compactMap(AeroDataBoxProvider.parseFlight)
        func score(_ a: Flight) -> Double {
            var s = abs(a.departure.scheduled.timeIntervalSince(flight.departure.scheduled))
            if a.departure.airport.code != flight.departure.airport.code { s += 1e8 }
            if a.arrival.airport.code != flight.arrival.airport.code { s += 1e6 }
            return s
        }
        guard var best = legs.min(by: { score($0) < score($1) }), score(best) < 1e6 else { return nil }
        best.lastUpdated = fetchedAt
        Provenance.stampProvided(&best, source: "AeroDataBox (sync server)", at: fetchedAt)
        return best
    }
}

// MARK: - When to ask AeroDataBox

enum MacSchedule {
    /// How often the menu bar app checks the sync server.
    static let syncInterval: TimeInterval = 5 * 60

    /// A flight added on this Mac is looked up again with your own AeroDataBox key only when it matters, to spare the
    /// free monthly quota: within 12 hours of departure or in the air, every 15 minutes (5 in the last hour and in the air).
    static func needsProviderRefresh(_ f: Flight, now: Date) -> Bool {
        guard f.source == .live else { return false }
        let ph = FlightClock.phase(f, at: now)
        guard !ph.isFinished else { return false }
        let toGo = f.departure.best.timeIntervalSince(now)
        guard ph.hasDeparted || toGo < 12 * 3600 else { return false }
        let every: TimeInterval = (ph.hasDeparted || toGo < 3600) ? 5 * 60 : 15 * 60
        guard let last = f.lastUpdated else { return true }
        return now.timeIntervalSince(last) >= every
    }
}
