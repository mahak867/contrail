import SwiftUI
import UIKit

/// Success haptic used when a flight is added (fires even while the sheet is dismissing).
enum AddHaptics {
    @MainActor static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

/// The one way a parsed flight becomes a saved flight: look it up, fall back to what was parsed, save, haptic.
/// Shared by the result lists and the boarding-pass confirm card so the lookup logic lives in one place.
enum CandidateAdder {
    @MainActor static func add(_ c: ImportCandidate, to model: AppModel) async -> Bool {
        guard var f = await model.resolve(c) else {
            model.lastError = String(localized: "Couldn't find \(c.number). Try Manual.")
            return false
        }
        f.travelReason = f.travelReason ?? c.travelReason
        model.add(f)
        AddHaptics.success()
        return true
    }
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
    /// A way in to open straight away (the welcome's "Scan a boarding pass" or "From a booking email or PDF").
    var start: AddRoute? = nil
    @State private var startedAt = false

    @State private var path: [AddRoute] = []
    /// Set when "Scan boarding pass" is chosen; the scanner consumes it and opens the camera.
    @State private var autoScan = false
    /// Flights saved when the first screen was pushed. A pop with more flights than this closes the sheet.
    @State private var baseline = 0

    var body: some View {
        NavigationStack(path: $path) {
            AddFlightSearchRoot(close: { dismiss() }, go: { route in
                if route == .scan { autoScan = true }
                path.append(route)
            })
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: AddRoute.self) { route in
                switch route {
                case .lookup(let number, let date):
                    FlightLookupView(number: number, date: date)
                case .route(let from):
                    RouteSearch(from: from)
                        .navigationTitle("Route search").navigationBarTitleDisplayMode(.inline)
                case .scan:
                    ScanImport(autoStart: $autoScan)
                        .navigationTitle("Scan boarding pass").navigationBarTitleDisplayMode(.inline)
                case .paste:
                    PasteImport()
                        .navigationTitle("Paste confirmation email").navigationBarTitleDisplayMode(.inline)
                case .calendar:
                    CalendarImport()
                        .navigationTitle("Import from Calendar").navigationBarTitleDisplayMode(.inline)
                case .manual:
                    ManualEntry()
                        .navigationTitle("Enter manually").navigationBarTitleDisplayMode(.inline)
                case .manualFor(let number, let date):
                    ManualEntry(number: number, date: date)
                        .navigationTitle("Enter manually").navigationBarTitleDisplayMode(.inline)
                case .airports:
                    AirportsView()
                }
            }
        }
        .onAppear {
            guard let start, !startedAt, path.isEmpty else { return }
            startedAt = true
            baseline = model.myFlights.count
            if start == .scan { autoScan = true }
            path.append(start)
        }
        .task { await model.syncCalendarFeeds() }
        .onChange(of: path) { old, new in
            if old.isEmpty && !new.isEmpty { baseline = model.myFlights.count }
            // A pushed screen pops itself after adding a flight; close the whole sheet then (also when manual entry
            // was opened from a lookup, so one pop leaves the lookup underneath).
            if new.count < old.count && model.myFlights.count > baseline { dismiss() }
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
                    if let note = SuggestedNote.text(for: c.suggested) {
                        Label(note, systemImage: "wand.and.stars").font(.caption).foregroundStyle(Theme.sky)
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
                            if await CandidateAdder.add(c, to: model) {
                                withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { _ = added.insert(c.id) }
                                AccessibilityNotification.Announcement(String(localized: "Added \(c.number)")).post()
                                if candidates.count == 1 {
                                    try? await Task.sleep(nanoseconds: 700_000_000)
                                    dismiss()
                                }
                            }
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
            if searching && results.isEmpty { LookupSkeleton(label: String(localized: "Searching")).transition(.opacity) }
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

    @MainActor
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
        } catch { message = FriendlyError.message(for: error) }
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

    init(from: AirportRef? = nil) { _from = State(initialValue: from) }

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
                        catch { message = FriendlyError.message(for: error) }
                        searching = false
                    }
                }
                .disabled(from == nil || to == nil || from?.code == to?.code || searching)
            } footer: { Text("Searches the departures board at the origin airport. Uses 2 of your monthly flight lookups.") }
            if searching { LookupSkeleton(rows: 3, label: String(localized: "Searching flights")).transition(.opacity) }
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
                            Text(r.statusLabel).font(.caption).foregroundStyle(Theme.muted)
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
    @State private var reading = false
    @State private var readTask: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                TextField("Paste a confirmation email, itinerary or message", text: $text, axis: .vertical)
                    .lineLimit(6...14)
                    .accessibilityIdentifier("paste.text")
                Button("Find flights") { find(String(text.prefix(50_000))) }
                    .disabled(text.isEmpty || reading)
                if text.isEmpty { InlineNotice(text: String(localized: "Paste text that contains a flight number, or tap Paste."), tone: .info) }
                PasteButton(payloadType: String.self) { s in
                    text = String(s.joined(separator: "\n").prefix(50_000))
                    find(text)
                }
            } footer: { Text("Text is read on this device only. Works with airline and travel-agency emails, calendar invites and chats.") }
            if reading {
                Section { LookupSkeleton(label: String(localized: "Reading the text on this device")) }
            } else if searched {
                Section {
                    CandidateList(candidates: found)
                } header: {
                    Text(found.isEmpty ? String(localized: "No flights found") : String(localized: "Found \(found.count)")).accessibilityAddTraits(.isHeader)
                } footer: {
                    if found.isEmpty {
                        Text("Try the Number tab, or paste the whole email including the flight number.")
                    } else if found.contains(where: { !$0.suggested.isEmpty }) {
                        Text("Suggested details were read by the on-device model. Check them before you add a flight.")
                    }
                }
            }
        }
        .onDisappear { readTask?.cancel() }
    }

    /// Rules first, at once; the on-device model only when they found nothing or left gaps, and only where it runs.
    private func find(_ input: String) {
        readTask?.cancel()
        let rule = ImportParser.parseText(input)
        guard OnDeviceFlightReader.shouldRead(after: rule) else { show(rule); return }
        reading = true
        readTask = Task {
            let merged = await OnDeviceFlightReader.candidates(in: input, source: "Pasted text", rule: rule)
            guard !Task.isCancelled else { return }
            show(merged)
        }
    }

    private func show(_ list: [ImportCandidate]) {
        found = list; searched = true; reading = false
        AccessibilityNotification.Announcement(found.isEmpty ? String(localized: "No flights found") : String(localized: "\(found.count) flights found")).post()
    }
}

