import SwiftUI
import PhotosUI
import Vision
import VisionKit

/// Success haptic used when a flight is added (fires even while the sheet is dismissing).
enum AddHaptics {
    @MainActor static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

/// Last five flight numbers searched, newest first.
enum RecentSearches {
    private static let key = "contrail.recentFlightSearches"
    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func remember(_ raw: String) {
        let d = FlightNumber.display(raw)
        var list = load().filter { $0 != d }
        list.insert(d, at: 0)
        UserDefaults.standard.set(Array(list.prefix(5)), forKey: key)
    }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}

/// A warning or hint in a form: an icon and words, so it never relies on colour alone.
struct InlineNotice: View {
    enum Tone { case warning, info }
    var text: String
    var tone: Tone = .warning

    var body: some View {
        Label {
            Text(text).font(.footnote)
        } icon: {
            Image(systemName: tone == .warning ? "exclamationmark.triangle.fill" : "info.circle")
        }
        .foregroundStyle(tone == .warning ? Theme.warn : Theme.muted)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tone == .warning ? String(localized: "Warning: \(text)") : text)
    }
}

/// Spoken line for a flight in a result list.
private func spokenFlight(_ f: Flight) -> String {
    let dtz = f.departure.airport.timeZone
    return String(localized: "\(f.number), \(f.departure.airport.city) to \(f.arrival.airport.city), departs \(Fmt.time(f.departure.best, tz: dtz)) \(Fmt.day(f.departure.best, tz: dtz)), \(f.airlineName)", comment: "VoiceOver: flight number, cities, departure time and date, airline")
}

struct AddFlightView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Mode: String, CaseIterable, Identifiable {
        case number = "Number", route = "Route", paste = "Paste", scan = "Scan", calendar = "Calendar", manual = "Manual"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .number: return String(localized: "Number", comment: "Add flight tab: search by flight number")
            case .route: return String(localized: "Route", comment: "Add flight tab: search by route")
            case .paste: return String(localized: "Paste", comment: "Add flight tab: paste an email or text")
            case .scan: return String(localized: "Scan", comment: "Add flight tab: scan a boarding pass")
            case .calendar: return String(localized: "Calendar", comment: "Add flight tab: find flights in the calendar")
            case .manual: return String(localized: "Manual", comment: "Add flight tab: enter by hand")
            }
        }
    }
    @State private var mode: Mode = .number

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if typeSize.isAccessibilitySize {
                    // Six segments can't hold large text; a menu keeps every option readable.
                    Picker("Add by", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .sensoryFeedback(.selection, trigger: mode)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Picker("Add by", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .sensoryFeedback(.selection, trigger: mode)
                        .frame(minWidth: 460)
                        .padding(.horizontal, 16)
                    }
                    .padding(.vertical, 8)
                }
                Group {
                    switch mode {
                    case .number: NumberSearch()
                    case .route: RouteSearch()
                    case .paste: PasteImport()
                    case .scan: ScanImport()
                    case .calendar: CalendarImport()
                    case .manual: ManualEntry()
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .navigationTitle("Add flight")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task { await model.syncCalendarFeeds() }
        }
    }
}

// MARK: - Result list shared by every mode

struct CandidateList: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var candidates: [ImportCandidate]
    @State private var adding: UUID?
    @State private var added: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ForEach(candidates) { c in
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.summary).font(.subheadline.weight(.semibold))
                    Text([Fmt.sourceName(c.source), c.seat.map { String(localized: "Seat \($0)") }, c.bookingCode.map { String(localized: "Ref \($0)", comment: "Booking reference code") }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                    if c.from == nil || c.to == nil {
                        Label("Airports missing: will look up by number", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(Theme.warn)
                    }
                }
                .accessibilityElement(children: .combine)
                if !typeSize.isAccessibilitySize { Spacer() }
                if added.contains(c.id) {
                    Label("Added", systemImage: "checkmark.circle.fill").labelStyle(.iconOnly).foregroundStyle(Theme.ok)
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel("Added \(c.number)")
                } else if adding == c.id {
                    ProgressView().accessibilityLabel("Adding \(c.number)")
                } else {
                    Button("Add") {
                        adding = c.id
                        Task {
                            if var f = await model.resolve(c) {
                                f.travelReason = f.travelReason ?? c.travelReason
                                model.add(f)
                                AddHaptics.success()
                                withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { _ = added.insert(c.id) }
                                AccessibilityNotification.Announcement(String(localized: "Added \(c.number)")).post()
                                if candidates.count == 1 {
                                    try? await Task.sleep(nanoseconds: 700_000_000)
                                    dismiss()
                                }
                            } else { model.lastError = String(localized: "Couldn't find \(c.number). Try Manual.") }
                            adding = nil
                        }
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Add \(c.number)")
                    .accessibilityHint(c.summary)
                }
            }
        }
    }
}

