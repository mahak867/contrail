import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// A flight sent from one Keepsky to another (AirDrop, Files, Mail): a small file that opens Keepsky on the other
// phone and offers "Follow this flight". The type is exported in Info.plist (UTExportedTypeDeclarations) and the app
// opens it (CFBundleDocumentTypes). Building, reading and checking the file is pure, so the tests cover it.

extension UTType {
    /// `app.keepsky.flight`, files ending in `.keepskyflight`.
    static let keepskyFlight = UTType(exportedAs: "app.keepsky.flight", conformingTo: .data)
}

/// What a flight file holds: only what a friend needs to follow the flight. The number, airline, route, scheduled
/// times, who sent it and the live web page when one runs. Never the seat, booking code, notes, alerts or history.
struct FlightFile: Codable, Equatable {
    static let currentVersion = 1
    static let fileExtension = "keepskyflight"
    /// What files sent from the app under its old name, Contrail, end in. They still open.
    static let oldFileExtension = "contrailflight"
    /// Anything larger isn't a flight file (a real one is a few hundred bytes).
    static let maxBytes = 16_384

    var v: Int
    /// Display number, "BA 117".
    var number: String
    var airline: String?
    /// Airport codes, as `AirportRef.code`.
    var from: String
    var to: String
    /// Scheduled departure and arrival, seconds since 1970.
    var dep: Double
    var arr: Double
    /// The sender's name (Settings › your name), when set.
    var by: String?
    /// The flight's live web page (https), when one is running.
    var page: String?

    init(v: Int = FlightFile.currentVersion, number: String, airline: String? = nil, from: String, to: String,
         dep: Double, arr: Double, by: String? = nil, page: String? = nil) {
        self.v = v
        self.number = number
        self.airline = airline
        self.from = from
        self.to = to
        self.dep = dep
        self.arr = arr
        self.by = by
        self.page = page
    }

    init(flight f: Flight, sharedBy name: String, livePage: URL?) {
        let sender = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.init(number: f.number,
                  airline: f.airlineName.isEmpty ? nil : f.airlineName,
                  from: f.departure.airport.code,
                  to: f.arrival.airport.code,
                  dep: f.departure.scheduled.timeIntervalSince1970.rounded(),
                  arr: f.arrival.scheduled.timeIntervalSince1970.rounded(),
                  by: sender.isEmpty ? nil : String(sender.prefix(40)),
                  page: Self.safePage(livePage)?.absoluteString)
    }

    /// "BA117.keepskyflight".
    var suggestedFileName: String {
        let stem = number.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return (stem.isEmpty ? "flight" : String(stem.prefix(12))) + "." + Self.fileExtension
    }

    /// JSON with sorted keys, so the same flight always gives the same bytes.
    func encoded() -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return (try? e.encode(self)) ?? Data()
    }

    /// The file's contents, or nil when they aren't a flight file this version can read.
    static func decode(_ data: Data) -> FlightFile? {
        guard !data.isEmpty, data.count <= maxBytes, let file = try? JSONDecoder().decode(FlightFile.self, from: data),
              file.v >= 1 else { return nil }
        return file
    }

    /// Only an https address with a host, no user name or password, and of a sane length.
    static func safePage(_ url: URL?) -> URL? {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.absoluteString.count <= 512 else { return nil }
        return url
    }

    /// The flight to offer, as a friend's flight. The file is untrusted input: every field is checked the same way a
    /// `keepsky://flight` link is, and nil means it isn't a flight Keepsky can follow.
    func offer(isDemo: Bool, airport: (String) -> AirportRef? = { AirportDatabase.shared.airport($0) }) -> FlightOffer? {
        let n = number.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.count <= 12, let parsed = FlightNumber.parse(n),
              from.count <= 4, to.count <= 4, let a = airport(from.uppercased()), let b = airport(to.uppercased()),
              a.code != b.code,
              dep.isFinite, arr.isFinite, abs(dep) < 4_102_444_800, abs(arr) < 4_102_444_800,
              arr > dep, arr - dep < FlightSanity.maxBlock else { return nil }
        let airlineName = (airline ?? "").filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        var f = Flight(number: FlightNumber.display(n), airlineName: String(airlineName.prefix(60)), airlineIATA: parsed.airline,
                       departure: FlightEndpoint(airport: a, scheduled: Date(timeIntervalSince1970: dep)),
                       arrival: FlightEndpoint(airport: b, scheduled: Date(timeIntervalSince1970: arr)))
        let sender = (by ?? "").filter { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        f.friendName = sender.isEmpty ? String(localized: "A friend") : String(sender.prefix(40))
        f.source = isDemo ? .manual : .live
        return FlightOffer(flight: f, livePage: Self.safePage(page.flatMap { URL(string: $0) }))
    }

    /// Writes the file into a "Shared flights" folder inside `dir` and returns its address.
    func write(in dir: URL) throws -> URL {
        let folder = dir.appendingPathComponent("SharedFlights", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(suggestedFileName)
        try encoded().write(to: url, options: .atomic)
        return url
    }

    /// Reads a flight file someone sent (AirDrop puts it in the app's Inbox). Nil when it can't be read or isn't one.
    static func read(_ url: URL) -> FlightFile? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= maxBytes, let data = try? Data(contentsOf: url) else { return nil }
        return decode(data)
    }

    /// True for a file Keepsky should read as a flight file (by its extension).
    static func isFlightFile(_ url: URL) -> Bool { [fileExtension, oldFileExtension].contains(url.pathExtension.lowercased()) }
}

/// The file as a `Transferable` (drag and drop, Files, share sheets that take it), read back only when it passes `decode`.
extension FlightFile: Transferable {
    struct NotAFlightFile: Error {}

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(contentType: .keepskyFlight) { (file: FlightFile) in
            file.encoded()
        } importing: { data in
            guard let file = FlightFile.decode(data) else { throw NotAFlightFile() }
            return file
        }
    }
}

/// A flight someone sent, waiting for "Follow this flight".
struct FlightOffer: Identifiable, Equatable {
    var flight: Flight
    var livePage: URL?

    var id: UUID { flight.id }

    /// The same flight already in Keepsky (yours or one you follow): same number, same origin, leaving within 12 hours.
    func existing(in flights: [Flight]) -> Flight? {
        flights.first { $0.sharesNumber(with: flight) && $0.departure.airport.code == flight.departure.airport.code
            && abs($0.departure.scheduled.timeIntervalSince(flight.departure.scheduled)) < 12 * 3600 }
    }
}

/// How a flight goes out when it is shared.
enum FlightShareRoute: Equatable {
    /// The live web page: anyone can open it, with or without Keepsky.
    case link(URL)
    /// The Keepsky flight file, which opens Keepsky on the other phone.
    case file
}

enum FlightSharePlan {
    /// AirDrop sends the live web page when one is running for the flight (it needs a Keepsky server), otherwise
    /// the flight file. Messages, Mail and the rest always get the text with the link.
    static func airDrop(livePage: URL?) -> FlightShareRoute {
        FlightFile.safePage(livePage).map { .link($0) } ?? .file
    }
}
