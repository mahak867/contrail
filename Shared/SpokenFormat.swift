import Foundation

/// Text for VoiceOver. The screen shows compact forms ("2h 05m", "25m late", "GMT+5:30", "0:42:10") that read badly
/// aloud ("25m" can come out as "25 metres"); these say the same things in words. In Shared so the widgets and the
/// Live Activity speak the same way as the app.
extension Fmt {
    /// "42 minutes", "2 hours, 5 minutes", "3 days": for VoiceOver.
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let m = Int((abs(seconds) / 60).rounded())
        if m < 1 { return String(localized: "less than a minute") }
        // Duration's units style gives correct plurals and word order in every language.
        if m >= 48 * 60 {
            return Duration.seconds((m / (24 * 60)) * 86_400).formatted(.units(allowed: [.days], width: .wide))
        }
        return Duration.seconds(m * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// "25 minutes late", "10 minutes early" or "on time": `delay` in words, with the same 5-minute threshold.
    static func spokenDelay(_ minutes: Int) -> String {
        if minutes >= 5 { return String(localized: "\(spokenDuration(Double(minutes) * 60)) late") }
        if minutes <= -5 { return String(localized: "\(spokenDuration(Double(-minutes) * 60)) early") }
        return String(localized: "on time")
    }

    /// "in 2 hours, 5 minutes", "3 minutes ago" or "now": `relative` in words.
    static func spokenRelative(_ d: Date, now: Date) -> String {
        let s = d.timeIntervalSince(now)
        if abs(s) < 60 { return String(localized: "now", comment: "Relative time: right now") }
        return s > 0 ? String(localized: "in \(spokenDuration(s))", comment: "Relative time in the future, e.g. in 2h 05m")
                     : String(localized: "\(spokenDuration(s)) ago", comment: "Relative time in the past, e.g. 2h 05m ago")
    }

    /// A time zone's name in words ("Pacific Time", "India Standard Time"); abbreviations such as "GMT+5:30" read badly.
    static func spokenZone(_ tz: TimeZone, at d: Date, locale: Locale = .current) -> String {
        if let generic = tz.localizedName(for: .generic, locale: locale), !generic.isEmpty { return generic }
        let style: NSTimeZone.NameStyle = tz.isDaylightSavingTime(for: d) ? .daylightSaving : .standard
        if let name = tz.localizedName(for: style, locale: locale), !name.isEmpty { return name }
        return tzAbbrev(d, tz: tz)
    }

    /// A local clock time with its zone in words: "9:42 AM London time" when the place is known, otherwise
    /// "9:42 AM Pacific Time".
    static func spokenTime(_ d: Date, tz: TimeZone, place: String? = nil, locale: Locale = .current) -> String {
        let t = time(d, tz: tz)
        if let place, !place.isEmpty {
            return String(localized: "\(t) \(place) time", comment: "VoiceOver: a clock time and the place whose local time it is, e.g. 9:42 AM London time")
        }
        return "\(t) \(spokenZone(tz, at: d, locale: locale))"
    }

    /// How far a time has moved from the schedule, for VoiceOver: "25 minutes late, was 9:10 AM", or nil when it moved
    /// less than 5 minutes (the screen strikes the old time through; this says it).
    static func spokenShift(scheduled: Date, best: Date, tz: TimeZone) -> String? {
        let minutes = Int((best.timeIntervalSince(scheduled) / 60).rounded())
        guard abs(minutes) >= 5 else { return nil }
        return String(localized: "\(spokenDelay(minutes)), was \(time(scheduled, tz: tz))", comment: "VoiceOver: e.g. 25 minutes late, was 9:10 AM")
    }

    /// A measurement with its unit in words ("450 knots", "34,000 feet", "6 miles"), where the screen shows "kt", "ft", "mi".
    static func spokenMeasurement(_ value: Double, _ unit: Dimension, locale: Locale = .current) -> String {
        let n = NumberFormatter()
        n.locale = locale
        n.numberStyle = .decimal
        n.maximumFractionDigits = 0
        let f = MeasurementFormatter()
        f.locale = locale
        f.unitOptions = .providedUnit
        f.unitStyle = .long
        f.numberFormatter = n
        return f.string(from: Measurement(value: value, unit: unit))
    }
}