// MARK: - By flight number

struct NumberSearch: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var number = ""
    @State private var date = Date()
    @State private var results: [Flight] = []
    @State private var searching = false
    @State private var message: String?
    @State private var touched = false
    @State private var recents = RecentSearches.load()
    @FocusState private var numberFocused: Bool

    private var invalid: Bool { touched && !number.trimmingCharacters(in: .whitespaces).isEmpty && FlightNumber.parse(number) == nil }
    private var empty: Bool { touched && number.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        Form {
            Section {
                TextField("Flight number, e.g. UA 841", text: $number)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($numberFocused)
                    .onSubmit { Task { await search() } }
                    .onChange(of: number) { _, _ in if touched && FlightNumber.parse(number) != nil { touched = false } }
                    .accessibilityLabel("Flight number")
                    .accessibilityHint("Airline code and number, like BA 117")
                if invalid || empty {
                    InlineNotice(text: String(localized: "Enter an airline code and number, like BA 117"))
                }
                DatePicker("Departure date", selection: $date, displayedComponents: .date)
                Button { Task { await search() } } label: {
                    HStack { Text("Search"); if searching { Spacer(); ProgressView().accessibilityLabel("Searching") } }
                }
                .disabled(searching)
            } footer: {
                Text(model.provider.isDemo ? String(localized: "Demo mode: any number returns a simulated flight.") : String(localized: "Searching \(model.provider.displayName). Use the date printed on your ticket."))
            }
            if let message { Section { InlineNotice(text: message) } }
            if results.isEmpty && !recents.isEmpty && !searching {
                Section {
                    ForEach(recents, id: \.self) { r in
                        Button {
                            number = r
                            Task { await search() }
                        } label: { Label(r, systemImage: "clock.arrow.circlepath") }
                        .foregroundStyle(.primary)
                        .accessibilityHint("Searches this flight again")
                    }
                } header: {
                    Text("Recent searches").accessibilityAddTraits(.isHeader)
                } footer: {
                    Button("Clear recent searches") { RecentSearches.clear(); recents = [] }.font(.footnote)
                }
            }
            if !results.isEmpty {
                Section {
                    ForEach(results) { f in
                        Button {
                            model.add(f)
                            AddHaptics.success()
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(f.number)  \(f.departure.airport.code) → \(f.arrival.airport.code)").font(.headline)
                                Text("\(f.departure.airport.city) to \(f.arrival.airport.city)").font(.subheadline).foregroundStyle(Theme.muted)
                                Text("Departs \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)) \(Fmt.day(f.departure.best, tz: f.departure.airport.timeZone)) · \(f.airlineName)")
                                    .font(.caption).foregroundStyle(Theme.muted)
                            }
                        }
                        .foregroundStyle(.primary)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(spokenFlight(f))
                        .accessibilityHint("Adds this flight")
                    }
                } header: {
                    Text(results.count > 1 ? String(localized: "Which flight?") : String(localized: "Found your flight")).accessibilityAddTraits(.isHeader)
                } footer: {
                    Text(results.count > 1 ? String(localized: "\(results.count) flights use this number. Tap the one you're taking.") : String(localized: "Tap it to add it to your flights."))
                }
            }
        }
        .task { numberFocused = true }
    }

    func search() async {
        touched = true
        guard FlightNumber.parse(number) != nil else {
            AccessibilityNotification.Announcement(String(localized: "Enter an airline code and number, like BA 117")).post()
            numberFocused = true
            return
        }
        numberFocused = false
        searching = true; message = nil; results = []
        defer { searching = false }
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        do {
            results = try await model.provider.flights(number: number, day: day)
            if results.isEmpty {
                message = String(localized: "No flights found for \(FlightNumber.display(number)) on that date. Check the number and date.")
            } else {
                RecentSearches.remember(number)
                recents = RecentSearches.load()
                AccessibilityNotification.Announcement(results.count > 1 ? String(localized: "\(results.count) flights found. Which flight?") : String(localized: "Flight found")).post()
            }
        } catch { message = error.localizedDescription }
    }
}

// MARK: - By route

