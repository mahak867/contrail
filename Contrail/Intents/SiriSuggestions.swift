import AppIntents
import Foundation

// Siri suggestions on travel day: "Next flight" and "What's my gate" are donated once a day while you have a flight
// that day, so they show up in Spotlight, on the Lock Screen and in the Siri Suggestions widget when they're useful
// and not the rest of the year. Whether today is a travel day is pure, so the tests cover it.

enum TravelDay {
    /// How far ahead a departure still counts, so the evening before an early flight is a travel day too.
    static let lookAhead: TimeInterval = 12 * 3600

    /// True when one of your own flights (not a friend's) leaves today, leaves in the next 12 hours, or is in the air
    /// or just landed. Cancelled flights and ones that arrived more than an hour ago don't count.
    static func isTravelDay(_ flights: [Flight], now: Date, calendar: Calendar = .current) -> Bool {
        flights.contains { f in
            guard !f.isFriend else { return false }
            let ph = FlightClock.phase(f, at: now)
            if ph == .cancelled { return false }
            if f.arrival.best < now.addingTimeInterval(-3600) { return false }
            if ph.hasDeparted { return true }
            let dep = f.departure.best
            return calendar.isDate(dep, inSameDayAs: now) || (dep >= now && dep.timeIntervalSince(now) <= lookAhead)
        }
    }

    /// "2026-06-01" in the calendar's time zone: one donation per day.
    static func dayKey(_ now: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: now)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    /// Donate when today is a travel day and nothing was donated yet today.
    static func shouldDonate(_ flights: [Flight], now: Date, lastDonatedDay: String?, calendar: Calendar = .current) -> Bool {
        lastDonatedDay != dayKey(now, calendar: calendar) && isTravelDay(flights, now: now, calendar: calendar)
    }
}

enum SiriSuggestions {
    private static let donatedKey = "siri.donatedDay"

    /// Called after each refresh. `flights` should leave out the demo trip, which isn't a real journey.
    @MainActor static func donateIfTravelDay(_ flights: [Flight], now: Date = .now) {
        guard !ScreenshotScenario.isActive else { return }
        let defaults = SharedStore.defaults
        guard TravelDay.shouldDonate(flights, now: now, lastDonatedDay: defaults.string(forKey: donatedKey)) else { return }
        defaults.set(TravelDay.dayKey(now), forKey: donatedKey)
        Task.detached(priority: .utility) {
            _ = try? await IntentDonationManager.shared.donate(intent: NextFlightIntent())
            _ = try? await IntentDonationManager.shared.donate(intent: NextGateIntent())
        }
    }
}
