import Foundation

/// Merges fresh data into a stored flight and works out what changed. Pure functions so they can be unit tested.
///
/// Rules:
/// - a source that lacks a field never wipes a value we already hold;
/// - scheduled times set by a schedule source are never overwritten (a retime shows up as a revised time and a note);
/// - `actual` comes only from a source-reported actual, never from our own estimate;
/// - gate strings are compared after normalisation, and a gate that flips X to Y and back to X within 15 minutes is not alerted;
/// - implausible updates (arrival before departure, absurd block time, a schedule moved by more than 36 h) are rejected;
/// - a codeshare "cancelled" counts only when the operating leg reports it.
enum FlightReconciler {
    // MARK: Merge

    static func merge(old: Flight, new: Flight, now: Date = .now) -> Flight {
        // 1. Sanity. Reject an update that doesn't add up, unless what we hold was already off.
        let problems = FlightSanity.check(old: old, new: new)
        if !problems.isEmpty, FlightSanity.check(old).isEmpty {
            var kept = old
            let why = problems.joined(separator: "; ")
            appendNote(&kept, String(localized: "Ignored an update that didn't add up: \(why). Kept the previous times."), now: now)
            return kept
        }

        let oldIsAuthority = old.source == .live || old.source == .demo
        let newIsAuthority = new.source == .live || new.source == .demo
        // A hand-entered record never overrides what a live source told us; it can only fill gaps.
        if oldIsAuthority && !newIsAuthority { return fillGaps(old: old, from: new) }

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
        m.stamps = old.stamps
        m.gateLog = old.gateLog
        m.inbound = new.inbound ?? old.inbound
        if old.source == .imported || old.source == .manual, new.source == .demo { m.source = old.source }

        // Numbers: the user's number stays the display number, and aliases accumulate.
        // The number the user knows the flight by never changes under them. If the source answered with a
        // different number (the operating flight of a codeshare), remember it as the operating number.
        m.number = old.number
        m.operatingNumber = new.operatingNumber ?? old.operatingNumber
        if m.operatingNumber == nil, !old.matches(number: new.number), !new.number.isEmpty { m.operatingNumber = new.number }
        m.isCodeshared = new.isCodeshared ?? old.isCodeshared
        m.operatingVerified = new.operatingVerified ?? old.operatingVerified
        let aliases = Set((old.marketingNumbers ?? []) + (new.marketingNumbers ?? [])).subtracting([m.number, m.operatingNumber ?? ""])
        m.marketingNumbers = aliases.isEmpty ? nil : aliases.sorted()
        if m.airlineName.isEmpty { m.airlineName = old.airlineName }
        if m.airlineIATA.isEmpty { m.airlineIATA = old.airlineIATA }
        if m.callsign == nil { m.callsign = old.callsign }

        // Times and places.
        let scheduleLocked = oldIsAuthority || Provenance.scheduleSources.contains(old.stamp(.depTime)?.source ?? "")
        m.departure = mergeEndpoint(old: old.departure, new: new.departure, lockSchedule: scheduleLocked, clearRevised: new.source == .live)
        m.arrival = mergeEndpoint(old: old.arrival, new: new.arrival, lockSchedule: scheduleLocked, clearRevised: new.source == .live)
        if scheduleLocked {
            noteRetime(&m, isDeparture: true, old.departure, new.departure, now: now)
            noteRetime(&m, isDeparture: false, old.arrival, new.arrival, now: now)
        }
        // The departure airport pins the leg.
        if old.departure.airport.code != "???" { m.departure.airport = old.departure.airport }

        // Phase, with the codeshare rule for cancellations.
        m.phase = new.phaseIsReported ? new.phase : old.phase
        m.phaseIsReported = new.phaseIsReported || old.phaseIsReported
        if m.phase == .cancelled, old.phase != .cancelled, new.isCodeshared == true, new.operatingVerified != true {
            m.phase = old.phase
            m.phaseIsReported = old.phaseIsReported
            appendNote(&m, String(localized: "\(new.number) shows cancelled for the airline that sells it, but the operating flight hasn't confirmed. Not treating it as cancelled yet."), now: now)
        }

        // Diversions: keep the filed arrival and record where the aircraft actually went.
        m.divertedTo = new.divertedTo ?? old.divertedTo
        if !oldIsAuthority, new.arrival.airport.code != "???" {
            // We only had a hand-entered or imported destination; the live source simply corrects it.
            m.arrival.airport = new.arrival.airport
        } else if new.arrival.airport.code != old.arrival.airport.code, old.arrival.airport.code != "???", new.arrival.airport.code != "???" {
            if new.phaseIsReported, new.phase == .diverted || new.phase.hasDeparted {
                m.divertedTo = new.divertedTo ?? new.arrival.airport
            } else {
                appendNote(&m, String(localized: "The data source lists \(new.arrival.airport.code) as the destination; kept the filed \(old.arrival.airport.code)."), now: now)
            }
            m.arrival.airport = old.arrival.airport
        } else if old.arrival.airport.code != "???" {
            m.arrival.airport = old.arrival.airport
        }
        if m.divertedTo?.code == m.arrival.airport.code { m.divertedTo = nil }

        // Aircraft and position.
        m.aircraft = mergeAircraft(old.aircraft?.registration == new.aircraft?.registration ? old.aircraft : nil, new.aircraft) ?? old.aircraft
        if let o = old.position, let n = new.position { m.position = n.reportedAt >= o.reportedAt ? n : o } else { m.position = new.position ?? old.position }

        recordGateSightings(&m, old: old, now: now)
        restamp(&m, old: old, new: new, now: now)
        return m
    }

