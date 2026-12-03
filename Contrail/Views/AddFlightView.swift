import SwiftUI
import PhotosUI
import Vision
import VisionKit

struct AddFlightView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss

    enum Mode: String, CaseIterable, Identifiable {
        case number = "Number", route = "Route", paste = "Paste", scan = "Scan", calendar = "Calendar", manual = "Manual"
        var id: String { rawValue }
    }
    @State private var mode: Mode = .number

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    Picker("Add by", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .sensoryFeedback(.selection, trigger: mode)
                    .frame(minWidth: 460)
                    .padding(.horizontal, 16)
                }
                .padding(.vertical, 8)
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

    var body: some View {
        ForEach(candidates) { c in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.summary).font(.subheadline.weight(.semibold))
                    Text([c.source, c.seat.map { "Seat \($0)" }, c.bookingCode.map { "Ref \($0)" }].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted)
                    if c.from == nil || c.to == nil { Text("Airports missing: will look up by number").font(.caption).foregroundStyle(Theme.warn) }
                }
                Spacer()
                if added.contains(c.id) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).accessibilityLabel("Added")
                        .transition(.scale.combined(with: .opacity))
                } else if adding == c.id {
                    ProgressView()
                } else {
                    Button("Add") {
                        adding = c.id
                        Task {
                            if var f = await model.resolve(c) {
                                f.travelReason = f.travelReason ?? c.travelReason
                                model.add(f)
                                withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { _ = added.insert(c.id) }
                            } else { model.lastError = "Couldn't find \(c.number). Try Manual." }
                            adding = nil
                        }
                    }.buttonStyle(.bordered)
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

    var body: some View {
        Form {
            Section {
                TextField("Flight number, e.g. UA 841", text: $number)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .onSubmit { Task { await search() } }
                DatePicker("Departure date", selection: $date, displayedComponents: .date)
                Button { Task { await search() } } label: {
                    HStack { Text("Search"); if searching { Spacer(); ProgressView() } }
                }
                .disabled(FlightNumber.parse(number) == nil || searching)
            } footer: {
                Text(model.provider.isDemo ? "Demo mode: any number returns a simulated flight." : "Searching \(model.provider.displayName). Use the date printed on your ticket.")
            }
            if let message { Section { Text(message).foregroundStyle(Theme.warn) } }
            if !results.isEmpty {
                Section("Results") {
                    ForEach(results) { f in
                        Button {
                            model.add(f)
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
                    }
                }
            }
        }
    }

    func search() async {
        searching = true; message = nil; results = []
        defer { searching = false }
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        do { results = try await model.provider.flights(number: number, day: day) }
        catch { message = error.localizedDescription }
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

    var body: some View {
        Form {
            Section {
                AirportPicker(title: "From", selection: $from)
                AirportPicker(title: "To", selection: $to)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                Button("Find flights") {
                    guard let from, let to else { return }
                    searching = true; message = nil
                    Task {
                        do { rows = try await model.provider.route(from: from, to: to, day: date); if rows.isEmpty { message = "No direct flights found that day." } }
                        catch { message = error.localizedDescription }
                        searching = false
                    }
                }
                .disabled(from == nil || to == nil || searching)
            } footer: { Text("Searches the departures board at the origin airport. Uses 2 data requests.") }
            if searching { ProgressView() }
            if let message { Section { Text(message).foregroundStyle(Theme.warn) } }
            Section {
                ForEach(rows) { r in
                    Button {
                        let c = ImportCandidate(number: r.number, date: r.scheduled, from: from, to: to, departureTime: r.scheduled, airlineName: r.airline, source: "Route search")
                        Task { if let f = await model.resolve(c) { model.add(f); dismiss() } }
                    } label: {
                        HStack {
                            Text(Fmt.time(r.best, tz: from?.timeZone ?? .current)).font(.headline.monospacedDigit())
                            VStack(alignment: .leading) {
                                Text(r.number).font(.subheadline.weight(.semibold))
                                Text(r.airline).font(.caption).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Text(r.status).font(.caption).foregroundStyle(Theme.muted)
                        }
                    }.foregroundStyle(.primary)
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
                Text(selection.map { "\($0.code) · \($0.city)" } ?? "Choose").foregroundStyle(Theme.muted)
            }
        }
        .sheet(isPresented: $open) {
            NavigationStack {
                List(AirportDatabase.shared.search(query)) { a in
                    Button {
                        selection = a; open = false
                    } label: {
                        VStack(alignment: .leading) {
                            Text("\(a.code)  \(a.city)").font(.headline)
                            Text("\(a.name), \(a.country)").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }.foregroundStyle(.primary)
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "City, airport or code")
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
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
                Button("Find flights") { found = ImportParser.parseText(text); searched = true }
                    .disabled(text.isEmpty)
                PasteButton(payloadType: String.self) { s in
                    text = s.joined(separator: "\n")
                    found = ImportParser.parseText(text); searched = true
                }
            } footer: { Text("Text is read on this device only. Works with airline and travel-agency emails, calendar invites and chats.") }
            if searched {
                Section(found.isEmpty ? "No flights found" : "Found \(found.count)") { CandidateList(candidates: found) }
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
            if let message { Section { Text(message).foregroundStyle(Theme.warn) } }
            if !found.isEmpty { Section("Found") { CandidateList(candidates: found) } }
        }
        .sheet(isPresented: $scanning) {
            BarcodeScanner { payload in
                scanning = false
                handle(payload)
            }
            .ignoresSafeArea()
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data)?.cgImage else { return }
                let payloads = BarcodeReader.read(img)
                if payloads.isEmpty { message = "No boarding-pass barcode found in that image." }
                payloads.forEach(handle)
            }
        }
    }

    func handle(_ payload: String) {
        if let c = ImportParser.parseBoardingPass(payload) {
            if !found.contains(where: { $0.number == c.number && $0.date == c.date }) { found.append(c) }
            message = nil
        } else {
            message = "That barcode isn't a boarding pass."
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

    var body: some View {
        Form {
            Section {
                Button {
                    scanning = true
                    Task {
                        do { found = try await CalendarSync.scan(); message = found.isEmpty ? "No flight numbers found in your calendar for the next year." : nil }
                        catch { message = error.localizedDescription }
                        scanning = false
                    }
                } label: { HStack { Label("Find flights in my calendar", systemImage: "calendar"); if scanning { Spacer(); ProgressView() } } }
            } footer: { Text("Looks for flight numbers in event titles, locations and notes. Your calendar is read on this device only.") }
            if let message { Section { Text(message).foregroundStyle(Theme.muted) } }
            if !found.isEmpty { Section("Found \(found.count)") { CandidateList(candidates: found) } }
            feedsSection
        }
    }

    private var feedsSection: some View {
        Section {
            HStack {
                TextField("Calendar feed URL (https:// or webcal://)", text: $feedURL)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                    .onSubmit(addFeed)
                Button("Add", action: addFeed)
                    .disabled(AppModel.feedURL(feedURL) == nil)
            }
            ForEach(model.settings.calendarFeeds, id: \.self) { feed in
                Text(feed).font(.footnote).lineLimit(1).truncationMode(.middle)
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
                HStack { Label("Sync now", systemImage: "arrow.triangle.2.circlepath"); if syncing { Spacer(); ProgressView() } }
            }
            .disabled(model.settings.calendarFeeds.isEmpty || syncing)
            if let feedMessage { Text(feedMessage).font(.footnote).foregroundStyle(Theme.muted) }
        } header: { Text("Calendar feeds (TripIt, airline calendars)") } footer: {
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

    var body: some View {
        Form {
            Section {
                TextField("Flight number", text: $number).textInputAutocapitalization(.characters)
                TextField("Airline (optional)", text: $airline)
                AirportPicker(title: "From", selection: $from)
                AirportPicker(title: "To", selection: $to)
            }
            Section {
                DatePicker("Departure", selection: $dep)
                Toggle("Estimate arrival from distance", isOn: $autoArrival)
                if !autoArrival { DatePicker("Arrival", selection: $arr) }
                TextField("Seat (optional)", text: $seat).textInputAutocapitalization(.characters)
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
                dismiss()
            }
            .disabled(from == nil || to == nil || (!autoArrival && arr <= dep))
        }
    }
}
