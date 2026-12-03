import Foundation

/// A flight found in pasted text, a boarding pass, a calendar event or a CSV file, waiting for the user to confirm.
struct ImportCandidate: Identifiable, Hashable {
    var id = UUID()
    var number: String
    var date: Date?
    var from: AirportRef?
    var to: AirportRef?
    var departureTime: Date?
    var arrivalTime: Date?
    var seat: String?
    var cabin: String?
    var bookingCode: String?
    var airlineName: String?
    var aircraft: String?
    var registration: String?
    var notes: String?
    var source: String

    var summary: String {
        var s = number
        if let f = from, let t = to { s += "  \(f.code) → \(t.code)" }
        if let d = date ?? departureTime { s += "  ·  \(Fmt.dayYear(d, tz: from?.timeZone ?? .current))" }
        return s
    }
}

enum ImportParser {
    private static let db = AirportDatabase.shared

    // MARK: Free text (confirmation emails, itineraries, calendar notes)

    static func parseText(_ text: String, source: String = "Pasted text") -> [ImportCandidate] {
        let lines = text.components(separatedBy: .newlines)
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
        let flightRx = try! NSRegularExpression(pattern: "\\b((?:[A-Z][0-9]|[0-9][A-Z]|[A-Z]{2})[A-Z]?)\\s?-?\\s?([0-9]{1,4})\\b")
        let codeRx = try! NSRegularExpression(pattern: "\\b([A-Z]{3})\\b")
        let pnrRx = try! NSRegularExpression(pattern: "(?i)(?:confirmation|booking|record locator|pnr|reference)[^A-Z0-9]{0,20}([A-Z0-9]{6})\\b")
        let seatRx = try! NSRegularExpression(pattern: "(?i)seat[^0-9]{0,6}([0-9]{1,2}[A-K])\\b")

        func matches(_ rx: NSRegularExpression, _ s: String) -> [[String]] {
            rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
                (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
            }
        }

        let pnr = matches(pnrRx, text).first?[1]
        let ignore: Set<String> = ["THE", "AND", "FOR", "YOU", "ARE", "NOT", "PNR", "REF", "USD", "EUR", "GBP", "INR", "PM", "AM", "SEAT", "GATE", "VIA", "NEW", "TBA", "TBD", "ETA", "ETD", "UTC", "GMT"]
        var out: [ImportCandidate] = []
        var seen = Set<String>()
        var lastDate: Date?

        for (i, line) in lines.enumerated() {
            let range = NSRange(line.startIndex..., in: line)
            if let d = detector?.firstMatch(in: line, range: range)?.date { lastDate = d }
            for m in matches(flightRx, line.uppercased()) {
                let raw = m[1] + m[2]
                guard let parsed = FlightNumber.parse(raw), !ignore.contains(parsed.airline) else { continue }
                // Look at this line and the two around it for airport codes and a date.
                let window = lines[max(0, i - 2)...min(lines.count - 1, i + 2)].joined(separator: " ")
                let codes = matches(codeRx, window.uppercased()).map { $0[1] }.filter { !ignore.contains($0) }.compactMap { db.airport($0) }
                var unique: [AirportRef] = []
                for c in codes where !unique.contains(where: { $0.code == c.code }) { unique.append(c) }
                let hasContext = unique.count >= 2 || line.lowercased().contains("flight")
                guard hasContext else { continue }
                var date = lastDate
                if let d = detector?.matches(in: window, range: NSRange(window.startIndex..., in: window)).compactMap(\.date).first { date = d }
                let display = "\(parsed.airline) \(parsed.number)"
                let key = display + (date.map { DateParse.localDay($0, tz: .current) } ?? "")
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                out.append(ImportCandidate(number: display, date: date, from: unique.first, to: unique.count > 1 ? unique[1] : nil,
                                           departureTime: date, seat: matches(seatRx, window).first?[1], bookingCode: pnr, source: source))
            }
        }
        return out
    }

    // MARK: Boarding pass barcode (IATA BCBP, PDF417 / Aztec / QR)

    static func parseBoardingPass(_ raw: String, now: Date = .now) -> ImportCandidate? {
        let s = Array(raw)
        guard s.count >= 58, s[0] == "M" else { return nil }
        func field(_ a: Int, _ len: Int) -> String { String(s[a..<min(s.count, a + len)]).trimmingCharacters(in: .whitespaces) }
        let pnr = field(23, 7), from = field(30, 3), to = field(33, 3), carrier = field(36, 3)
        var flight = field(39, 5).filter(\.isNumber)
        while flight.hasPrefix("0") && flight.count > 1 { flight.removeFirst() }
        let julian = Int(field(44, 3)) ?? 0
        let cabinCode = field(47, 1)
        var seat = field(48, 4)
        while seat.hasPrefix("0") && seat.count > 2 { seat.removeFirst() }
        guard !flight.isEmpty, julian > 0 else { return nil }

        // The pass stores only the day of the year: pick the year that puts it closest to today.
        let cal = Calendar(identifier: .gregorian)
        let y = cal.component(.year, from: now)
        let dates = [y - 1, y, y + 1].compactMap { year -> Date? in
            guard let jan1 = cal.date(from: DateComponents(year: year, month: 1, day: 1)) else { return nil }
            return cal.date(byAdding: .day, value: julian - 1, to: jan1)
        }
        let date = dates.min { abs($0.timeIntervalSince(now)) < abs($1.timeIntervalSince(now)) }
        let cabins = ["F": "First", "A": "First", "J": "Business", "C": "Business", "D": "Business", "Z": "Business", "W": "Premium economy", "P": "Premium economy"]
        let name = field(2, 20).replacingOccurrences(of: "/", with: " ")
        return ImportCandidate(number: "\(carrier) \(flight)", date: date, from: db.airport(from), to: db.airport(to), seat: seat.isEmpty ? nil : seat,
                               cabin: cabins[cabinCode] ?? "Economy", bookingCode: pnr.isEmpty ? nil : pnr, notes: name.isEmpty ? nil : "Passenger: \(name)",
                               source: "Boarding pass")
    }