    /// Fills the takeoff and landing (runway) times from what ADS-B observed, only where no source has given them and only
    /// when the time is known to within five minutes. A time the airline later reports replaces it in `merge`, and the
    /// ADS-B one stays visible next to it, worked out again from the track. Returns true when anything was filled.
    @discardableResult
    static func applyADSB(_ obs: ADSBObservation, to f: inout Flight) -> Bool {
        var filled = false
        if let off = obs.takeoff, off.bracket <= ADSBMilestones.maxBracket, f.departure.runway == nil {
            f.departure.runway = off.time
            filled = true
        }
        if let down = obs.landing, down.bracket <= ADSBMilestones.maxBracket, f.arrival.runway == nil,
           down.airportCode == f.arrival.airport.code {
            f.arrival.runway = down.time
            filled = true
        }
        return filled
    }

    /// True when the runway time on this endpoint is the one ADS-B observed (filled by `applyADSB`), not a source's.
    static func runwayIsADSB(_ e: FlightEndpoint, observed: ADSBMilestone?) -> Bool {
        guard let r = e.runway, let o = observed else { return false }
        return abs(r.timeIntervalSince(o.time)) < 1
    }

    /// A hand-entered record can add what's missing but never replaces live data.
    private static func fillGaps(old: Flight, from new: Flight) -> Flight {
        var m = old
        m.departure.gate = old.departure.gate ?? new.departure.gate
        m.departure.terminal = old.departure.terminal ?? new.departure.terminal
        m.arrival.gate = old.arrival.gate ?? new.arrival.gate
        m.arrival.terminal = old.arrival.terminal ?? new.arrival.terminal
        m.seat = old.seat ?? new.seat
        m.cabin = old.cabin ?? new.cabin
        m.bookingCode = old.bookingCode ?? new.bookingCode
        m.notes = old.notes ?? new.notes
        m.travelReason = old.travelReason ?? new.travelReason
        m.aircraft = mergeAircraft(old.aircraft, new.aircraft)
        return m
    }

