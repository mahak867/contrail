import Foundation

// MARK: - Time and duration text

extension Fmt {
    /// "9:42 AM PST": a time that always names its zone.
    static func timeWithZone(_ d: Date, tz: TimeZone) -> String {
        "\(time(d, tz: tz)) \(tzAbbrev(d, tz: tz))"
    }

    /// Day offset with a real minus sign: "+1" or "−1".
    static func signedOffset(_ raw: String) -> String {
        raw.replacingOccurrences(of: "-", with: "\u{2212}")
    }

    /// Spoken day offset: "plus one day".
    static func spokenOffset(_ raw: String) -> String {
        let n = Int(raw.replacingOccurrences(of: "+", with: "")) ?? 0
        let days = abs(n)
        return "\(n > 0 ? "plus" : "minus") \(days) day\(days == 1 ? "" : "s")"
    }

    /// "42 minutes", "2 hours 5 minutes", "3 days": for VoiceOver.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let m = Int((abs(seconds) / 60).rounded())
        if m < 1 { return "less than a minute" }
        if m < 60 { return "\(m) minute\(m == 1 ? "" : "s")" }
        let h = m / 60, r = m % 60
        if h >= 48 { return "\(h / 24) days" }
        let hs = "\(h) hour\(h == 1 ? "" : "s")"
        return r == 0 ? hs : "\(hs) \(r) minute\(r == 1 ? "" : "s")"
    }

    /// "just now", "3 min ago", "2 h 05 min ago".
    static func agoText(_ seconds: TimeInterval) -> String {
        let m = Int((max(0, seconds) / 60).rounded())
        if m < 1 { return "just now" }
        if m < 60 { return "\(m) min ago" }
        if m < 24 * 60 { return "\(m / 60) h \(String(format: "%02d", m % 60)) min ago" }
        return "\(m / (24 * 60)) d ago"
    }
}

// MARK: - Freshness of a whole flight (for list rows)

extension Flight {
    /// Overall data age for a list row: nil when it is not worth mentioning.
    /// Only live flights that are close to departure or under way are judged.
    func rowFreshness(now: Date) -> (level: Freshness, age: TimeInterval)? {
        guard source == .live, let last = AccuracyBridge.lastConfirmation(self) else { return nil }
        let ph = FlightClock.phase(self, at: now)
        guard !ph.isFinished, ph != .arrived else { return nil }
        guard now >= departure.scheduled.addingTimeInterval(-24 * 3600) else { return nil }
        let age = now.timeIntervalSince(last)
        let level: Freshness = age < 900 ? .fresh : (age < 3600 ? .aging : .stale)
        return (level, age)
    }
}

// MARK: - Spoken summary

extension Flight {
    /// One sentence for VoiceOver, e.g. "BA 117, London to New York, departs 11:20 AM from gate B32,
    /// delayed 25 minutes, boarding in 40 minutes".
    func spokenSummary(now: Date = .now, detailed: Bool = false) -> String {
        let ph = FlightClock.phase(self, at: now)
        let dTZ = departure.airport.timeZone, aTZ = arrival.airport.timeZone
        func place(_ a: AirportRef) -> String { a.city.isEmpty ? a.code : a.city }
        var parts = ["\(number), \(place(departure.airport)) to \(place(arrival.airport))"]
        let arrivalZone = aTZ.identifier == dTZ.identifier ? "" : " \(Fmt.tzAbbrev(arrival.best, tz: aTZ))"

        switch ph {
        case .cancelled:
            parts.append("cancelled")
        case .diverted:
            parts.append("diverted\(divertedTo.map { " to \(place($0))" } ?? "")")
        case .arrived:
            parts.append("arrived at \(Fmt.time(arrival.best, tz: aTZ))\(arrivalZone)")
        case .landed:
            parts.append("landed, at the gate at \(Fmt.time(arrival.best, tz: aTZ))\(arrivalZone)")
        case .enRoute:
            parts.append("in the air, arrives \(Fmt.time(arrival.best, tz: aTZ))\(arrivalZone)")
        case .taxiOut:
            parts.append("taxiing, left the gate at \(Fmt.time(departure.best, tz: dTZ))")
        default:
            var dep = "departs \(Fmt.time(departure.best, tz: dTZ))"
            if let g = departure.gate { dep += " from gate \(g)" } else { dep += ", gate not published yet" }
            parts.append(dep)
        }

        if ph != .cancelled && ph != .diverted {
            let d = ph.hasDeparted ? arrival.delayMinutes : departure.delayMinutes
            if d >= 5 { parts.append("delayed \(Fmt.spokenDuration(Double(d) * 60))") }
            else if d <= -5 { parts.append("\(Fmt.spokenDuration(Double(-d) * 60)) early") }
            else { parts.append("on time") }
        }

        if let m = NextUpCard.nextMilestone(self, now: now) {
            parts.append("\(m.label.lowercased()) \(Fmt.spokenDuration(m.date.timeIntervalSince(now)))")
        }

        if detailed {
            if !ph.hasDeparted { parts.append("arrives \(Fmt.time(arrival.best, tz: aTZ))\(arrivalZone)") }
            if let g = arrival.gate { parts.append("arrival gate \(g)") }
            if let t = arrival.terminal { parts.append("arrival terminal \(t)") }
            if let b = arrival.baggageBelt { parts.append("baggage belt \(b)") }
        }
        if AccuracyBridge.isUnconfirmed(self, now: now) { parts.append("no recent update from the airline") }
        return parts.joined(separator: ", ")
    }
}
