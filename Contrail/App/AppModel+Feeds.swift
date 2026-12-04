import Foundation

/// What a calendar-feed sync did, for the "Sync now" button to report.
struct FeedSyncReport {
    var feeds = 0
    var found = 0
    var added = 0
    var failed: [String] = []

    var message: String {
        if feeds == 0 { return String(localized: "No calendar feeds yet.") }
        var parts = [added == 0 ? String(localized: "Nothing new") : String(localized: "Added \(added) flights")]
        if found > 0 {
            let feedsText = String(localized: "\(feeds) feeds")
            parts.append(String(localized: "\(found) found in \(feedsText)"))
        }
        if !failed.isEmpty { parts.append(String(localized: "\(failed.count) couldn't be read")) }
        return parts.joined(separator: " · ")
    }
}

extension AppModel {
    /// Feeds look back this many days, so a long-running TripIt calendar doesn't dump years of old trips into Flights.
    private static let feedLookBackDays = 7
    private static let feedMaxAddsPerSync = 40

    /// webcal:// and webcals:// are https in practice.
    static func feedURL(_ raw: String) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = s.lowercased()
        if lower.hasPrefix("webcals://") { s = "https://" + String(s.dropFirst("webcals://".count)) }
        else if lower.hasPrefix("webcal://") { s = "https://" + String(s.dropFirst("webcal://".count)) }
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "https", url.host != nil else { return nil }
        return url
    }

    /// Downloads each subscribed calendar, reads its flights and adds the ones not already in your flights (matched by number and date).
    func syncCalendarFeeds() async {
        _ = await syncCalendarFeedsReporting()
    }

    func syncCalendarFeedsReporting() async -> FeedSyncReport {
        var report = FeedSyncReport()
        let feeds = settings.calendarFeeds
        report.feeds = feeds.count
        let cutoff = Date().addingTimeInterval(-Double(Self.feedLookBackDays) * 86400)
        for raw in feeds {
            guard let url = Self.feedURL(raw) else { report.failed.append(raw); continue }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            request.setValue("text/calendar, text/plain", forHTTPHeaderField: "Accept")
            let text: String
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { report.failed.append(raw); continue }
                // A calendar is a few hundred KB at most; refuse anything bigger rather than parse it.
                if data.count > 5_000_000 { report.failed.append(raw); continue }
                guard let t = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { report.failed.append(raw); continue }
                text = t
            } catch {
                report.failed.append(raw)
                continue
            }
            for c in ImportParser.parseICS(text) {
                guard c.number != "—", let day = c.date ?? c.departureTime, day >= cutoff else { continue }
                report.found += 1
                let present = myFlights.contains { $0.matches(number: c.number) && Calendar.current.isDate($0.departure.scheduled, inSameDayAs: day) }
                guard !present, report.added < Self.feedMaxAddsPerSync else { continue }
                if var f = await resolve(c) {
                    f.travelReason = f.travelReason ?? c.travelReason
                    add(f)
                    report.added += 1
                }
            }
        }
        return report
    }

    /// A flight from an import candidate, with the reason column carried across.
    func importedFlight(from c: ImportCandidate) -> Flight? {
        guard var f = flight(from: c) else { return nil }
        f.travelReason = f.travelReason ?? c.travelReason
        return f
    }
}