    private static func mergeEndpoint(old: FlightEndpoint, new: FlightEndpoint, lockSchedule: Bool, clearRevised: Bool) -> FlightEndpoint {
        var e = new
        e.airport = new.airport.code == "???" ? old.airport : new.airport
        if lockSchedule { e.scheduled = old.scheduled }
        // A retimed schedule from the source becomes the revised time when the source gave none.
        if lockSchedule, abs(new.scheduled.timeIntervalSince(old.scheduled)) >= 60, new.revised == nil { e.revised = new.scheduled }
        e.revised = e.revised ?? (clearRevised ? nil : old.revised)
        // Never wipe, and never invent: actual comes only from a source.
        e.actual = new.actual ?? old.actual
        e.runway = new.runway ?? old.runway
        let terminal = keep(old.terminal, new.terminal, same: { GateNormalizer.normalizeTerminal($0) == GateNormalizer.normalizeTerminal($1) })
        e.terminal = terminal
        e.gate = keep(old.gate, new.gate, same: { GateNormalizer.normalize(gate: $0, terminal: terminal) == GateNormalizer.normalize(gate: $1, terminal: terminal) })
        e.baggageBelt = keep(old.baggageBelt, new.baggageBelt, same: { $0.uppercased() == $1.uppercased() })
        e.checkInDesk = new.checkInDesk ?? old.checkInDesk
        e.runwayName = new.runwayName ?? old.runwayName
        return e
    }

    /// New value when present and different in substance; otherwise the old one (so "A36" and "36" don't flip the display).
    private static func keep(_ old: String?, _ new: String?, same: (String, String) -> Bool) -> String? {
        let n = new?.trimmingCharacters(in: .whitespaces), o = old
        guard let n, !n.isEmpty else { return o }
        if let o, same(o, n) { return o }
        return n
    }

    private static func noteRetime(_ m: inout Flight, isDeparture: Bool, _ old: FlightEndpoint, _ new: FlightEndpoint, now: Date) {
        guard abs(new.scheduled.timeIntervalSince(old.scheduled)) >= 5 * 60 else { return }
        let tz = old.airport.timeZone
        let newT = Fmt.time(new.scheduled, tz: tz), oldT = Fmt.time(old.scheduled, tz: tz)
        let text = isDeparture
            ? String(localized: "The source now lists the departure at \(newT) instead of the \(oldT) we had. Kept the original schedule and treated the new time as a revision.")
            : String(localized: "The source now lists the arrival at \(newT) instead of the \(oldT) we had. Kept the original schedule and treated the new time as a revision.")
        appendNote(&m, text, now: now)
    }

    /// Adds a note unless the same one is already among the latest events.
    static func appendNote(_ f: inout Flight, _ message: String, now: Date) {
        if f.events.suffix(6).contains(where: { $0.kind == .note && $0.message == message }) { return }
        f.events.append(FlightEvent(date: now, kind: .note, message: message))
    }

