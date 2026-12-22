import Foundation

/// What an airline may owe a passenger when a flight is badly delayed or cancelled.
///
/// Rules as of December 2026, from the regulators' own summaries:
/// - India: DGCA CAR Section 3, Series M, Part IV (domestic flights).
/// - EU: Regulation (EC) 261/2004 (the 2026 revision applies from mid-2027, so the current rules still hold).
/// - UK: UK261 as published by the Civil Aviation Authority.
/// - US: DOT refund rule (significant delay is 3 h domestic, 6 h international).
///
/// Pure and conservative: every amount is "up to", and every result carries the
/// extraordinary-circumstances caveat. This is a guide, not legal advice.
enum PassengerRights {
    enum Regime: String, CaseIterable, Hashable {
        case dgca, eu261, uk261, usDOT

        var title: String {
            switch self {
            case .dgca: return String(localized: "India (DGCA)")
            case .eu261: return String(localized: "EU rules (EU261)")
            case .uk261: return String(localized: "UK rules (UK261)")
            case .usDOT: return String(localized: "US refund rules (DOT)")
            }
        }

        var source: String {
            switch self {
            case .dgca: return "DGCA CAR Section 3, Series M, Part IV"
            case .eu261: return "Regulation (EC) 261/2004"
            case .uk261: return "UK261 (Civil Aviation Authority)"
            case .usDOT: return "US DOT refund rule"
            }
        }
    }

    /// One regime's verdict for one flight.
    struct Finding: Hashable {
        var regime: Regime
        /// Short line in bold, e.g. "Up to €600 compensation".
        var headline: String
        /// Plain-language entitlements, most valuable first.
        var items: [String]
        /// Compensation ceiling in the regime's currency, when there is one.
        var amount: Int?
        var currency: String?
    }

    /// The facts the rules depend on, pulled out of a flight so the logic is easy to test.
    struct Situation: Hashable {
        var cancelled: Bool
        /// Best-known arrival delay in minutes (positive = late).
        var arrivalDelay: Int
        /// Best-known departure delay in minutes.
        var departureDelay: Int
        /// Great-circle distance between the scheduled airports.
        var distanceKm: Double
        /// Scheduled gate-to-gate time in minutes.
        var blockMinutes: Int
        var fromCountry: String
        var toCountry: String
        /// ISO 3166 alpha-2 home country of the operating airline, when known.
        var airlineCountry: String?
        /// How long before the scheduled departure the cancellation was announced, when known.
        var cancellationNoticeHours: Double?
        /// Scheduled departure hour in the departure airport's local time (0–23).
        var departureLocalHour: Int
    }

    // MARK: Regions

    /// EU member states plus Iceland, Norway and Switzerland, which also apply EU261. Names as in the airport database.
    static let euCountries: Set<String> = [
        "Austria", "Belgium", "Bulgaria", "Croatia", "Cyprus", "Czech Republic", "Denmark", "Estonia", "Finland", "France",
        "Germany", "Greece", "Hungary", "Ireland", "Italy", "Latvia", "Lithuania", "Luxembourg", "Malta", "Netherlands",
        "Poland", "Portugal", "Romania", "Slovakia", "Slovenia", "Spain", "Sweden",
        "Iceland", "Norway", "Switzerland",
        // Outermost regions that are part of the EU.
        "Guadeloupe", "Martinique", "French Guiana", "Reunion", "Mayotte"
    ]
    /// The same set as ISO codes, for airline home countries.
    static let euAirlineCountries: Set<String> = [
        "AT", "BE", "BG", "HR", "CY", "CZ", "DK", "EE", "FI", "FR", "DE", "GR", "HU", "IE", "IT", "LV", "LT", "LU", "MT", "NL",
        "PL", "PT", "RO", "SK", "SI", "ES", "SE", "IS", "NO", "CH"
    ]
    static let ukCountries: Set<String> = ["United Kingdom"]
    static let usCountries: Set<String> = ["United States", "Puerto Rico", "Guam", "Virgin Islands", "American Samoa", "Northern Mariana Islands"]

    // MARK: Entry points

    /// Delay at which any of the regimes starts to matter. Below this the card stays hidden.
    static let minimumDelay = 120

    static func situation(for f: Flight) -> Situation {
        let km = GeoMath.distanceKm(f.departure.airport.coordinate, f.arrival.airport.coordinate)
        let block = max(1, Int((f.arrival.scheduled.timeIntervalSince(f.departure.scheduled) / 60).rounded()))
        var notice: Double?
        if f.phase == .cancelled, let ev = f.events.filter({ $0.kind == .cancelled }).map(\.date).min() {
            notice = f.departure.scheduled.timeIntervalSince(ev) / 3600
        }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = f.departure.airport.timeZone
        let airline = AirlineDirectory.airline(iata: f.operatingNumber.flatMap { FlightNumber.parse($0)?.airline } ?? f.airlineIATA)
        return Situation(cancelled: f.phase == .cancelled,
                         arrivalDelay: f.arrival.delayMinutes,
                         departureDelay: f.departure.delayMinutes,
                         distanceKm: km,
                         blockMinutes: block,
                         fromCountry: f.departure.airport.country,
                         toCountry: f.arrival.airport.country,
                         airlineCountry: airline?.country,
                         cancellationNoticeHours: notice,
                         departureLocalHour: cal.component(.hour, from: f.departure.scheduled))
    }

