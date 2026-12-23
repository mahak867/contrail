import SwiftUI

/// Screens the Add Flight sheet can push.
enum AddRoute: Hashable {
    case lookup(number: String, date: Date)
    case route(from: AirportRef?)
    case scan, paste, calendar, manual, airports
    /// Manual entry started from a lookup that found nothing, with the number and day already filled in.
    case manualFor(number: String, date: Date)
}

// MARK: - History

/// What the person flies most, read from their own flights. Drives the placeholder, the
/// "Frequently used" list and the airline matches.
private struct AddHistory {
    struct Airline: Identifiable, Hashable {
        var code: String
        var name: String
        var count: Int
        var id: String { code }
        var displayName: String { name.isEmpty ? (AirlineDirectory.airline(iata: code)?.name ?? code) : name }
        /// "G9 · ABY" when the directory knows the ICAO code, else just the IATA code.
        var codeLine: String {
            guard let icao = AirlineDirectory.airline(iata: code)?.icao, !icao.isEmpty else { return code }
            return "\(code) · \(icao)"
        }
    }

    var airlines: [Airline] = []
    var airports: [AirportRef] = []

    init() {}

    init(flights: [Flight]) {
        var al: [String: Airline] = [:]
        var ap: [String: (AirportRef, Int)] = [:]
        for f in flights {
            var code = f.airlineIATA.uppercased()
            if code.isEmpty { code = FlightNumber.parse(f.number)?.airline ?? "" }
            if !code.isEmpty {
                var e = al[code] ?? Airline(code: code, name: f.airlineName, count: 0)
                if e.name.isEmpty { e.name = f.airlineName }
                e.count += 1
                al[code] = e
            }
            for a in [f.departure.airport, f.arrival.airport] where !a.code.isEmpty && a.code != "???" {
                ap[a.code] = (ap[a.code]?.0 ?? a, (ap[a.code]?.1 ?? 0) + 1)
            }
        }
        airlines = al.values.sorted { $0.count != $1.count ? $0.count > $1.count : $0.code < $1.code }
        airports = ap.values.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.code < $1.0.code }.map(\.0)
    }

    var placeholder: String {
        guard let al = airlines.first, let ap = airports.first else {
            return String(localized: "Airline, airport or flight number")
        }
        let name = al.displayName
        return String(localized: "\(name), \(ap.code) or \(al.code) 123", comment: "Search placeholder built from the user's own airline, airport and airline code")
    }
}

/// Live results for a typed query.
private struct AddResults {
    var query: String
    var flight: (airline: String, number: String)?
    var airlines: [AddHistory.Airline] = []
    var airports: [AirportRef] = []
    var isEmpty: Bool { flight == nil && airlines.isEmpty && airports.isEmpty }

    static func compute(_ raw: String, history: AddHistory) -> AddResults {
        let q = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var r = AddResults(query: raw)
        guard !q.isEmpty else { return r }
        if let p = FlightNumber.parse(q) {
            r.flight = p
            return r
        }
        let lower = q.lowercased(), upper = q.uppercased()
        var matches = history.airlines.filter { $0.code == upper || $0.code.hasPrefix(upper) || $0.name.lowercased().contains(lower) }
        var seen = Set(matches.map(\.code))
        for d in AirlineDirectory.search(q, limit: 8) where seen.insert(d.iata).inserted {
            matches.append(AddHistory.Airline(code: d.iata, name: d.name, count: 0))
        }
        r.airlines = matches
        if q.count >= 2 { r.airports = AirportDatabase.shared.search(q, limit: 8) }
        return r
    }
}

// MARK: - Small building blocks

/// Row press highlight.
private struct SearchRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Theme.route.opacity(0.12) : Color.clear)
            .contentShape(Rectangle())
    }
}

private struct SectionLabel: View {
    var text: LocalizedStringKey
    init(_ text: LocalizedStringKey) { self.text = text }
    var body: some View {
        Text(text)
            .font(.caption.weight(.semibold)).tracking(0.8).textCase(.uppercase)
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Rows in one rounded card, hairline between them.
private struct RowCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) { content }
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
    }
}

private struct RowDivider: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 0.5).padding(.leading, 64) }
}