struct RouteSearch: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var from: AirportRef?
    @State private var to: AirportRef?
    @State private var date = Date()
    @State private var rows: [BoardRow] = []
    @State private var searching = false
    @State private var message: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section {
                AirportPicker(title: String(localized: "From"), selection: $from)
                AirportPicker(title: String(localized: "To"), selection: $to)
                if let from, let to, from.code == to.code {
                    InlineNotice(text: String(localized: "Choose two different airports"))
                } else if from == nil || to == nil {
                    InlineNotice(text: String(localized: "Choose both airports to search"), tone: .info)
                }
                DatePicker("Date", selection: $date, displayedComponents: .date)
                Button("Find flights") {
                    guard let from, let to else { return }
                    searching = true; message = nil
                    Task {
                        do {
                            rows = try await model.provider.route(from: from, to: to, day: date)
                            if rows.isEmpty { message = String(localized: "No direct flights found that day.") }
                            else { AccessibilityNotification.Announcement(String(localized: "\(rows.count) flights found. Which flight?")).post() }
                        }
                        catch { message = error.localizedDescription }
                        searching = false
                    }
                }
                .disabled(from == nil || to == nil || from?.code == to?.code || searching)
            } footer: { Text("Searches the departures board at the origin airport. Uses 2 data requests.") }
            if searching { ProgressView().accessibilityLabel("Searching flights").frame(maxWidth: .infinity) }
            if let message { Section { InlineNotice(text: message) } }
            if !rows.isEmpty {
            Section {
                ForEach(rows) { r in
                    Button {
                        let c = ImportCandidate(number: r.number, date: r.scheduled, from: from, to: to, departureTime: r.scheduled, airlineName: r.airline, source: "Route search")
                        Task { if let f = await model.resolve(c) { model.add(f); AddHaptics.success(); dismiss() } }
                    } label: {
                        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout())
                        layout {
                            Text(Fmt.time(r.best, tz: from?.timeZone ?? .current)).font(.headline.monospacedDigit())
                            VStack(alignment: .leading) {
                                Text(r.number).font(.subheadline.weight(.semibold))
                                Text(r.airline).font(.caption).foregroundStyle(Theme.muted)
                            }
                            if !typeSize.isAccessibilitySize { Spacer() }
                            Text(r.status).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .foregroundStyle(.primary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(String(localized: "\(r.number), \(r.airline), departs \(Fmt.time(r.best, tz: from?.timeZone ?? .current)), \(r.statusLabel)"))
                    .accessibilityHint("Adds this flight")
                }
            } header: {
                Text("Which flight?").accessibilityAddTraits(.isHeader)
            }
            }
        }
    }
}

struct AirportPicker: View {
    var title: String
    @Binding var selection: AirportRef?
    @State private var query = ""
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary)
                Spacer()
                Text(selection.map { "\($0.code) · \($0.city)" } ?? String(localized: "Choose")).foregroundStyle(Theme.muted)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(selection.map { "\($0.city), \($0.code)" } ?? String(localized: "Not chosen"))
        .accessibilityHint("Opens an airport search")
        .sheet(isPresented: $open) {
            NavigationStack {
                let found = AirportDatabase.shared.search(query)
                List(found) { a in
                    Button {
                        selection = a; open = false
                        AccessibilityNotification.Announcement(String(localized: "\(a.city), \(a.code) chosen")).post()
                    } label: {
                        VStack(alignment: .leading) {
                            Text("\(a.code)  \(a.city)").font(.headline)
                            Text("\(a.name), \(a.country)").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                    .foregroundStyle(.primary)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(a.city), \(a.name), \(a.code), \(a.country)")
                }
                .overlay {
                    if found.isEmpty && !query.isEmpty { ContentUnavailableView.search(text: query) }
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "City, airport or code")
                .autocorrectionDisabled()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { open = false } } }
            }
        }
    }
}

// MARK: - Paste an email or itinerary

struct PasteImport: View {
    @State private var text = ""
    @State private var found: [ImportCandidate] = []
    @State private var searched = false

    var body: some View {
        Form {
            Section {
                TextField("Paste a confirmation email, itinerary or message", text: $text, axis: .vertical)
                    .lineLimit(6...14)
                Button("Find flights") {
                    found = ImportParser.parseText(text); searched = true
                    AccessibilityNotification.Announcement(found.isEmpty ? String(localized: "No flights found") : String(localized: "\(found.count) flights found")).post()
                }
                .disabled(text.isEmpty)
                if text.isEmpty { InlineNotice(text: String(localized: "Paste text that contains a flight number, or tap Paste."), tone: .info) }
                PasteButton(payloadType: String.self) { s in
                    text = s.joined(separator: "\n")
                    found = ImportParser.parseText(text); searched = true
                    AccessibilityNotification.Announcement(found.isEmpty ? String(localized: "No flights found") : String(localized: "\(found.count) flights found")).post()
                }
            } footer: { Text("Text is read on this device only. Works with airline and travel-agency emails, calendar invites and chats.") }
            if searched {
                Section {
                    CandidateList(candidates: found)
                } header: {
                    Text(found.isEmpty ? String(localized: "No flights found") : String(localized: "Found \(found.count)")).accessibilityAddTraits(.isHeader)
                } footer: {
                    if found.isEmpty { Text("Try the Number tab, or paste the whole email including the flight number.") }
                }
            }
        }
    }
}