    /// Every regime that covers this flight and gives the passenger something right now. Empty when nothing applies.
    static func assess(_ f: Flight) -> [Finding] {
        guard !f.isFriend else { return [] }
        return assess(situation(for: f))
    }

    static func assess(_ s: Situation) -> [Finding] {
        guard s.cancelled || max(s.arrivalDelay, s.departureDelay) >= minimumDelay else { return [] }
        return [dgca(s), eu(s), uk(s), us(s)].compactMap { $0 }
    }

    // MARK: India

    static func dgca(_ s: Situation) -> Finding? {
        guard s.fromCountry == "India", s.toCountry == "India" else { return nil }
        var items: [String] = []
        var amount: Int?
        if s.cancelled {
            items.append(String(localized: "An alternate flight or a full refund, your choice."))
            let cap = s.blockMinutes <= 60 ? 5_000 : (s.blockMinutes <= 120 ? 7_500 : 10_000)
            switch s.cancellationNoticeHours {
            case let h? where h >= 24:
                items.append(String(localized: "No cash compensation, because the cancellation was announced at least 24 hours ahead."))
            case let h?:
                amount = cap
                items.append(String(localized: "Compensation of up to ₹\(cap.formatted()), or your one-way basic fare plus fuel charge if that is lower, because you were told \(max(0, Int(h.rounded()))) hours ahead."))
            case nil:
                amount = cap
                items.append(String(localized: "Compensation of up to ₹\(cap.formatted()) if you were told less than 24 hours ahead (capped at your one-way basic fare plus fuel charge)."))
            }
            items.append(String(localized: "Meals and refreshments while you wait at the airport for the replacement flight."))
        } else {
            let mealAt = s.blockMinutes <= 150 ? 120 : (s.blockMinutes <= 300 ? 180 : 240)
            if s.departureDelay >= mealAt {
                items.append(String(localized: "Free meals and refreshments, owed from \(mealAt / 60) hours of delay on a flight of this length."))
            }
            if s.departureDelay > 360 {
                items.append(String(localized: "An alternate flight within 6 hours or a full refund, unless the new time was announced more than 24 hours before departure."))
            }
            let overnight = s.departureLocalHour >= 20 || s.departureLocalHour < 3
            if s.departureDelay > 24 * 60 || (overnight && s.departureDelay > 360) {
                items.append(String(localized: "A hotel with transfers if you need one."))
            }
            items.append(String(localized: "Delays alone carry no cash compensation in India."))
        }
        guard items.count > (s.cancelled ? 0 : 1) else { return nil }
        let headline = amount.map { String(localized: "Up to ₹\($0.formatted()) compensation") }
            ?? (s.cancelled ? String(localized: "Refund or a new flight") : String(localized: "Care while you wait"))
        return Finding(regime: .dgca, headline: headline, items: items, amount: amount, currency: amount == nil ? nil : "INR")
    }

    // MARK: EU and UK

    enum EuropeBand: Int { case short, medium, long }

    static func band(distanceKm km: Double, intraRegion: Bool) -> EuropeBand {
        if km <= 1500 { return .short }
        if intraRegion || km <= 3500 { return .medium }
        return .long
    }

    /// Full compensation per distance band (short, medium, long).
    static let euAmounts = [250, 400, 600]
    static let ukAmounts = [220, 350, 520]

    static func eu(_ s: Situation) -> Finding? {
        let fromEU = euCountries.contains(s.fromCountry), toEU = euCountries.contains(s.toCountry)
        let euCarrier = s.airlineCountry.map { euAirlineCountries.contains($0) } ?? false
        guard fromEU || (toEU && euCarrier) else { return nil }
        let band = band(distanceKm: s.distanceKm, intraRegion: fromEU && toEU)
        let full = euAmounts[band.rawValue]
        return europe(s, regime: .eu261, band: band, full: full, reduced: band == .long ? 300 : nil, symbol: "€")
    }