// MARK: - Root

struct AddFlightSearchRoot: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var close: () -> Void
    var go: (AddRoute) -> Void

    @State private var query = ""
    @State private var history = AddHistory()
    @State private var results: AddResults?
    @State private var didFocus = false
    @State private var showDatePicker = false
    @State private var pickedDate = Date()
    @FocusState private var focused: Bool

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            header
            searchField
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if trimmed.isEmpty {
                        frequent
                        more
                    } else if let results {
                        resultsView(results)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Theme.ground.ignoresSafeArea())
        .task(id: model.myFlights.count) { history = AddHistory(flights: model.myFlights) }
        .task(id: query) {
            if trimmed.isEmpty { results = nil; return }
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let h = history, q = query
            let r = AddResults.compute(q, history: h)
            withAnimation(Theme.Motion.resolve(Theme.Motion.snappy, reduceMotion: reduceMotion)) { results = r }
        }
        .task {
            guard !didFocus else { return }
            didFocus = true
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
        .sheet(isPresented: $showDatePicker) { datePickerSheet }
    }

    // MARK: Header and field

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Flight")
                    .scaledRoundedFont(34, weight: .bold)
                    .minimumScaleFactor(0.7).lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                Text("Search an airline, airport or flight number")
                    .font(.subheadline).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 8)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contrailGlass(in: Circle(), interactive: true)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .accessibilityIdentifier("addFlight.close")
        }
        .padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 14)
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.muted).accessibilityHidden(true)
            TextField(history.placeholder, text: $query)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
                .submitLabel(.search)
                .focused($focused)
                .onSubmit(submit)
                .accessibilityLabel("Search airlines, airports and flight numbers")
                .accessibilityIdentifier("addFlight.search")
                .accessibilityHint("Type an airline, an airport or a flight number like BA 117")
            if !query.isEmpty {
                Button { query = ""; focused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14).padding(.trailing, query.isEmpty ? 14 : 2)
        .frame(minHeight: 50)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
        .padding(.horizontal, 16).padding(.bottom, 6)
    }

    // MARK: Actions

    private func submit() {
        let r = AddResults.compute(query, history: history)
        if let f = r.flight { go(.lookup(number: "\(f.airline) \(f.number)", date: Date())) }
        else if let a = r.airlines.first { prefill(a.code) }
        else if let ap = r.airports.first { go(.route(from: ap)) }
    }

    private func prefill(_ code: String) {
        query = code + " "
        focused = true
    }

    // MARK: Empty state

    @ViewBuilder private var frequent: some View {
        let airlines = Array(history.airlines.prefix(3))
        let airports = Array(history.airports.prefix(4))
        if !airlines.isEmpty || !airports.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionLabel("Frequently used")
                RowCard {
                    ForEach(Array(airlines.enumerated()), id: \.element.id) { i, a in
                        airlineRow(a)
                            .staggeredAppear(i)
                        if i < airlines.count - 1 || !airports.isEmpty { RowDivider() }
                    }
                    ForEach(Array(airports.enumerated()), id: \.element.id) { i, ap in
                        airportRow(ap)
                            .staggeredAppear(i + airlines.count)
                        if i < airports.count - 1 { RowDivider() }
                    }
                }
            }
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel("More")
            RowCard {
                moreRow("barcode.viewfinder", .indigo, "Scan boarding pass", hint: "Opens the camera to read the barcode on your boarding pass", route: .scan)
                    .accessibilityIdentifier("addFlight.more.scan")
                RowDivider()
                moreRow("doc.on.clipboard", .teal, "Paste confirmation email", hint: nil, route: .paste)
                    .accessibilityIdentifier("addFlight.more.paste")
                RowDivider()
                moreRow("calendar", .red, "Import from Calendar", hint: nil, route: .calendar)
                    .accessibilityIdentifier("addFlight.more.calendar")
                RowDivider()
                moreRow("square.and.pencil", .orange, "Enter manually", hint: nil, route: .manual)
                    .accessibilityIdentifier("addFlight.more.manual")
                RowDivider()
                moreRow("building.2", .green, "Browse airports", hint: nil, route: .airports)
                    .accessibilityIdentifier("addFlight.more.airports")
            }
        }
    }

    private func moreRow(_ symbol: String, _ tint: Color, _ title: LocalizedStringKey, hint: LocalizedStringKey?, route: AddRoute) -> some View {
        Button { go(route) } label: {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityHidden(true)
                Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
                    .lineLimit(2).minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 56)
        }
        .buttonStyle(SearchRowStyle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(hint ?? "")
    }

    // MARK: Rows

    private func airlineRow(_ a: AddHistory.Airline) -> some View {
        Button { prefill(a.code) } label: {
            HStack(spacing: 12) {
                AirlineBadge(iata: a.code, name: a.name, size: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(a.displayName).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    Text(a.codeLine).font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.right")
                    .font(.system(size: 13, weight: .bold)).foregroundStyle(Theme.route)
                    .frame(width: 44, height: 32)
                    .background(Theme.route.opacity(0.12), in: Capsule())
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 56)
        }
        .buttonStyle(SearchRowStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(a.displayName), \(a.codeLine)")
        .accessibilityHint("Starts a flight number with this airline")
        .accessibilityAddTraits(.isButton)
    }

    private func airportRow(_ ap: AirportRef) -> some View {
        Button { go(.route(from: ap)) } label: {
            HStack(spacing: 12) {
                FlagCoin(country: ap.country, size: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(ap.name).font(.body.weight(.semibold)).foregroundStyle(.primary).lineLimit(2)
                    Text([ap.iata, ap.icao, ap.city].filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Theme.muted)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(minHeight: 56)
        }
        .buttonStyle(SearchRowStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(ap.name), \(ap.code), \(ap.city)")
        .accessibilityHint("Searches flights departing from this airport")
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Results

    @ViewBuilder private func resultsView(_ r: AddResults) -> some View {
        if r.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.title2).foregroundStyle(Theme.muted).accessibilityHidden(true)
                Text("No matches. Try a flight number like EK 202.")
                    .font(.subheadline).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity).padding(.top, 40)
            .accessibilityElement(children: .combine)
        } else {
            if let f = r.flight { flightResult(f) }
            if !r.airlines.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Airlines")
                    RowCard {
                        ForEach(Array(r.airlines.enumerated()), id: \.element.id) { i, a in
                            airlineRow(a).staggeredAppear(i)
                            if i < r.airlines.count - 1 { RowDivider() }
                        }
                    }
                }
            }
            if !r.airports.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel("Airports")
                    RowCard {
                        ForEach(Array(r.airports.enumerated()), id: \.element.id) { i, ap in
                            airportRow(ap).staggeredAppear(i + r.airlines.count)
                            if i < r.airports.count - 1 { RowDivider() }
                        }
                    }
                }
            }
        }
    }

    private func flightResult(_ f: (airline: String, number: String)) -> some View {
        let display = "\(f.airline) \(f.number)"
        let name = history.airlines.first { $0.code == f.airline }?.name ?? AirlineDirectory.airline(iata: f.airline)?.name ?? ""
        let days = (0..<7).compactMap { Calendar.current.date(byAdding: .day, value: $0, to: Calendar.current.startOfDay(for: Date())) }
        return VStack(alignment: .leading, spacing: 8) {
            SectionLabel("Flight number")
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    AirlineBadge(iata: f.airline, name: name, size: 36).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display).font(.title3.weight(.bold)).foregroundStyle(.primary)
                        Text(name.isEmpty ? String(localized: "Choose the departure date") : name)
                            .font(.caption).foregroundStyle(Theme.muted)
                    }
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(days.enumerated()), id: \.offset) { i, d in
                            dateChip(d, index: i, number: display)
                        }
                        Button {
                            pickedDate = Date(); showDatePicker = true
                        } label: {
                            Label("Other date", systemImage: "calendar")
                                .font(.subheadline.weight(.semibold)).foregroundStyle(Theme.route)
                                .padding(.horizontal, 14).frame(minHeight: 44)
                                .overlay(Capsule().strokeBorder(Theme.route.opacity(0.4), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens a calendar to pick the departure date")
                    }
                }
            }
            .padding(14)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 0.5))
            .staggeredAppear(0)
        }
    }

    private func dateChip(_ d: Date, index: Int, number: String) -> some View {
        let label: String = index == 0 ? String(localized: "Today")
            : index == 1 ? String(localized: "Tomorrow")
            : d.formatted(.dateTime.weekday(.abbreviated).day())
        return Button { go(.lookup(number: number, date: d)) } label: {
            Text(label).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(Theme.route.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(d.formatted(date: .complete, time: .omitted))
        .accessibilityHint("Looks up \(number) on this date")
        .accessibilityIdentifier("addFlight.day.\(index)")
    }

    private var datePickerSheet: some View {
        NavigationStack {
            VStack {
                DatePicker("Departure date", selection: $pickedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical).padding(.horizontal, 12)
                Spacer(minLength: 0)
                Button {
                    showDatePicker = false
                    if let f = FlightNumber.parse(query) {
                        go(.lookup(number: "\(f.airline) \(f.number)", date: pickedDate))
                    }
                } label: {
                    Text("Search").font(.headline).frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent).tint(Theme.routeFill)
                .padding(16)
            }
            .navigationTitle("Departure date").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showDatePicker = false } } }
        }
        .presentationDetents([.large])
    }
}