// MARK: - Boarding pass

struct ScanImport: View {
    @State private var scanning = false
    @State private var photo: PhotosPickerItem?
    @State private var found: [ImportCandidate] = []
    @State private var message: String?

    var body: some View {
        Form {
            Section {
                if DataScannerViewController.isSupported {
                    Button { scanning = true } label: { Label("Scan a boarding pass", systemImage: "barcode.viewfinder") }
                }
                PhotosPicker(selection: $photo, matching: .images) {
                    Label("Choose a screenshot or photo", systemImage: "photo")
                }
            } footer: { Text("Reads the barcode on paper, PDF or Wallet boarding passes (IATA standard). Nothing leaves your phone.") }
            if let message { Section { InlineNotice(text: message) } }
            if !found.isEmpty { Section { CandidateList(candidates: found) } header: { Text("Found").accessibilityAddTraits(.isHeader) } }
        }
        .sheet(isPresented: $scanning) {
            BarcodeScanner { payload in
                scanning = false
                handle(payload)
            }
            .ignoresSafeArea()
            .accessibilityLabel("Boarding pass scanner. Point the camera at the barcode.")
            .overlay(alignment: .topTrailing) {
                Button { scanning = false } label: {
                    Label("Close scanner", systemImage: "xmark.circle.fill").labelStyle(.iconOnly).font(.title).symbolRenderingMode(.palette).foregroundStyle(.white, .black.opacity(0.5))
                }
                .padding(16)
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data)?.cgImage else { return }
                let payloads = BarcodeReader.read(img)
                if payloads.isEmpty { message = String(localized: "No boarding-pass barcode found in that image.") }
                payloads.forEach(handle)
            }
        }
    }

    func handle(_ payload: String) {
        if let c = ImportParser.parseBoardingPass(payload) {
            if !found.contains(where: { $0.number == c.number && $0.date == c.date }) { found.append(c) }
            message = nil
        } else {
            message = String(localized: "That barcode isn't a boarding pass.")
        }
    }
}

enum BarcodeReader {
    static func read(_ image: CGImage) -> [String] {
        let req = VNDetectBarcodesRequest()
        req.symbologies = [.pdf417, .aztec, .qr, .dataMatrix]
        try? VNImageRequestHandler(cgImage: image).perform([req])
        return (req.results ?? []).compactMap(\.payloadStringValue)
    }
}

struct BarcodeScanner: UIViewControllerRepresentable {
    var onFound: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.pdf417, .aztec, .qr, .dataMatrix])],
                                           qualityLevel: .accurate, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onFound: onFound) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onFound: (String) -> Void
        var done = false
        init(onFound: @escaping (String) -> Void) { self.onFound = onFound }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let b) = item, let s = b.payloadStringValue {
                    done = true
                    dataScanner.stopScanning()
                    onFound(s)
                    return
                }
            }
        }
    }
}

// MARK: - Calendar scan