    static func mergeAircraft(_ a: AircraftInfo?, _ b: AircraftInfo?) -> AircraftInfo? {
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

    // MARK: Stamps and gate sightings

    private static func sourceLabel(_ f: Flight) -> String {
        switch f.source {
        case .live: return "AeroDataBox"
        case .demo: return "Demo"
        case .imported: return "Import"
        case .manual: return "You"
        }
    }

    private static func restamp(_ m: inout Flight, old: Flight, new: Flight, now: Date) {
        for field in TrackedField.allCases {
            let ns = new.stamp(field)
            let provided = ns != nil || Provenance.value(new, field) != nil
            guard provided, let nv = Provenance.value(m, field) else { continue }
            let changed = Provenance.value(old, field) != nv
            let at = field == .position ? (m.position?.reportedAt ?? now) : now
            m.setStamp(field, source: ns?.source ?? sourceLabel(new), at: at, changed: changed)
        }
    }

    private static func recordGateSightings(_ m: inout Flight, old: Flight, now: Date) {
        for (side, oe, me) in [("dep", old.departure, m.departure), ("arr", old.arrival, m.arrival)] {
            let norm = GateNormalizer.normalize(gate: me.gate, terminal: me.terminal)
            guard !norm.isEmpty, let gate = me.gate else { continue }
            var log = m.gateLog ?? []
            if !log.contains(where: { $0.side == side }), let og = oe.gate {
                let on = GateNormalizer.normalize(gate: og, terminal: oe.terminal)
                if !on.isEmpty { log.append(GateSighting(side: side, gate: og, norm: on, at: old.lastUpdated ?? now)) }
            }
            if log.last(where: { $0.side == side })?.norm != norm { log.append(GateSighting(side: side, gate: gate, norm: norm, at: now)) }
            m.gateLog = Array(log.suffix(16))
        }
    }

    // MARK: Diff

    static func diff(old o: Flight, new n: Flight, others: [Flight] = [], now: Date = .now) -> [FlightEvent] {
        var e: [FlightEvent] = []
        let dTZ = n.departure.airport.timeZone

        let ng = n.departure.gate
        if let g = ng, !GateNormalizer.same(o.departure.gate, o.departure.terminal, ng, n.departure.terminal) {
            if let y = GateNormalizer.flipBack(n.gateLog, side: "dep") {
                e.append(.init(date: now, kind: .note, message: String(localized: "Gate briefly showed \(y)")))
            } else if let og = o.departure.gate, !GateNormalizer.normalize(gate: og, terminal: o.departure.terminal).isEmpty {
                e.append(.init(date: now, kind: .gateChange, message: String(localized: "Gate changed from \(og) to \(g)"), short: String(localized: "Gate \(og) → \(g)")))
            } else {
                e.append(.init(date: now, kind: .gateChange, message: String(localized: "Departure gate assigned: \(g)"), short: String(localized: "Gate \(g)")))
            }
        }
        if let ot = o.departure.terminal, !GateNormalizer.normalizeTerminal(ot).isEmpty, let t = n.departure.terminal,
           GateNormalizer.normalizeTerminal(ot) != GateNormalizer.normalizeTerminal(t) {
            e.append(.init(date: now, kind: .terminalChange, message: String(localized: "Departure terminal changed to \(t)"), short: String(localized: "Terminal \(t)")))
        }
        let dd = n.departure.best.timeIntervalSince(o.departure.best) / 60
        if dd >= 10 {
            let mins = Int(dd), nowT = Fmt.time(n.departure.best, tz: dTZ), shortMins = max(Int(dd), n.departure.delayMinutes)
            e.append(.init(date: now, kind: .delay, message: String(localized: "Departure moved \(mins) min later, now \(nowT)"),
                           short: String(localized: "Delayed \(shortMins) min")))
        }
        if dd <= -10 {
            let mins = Int(-dd), nowT = Fmt.time(n.departure.best, tz: dTZ)
            e.append(.init(date: now, kind: .earlier, message: String(localized: "Departure moved \(mins) min earlier, now \(nowT)"),
                           short: String(localized: "\(mins) min earlier")))
        }
        if o.phase != .cancelled && n.phase == .cancelled { e.append(.init(date: now, kind: .cancelled, message: String(localized: "\(n.number) is cancelled"), short: String(localized: "Cancelled"))) }
        func diverted(_ f: Flight) -> Bool { f.phase == .diverted || f.divertedTo != nil }
        if diverted(n) && !diverted(o) {
            if let d = n.divertedTo {
                e.append(.init(date: now, kind: .diverted, message: String(localized: "\(n.number) diverted to \(d.code)"), short: String(localized: "Diverted to \(d.code)")))
            } else {
                e.append(.init(date: now, kind: .diverted, message: String(localized: "\(n.number) diverted"), short: String(localized: "Diverted")))
            }
        }
        if let a = o.aircraft?.registration, let b = n.aircraft?.registration, a != b {
            let swapped = n.aircraft?.model.map { String(localized: "Aircraft swapped: \(b) (\($0))") } ?? String(localized: "Aircraft swapped: \(b)")
            e.append(.init(date: now, kind: .aircraftChange, message: swapped, short: String(localized: "Aircraft \(b)")))
        }
        if let reg = n.aircraft?.registration, !reg.isEmpty, reg != o.aircraft?.registration {
            let detail = [n.aircraft?.model, n.aircraft?.ageYears.map { String(localized: "\(Fmt.number($0, digits: 1)) yrs") }].compactMap { $0 }.joined(separator: ", ")
            var msg = detail.isEmpty ? String(localized: "Aircraft \(reg) assigned") : String(localized: "Aircraft \(reg) (\(detail)) assigned")
            let times = others.filter {
                !$0.isFriend && $0.id != n.id && $0.arrival.best < now && $0.aircraft?.registration?.uppercased() == reg.uppercased()
            }.count
            if times > 0 { msg += ". " + String(localized: "You've flown this plane before (\(times) times)") }
            e.append(.init(date: now, kind: .tailAssigned, message: msg, short: String(localized: "Aircraft \(reg)")))
        }
        if o.arrival.baggageBelt == nil, let b = n.arrival.baggageBelt, FlightClock.phase(n, at: now).hasDeparted {
            e.append(.init(date: now, kind: .baggageBelt, message: String(localized: "Bags on belt \(b)"), short: String(localized: "Belt \(b)")))
        }
        let po = FlightClock.phase(o, at: o.lastUpdated ?? now), pn = FlightClock.phase(n, at: now)
        if po != pn {
            switch pn {
            case .taxiOut:
                let left = FlightClock.taxiOutMinutes(n).map { String(localized: "Left the gate, \($0) min taxi") } ?? String(localized: "Left the gate")
                e.append(.init(date: now, kind: .departed, message: left, short: String(localized: "Left the gate")))
            case .enRoute: e.append(.init(date: now, kind: .takeoff, message: String(localized: "Took off from \(n.departure.airport.code)"), short: String(localized: "Took off")))
            case .landed:
                let land = (n.divertedTo ?? n.arrival.airport).code
                e.append(.init(date: now, kind: .landed, message: String(localized: "Landed at \(land)"), short: String(localized: "Landed")))
            case .arrived:
                let at = n.arrival.gate.map { String(localized: "Arrived at the gate \($0)") } ?? String(localized: "Arrived at the gate")
                e.append(.init(date: now, kind: .arrived, message: at, short: String(localized: "At the gate")))
            default: break
            }
        }
        if let ni = n.inbound, ni.arrivalDelayMinutes >= 20, (o.inbound?.arrivalDelayMinutes ?? 0) < 20 {
            e.append(.init(date: now, kind: .inboundLate, message: String(localized: "Your plane is coming from \(ni.from.code) \(ni.arrivalDelayMinutes) min late"), short: String(localized: "Plane \(ni.arrivalDelayMinutes) min late")))
        }
        if let fo = n.forecast, fo.expectedMinutes >= 20, (o.forecast?.expectedMinutes ?? 0) < 20, n.departure.delayMinutes < 15 {
            e.append(.init(date: now, kind: .delay, message: String(localized: "Likely delay of about \(fo.expectedMinutes) min before the airline says so"), short: String(localized: "Likely ~\(fo.expectedMinutes) min late"),
                           isForecast: true))
        }
        return e
    }

    // MARK: Notification text

    /// Sort order for a combined notification: the most important change first.
    static func priority(_ k: FlightEvent.Kind) -> Int {
        switch k {
        case .cancelled: return 0
        case .diverted: return 1
        case .gateChange: return 2
        case .terminalChange: return 3
        case .delay, .earlier: return 4
        case .aircraftChange, .tailAssigned: return 5
        case .baggageBelt: return 6
        default: return 7
        }
    }

    /// One line for several events from one refresh, e.g. "Gate B12 → C3 · Delayed 25 min".
    static func combinedBody(_ events: [FlightEvent]) -> String {
        let ordered = events.enumerated().sorted { (priority($0.element.kind), $0.offset) < (priority($1.element.kind), $1.offset) }.map(\.element)
        var parts: [String] = []
        for ev in ordered {
            let p = ev.short ?? ev.message
            if !parts.contains(p) { parts.append(p) }
        }
        if parts.count > 4 { return parts.prefix(3).joined(separator: " · ") + " · " + String(localized: "+\(parts.count - 3) more") }
        return parts.joined(separator: " · ")
    }
}
