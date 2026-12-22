import Foundation

// Schedule changes weeks ahead: the airline retimes a flight, gives it a new number, sends it to another airport or
// cancels it, often without telling the passenger. Each refresh compares the schedule the data source now lists with the
// one first saved for the flight (the booked schedule). A real change is alerted once, shown on a "Your flight changed"
// card with before and after, and explained against the published passenger rules.
//
// Rules checked on the regulators' own pages (December 2026):
// - US DOT (transportation.gov/individuals/aviation-consumer-protection/refunds): a significant change is a departure
//   3 h (domestic) or 6 h (international) earlier, an arrival 3 h or 6 h later, or a different origin or destination
//   airport. The passenger is owed a refund if they choose not to travel.
// - EU261 (europa.eu Your Europe, air passenger rights): a departure brought forward by more than 1 hour, or being moved
//   to another scheduled flight, counts as a cancellation. No compensation with 14 or more days' notice; with 7 to 14
//   days, none if the new flight leaves no more than 2 h earlier and arrives less than 4 h later; with under 7 days,
//   none if it leaves no more than 1 h earlier and arrives less than 2 h later.
// - UK261 (caa.co.uk, cancellations): the same 14 and 7 day notice rules for cancellations. The CAA page says nothing
//   about retimes, so UK lines are given only for cancellations.
// Everything is worded as "may": the airline decides case by case, and extraordinary circumstances remove compensation.

/// The schedule facts a change is measured on.
struct ScheduleSnapshot: Codable, Hashable {
    var number: String
    var from: String
    var to: String
    var departure: Date
    var arrival: Date
    var aircraftType: String?
    var cancelled: Bool
    var seenAt: Date
}

/// What is kept per flight between refreshes.
struct ScheduleRecord: Codable, Hashable {
    /// The schedule first saved (or first confirmed by a schedule source).
    var booked: ScheduleSnapshot
    /// The schedule the source listed at the last check.
    var latest: ScheduleSnapshot
    /// When the current change was first seen; nil while the schedule matches the booked one.
    var changedAt: Date?
    /// Fingerprint of the last change an alert was made for, so each change is alerted once.
    var alerted: String?
}

/// The difference between the booked schedule and the latest one.
struct ScheduleChange: Hashable {
    var booked: ScheduleSnapshot
    var latest: ScheduleSnapshot
    /// Latest minus booked, whole minutes (positive = later).
    var departureMinutes: Int
    var arrivalMinutes: Int
    var renumbered: Bool
    var originChanged: Bool
    var destinationChanged: Bool
    var cancelled: Bool
    var aircraftChanged: Bool
    /// Days between first seeing the change and the booked departure.
    var noticeDays: Int

    var retimed: Bool {
        abs(departureMinutes) >= ScheduleWatch.minRetimeMinutes || abs(arrivalMinutes) >= ScheduleWatch.minRetimeMinutes
    }
    var rerouted: Bool { originChanged || destinationChanged }
    /// A change worth a card and an alert. A new aircraft type alone is shown but not alerted.
    var isReal: Bool { retimed || renumbered || rerouted || cancelled }

    /// Identifies this exact change: the same new times, number and airports give the same fingerprint.
    var fingerprint: String {
        let d = Int(latest.departure.timeIntervalSince1970 / 60), a = Int(latest.arrival.timeIntervalSince1970 / 60)
        return [cancelled ? "x" : "", retimed ? "\(d)|\(a)" : "", renumbered ? latest.number : "",
                rerouted ? "\(latest.from)-\(latest.to)" : ""].joined(separator: "/")
    }
}

/// What one set of rules may offer for a schedule change.
struct ScheduleRights: Hashable {
    var regime: PassengerRights.Regime
    var items: [String]
}

enum ScheduleWatch {
    /// Retimes smaller than this are ignored (airlines nudge times by a few minutes all the time).
    static let minRetimeMinutes = 15
    /// Flights further out than this aren't checked.
    static let maxDaysAhead = 120.0

    // MARK: Snapshots

    static func snapshot(_ f: Flight, at date: Date) -> ScheduleSnapshot {
        ScheduleSnapshot(number: FlightNumber.display(f.operatingNumber ?? f.number), from: f.departure.airport.code,
                         to: f.arrival.airport.code, departure: f.departure.scheduled, arrival: f.arrival.scheduled,
                         aircraftType: f.aircraft?.typeCode ?? f.aircraft?.model, cancelled: f.phase == .cancelled, seenAt: date)
    }