/// The caption under a flight whose details came from the on-device model.
enum SuggestedNote {
    static func names(for fields: Set<SuggestedField>) -> [String] {
        SuggestedField.allCases.filter { fields.contains($0) }.map { f in
            switch f {
            case .number: return String(localized: "flight number")
            case .date: return String(localized: "date")
            case .route: return String(localized: "airports")
            case .bookingCode: return String(localized: "booking reference")
            }
        }
    }

    static func text(for fields: Set<SuggestedField>) -> String? {
        let list = names(for: fields)
        guard !list.isEmpty else { return nil }
        let joined = ListFormatter.localizedString(byJoining: list)
        return String(localized: "Suggested: \(joined)", comment: "Flight details read by the on-device model; the user should check them")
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
                    .buttonStyle(.borderless)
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

    init() {}

    /// Starts with a number and day already in place (from a lookup that found nothing).
    init(number: String, date: Date) {
        _number = State(initialValue: number)
        _dep = State(initialValue: date)
        _arr = State(initialValue: date.addingTimeInterval(3 * 3600))
    }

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
                    .environment(\.timeZone, from?.timeZone ?? .current)
                Toggle("Estimate arrival from distance", isOn: $autoArrival)
                if !autoArrival {
                    DatePicker("Arrival", selection: $arr)
                        .environment(\.timeZone, to?.timeZone ?? .current)
                }
                TextField("Seat (optional)", text: $seat).textInputAutocapitalization(.characters)
                    .focused($focus, equals: .seat).submitLabel(.done).onSubmit { focus = nil }
                if !autoArrival && arr <= dep { InlineNotice(text: String(localized: "Arrival must be after departure")) }
            } footer: { Text("Enter each time in that airport's local time. Use this for past flights or private and charter flights.") }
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
            .disabled(from == nil || to == nil || from?.code == to?.code || (!autoArrival && arr <= dep))
            if from == nil || to == nil {
                InlineNotice(text: String(localized: "Choose where you're flying from and to"), tone: .info)
            } else if from?.code == to?.code {
                InlineNotice(text: String(localized: "Choose two different airports"))
            }
        }
    }
}
