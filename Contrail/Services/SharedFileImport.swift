import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Flights found in a file someone shared to Contrail or opened with it (a booking PDF, a calendar invite, a saved email,
/// a CSV export or plain text). The file is read once, on the phone, and nothing is uploaded.
struct SharedImport: Identifiable {
    let id = UUID()
    var fileName: String
    var candidates: [ImportCandidate]
    /// The start of a PDF's or text file's text, kept so the on-device model can read it when the rules miss flights.
    /// Empty for calendars and CSV files, which are structured.
    var text: String = ""
}

enum SharedFileImport {
    /// Files larger than this are skipped: no booking confirmation is anywhere near this size.
    static let maxBytes = 20_000_000

    enum Kind: Equatable { case pdf, calendar, csv, text }

    static func kind(forExtension ext: String) -> Kind {
        switch ext.lowercased() {
        case "pdf": return .pdf
        case "ics", "ical", "ifb": return .calendar
        case "csv": return .csv
        default: return .text
        }
    }

    /// Picks the parser for the kind of text the file held.
    static func candidates(fromText text: String, kind: Kind, fileName: String) -> [ImportCandidate] {
        switch kind {
        case .calendar: return ImportParser.parseICS(text)
        case .csv:
            let rows = ImportParser.parseCSV(text)
            return rows.isEmpty ? ImportParser.parseText(text, source: fileName) : rows
        case .pdf, .text: return ImportParser.parseText(text, source: fileName)
        }
    }

    /// Reads the file at `url`. Returns nil when it can't be read; an empty list when it held no flights.
    static func read(_ url: URL) -> SharedImport? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes else { return nil }
        let kind = kind(forExtension: url.pathExtension)
        let text: String?
        if kind == .pdf {
            text = PDFDocument(url: url)?.string
        } else if let data = try? Data(contentsOf: url) {
            text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        } else {
            text = nil
        }
        guard let text else { return nil }
        let name = url.lastPathComponent
        var found = SharedImport(fileName: name, candidates: candidates(fromText: text, kind: kind, fileName: name))
        if kind == .pdf || kind == .text { found.text = String(text.prefix(SmartImport.maxInputCharacters)) }
        return found
    }
}