// MARK: - Lookup by number and date

/// Looks one flight number up for a date and lets the person tap the flight they're taking. When nothing turns up it
/// never dead-ends: the days either side are one tap away, a failed lookup can be tried again, and the flight can be
/// entered by hand with the number and day already filled in.
struct FlightLookupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var number: String
    @State var date: Date
    @State private var results: [Flight] = []
    @State private var searching = true
    @State private var outcome: LookupOutcome?
    @State private var added: UUID?
    /// Bumped by Try again, so the lookup runs again for the same day.
    @State private var attempt = 0

    init(number: String, date: Date) {
        self.number = number
        _date = State(initialValue: date)
    }

    private struct SearchKey: Equatable {
        var date: Date
        var attempt: Int
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    AirlineBadge(iata: FlightNumber.parse(number)?.airline ?? "", name: "", size: 36).accessibilityHidden(true)
                    Text(FlightNumber.display(number)).font(.title3.weight(.bold))
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                DatePicker("Departure date", selection: $date, displayedComponents: .date)
            } footer: {
                Text(model.provider.isDemo ? String(localized: "Demo mode: any number returns a simulated flight.") : String(localized: "Searching \(model.provider.displayName). Use the date printed on your ticket."))
            }
            if searching {
                LookupSkeleton(label: String(localized: "Searching"))
                    .transition(.opacity)
            }
            if let outcome, !searching { outcomeSection(outcome) }
            if !results.isEmpty {
                Section {
                    ForEach(results) { f in row(f) }
                } header: {
                    Text(results.count > 1 ? String(localized: "Which flight?") : String(localized: "Found your flight")).accessibilityAddTraits(.isHeader)
                } footer: {
                    Text(results.count > 1 ? String(localized: "\(results.count) flights use this number. Tap the one you're taking.") : String(localized: "Tap it to add it to your flights."))
                }
            }
        }
        .navigationTitle("Flight lookup").navigationBarTitleDisplayMode(.inline)
        .task(id: SearchKey(date: date, attempt: attempt)) { await search() }
    }

    /// Nothing found, or the lookup failed: what happened in plain words, then the ways on.
    @ViewBuilder
    private func outcomeSection(_ outcome: LookupOutcome) -> some View {
        Section {
            InlineNotice(text: outcome.message, tone: outcome.isFailure ? .warning : .info)
            if outcome.isFailure {
                Button {
                    attempt += 1
                } label: { Label("Try again", systemImage: "arrow.clockwise") }
                .accessibilityIdentifier("lookup.retry")
            } else if outcome.offersOtherDays {
                ForEach(LookupOutcome.nearbyDays(around: date), id: \.self) { day in
                    Button {
                        date = day
                    } label: {
                        Label(String(localized: "Try \(day.formatted(.dateTime.weekday(.wide).day().month(.abbreviated)))",
                                     comment: "Looks the flight up again on another day, e.g. Try Thursday 24 Dec"),
                              systemImage: "calendar")
                    }
                }
            }
            NavigationLink(value: AddRoute.manualFor(number: FlightNumber.display(number), date: date)) {
                Label("Enter it by hand", systemImage: "square.and.pencil")
            }
            .accessibilityIdentifier("lookup.manual")
        }
    }

    private func row(_ f: Flight) -> some View {
        Button {
            guard added == nil else { return }
            model.add(f)
            AddHaptics.success()
            withAnimation(Theme.Motion.resolve(Theme.Motion.bouncy, reduceMotion: reduceMotion)) { added = f.id }
            AccessibilityNotification.Announcement(String(localized: "Added \(f.number)")).post()
            Task {
                try? await Task.sleep(nanoseconds: 700_000_000)
                dismiss()
            }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("\(f.number)  \(f.departure.airport.code) → \(f.arrival.airport.code)").font(.headline)
                        if f.source == .demo { DemoBadge() }
                    }
                    Text("\(f.departure.airport.city) to \(f.arrival.airport.city)").font(.subheadline).foregroundStyle(Theme.muted)
                    Text("Departs \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)) \(Fmt.day(f.departure.best, tz: f.departure.airport.timeZone)) · \(f.airlineName)")
                        .font(.caption).foregroundStyle(Theme.muted)
                }
                Spacer(minLength: 8)
                if added == f.id {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok).font(.title2)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(minHeight: 44)
        }
        .foregroundStyle(.primary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(f.number), \(f.departure.airport.city) to \(f.arrival.airport.city), departs \(Fmt.time(f.departure.best, tz: f.departure.airport.timeZone)) \(Fmt.day(f.departure.best, tz: f.departure.airport.timeZone)), \(f.airlineName)", comment: "VoiceOver: flight number, cities, departure time and date, airline"))
        .accessibilityValue(added == f.id ? String(localized: "Added") : (f.source == .demo ? String(localized: "Demo data") : ""))
        .accessibilityHint("Adds this flight")
        .accessibilityIdentifier("lookup.result.\(f.number)")
    }

    @MainActor
    private func search() async {
        guard FlightNumber.parse(number) != nil else {
            outcome = .invalidNumber
            searching = false
            return
        }
        searching = true; outcome = nil; results = []
        defer { searching = false }
        let day = Calendar.current.dateComponents([.year, .month, .day], from: date)
        do {
            let found = try await model.provider.flights(number: number, day: day)
            if Task.isCancelled { return }
            results = found
            if found.isEmpty {
                outcome = .nothingFound(FlightNumber.display(number))
            } else {
                RecentSearches.remember(number)
                AccessibilityNotification.Announcement(found.count > 1 ? String(localized: "\(found.count) flights found. Which flight?") : String(localized: "Flight found")).post()
            }
        } catch NetError.notFound {
            if !Task.isCancelled { outcome = .nothingFound(FlightNumber.display(number)) }
        } catch {
            if !Task.isCancelled { outcome = .failed(FriendlyError.message(for: error)) }
        }
        if let outcome, !Task.isCancelled {
            AccessibilityNotification.Announcement(outcome.message).post()
        }
    }
}

/// What a lookup that found no flight says, and which days it offers next. Pure, so it is unit-tested.
enum LookupOutcome: Equatable {
    case invalidNumber
    case nothingFound(String)
    case failed(String)

    var message: String {
        switch self {
        case .invalidNumber:
            return String(localized: "Enter an airline code and number, like BA 117")
        case .nothingFound(let number):
            return String(localized: "No \(number) found on that day. It may fly on the day before or after, or under another number.")
        case .failed(let message):
            return message
        }
    }

    /// A failed lookup offers Try again; an empty answer offers other days instead.
    var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    /// Only an empty answer for a valid number is worth another day.
    var offersOtherDays: Bool {
        if case .nothingFound = self { return true }
        return false
    }

    /// The day before and the day after `date`, for a quick second look (overnight and early flights are often filed
    /// under the neighbouring day).
    static func nearbyDays(around date: Date, calendar: Calendar = .current) -> [Date] {
        let start = calendar.startOfDay(for: date)
        return [-1, 1].compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
    }
}
