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
    /// Read from a Reason / Flight reason column when the file has one.
    var travelReason: TravelReason?
    var source: String
    /// Fields the on-device model filled in (see `SmartImport`); the review list marks them as suggested.
    var suggested: Set<SuggestedField> = []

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

    // Built once and shared: a calendar scan reads every event of the year through `parseText`, and building a date
    // detector and four patterns for each one cost more than the reading. Both kinds are safe to share across threads.
    private static let textDateDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue)
    private static let textFlightRx = try! NSRegularExpression(pattern: "\\b((?:[A-Z][0-9]|[0-9][A-Z]|[A-Z]{2})[A-Z]?)\\s?-?\\s?([0-9]{1,4})\\b")
    private static let textCodeRx = try! NSRegularExpression(pattern: "\\b([A-Z]{3})\\b")
    private static let textPNRRx = try! NSRegularExpression(pattern: "(?i)(?:confirmation|booking|record locator|pnr|reference)[^A-Z0-9]{0,20}([A-Z0-9]{6})\\b")
    private static let textSeatRx = try! NSRegularExpression(pattern: "(?i)seat[^0-9]{0,6}([0-9]{1,2}[A-K])\\b")

    static func parseText(_ text: String, source: String = "Pasted text") -> [ImportCandidate] {
        let lines = text.components(separatedBy: .newlines)
        let detector = textDateDetector
        let flightRx = textFlightRx
        let codeRx = textCodeRx
        let pnrRx = textPNRRx
        let seatRx = textSeatRx

        func matches(_ rx: NSRegularExpression, _ s: String) -> [[String]] {
            rx.matches(in: s, range: NSRange(s.startIndex..., in: s)).map { m in
                (0..<m.numberOfRanges).map { i in Range(m.range(at: i), in: s).map { String(s[$0]) } ?? "" }
            }
        }

        let pnr = matches(pnrRx, text).first?[1]
        let ignore: Set<String> = ["THE", "AND", "FOR", "YOU", "ARE", "NOT", "PNR", "REF", "USD", "EUR", "GBP", "INR", "PM", "AM", "SEAT", "GATE", "VIA", "NEW", "TBA", "TBD", "ETA", "ETD", "UTC", "GMT",
                                    // English words that are also airport codes
                                    "BUT", "SET", "ALL", "TOO", "KEY", "NON"]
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

    /// First leg of a boarding-pass barcode, or nil when the payload is not a valid BCBP. See `BoardingPass.parse`.
    static func parseBoardingPass(_ raw: String, now: Date = .now) -> ImportCandidate? {
        parseBoardingPassLegs(raw, now: now).first
    }

    /// Every leg of a boarding-pass barcode (1 to 4). The passenger name is validated and dropped, never kept.
    static func parseBoardingPassLegs(_ raw: String, now: Date = .now) -> [ImportCandidate] {
        guard case .success(let pass) = BoardingPass.parse(raw, now: now) else { return [] }
        return pass.legs.map(\.candidate)
    }

    // MARK: CSV (myFlightradar24, OpenFlights, App in the Air, FlightMemory, Logmyflight, JetLovers, Flighty or a spreadsheet)

    private static let codeRx = try! NSRegularExpression(pattern: "\\b([A-Z]{3,4})\\b")
    private static let dateFormats = [
        "yyyy-MM-dd", "yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy/MM/dd",
        "dd/MM/yyyy", "dd/MM/yyyy HH:mm", "MM/dd/yyyy", "MM/dd/yyyy HH:mm", "dd.MM.yyyy", "dd.MM.yyyy HH:mm", "dd-MM-yyyy",
        "d MMM yyyy", "dd MMM yyyy", "d MMMM yyyy", "MMM d, yyyy", "MMMM d, yyyy", "dd-MMM-yy", "dd-MMM-yyyy", "EEE, d MMM yyyy", "yyyyMMdd"
    ]

    /// The CSV date formatters for one time zone. Each import builds its own set per zone, once: a formatter shared
    /// between imports and moved from zone to zone for every row was slow (each move rebuilds it) and unsafe when two
    /// imports ran at once.
    static func dateFormatters(in tz: TimeZone) -> [DateFormatter] {
        dateFormats.map { f in
            let x = DateFormatter()
            x.locale = Locale(identifier: "en_US_POSIX")
            x.timeZone = tz
            x.dateFormat = f
            return x
        }
    }

    /// A flight list is a few hundred KB at most; a bigger file is not one, and is not read into memory.
    static let maxCSVBytes = 10_000_000

    /// The flights in a CSV logbook file, or nil when the file can't be read. Safe to call off the main thread.
    static func readCSVFile(at url: URL) -> [ImportCandidate]? {
        let ok = url.startAccessingSecurityScopedResource()
        defer { if ok { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxCSVBytes, let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return parseCSV(text)
    }

    /// Pulls an airport out of "LHR", "EGLL", "LHR/EGLL" or "London Heathrow (LHR/EGLL)". Brackets win over loose words.
    static func airport(in raw: String) -> AirportRef? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        var scopes: [String] = []
        if let open = s.lastIndex(of: "("), let close = s[open...].firstIndex(of: ")") { scopes.append(String(s[s.index(after: open)..<close])) }
        scopes.append(s)
        for scope in scopes {
            let bare = scope.trimmingCharacters(in: .whitespaces)
            if bare.count == 3 || bare.count == 4, !bare.contains(" "), let a = db.airport(bare) { return a }
            for m in codeRx.matches(in: scope, range: NSRange(scope.startIndex..., in: scope)) {
                if let r = Range(m.range(at: 1), in: scope), let a = db.airport(String(scope[r])) { return a }
            }
        }
        return nil
    }

    /// OpenFlights uses B/L/C/O, myFlightradar24 and others use words or 1/2/3.
    static func travelReason(from raw: String?) -> TravelReason? {
        guard let t = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !t.isEmpty else { return nil }
        switch t {
        case "b", "2": return .business
        case "l", "p", "1": return .personal
        case "c", "3": return .crew
        default: break
        }
        if t.contains("business") || t.contains("work") || t.contains("commerc") { return .business }
        if t.contains("crew") || t.contains("duty") || t.contains("pilot") || t.contains("cabin crew") { return .crew }
        if t.contains("leisure") || t.contains("personal") || t.contains("holiday") || t.contains("vacation") || t.contains("private") || t.contains("other") { return .personal }
        return nil
    }

    /// Cabin names from words, OpenFlights letters (Y/W/C/F) or myFlightradar24 digits (1 to 4).
    static func cabin(from raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespaces), !t.isEmpty else { return nil }
        switch t.lowercased() {
        case "y", "1", "e": return "Economy"
        case "w", "4": return "Premium economy"
        case "c", "j", "2": return "Business"
        case "f", "3": return "First"
        default: return t
        }
    }

    static func parseCSV(_ text: String) -> [ImportCandidate] {
        var rows = csvRows(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
        // Some exports start with a title line before the header; use the first row that mentions a from/to style column.
        if let k = rows.prefix(4).firstIndex(where: { r in r.contains { ["from", "origin", "to", "destination", "departure", "dep", "arrival", "arr"].contains($0.lowercased().trimmingCharacters(in: .whitespaces)) } }), k > 0 {
            rows.removeFirst(k)
        }
        guard let header = rows.first?.map({ $0.lowercased().replacingOccurrences(of: "_", with: " ").trimmingCharacters(in: .whitespaces) }) else { return [] }

        /// Exact header match in alias order first; then a loose "contains" for longer aliases, skipping headers with an avoided word.
        func col(_ names: [String], avoid: [String] = [], not taken: [Int?] = []) -> Int? {
            let used = Set(taken.compactMap { $0 })
            for n in names { if let i = header.firstIndex(where: { $0 == n }), !used.contains(i) { return i } }
            for n in names where n.count >= 4 {
                for i in header.indices where !used.contains(i) && header[i].contains(n) {
                    if !avoid.contains(where: { header[i].contains($0) }) { return i }
                }
            }
            return nil
        }
        let cFrom = col(["from", "origin", "departure airport", "dep airport", "from airport", "origin airport", "airport from", "departure", "dep", "depart", "from iata", "from code"], avoid: ["date", "time", "oid"])
        let cTo = col(["to", "destination", "arrival airport", "arr airport", "to airport", "destination airport", "airport to", "arrival", "arr", "to iata", "to code"], avoid: ["date", "time", "oid"], not: [cFrom])
        let cDate = col(["date", "flight date", "departure date", "dep date", "date local", "depart date", "date of flight", "day"], avoid: ["arr", "update", "created", "oid"])
        let cFlight = col(["flight number", "flight no", "flightno", "flight nr", "flight num", "flight", "flight code", "flight #", "flt no", "flight n°"], avoid: ["date", "time", "class", "reason", "duration", "distance", "oid", "aircraft"])
        let cAirline = col(["airline", "airline name", "carrier", "operator"], avoid: ["id", "oid"])
        let cSeat = col(["seat number", "seat no", "seat", "seat nr"], avoid: ["type", "class"])
        let cClass = col(["flight class", "class", "cabin", "cabin class", "travel class", "seat class", "seat type"], avoid: ["oid"])
        let cAircraft = col(["aircraft type", "aircraft", "plane type", "plane", "equipment", "aircraft model", "type"], avoid: ["reg", "tail", "oid", "seat", "id"])
        let cReg = col(["registration", "reg", "reg.", "tail", "tail number", "tailnumber", "aircraft registration", "plane registration"])
        let cDep = col(["dep time", "departure time", "gate departure scheduled", "departure time local", "std", "time"], avoid: ["arr", "duration", "flight", "oid", "date"])
        let cArr = col(["arr time", "arrival time", "gate arrival scheduled", "arrival time local", "sta"], avoid: ["dep", "duration", "oid"])
        let cNote = col(["note", "notes", "comment", "comments", "remarks", "memo"])
        let cReason = col(["flight reason", "reason", "purpose", "trip type", "travel reason", "flight purpose"], avoid: ["oid"])
        guard cFrom != nil, cTo != nil else { return [] }

        var formattersByZone: [String: [DateFormatter]] = [:]
        func parseDate(_ s: String, tz: TimeZone) -> Date? {
            let formatters: [DateFormatter]
            if let made = formattersByZone[tz.identifier] {
                formatters = made
            } else {
                formatters = dateFormatters(in: tz)
                formattersByZone[tz.identifier] = formatters
            }
            for d in formatters { if let x = d.date(from: s) { return x } }
            return DateParse.parse(s)
        }
        func clock(_ s: String, day: Date, tz: TimeZone) -> Date? {
            if s.count > 8 { return parseDate(s, tz: tz) }
            guard let hm = DateParse.parseHHMMSS(s) else { return nil }
            var cal = Calendar(identifier: .gregorian); cal.timeZone = tz
            return cal.date(byAdding: .minute, value: hm, to: cal.startOfDay(for: day))
        }

        return rows.dropFirst().compactMap { r in
            func v(_ i: Int?) -> String? { i.flatMap { $0 < r.count ? r[$0].trimmingCharacters(in: .whitespaces) : nil }.flatMap { $0.isEmpty ? nil : $0 } }
            guard let f = v(cFrom).flatMap(airport(in:)), let t = v(cTo).flatMap(airport(in:)) else { return nil }
            var date: Date?
            if let s = v(cDate) { date = parseDate(s, tz: f.timeZone) }
            var dep: Date?
            if let s = v(cDep) { dep = date.flatMap { clock(s, day: $0, tz: f.timeZone) } ?? parseDate(s, tz: f.timeZone) }
            var arr: Date?
            if let s = v(cArr), let base = dep ?? date {
                arr = clock(s, day: base, tz: t.timeZone) ?? parseDate(s, tz: t.timeZone)
                // Same-day clock times that land before departure belong to the next day.
                if let a = arr, a <= (dep ?? base) { arr = Calendar.current.date(byAdding: .day, value: 1, to: a) }
                // Anything over a day long is a mis-read column: drop it and estimate instead.
                if let a = arr, a.timeIntervalSince(dep ?? base) > 24 * 3600 { arr = nil }
            }
            let num = v(cFlight).map { FlightNumber.display($0) } ?? "—"
            var c = ImportCandidate(number: num, date: date, from: f, to: t, departureTime: dep ?? date, arrivalTime: arr, seat: v(cSeat), cabin: cabin(from: v(cClass)),
                                    airlineName: v(cAirline), aircraft: v(cAircraft), registration: v(cReg), notes: v(cNote), source: "CSV import")
            c.travelReason = travelReason(from: v(cReason))
            return c
        }
    }

    // MARK: Calendar feeds (.ics: TripIt, airline and travel-agent calendars)

    /// Reads every VEVENT's SUMMARY, DESCRIPTION, LOCATION, DTSTART and DTEND. Summaries like "UA841 SFO to NRT" work.
    static func parseICS(_ text: String) -> [ImportCandidate] {
        // Unfold: a line starting with a space or tab continues the previous one.
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n") {
            if let first = raw.first, first == " " || first == "\t", !lines.isEmpty { lines[lines.count - 1] += String(raw.dropFirst()) }
            else { lines.append(raw) }
        }

        struct Prop { var params: [String: String]; var value: String }
        func unescape(_ s: String) -> String {
            s.replacingOccurrences(of: "\\\\", with: "\u{0}").replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
                .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";").replacingOccurrences(of: "\u{0}", with: "\\")
        }
        func parseLine(_ line: String) -> (String, Prop)? {
            // The value starts at the first colon that is outside double quotes.
            var inQuotes = false
            var split: String.Index?
            for idx in line.indices {
                let ch = line[idx]
                if ch == "\"" { inQuotes.toggle() } else if ch == ":" && !inQuotes { split = idx; break }
            }
            guard let split else { return nil }
            let head = line[..<split].split(separator: ";", omittingEmptySubsequences: true).map(String.init)
            guard let name = head.first?.uppercased() else { return nil }
            var params: [String: String] = [:]
            for p in head.dropFirst() {
                let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
                if kv.count == 2 { params[kv[0].uppercased()] = kv[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }
            }
            return (name, Prop(params: params, value: String(line[line.index(after: split)...])))
        }
        /// 20250115T133000Z, 20250115T133000 with TZID, or an all-day 20250115. Floating times use `fallback`.
        func icsDate(_ p: Prop, fallback: TimeZone) -> (date: Date, allDay: Bool)? {
            let v = p.value.trimmingCharacters(in: .whitespaces)
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            if v.count == 8 || p.params["VALUE"] == "DATE" {
                f.timeZone = fallback; f.dateFormat = "yyyyMMdd"
                return f.date(from: String(v.prefix(8))).map { (date: $0, allDay: true) }
            }
            let zulu = v.hasSuffix("Z")
            f.dateFormat = "yyyyMMdd'T'HHmmss"
            f.timeZone = zulu ? TimeZone(identifier: "UTC") : (p.params["TZID"].flatMap { TimeZone(identifier: $0) } ?? fallback)
            return f.date(from: zulu ? String(v.dropLast()) : v).map { (date: $0, allDay: false) }
        }

        var out: [ImportCandidate] = []
        var seen = Set<String>()
        var event: [String: Prop]?
        for line in lines {
            let up = line.uppercased()
            if up == "BEGIN:VEVENT" { event = [:]; continue }
            if up == "END:VEVENT" {
                defer { event = nil }
                guard let e = event else { continue }
                if e["STATUS"]?.value.uppercased() == "CANCELLED" { continue }
                let summary = unescape(e["SUMMARY"]?.value ?? ""), desc = unescape(e["DESCRIPTION"]?.value ?? ""), loc = unescape(e["LOCATION"]?.value ?? "")
                // The title is the most reliable place for number and route, so try it alone before the noisy description.
                var found = parseText(summary, source: "Calendar feed")
                if found.isEmpty { found = Array(parseText([summary, loc, desc].filter { !$0.isEmpty }.joined(separator: "\n"), source: "Calendar feed").prefix(1)) }
                for var c in found {
                    let tz = c.from?.timeZone ?? .current
                    if let s = e["DTSTART"].flatMap({ icsDate($0, fallback: tz) }) {
                        c.date = s.date
                        c.departureTime = s.allDay ? nil : s.date
                        if !s.allDay, c.from != nil, c.to != nil, let end = e["DTEND"].flatMap({ icsDate($0, fallback: c.to?.timeZone ?? tz) })?.date,
                           end > s.date, end.timeIntervalSince(s.date) <= 22 * 3600 {
                            c.arrivalTime = end
                        }
                    } else if c.date == nil { continue }
                    let key = FlightNumber.compact(c.number) + (c.date.map { DateParse.localDay($0, tz: tz) } ?? "")
                    if seen.insert(key).inserted { out.append(c) }
                }
                continue
            }
            guard event != nil, let parsed = parseLine(line) else { continue }
            let (name, prop) = parsed
            if event?[name] == nil { event?[name] = prop }
        }
        return out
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
        func q(_ s: String?) -> String {
            var v = s ?? ""
            // A cell that starts like a formula would run in Excel or Sheets (CSV injection). Numbers such as "-5" stay as they are.
            if let c = v.first, "=+@\t\r".contains(c) || (c == "-" && Double(v) == nil) { v = "'" + v }
            return "\"\(v.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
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