    /// True when the stored flight's times came from a schedule source, so they are what was booked. A hand-entered or
    /// imported flight takes the first schedule a source confirms instead, so a typed time a few minutes off isn't a change.
    static func storedIsBooked(_ f: Flight) -> Bool {
        f.source == .live || f.source == .demo || Provenance.scheduleSources.contains(f.stamp(.depTime)?.source ?? "")
    }

    /// Same airline designator, different number: a renumbered flight. A different airline is a codeshare, not a change.
    static func isRenumber(_ a: String, _ b: String) -> Bool {
        guard let x = FlightNumber.parse(a), let y = FlightNumber.parse(b) else { return false }
        return x.airline == y.airline && x.number != y.number
    }

    static func compare(booked b: ScheduleSnapshot, latest l: ScheduleSnapshot, changedAt: Date?) -> ScheduleChange {
        func known(_ code: String) -> Bool { !code.isEmpty && code != "???" }
        let notice = (changedAt ?? l.seenAt).distance(to: b.departure) / 86_400
        let aircraft: Bool = {
            guard let x = b.aircraftType, let y = l.aircraftType, !x.isEmpty, !y.isEmpty else { return false }
            return x.uppercased() != y.uppercased()
        }()
        return ScheduleChange(booked: b, latest: l,
                              departureMinutes: Int((l.departure.timeIntervalSince(b.departure) / 60).rounded()),
                              arrivalMinutes: Int((l.arrival.timeIntervalSince(b.arrival) / 60).rounded()),
                              renumbered: isRenumber(b.number, l.number),
                              originChanged: known(b.from) && known(l.from) && b.from != l.from,
                              destinationChanged: known(b.to) && known(l.to) && b.to != l.to,
                              cancelled: l.cancelled && !b.cancelled,
                              aircraftChanged: aircraft,
                              noticeDays: max(0, Int(notice.rounded(.down))))
    }

    /// The change a record holds, or nil when the schedule still matches what was booked.
    static func change(in r: ScheduleRecord?) -> ScheduleChange? {
        guard let r else { return nil }
        let c = compare(booked: r.booked, latest: r.latest, changedAt: r.changedAt)
        return c.isReal || c.aircraftChanged ? c : nil
    }

    // MARK: Update on refresh

    /// Folds one refresh into the record. `stored` is the flight before the refresh, `fresh` what the source returned and
    /// `merged` the result of merging the two (it carries the cancellation rules for codeshares). Returns the new record
    /// and, at most once per change, an event for the timeline and the alert. A cancellation makes no event here: the
    /// cancellation alert already covers it.
    static func update(_ record: ScheduleRecord?, stored: Flight, fresh: Flight, merged: Flight, now: Date) -> (ScheduleRecord, FlightEvent?) {
        var latest = snapshot(fresh, at: now)
        latest.cancelled = merged.phase == .cancelled
        if latest.from == "???" { latest.from = stored.departure.airport.code }
        if latest.to == "???" { latest.to = stored.arrival.airport.code }
        if latest.aircraftType == nil { latest.aircraftType = record?.latest.aircraftType }
        var booked = record?.booked ?? (storedIsBooked(stored) ? snapshot(stored, at: now) : latest)
        if booked.aircraftType == nil { booked.aircraftType = latest.aircraftType }

        let previous = record.map { compare(booked: $0.booked, latest: $0.latest, changedAt: $0.changedAt) }
        let probe = compare(booked: booked, latest: latest, changedAt: nil)
        var changedAt: Date?
        if probe.isReal {
            // The same change seen again keeps the moment it was first seen.
            changedAt = (previous?.isReal == true && previous?.fingerprint == probe.fingerprint) ? record?.changedAt : now
        }
        var rec = ScheduleRecord(booked: booked, latest: latest, changedAt: changedAt, alerted: record?.alerted)
        let change = compare(booked: booked, latest: latest, changedAt: changedAt)

        var event: FlightEvent?
        if change.isReal {
            if change.fingerprint != rec.alerted {
                rec.alerted = change.fingerprint
                if !change.cancelled { event = self.event(change, flight: merged, now: now) }
            }
        } else if rec.alerted != nil {
            // Back to what was booked after an alerted change: say so once.
            rec.alerted = nil
            let t = Fmt.time(booked.departure, tz: merged.departure.airport.timeZone)
            event = FlightEvent(date: now, kind: .scheduleChange,
                                message: String(localized: "Back to the schedule you booked: departs \(t)."),
                                short: String(localized: "Back to booked times"))
        }
        return (rec, event)
    }

