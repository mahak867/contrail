import Foundation

/// The iPhone's alert categories (`NotificationPolicy.Category`, which only the iPhone app compiles), named again
/// here so the watch can give each its own long-look notification. A unit test keeps the two lists identical.
enum WatchNotificationCategory: String, CaseIterable {
    case gate = "contrail.alert.gate"
    case delay = "contrail.alert.delay"
    case boarding = "contrail.alert.boarding"
    case cancelled = "contrail.alert.cancelled"
    case diverted = "contrail.alert.diverted"
    case combined = "contrail.alert.combined"
    case general = "contrail.alert.general"
}

extension Flight {
    /// The departure gate before the latest move, from the gate log (nil when the gate never moved).
    var previousDepartureGate: String? {
        let dep = (gateLog ?? []).filter { $0.side == "dep" }.sorted { $0.at < $1.at }
        guard dep.count > 1 else { return nil }
        let before = dep[dep.count - 2].gate
        return WatchPushPolicy.normalized(before) == WatchPushPolicy.normalized(departure.gate) ? nil : before
    }
}

/// What the watch's long-look notification shows: the alert's own words, then the fact to act on drawn big (the new
/// gate with the old one struck through, the new time, the belt), the walk when it is known and a matching tap.
/// Built from the notification and the flight the watch already holds; nothing is fetched.
struct WatchNotificationModel: Equatable {
    enum Style: Equatable { case gate, boarding, delay, landed, cancelled, diverted, general }

    var style: Style
    var title: String
    var body: String
    var number: String?
    var route: String?
    var tileTitle: String?
    var tileValue: String?
    var terminal: String?
    /// The gate before the change, shown struck through.
    var oldValue: String?
    /// Minutes from the arrival gate of your previous leg to this gate, when the iPhone timed it.
    var walkMinutes: Int?
    var walkSymbol: String?
    /// "Departs 14:05" / "Lands 09:40", in the airport's time.
    var timeLine: String?
    /// "45m late" / "10m early".
    var delayText: String?
    var haptic: WatchAlertKind?

    static func make(category: String, title: String, body: String, flight f: Flight?, flights: [Flight] = [],
                     info: [String: WatchFlightInfo] = [:], now: Date) -> WatchNotificationModel {
        let cat = WatchNotificationCategory(rawValue: category) ?? .general
        var m = WatchNotificationModel(style: .general, title: title, body: body)
        guard let f else { return m }
        let stage = WatchStage(FlightClock.phase(f, at: now))
        m.number = f.number
        m.route = "\(f.departure.airport.code) → \(f.arrival.airport.code)"
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        switch cat {
        case .gate:
            m.style = .gate
            m.tileTitle = String(localized: "GATE")
            m.tileValue = f.departure.gate
            m.terminal = f.departure.terminal
            m.oldValue = f.previousDepartureGate
            m.haptic = .gateChange
        case .boarding:
            m.style = .boarding
            m.tileTitle = String(localized: "GATE")
            m.tileValue = f.departure.gate
            m.terminal = f.departure.terminal
            m.haptic = .boarding
        case .delay:
            m.style = .delay
            m.tileTitle = String(localized: "GATE")
            m.tileValue = f.departure.gate
            m.terminal = f.departure.terminal
            m.delayText = Fmt.delay(f.departure.delayMinutes)
            m.haptic = f.departure.delayMinutes > 0 ? .delayWorse : .delayBetter
        case .cancelled:
            m.style = .cancelled
            m.haptic = .cancelled
        case .diverted:
            m.style = .diverted
            m.tileTitle = String(localized: "NOW TO")
            m.tileValue = f.divertedTo?.code
            m.haptic = .diverted
        case .combined, .general:
            if stage == .landed {
                m.style = .landed
                if let g = f.arrival.gate {
                    m.tileTitle = String(localized: "ARR GATE"); m.tileValue = g; m.terminal = f.arrival.terminal
                } else if let b = f.arrival.baggageBelt {
                    m.tileTitle = String(localized: "BELT"); m.tileValue = b
                }
                m.haptic = .landed
            } else if stage < .departed, f.departure.gate != nil {
                m.tileTitle = String(localized: "GATE"); m.tileValue = f.departure.gate; m.terminal = f.departure.terminal
            }
        }
        if m.style == .landed {
            m.timeLine = String(localized: "Landed \(Fmt.time(FlightClock.landing(f), tz: aTZ))", comment: "Notification: landing time in the arrival airport's time")
        } else if stage >= .departed, stage != .cancelled {
            m.timeLine = String(localized: "Lands \(Fmt.time(FlightClock.landing(f), tz: aTZ))", comment: "Inline complication: landing time")
        } else if stage != .cancelled {
            m.timeLine = String(localized: "Departs \(Fmt.time(f.departure.best, tz: dTZ))", comment: "Notification: departure time in the departure airport's time")
            if m.delayText == nil, abs(f.departure.delayMinutes) >= 5 { m.delayText = Fmt.delay(f.departure.delayMinutes) }
        }
        if m.style == .gate || m.style == .boarding || m.style == .delay, let c = connection(into: f, flights: flights, info: info) {
            m.walkMinutes = c.walkMinutes
            m.walkSymbol = c.walkSymbol
        }
        return m
    }

    init(style: Style, title: String, body: String) {
        self.style = style
        self.title = title
        self.body = body
    }

    /// The connection whose next flight is `f`: the walk from your previous leg's arrival gate to this one.
    static func connection(into f: Flight, flights: [Flight], info: [String: WatchFlightInfo]) -> WatchConnection? {
        for other in flights where other.id != f.id && !other.isFriend {
            if let c = info[other.id.uuidString]?.connection, f.matches(number: c.nextNumber),
               other.arrival.airport.code == f.departure.airport.code { return c }
        }
        return nil
    }

    /// "Gate to gate 12m": the walk line, when known.
    var walkText: String? {
        guard let w = walkMinutes else { return nil }
        return String(localized: "Gate to gate \(Fmt.duration(Double(w) * 60))", comment: "Walking time between two gates, e.g. Gate to gate 12m")
    }
}