    static func uk(_ s: Situation) -> Finding? {
        let fromUK = ukCountries.contains(s.fromCountry), toUK = ukCountries.contains(s.toCountry)
        let ukOrEUCarrier = s.airlineCountry.map { $0 == "GB" || euAirlineCountries.contains($0) } ?? false
        // A flight from the EU to the UK is already covered by EU261; UK261 covers departures from the UK
        // and arrivals in the UK from elsewhere on a UK or EU airline.
        guard fromUK || (toUK && ukOrEUCarrier && !euCountries.contains(s.fromCountry)) else { return nil }
        let band = band(distanceKm: s.distanceKm, intraRegion: fromUK && toUK)
        let full = ukAmounts[band.rawValue]
        return europe(s, regime: .uk261, band: band, full: full, reduced: band == .long ? 260 : nil, symbol: "£")
    }

    private static func europe(_ s: Situation, regime: Regime, band: EuropeBand, full: Int, reduced: Int?, symbol: String) -> Finding? {
        var items: [String] = []
        var amount: Int?
        let currency = symbol == "€" ? "EUR" : "GBP"
        if s.cancelled {
            items.append(String(localized: "A refund or a new flight, your choice."))
            if let h = s.cancellationNoticeHours, h >= 14 * 24 {
                items.append(String(localized: "No compensation, because the cancellation was announced at least 14 days ahead."))
            } else {
                amount = full
                items.append(String(localized: "Compensation of up to \(symbol)\(full) unless you were told 14 or more days ahead. It can be lower if the new flight gets you there close to the original time."))
            }
        } else {
            if s.arrivalDelay >= 180 {
                let value = (s.arrivalDelay < 240 ? reduced : nil) ?? full
                amount = value
                items.append(String(localized: "Compensation of up to \(symbol)\(value) for arriving \(s.arrivalDelay / 60) hours or more late."))
            }
            if s.departureDelay >= 300 {
                items.append(String(localized: "A full refund if you choose not to fly, after 5 hours of delay."))
            }
        }
        let careAt = [120, 180, 240][band.rawValue]
        if s.cancelled || s.departureDelay >= careAt {
            items.append(String(localized: "Meals, refreshments and a way to contact people while you wait, and a hotel if you have to stay overnight."))
        }
        guard !items.isEmpty else { return nil }
        let headline = amount.map { String(localized: "Up to \(symbol)\($0) compensation") }
            ?? (s.cancelled ? String(localized: "Refund or a new flight") : String(localized: "Care while you wait"))
        return Finding(regime: regime, headline: headline, items: items, amount: amount, currency: amount == nil ? nil : currency)
    }

    // MARK: United States

    static func us(_ s: Situation) -> Finding? {
        let fromUS = usCountries.contains(s.fromCountry), toUS = usCountries.contains(s.toCountry)
        guard fromUS || toUS else { return nil }
        let domestic = fromUS && toUS
        let threshold = domestic ? 180 : 360
        if s.cancelled {
            return Finding(regime: .usDOT, headline: String(localized: "Cash refund if you don't fly"),
                           items: [String(localized: "A full refund to your original payment if you turn down the rebooking or travel credit, whatever the reason for the cancellation."),
                                   String(localized: "Card refunds are due within 7 business days.")],
                           amount: nil, currency: nil)
        }
        guard s.arrivalDelay >= threshold else { return nil }
        return Finding(regime: .usDOT, headline: String(localized: "Cash refund if you don't fly"),
                       items: [domestic
                               ? String(localized: "A full refund if you decide not to travel, because the delay is 3 hours or more on a domestic flight.")
                               : String(localized: "A full refund if you decide not to travel, because the delay is 6 hours or more on an international flight."),
                               String(localized: "US rules don't require cash compensation for delays.")],
                       amount: nil, currency: nil)
    }

    // MARK: Claim text

    /// A neutral summary the passenger can paste into an airline's claim form. Never includes seat or booking code.
    static func claimSummary(_ f: Flight, findings: [Finding]) -> String {
        let dTZ = f.departure.airport.timeZone, aTZ = f.arrival.airport.timeZone
        func t(_ d: Date, _ tz: TimeZone) -> String {
            let fmt = DateFormatter()
            fmt.locale = Locale(identifier: "en_GB")
            fmt.timeZone = tz
            fmt.dateFormat = "d MMM yyyy, HH:mm"
            return fmt.string(from: d)
        }
        var lines = [
            "Flight \(f.number), \(f.departure.airport.code) to \(f.arrival.airport.code)",
            "Scheduled departure: \(t(f.departure.scheduled, dTZ)) local",
        ]
        if f.phase == .cancelled {
            lines.append("Status: cancelled")
        } else {
            lines.append("Scheduled arrival: \(t(f.arrival.scheduled, aTZ)) local")
            lines.append("\(f.arrival.actual == nil ? "Expected" : "Actual") arrival: \(t(f.arrival.best, aTZ)) local (\(f.arrival.delayMinutes) minutes late)")
        }
        if !findings.isEmpty {
            lines.append("Rules that may apply: " + findings.map(\.regime.source).joined(separator: "; "))
        }
        lines.append("I request the care, refund and compensation these rules provide.")
        return lines.joined(separator: "\n")
    }
}