    /// Keeps one message per refresh: when the schedule changed, the delay or earlier event the same retime caused is
    /// dropped, because the schedule change says it better.
    static func combine(_ events: [FlightEvent], with change: FlightEvent) -> [FlightEvent] {
        events.filter { $0.kind != .delay && $0.kind != .earlier && $0.kind != .scheduleChange } + [change]
    }

    /// Whether a flight 3 to 120 days out is due a schedule check: every 12 hours within 2 weeks, daily beyond.
    /// Closer flights are refreshed by the normal schedule.
    static func isDue(_ f: Flight, lastCheck: Date?, now: Date) -> Bool {
        guard !f.isFriend, f.phase != .cancelled else { return false }
        let days = f.departure.scheduled.timeIntervalSince(now) / 86_400
        guard days > 3, days <= maxDaysAhead else { return false }
        guard let last = lastCheck else { return true }
        return now.timeIntervalSince(last) >= (days <= 14 ? 12 : 24) * 3600
    }

    // MARK: Words

    /// "Departs 18:10 instead of 09:40", "New flight number AA 1100", "Now lands at EWR instead of JFK".
    static func headline(_ c: ScheduleChange, tz: TimeZone) -> String {
        if c.cancelled { return String(localized: "Cancelled \(c.noticeDays) days before departure") }
        if abs(c.departureMinutes) >= minRetimeMinutes {
            let span = Fmt.duration(Double(abs(c.departureMinutes)) * 60)
            return c.departureMinutes > 0 ? String(localized: "Departs \(span) later than booked")
                                          : String(localized: "Departs \(span) earlier than booked")
        }
        if abs(c.arrivalMinutes) >= minRetimeMinutes {
            let span = Fmt.duration(Double(abs(c.arrivalMinutes)) * 60)
            return c.arrivalMinutes > 0 ? String(localized: "Arrives \(span) later than booked")
                                        : String(localized: "Arrives \(span) earlier than booked")
        }
        if c.destinationChanged { return String(localized: "Now lands at \(c.latest.to) instead of \(c.booked.to)") }
        if c.originChanged { return String(localized: "Now leaves from \(c.latest.from) instead of \(c.booked.from)") }
        if c.renumbered { return String(localized: "New flight number \(c.latest.number)") }
        return String(localized: "New aircraft type")
    }

    /// One compact line for the alert and the timeline: "Departs 18:10, was 09:40". Distinct for every distinct change.
    static func shortLine(_ c: ScheduleChange, depTZ: TimeZone) -> String {
        if c.retimed {
            let n = Fmt.time(c.latest.departure, tz: depTZ), o = Fmt.time(c.booked.departure, tz: depTZ)
            if Fmt.day(c.latest.departure, tz: depTZ) != Fmt.day(c.booked.departure, tz: depTZ) {
                let nd = Fmt.day(c.latest.departure, tz: depTZ)
                return String(localized: "Departs \(nd) \(n), was \(o)")
            }
            return String(localized: "Departs \(n), was \(o)")
        }
        if c.rerouted { return String(localized: "Now \(c.latest.from) to \(c.latest.to)") }
        if c.renumbered { return String(localized: "Now flight \(c.latest.number)") }
        return String(localized: "Schedule changed")
    }

    static func event(_ c: ScheduleChange, flight f: Flight, now: Date) -> FlightEvent {
        let depTZ = f.departure.airport.timeZone
        var parts = [headline(c, tz: depTZ) + "."]
        if c.retimed { parts.append(shortLine(c, depTZ: depTZ) + ".") }
        if let first = rights(c, flight: f).first?.items.first { parts.append(first) }
        return FlightEvent(date: now, kind: .scheduleChange, message: parts.joined(separator: " "), short: shortLine(c, depTZ: depTZ))
    }

    // MARK: Rules

