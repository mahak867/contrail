import Foundation

/// Reuses formatters instead of building one per call. `Fmt.time` and friends run for every row, widget entry and
/// countdown tick, and `setLocalizedDateFormatFromTemplate` asks ICU to generate a pattern each time it is called,
/// so a fresh `DateFormatter` per label was the most expensive part of drawing a flight row.
/// Formatters are keyed by everything that changes their output (template, time zone, locale), so a change of
/// region or language simply misses the cache. DateFormatter and NumberFormatter are thread-safe for formatting
/// since iOS 7, and the dictionary itself is guarded by a lock, so widgets and background work can share it.
final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()

    private let lock = NSLock()
    private var dates: [String: DateFormatter] = [:]
    private var numbers: [String: NumberFormatter] = [:]
    /// A runaway set of keys (every time zone on earth) would only cost memory; start over past this.
    let limit: Int

    init(limit: Int = 256) { self.limit = limit }

    var count: Int { lock.lock(); defer { lock.unlock() }; return dates.count + numbers.count }

    /// A formatter for a localized template such as "jmm", in a time zone and locale.
    func date(template: String, tz: TimeZone, locale: Locale = .current) -> DateFormatter {
        let key = "t|\(template)|\(tz.identifier)|\(locale.identifier)"
        return date(key) {
            let f = DateFormatter()
            f.timeZone = tz
            f.locale = locale
            f.setLocalizedDateFormatFromTemplate(template)
            return f
        }
    }

    /// A formatter for a fixed pattern such as "yyyy-MM-dd" (POSIX locale, for machine-readable strings).
    func date(fixed format: String, tz: TimeZone) -> DateFormatter {
        let key = "f|\(format)|\(tz.identifier)"
        return date(key) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = tz
            f.dateFormat = format
            return f
        }
    }

    /// A decimal number formatter with the given fraction digits.
    func decimal(minFraction: Int, maxFraction: Int, locale: Locale = .current) -> NumberFormatter {
        let key = "\(minFraction)|\(maxFraction)|\(locale.identifier)"
        lock.lock(); defer { lock.unlock() }
        if let f = numbers[key] { return f }
        if numbers.count >= limit { numbers.removeAll() }
        let n = NumberFormatter()
        n.locale = locale
        n.numberStyle = .decimal
        n.minimumFractionDigits = minFraction
        n.maximumFractionDigits = maxFraction
        numbers[key] = n
        return n
    }

    private func date(_ key: String, make: () -> DateFormatter) -> DateFormatter {
        lock.lock(); defer { lock.unlock() }
        if let f = dates[key] { return f }
        if dates.count >= limit { dates.removeAll() }
        let f = make()
        dates[key] = f
        return f
    }
}