struct CalendarImport: View {
    @EnvironmentObject var model: AppModel
    @State private var found: [ImportCandidate] = []
    @State private var scanning = false
    @State private var message: String?
    @State private var feedURL = ""
    @State private var syncing = false
    @State private var feedMessage: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Form {
            Section {
                Button {
                    scanning = true
                    Task {
                        do { found = try await CalendarSync.scan(); message = found.isEmpty ? String(localized: "No flight numbers found in your calendar for the next year.") : nil }
                        catch { message = error.localizedDescription }
                        scanning = false
                    }
                } label: { HStack { Label("Find flights in my calendar", systemImage: "calendar"); if scanning { Spacer(); ProgressView().accessibilityLabel("Searching your calendar") } } }
            } footer: { Text("Looks for flight numbers in event titles, locations and notes. Your calendar is read on this device only.") }
            if let message { Section { InlineNotice(text: message, tone: .info) } }
            if !found.isEmpty { Section { CandidateList(candidates: found) } header: { Text("Found \(found.count)").accessibilityAddTraits(.isHeader) } }
            feedsSection
        }
    }

    private var feedsSection: some View {
        Section {
            let feedLayout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
            feedLayout {
                TextField("Calendar feed URL (https:// or webcal://)", text: $feedURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .submitLabel(.done)
                    .onSubmit(addFeed)
                Button("Add", action: addFeed)
                    .disabled(AppModel.feedURL(feedURL) == nil)
                    .accessibilityLabel("Add calendar feed")
            }
            if !feedURL.isEmpty && AppModel.feedURL(feedURL) == nil {
                InlineNotice(text: String(localized: "Enter a link that starts with https:// or webcal://"))
            }
            ForEach(model.settings.calendarFeeds, id: \.self) { feed in
                Text(feed).font(.footnote).lineLimit(typeSize.isAccessibilitySize ? 4 : 1).truncationMode(.middle)
                    .accessibilityLabel("Calendar feed \(feed)")
            }
            .onDelete { model.settings.calendarFeeds.remove(atOffsets: $0) }
            Button {
                syncing = true
                Task {
                    let r = await model.syncCalendarFeedsReporting()
                    feedMessage = r.message
                    syncing = false
                }
            } label: {
                HStack { Label("Sync now", systemImage: "arrow.triangle.2.circlepath"); if syncing { Spacer(); ProgressView().accessibilityLabel("Syncing") } }
            }
            .disabled(model.settings.calendarFeeds.isEmpty || syncing)
            if let feedMessage { Text(feedMessage).font(.footnote).foregroundStyle(Theme.muted) }
        } header: { Text("Calendar feeds (TripIt, airline calendars)").accessibilityAddTraits(.isHeader) } footer: {
            Text("Paste the iCal link from TripIt or an airline calendar. New flights from the last week onward are added when you open this screen or tap Sync now. Feed addresses stay on this device.")
        }
    }

    private func addFeed() {
        let s = feedURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard AppModel.feedURL(s) != nil, !model.settings.calendarFeeds.contains(s) else { return }
        model.settings.calendarFeeds.append(s)
        feedURL = ""
    }
}

// MARK: - Manual

struct ManualEntry: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State private var number = ""
    @State private var airline = ""
    @State private var from: AirportRef?
    @State private var to: AirportRef?
    @State private var dep = Date()
    @State private var arr = Date().addingTimeInterval(3 * 3600)
    @State private var autoArrival = true
    @State private var seat = ""
    @FocusState private var focus: Field?
    private enum Field { case number, airline, seat }

    private var numberLooksWrong: Bool { !number.trimmingCharacters(in: .whitespaces).isEmpty && FlightNumber.parse(number) == nil }

    var body: some View {
        Form {
            Section {
                TextField("Flight number", text: $number).textInputAutocapitalization(.characters)
                    .focused($focus, equals: .number).submitLabel(.next).onSubmit { focus = .airline }
                if numberLooksWrong {
                    InlineNotice(text: String(localized: "Flight numbers look like BA 117. Leave it blank for a private flight."), tone: .info)
                }
                TextField("Airline (optional)", text: $airline)
                    .focused($focus, equals: .airline).submitLabel(.done).onSubmit { focus = nil }
                AirportPicker(title: String(localized: "From"), selection: $from)
                AirportPicker(title: String(localized: "To"), selection: $to)
            }
            Section {
                DatePicker("Departure", selection: $dep)
                Toggle("Estimate arrival from distance", isOn: $autoArrival)
                if !autoArrival { DatePicker("Arrival", selection: $arr) }
                TextField("Seat (optional)", text: $seat).textInputAutocapitalization(.characters)
                    .focused($focus, equals: .seat).submitLabel(.done).onSubmit { focus = nil }
                if !autoArrival && arr <= dep { InlineNotice(text: String(localized: "Arrival must be after departure")) }
            } footer: { Text("Times use your phone's time zone here and are shown in each airport's local time afterwards. Use this for past flights or private and charter flights.") }
            Button("Add flight") {
                guard let from, let to else { return }
                let km = GeoMath.distanceKm(from.coordinate, to.coordinate)
                let arrival = autoArrival ? dep.addingTimeInterval(Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60) : arr
                var f = Flight(number: number.isEmpty ? "—" : FlightNumber.display(number), airlineName: airline,
                               airlineIATA: FlightNumber.parse(number)?.airline ?? "",
                               departure: FlightEndpoint(airport: from, scheduled: dep), arrival: FlightEndpoint(airport: to, scheduled: arrival))
                f.seat = seat.isEmpty ? nil : seat
                f.source = .manual
                model.add(f)
                AddHaptics.success()
                dismiss()
            }
            .disabled(from == nil || to == nil || (!autoArrival && arr <= dep))
            if from == nil || to == nil {
                InlineNotice(text: String(localized: "Choose where you're flying from and to"), tone: .info)
            }
        }
    }
}