    /// What each set of rules that covers the trip may offer for this change. Empty when none says anything.
    static func rights(_ c: ScheduleChange, flight f: Flight) -> [ScheduleRights] {
        guard !f.isFriend else { return [] }
        let db = AirportDatabase.shared
        let fromCountry = db.airport(c.booked.from)?.country ?? f.departure.airport.country
        let toCountry = db.airport(c.booked.to)?.country ?? f.arrival.airport.country
        let airline = AirlineDirectory.airline(iata: f.operatingNumber.flatMap { FlightNumber.parse($0)?.airline } ?? f.airlineIATA)?.country
        let km = f.distanceKm
        return [us(c, from: fromCountry, to: toCountry), eu(c, from: fromCountry, to: toCountry, airline: airline, km: km),
                uk(c, from: fromCountry, to: toCountry, airline: airline, km: km)].compactMap { $0 }
    }

    static func us(_ c: ScheduleChange, from: String, to: String) -> ScheduleRights? {
        let fromUS = PassengerRights.usCountries.contains(from), toUS = PassengerRights.usCountries.contains(to)
        guard fromUS || toUS else { return nil }
        if c.cancelled {
            return ScheduleRights(regime: .usDOT, items: [String(localized: "You may get a full refund if you turn down the rebooking or travel credit.")])
        }
        let hours = fromUS && toUS ? 3 : 6
        var reasons: [String] = []
        if c.departureMinutes <= -hours * 60 { reasons.append(String(localized: "It now departs \(hours) hours or more earlier than booked.")) }
        if c.arrivalMinutes >= hours * 60 { reasons.append(String(localized: "It now arrives \(hours) hours or more later than booked.")) }
        if c.rerouted { reasons.append(String(localized: "It now leaves from or lands at a different airport.")) }
        if reasons.isEmpty {
            guard c.retimed else { return nil }
            return ScheduleRights(regime: .usDOT, items: [String(localized: "Below the US significant-change line of \(hours) hours on this trip, so a refund is up to the airline.")])
        }
        return ScheduleRights(regime: .usDOT, items: [String(localized: "This may be a significant change: you may get a full refund if you decide not to fly.")] + reasons)
    }

    static func eu(_ c: ScheduleChange, from: String, to: String, airline: String?, km: Double) -> ScheduleRights? {
        let fromEU = PassengerRights.euCountries.contains(from), toEU = PassengerRights.euCountries.contains(to)
        let euCarrier = airline.map { PassengerRights.euAirlineCountries.contains($0) } ?? false
        guard fromEU || (toEU && euCarrier) else { return nil }
        var items: [String] = []
        if !c.cancelled {
            if c.departureMinutes < -60 {
                items.append(String(localized: "A departure brought forward by more than 1 hour counts as a cancellation under EU rules."))
            } else if c.renumbered {
                items.append(String(localized: "Being moved to another scheduled flight counts as a cancellation under EU rules."))
            } else {
                return nil
            }
        }
        let band = PassengerRights.band(distanceKm: km, intraRegion: fromEU && toEU)
        items += cancellationItems(c, amount: "€\(PassengerRights.euAmounts[band.rawValue])")
        return ScheduleRights(regime: .eu261, items: items)
    }

    /// UK rules on the CAA's page cover cancellations; retimes get no UK lines.
    static func uk(_ c: ScheduleChange, from: String, to: String, airline: String?, km: Double) -> ScheduleRights? {
        guard c.cancelled else { return nil }
        let fromUK = PassengerRights.ukCountries.contains(from), toUK = PassengerRights.ukCountries.contains(to)
        let ukOrEUCarrier = airline.map { $0 == "GB" || PassengerRights.euAirlineCountries.contains($0) } ?? false
        guard fromUK || (toUK && ukOrEUCarrier && !PassengerRights.euCountries.contains(from)) else { return nil }
        let band = PassengerRights.band(distanceKm: km, intraRegion: fromUK && toUK)
        return ScheduleRights(regime: .uk261, items: cancellationItems(c, amount: "£\(PassengerRights.ukAmounts[band.rawValue])"))
    }

