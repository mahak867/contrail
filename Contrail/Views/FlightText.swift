import Foundation

// MARK: - Time and duration text

extension Fmt {
    /// Display name for a stored data-source label. Labels are saved in English; this shows them in the user's language.
    static func sourceName(_ s: String) -> String {
        switch s {
        case "You": return String(localized: "You")
        case "Import": return String(localized: "Import")
        case "Demo": return String(localized: "Demo")
        case "Boarding pass": return String(localized: "Boarding pass")
        case "Calendar": return String(localized: "Calendar")
        case "Calendar feed": return String(localized: "Calendar feed")
        case "Pasted text": return String(localized: "Pasted text")
        case "CSV import": return String(localized: "CSV import")
        case "Route search": return String(localized: "Route search")
        case "OpenSky ADS-B": return String(localized: "OpenSky ADS-B")
        case "Shortcut": return String(localized: "Shortcut")
        default: return s
        }
    }

    /// Cabin names are stored in English; this shows them in the user's language.
    static func cabinName(_ s: String) -> String {
        switch s.lowercased() {
        case "economy": return String(localized: "Economy")
        case "premium economy": return String(localized: "Premium economy")
        case "business": return String(localized: "Business")
        case "first": return String(localized: "First")
        default: return s
        }
    }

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
        return n > 0 ? String(localized: "plus \(days) days", comment: "VoiceOver: day offset of arrival date") : String(localized: "minus \(days) days", comment: "VoiceOver: day offset of arrival date")
    }

    /// "42 minutes", "2 hours 5 minutes", "3 days": for VoiceOver.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let m = Int((abs(seconds) / 60).rounded())
        if m < 1 { return String(localized: "less than a minute") }
        // Duration's units style gives correct plurals and word order in every language.
        if m >= 48 * 60 {
            return Duration.seconds((m / (24 * 60)) * 86_400).formatted(.units(allowed: [.days], width: .wide))
        }
        return Duration.seconds(m * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// "just now", "3 min ago", "2 h 05 min ago".
    static func agoText(_ seconds: TimeInterval) -> String {
        let m = Int((max(0, seconds) / 60).rounded())
        if m < 1 { return String(localized: "just now") }
        if m < 60 { return String(localized: "\(m) min ago", comment: "Relative time, minutes") }
        if m < 24 * 60 { return String(localized: "\(m / 60) h \(String(format: "%02d", m % 60)) min ago", comment: "Relative time, hours and zero-padded minutes") }
        return String(localized: "\(m / (24 * 60)) d ago", comment: "Relative time, days")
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
        var parts = [String(localized: "\(number), \(place(departure.airport)) to \(place(arrival.airport))", comment: "VoiceOver: flight number, origin city, destination city")]
        let arrivalZone = aTZ.identifier == dTZ.identifier ? "" : " \(Fmt.tzAbbrev(arrival.best, tz: aTZ))"
        let arrStr = "\(Fmt.time(arrival.best, tz: aTZ))\(arrivalZone)"

        switch ph {
        case .cancelled:
            parts.append(String(localized: "cancelled"))
        case .diverted:
            if let to = divertedTo { parts.append(String(localized: "diverted to \(place(to))")) } else { parts.append(String(localized: "diverted")) }
        case .arrived:
            parts.append(String(localized: "arrived at \(arrStr)"))
        case .landed:
            parts.append(String(localized: "landed, at the gate at \(arrStr)"))
        case .enRoute:
            parts.append(String(localized: "in the air, arrives \(arrStr)"))
        case .taxiOut:
            parts.append(String(localized: "taxiing, left the gate at \(Fmt.time(departure.best, tz: dTZ))"))
        default:
            let t = Fmt.time(departure.best, tz: dTZ)
            if let g = departure.gate { parts.append(String(localized: "departs \(t) from gate \(g)")) }
            else { parts.append(String(localized: "departs \(t), gate not published yet")) }
        }

        if ph != .cancelled && ph != .diverted {
            let d = ph.hasDeparted ? arrival.delayMinutes : departure.delayMinutes
            if d >= 5 { parts.append(String(localized: "delayed \(Fmt.spokenDuration(Double(d) * 60))")) }
            else if d <= -5 { parts.append(String(localized: "\(Fmt.spokenDuration(Double(-d) * 60)) early")) }
            else { parts.append(String(localized: "on time")) }
        }

        if let m = NextUpCard.nextMilestone(self, now: now) {
            parts.append(m.spoken(Fmt.spokenDuration(m.date.timeIntervalSince(now))))
        }

        if detailed {
            if !ph.hasDeparted { parts.append(String(localized: "arrives \(arrStr)")) }
            if let g = arrival.gate { parts.append(String(localized: "arrival gate \(g)")) }
            if let t = arrival.terminal { parts.append(String(localized: "arrival terminal \(t)")) }
            if let b = arrival.baggageBelt { parts.append(String(localized: "baggage belt \(b)")) }
        }
        if AccuracyBridge.isUnconfirmed(self, now: now) { parts.append(String(localized: "no recent update from the airline")) }
        return parts.joined(separator: ", ")
    }
}