    // MARK: CSV (myFlightradar24, OpenFlights, Flighty, App in the Air exports, or a spreadsheet)

    static func parseCSV(_ text: String) -> [ImportCandidate] {
        let rows = csvRows(text)
        guard let header = rows.first?.map({ $0.lowercased().trimmingCharacters(in: .whitespaces) }) else { return [] }
        func col(_ names: [String]) -> Int? {
            for n in names { if let i = header.firstIndex(where: { $0 == n }) { return i } }
            for n in names { if let i = header.firstIndex(where: { $0.contains(n) }) { return i } }
            return nil
        }
        let cDate = col(["date", "departure date", "dep date"]), cFlight = col(["flight number", "flight_number", "flight", "flight no"])
        let cFrom = col(["from", "origin", "departure airport", "dep airport"]), cTo = col(["to", "destination", "arrival airport", "arr airport"])
        let cAirline = col(["airline"]), cSeat = col(["seat number", "seat"]), cClass = col(["flight class", "class", "cabin"])
        let cAircraft = col(["aircraft", "plane", "aircraft type"]), cReg = col(["registration", "tail"]), cDep = col(["dep time", "departure time", "gate departure (scheduled)"])
        let cNote = col(["note", "notes"])
        guard cFrom != nil, cTo != nil else { return [] }

        let df = ["yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "dd/MM/yyyy", "MM/dd/yyyy", "yyyy/MM/dd", "dd.MM.yyyy", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss"].map { f -> DateFormatter in
            let x = DateFormatter(); x.locale = Locale(identifier: "en_US_POSIX"); x.dateFormat = f; return x
        }
        func code(_ s: String) -> AirportRef? {
            if let a = db.airport(s.trimmingCharacters(in: .whitespaces)) { return a }
            let rx = try! NSRegularExpression(pattern: "\\b([A-Z]{3})\\b")
            for m in rx.matches(in: s, range: NSRange(s.startIndex..., in: s)) {
                if let r = Range(m.range(at: 1), in: s), let a = db.airport(String(s[r])) { return a }
            }
            return nil
        }

        return rows.dropFirst().compactMap { r in
            func v(_ i: Int?) -> String? { i.flatMap { $0 < r.count ? r[$0].trimmingCharacters(in: .whitespaces) : nil }.flatMap { $0.isEmpty ? nil : $0 } }
            guard let f = v(cFrom).flatMap(code), let t = v(cTo).flatMap(code) else { return nil }
            let tz = f.timeZone
            var date: Date?
            for d in df { d.timeZone = tz; if let s = v(cDate), let x = d.date(from: s) { date = x; break } }
            var dep: Date?
            if let s = v(cDep) {
                for d in df { d.timeZone = tz; if let x = d.date(from: s) { dep = x; break } }
                if dep == nil, let date, let hm = DateParse.parseHHMMSS(s + ":00") {
                    dep = Calendar.current.date(byAdding: .minute, value: hm, to: Calendar.current.startOfDay(for: date))
                }
            }
            let num = v(cFlight).map { FlightNumber.display($0) } ?? "—"
            return ImportCandidate(number: num, date: date, from: f, to: t, departureTime: dep ?? date, seat: v(cSeat), cabin: v(cClass),
                                   airlineName: v(cAirline), aircraft: v(cAircraft), registration: v(cReg), notes: v(cNote), source: "CSV import")
        }
    }

    static func csvRows(_ text: String) -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", inQuotes = false
        let sep: Character = text.prefix(2000).filter({ $0 == ";" }).count > text.prefix(2000).filter({ $0 == "," }).count ? ";" : ","
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            i += 1
            if inQuotes {
                if c == "\"" {
                    if i < chars.count && chars[i] == "\"" { field.append("\""); i += 1 } else { inQuotes = false }
                } else { field.append(c) }
            } else if c == "\"" { inQuotes = true }
            else if c == sep { row.append(field); field = "" }
            else if c == "\n" || c == "\r\n" { row.append(field); rows.append(row); row = []; field = "" }
            else if c == "\r" { continue }
            else { field.append(c) }
        }
        if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
        return rows.filter { !($0.count == 1 && $0[0].isEmpty) }
    }

    static func exportCSV(_ flights: [Flight]) -> String {
        func q(_ s: String?) -> String { "\"\((s ?? "").replacingOccurrences(of: "\"", with: "\"\""))\"" }
        var out = "Date,Flight number,From,To,Dep time,Arr time,Airline,Aircraft,Registration,Seat,Class,Dep terminal,Dep gate,Arr terminal,Arr gate,Delay min,Distance km,Note\n"
        for f in flights.sorted(by: { $0.departure.scheduled < $1.departure.scheduled }) {
            let dtz = f.departure.airport.timeZone, atz = f.arrival.airport.timeZone
            let cols = [DateParse.localDay(f.departure.scheduled, tz: dtz), f.number, f.departure.airport.code, f.arrival.airport.code,
                        DateParse.localMinute(f.departure.best, tz: dtz), DateParse.localMinute(f.arrival.best, tz: atz), f.airlineName,
                        f.aircraft?.model, f.aircraft?.registration, f.seat, f.cabin, f.departure.terminal, f.departure.gate,
                        f.arrival.terminal, f.arrival.gate, "\(f.departure.delayMinutes)", "\(Int(f.distanceKm))", f.notes]
            out += cols.map { q($0) }.joined(separator: ",") + "\n"
        }
        return out
    }
}