    /// The refund choice and the notice rule for compensation, measured from when Contrail first saw the change
    /// (the airline may have told you sooner).
    static func cancellationItems(_ c: ScheduleChange, amount: String) -> [String] {
        var items = [String(localized: "You may choose a refund or another flight.")]
        let days = c.noticeDays
        if days >= 14 {
            items.append(String(localized: "Seen \(days) days before departure. With 14 or more days' notice, no compensation is due."))
            return items
        }
        if c.cancelled {
            items.append(String(localized: "Seen \(days) days before departure. You may be owed up to \(amount) unless the new flight you're offered is close to the original times."))
            return items
        }
        let (earliest, latest) = days >= 7 ? (120, 240) : (60, 120)
        if c.departureMinutes >= -earliest && c.arrivalMinutes < latest {
            items.append(days >= 7
                         ? String(localized: "Seen \(days) days before departure. The new times leave no more than 2 hours earlier and arrive less than 4 hours later, so no compensation is due.")
                         : String(localized: "Seen \(days) days before departure. The new times leave no more than 1 hour earlier and arrive less than 2 hours later, so no compensation is due."))
        } else {
            items.append(String(localized: "Seen \(days) days before departure. You may be owed up to \(amount) unless the airline told you sooner or the cause was outside its control."))
        }
        return items
    }
}

// MARK: - Storage

/// Schedule records per flight, kept in the app group's defaults apart from the flights file.
@MainActor
final class ScheduleStore: ObservableObject {
    static let shared = ScheduleStore()
    static let key = "scheduleWatch.v1"
    static let checksKey = "scheduleWatch.checks.v1"

    @Published private(set) var records: [UUID: ScheduleRecord] = [:]
    /// When each far-off flight was last looked up for its schedule.
    private var checks: [UUID: Date] = [:]

    private init() {
        let d = SharedStore.defaults
        if let data = d.data(forKey: Self.key), let r = try? JSONDecoder().decode([UUID: ScheduleRecord].self, from: data) { records = r }
        if let data = d.data(forKey: Self.checksKey), let c = try? JSONDecoder().decode([UUID: Date].self, from: data) { checks = c }
    }

    func record(_ id: UUID) -> ScheduleRecord? { records[id] }
    func lastCheck(_ id: UUID) -> Date? { checks[id] }

    func set(_ r: ScheduleRecord, for id: UUID) {
        guard records[id] != r else { return }
        records[id] = r
        save()
    }

    func markChecked(_ id: UUID, at date: Date) {
        checks[id] = date
        if let data = try? JSONEncoder().encode(checks) { SharedStore.defaults.set(data, forKey: Self.checksKey) }
    }

    func remove(_ id: UUID) {
        let hadRecord = records.removeValue(forKey: id) != nil
        let hadCheck = checks.removeValue(forKey: id) != nil
        if hadRecord || hadCheck { save() }
    }

    /// Drops records of flights that are gone or landed more than 30 days ago.
    func prune(flights: [Flight], now: Date = .now) {
        let keep = Set(flights.filter { now.timeIntervalSince($0.arrival.scheduled) < 30 * 86_400 }.map(\.id))
        let kept = records.filter { keep.contains($0.key) }
        checks = checks.filter { keep.contains($0.key) }
        guard kept.count != records.count else { return }
        records = kept
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(records) { SharedStore.defaults.set(data, forKey: Self.key) }
        if let data = try? JSONEncoder().encode(checks) { SharedStore.defaults.set(data, forKey: Self.checksKey) }
    }

    /// Screenshot runs with `-contrail.shot.schedule YES`: "VL 3" was booked 6 h 40 min earlier, and the change was seen
    /// 10 days before departure, so the card shows a retime with the US refund line.
    func seedForScreenshots(_ flights: [Flight], now: Date = .now) {
        guard let f = flights.first(where: { $0.number == "VL 3" && !$0.isFriend }) else { return }
        var booked = ScheduleWatch.snapshot(f, at: now.addingTimeInterval(-40 * 86_400))
        booked.departure = f.departure.scheduled.addingTimeInterval(-400 * 60)
        booked.arrival = f.arrival.scheduled.addingTimeInterval(-400 * 60)
        let latest = ScheduleWatch.snapshot(f, at: now)
        records[f.id] = ScheduleRecord(booked: booked, latest: latest, changedAt: f.departure.scheduled.addingTimeInterval(-10 * 86_400),
                                       alerted: nil)
    }
}
