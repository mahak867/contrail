import Foundation
import SwiftUI
import BackgroundTasks
#if canImport(UIKit)
import UIKit
#endif

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var flights: [Flight] = []
    @Published var settings: AppSettings { didSet { if settings != oldValue { settings.save(); objectWillChange.send() } } }
    @Published var isRefreshing = false
    @Published var lastError: String?
    @Published var selectedFlightID: UUID?
    /// A keyboard command (Command-N, -F or -R) waiting for the screen on show to carry it out.
    @Published var pendingCommand: AppCommand?
    /// Set by a "Show gate on map" notification action; the detail view consumes it and zooms to the gate.
    @Published var pendingGateFocus: UUID?
    @Published var pendingFriendImport: Flight?
    /// Flights found in a file shared to Contrail, waiting for you to pick which to add.
    @Published var pendingSharedImport: SharedImport?
    /// A flight someone sent as a `.contrailflight` file (AirDrop), waiting for "Follow this flight".
    @Published var pendingFlightOffer: FlightOffer?
    /// When the last refresh finished without an error, foreground or background.
    @Published var lastCheck: Date?
    /// When iOS may next run our background refresh (earliest, not a promise).
    @Published var nextCheckAfter: Date?
    @Published var lastForegroundCheck: Date?
    @Published var lastBackgroundCheck: Date?

    // Caches for airport conditions.
    @Published var weather: [String: AirportWeather] = [:]
    @Published var airportStats: [String: AirportDelayStats] = [:]
    @Published var faaPrograms: [FAAProgram] = []
    /// Plain-word NOTAMs per airport code; only filled when FAA NOTAM API credentials are set.
    @Published var notams: [String: [PlainNOTAM]] = [:]
    @Published var leavePlans: [UUID: LeavePlan] = [:]
    @Published var histories: [UUID: [Flight]] = [:]
    /// Set by the Contrail Focus filter (hide friends' flights, silence their alerts).
    @Published var focusFilter = FocusFilterState.load()
    private var faaFetchedAt: Date?
    private var weatherFetchedAt: [String: Date] = [:]
    private var statsFetchedAt: [String: Date] = [:]
    private var notamsFetchedAt: [String: Date] = [:]
    /// Registrations already looked up this launch (hit or miss), so a missing record is not requested on every refresh.
    private var aircraftLookedUp: Set<String> = []
    private var inboundFetchedAt: [UUID: Date] = [:]

    var apiKey: String? {
        get { Keychain.get("aerodatabox.key") }
        set { Keychain.set(newValue, for: "aerodatabox.key"); objectWillChange.send() }
    }

    /// The user's own free FAA NOTAM API credentials (https://api.faa.gov), kept in the Keychain like the AeroDataBox key.
    var notamClientID: String? {
        get { Keychain.get("faa.notam.clientID") }
        set { Keychain.set(newValue, for: "faa.notam.clientID"); resetNOTAMs() }
    }

    var notamClientSecret: String? {
        get { Keychain.get("faa.notam.clientSecret") }
        set { Keychain.set(newValue, for: "faa.notam.clientSecret"); resetNOTAMs() }
    }

    var hasNOTAMCredentials: Bool { notamClientID?.isEmpty == false && notamClientSecret?.isEmpty == false }

    /// New or removed credentials: drop what was fetched so the next load asks again (or shows nothing).
    private func resetNOTAMs() {
        notams = [:]
        notamsFetchedAt = [:]
        objectWillChange.send()
    }

    var provider: FlightDataProvider {
        if !settings.useDemoData, let k = apiKey, !k.isEmpty { return AeroDataBoxProvider(apiKey: k) }
        return DemoProvider()
    }

    private init() {
        settings = AppSettings.load()
        flights = SharedStore.loadFlights()
        lastForegroundCheck = SharedStore.defaults.object(forKey: "lastForegroundRefresh") as? Date
        lastBackgroundCheck = SharedStore.defaults.object(forKey: "lastBackgroundRefresh") as? Date
        nextCheckAfter = SharedStore.defaults.object(forKey: "nextBackgroundRefreshAfter") as? Date
        lastCheck = [lastForegroundCheck, lastBackgroundCheck].compactMap { $0 }.max()
        // A new install starts empty: the welcome and the empty states offer a labelled demo trip instead.
        // Screenshot runs still start from the demo flights (or from nothing, for the empty-state shot).
        if ScreenshotScenario.startsEmpty {
            flights = []
        } else if ScreenshotScenario.isActive && flights.isEmpty {
            flights = DemoProvider.sampleFlights()
            persist()
        }
        // ADS-B tracks: drop the ones past their 30 days, and give screenshot runs a flown line to draw.
        TrackStore.shared.prune(flights: flights)
        if ScreenshotScenario.isActive { TrackStore.shared.seedForScreenshots(flights) }
        Task { await TrackStore.shared.save() }
        // Schedule records: drop those of flights long gone; screenshot runs can show a changed schedule.
        ScheduleStore.shared.prune(flights: flights)
        if ScreenshotScenario.isActive, UserDefaults.standard.bool(forKey: "contrail.shot.schedule") {
            ScheduleStore.shared.seedForScreenshots(flights)
        }
    }

    // MARK: Collections

    var myFlights: [Flight] { flights.filter { !$0.isFriend } }

    // MARK: Sample trip

    var sampleTripIDs: Set<UUID> { Set(settings.sampleTripIDs) }
    func isSample(_ f: Flight) -> Bool { settings.sampleTripIDs.contains(f.id) }
    /// The demo trip is loaded and at least one of its flights is still here.
    var hasSampleTrip: Bool { !settings.sampleTripIDs.isEmpty && flights.contains { isSample($0) } }
    /// Flights you added yourself or a friend shared, still to land.
    func upcomingTracked(now: Date = .now) -> [Flight] { FirstRun.upcomingTracked(flights, sampleIDs: sampleTripIDs, now: now) }

    /// Adds the made-up demo trip next to anything already saved. Nothing is looked up, so no data key is spent on it.
    func loadSampleTrip() {
        let result = FirstRun.SampleTrip.add(FirstRun.SampleTrip.flights(), to: flights)
        flights = result.flights
        settings.sampleTripIDs = FirstRun.SampleTrip.live(ids: settings.sampleTripIDs, in: flights) + result.added
        persist()
    }

    /// Removes every flight of the demo trip in one go, with its reminders, Live Activity and Spotlight entry.
    func removeSampleTrip() {
        let ids = sampleTripIDs
        for f in flights where ids.contains(f.id) {
            Notifier.cancelAll(for: f)
            Spotlight.remove(f.id)
            Task { await LiveActivities.stop(f) }
        }
        flights = FirstRun.SampleTrip.remove(from: flights, ids: ids)
        settings.sampleTripIDs = []
        persist()
    }
    var friendFlights: [Flight] { flights.filter(\.isFriend) }

    func active(now: Date = .now) -> [Flight] {
        myFlights.filter { $0.arrival.best > now.addingTimeInterval(-3 * 3600) }.sorted { $0.departure.best < $1.departure.best }
    }

    func past(now: Date = .now) -> [Flight] {
        myFlights.filter { $0.arrival.best <= now.addingTimeInterval(-3 * 3600) }.sorted { $0.departure.best > $1.departure.best }
    }

    func flight(_ id: UUID) -> Flight? { flights.first { $0.id == id } }

    var connections: [ConnectionPlan] { ConnectionAnalyzer.plans(for: active(), citizenship: settings.citizenship) }

    func connection(after f: Flight) -> ConnectionPlan? { connections.first { $0.first.id == f.id } }
    func connection(before f: Flight) -> ConnectionPlan? { connections.first { $0.next.id == f.id } }

    // MARK: Mutations

    func add(_ f: Flight) {
        var f = f
        if f.stamps == nil, f.source == .manual || f.source == .imported {
            // Hand-entered times are stamped as such, so the UI never presents them as live.
            f.setStamp(.depTime, source: f.source == .manual ? "You" : "Import", at: .now, changed: true)
            f.setStamp(.arrTime, source: f.source == .manual ? "You" : "Import", at: .now, changed: true)
        }
        let aFriend = String(localized: "a friend")
        if f.events.isEmpty { f.events.append(FlightEvent(date: .now, kind: .added, message: f.isFriend ? String(localized: "Shared by \(f.friendName ?? aFriend)") : String(localized: "Added to your flights"))) }
        if let i = flights.firstIndex(where: { existing in
            existing.sharesNumber(with: f)
                && existing.departure.airport.code == f.departure.airport.code
                && Calendar.current.isDate(existing.departure.scheduled, inSameDayAs: f.departure.scheduled) && existing.isFriend == f.isFriend }) {
            f.id = flights[i].id
            flights[i] = merge(old: flights[i], new: f)
            // Added for real: it is yours now, not part of the demo trip.
            settings.sampleTripIDs.removeAll { $0 == f.id }
        } else {
            flights.append(f)
        }
        persist()
        Task { await refresh(id: f.id, force: true) }
    }

    func update(_ f: Flight) {
        guard let i = flights.firstIndex(where: { $0.id == f.id }) else { return }
        flights[i] = f
        persist()
    }

    func delete(_ f: Flight) {
        flights.removeAll { $0.id == f.id }
        if isSample(f) { settings.sampleTripIDs.removeAll { $0 == f.id } }
        Notifier.cancelAll(for: f)
        Notifier.setAlertLevel(.everything, id: f.id)
        Spotlight.remove(f.id)
        Task { await LiveActivities.stop(f) }
        TrackStore.shared.remove(f.id)
        ScheduleStore.shared.remove(f.id)
        persist()
        Task { await TrackStore.shared.save() }
    }

    // MARK: Saving

    /// Nested refreshes (refresh-all calls refresh per flight) save once at the end instead of once per flight.
    private var persistBatchDepth = 0
    private var persistPending = false
    private var persistGeneration = 0
    private var lastWidgetDigest: Int?
    /// The latest disk write and the widget reload that follows it, so a background task can wait for both.
    private var pendingWrite: Task<Void, Never>?

    /// Saves the flights and tells widgets, controls, Spotlight and the watch, doing only the parts that changed.
    /// Encoding and writing happen off the main actor; a newer save always wins over an older one still queued.
    func persist() {
        if persistBatchDepth > 0 { persistPending = true; return }
        persistPending = false
        persistGeneration += 1
        let generation = persistGeneration, snapshot = flights, now = Date()
        let digest = EfficiencyPolicy.widgetDigest(snapshot, now: now)
        let reloadWidgets = digest != lastWidgetDigest
        lastWidgetDigest = digest
        let write = Task.detached(priority: .utility) { await FlightWriter.shared.write(snapshot, generation: generation) }
        let previous = pendingWrite
        pendingWrite = Task {
            await previous?.value
            await write.value
            // Widgets read the file, so they reload only after it is on disk.
            if reloadWidgets { Widgets.reload() }
        }
        FlightSpotlight.sync(snapshot, sharedBy: settings.displayName, now: now)
        WatchBridge.shared.send(snapshot, citizenship: settings.citizenship)
    }

    /// Runs `work` with saving deferred to one save at the end (if anything asked to save).
    func batchingSaves(_ work: () async -> Void) async {
        persistBatchDepth += 1
        await work()
        persistBatchDepth -= 1
        if persistBatchDepth == 0 && persistPending { persist() }
    }

    /// Waits until the last save is on disk and the widgets have been told. Background work calls this before it
    /// reports completion, since iOS may suspend the app right after.
    func flushSaves() async {
        await pendingWrite?.value
    }

    // MARK: Refresh

    /// How long iOS should wait before waking us for the next background refresh.
    var backgroundRefreshDelay: TimeInterval {
        EfficiencyPolicy.backgroundRefreshDelay(flights, now: .now,
                                                watchesAirports: settings.alertAirportDisruptions && !settings.favoriteAirports.isEmpty)
    }

    /// Refresh everything that's live or coming up. Past flights are left alone.
    func refreshAll(force: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        lastError = nil
        // The sync server, when one is set up: pull other devices' changes and the server's fresh statuses first,
        // so flights it just checked aren't fetched again here.
        await BackendSync.shared.syncIfConfigured(model: self)
        let now = Date()
        // With a real data key, the made-up sample trip isn't looked up (it would only spend lookups on fake numbers).
        let providerIsDemo = provider.isDemo
        let samples = sampleTripIDs
        let due = flights.filter { f in
            if !FirstRun.looksUp(f.id, sampleIDs: samples, providerIsDemo: providerIsDemo) { return false }
            let start = f.departure.best.addingTimeInterval(-3 * 24 * 3600), end = f.arrival.best.addingTimeInterval(2 * 3600)
            guard now >= start && now <= end else { return false }
            guard !force, let u = f.lastUpdated else { return true }
            // Poll faster near and during the flight.
            let near = abs(f.departure.best.timeIntervalSince(now)) < 3 * 3600 || FlightClock.phase(f, at: now) == .enRoute
            return now.timeIntervalSince(u) > (near ? 120 : 15 * 60)
        }
        // Flights 3 to 120 days out: a schedule check every 12 or 24 hours, to catch retimes, new numbers, new airports and
        // cancellations long before the day. Only with a real data key (the demo source never changes a schedule).
        let schedules = ScheduleStore.shared
        let dueIDs = Set(due.map(\.id))
        let scheduleDue: [Flight] = providerIsDemo ? [] : flights.filter { f in
            FirstRun.looksUp(f.id, sampleIDs: samples, providerIsDemo: providerIsDemo) && !dueIDs.contains(f.id)
                && ScheduleWatch.isDue(f, lastCheck: schedules.lastCheck(f.id), now: now)
        }
        await batchingSaves {
            if settings.useFAA, faaFetchedAt.map({ now.timeIntervalSince($0) > 600 }) ?? true {
                faaPrograms = await FAAStatus.current()
                faaFetchedAt = now
            }
            for f in due { await refresh(id: f.id, force: true) }
            for f in scheduleDue {
                schedules.markChecked(f.id, at: now)
                await refresh(id: f.id, force: true)
            }
            if settings.alertAirportDisruptions {
                for code in settings.favoriteAirports.prefix(8) {
                    if let a = AirportDatabase.shared.airport(code) { await loadConditions(a) }
                }
                checkAirportDisruptions()
            }
            await LiveActivities.autoManage(flights, enabled: settings.autoLiveActivities, manualOnly: samples)
            startFocusLiveActivity(now: now)   // a Travel Focus can ask for the next flight's activity
            CalendarSync.keepCurrent(flights)
            persist()
        }
        await flushSaves()
        // Live web pages: send the fresh times to the pages still running.
        await LiveShareManager.shared.syncAll(flights)
        recordCheck(success: lastError == nil, at: now)
        // Travel day: offer "Next flight" and "What's my gate" as Siri suggestions (the demo trip doesn't count).
        SiriSuggestions.donateIfTravelDay(flights.filter { !isSample($0) })
    }

    /// Notes a finished refresh for the "alerts armed" status, and reads when iOS may next wake us.
    private func recordCheck(success: Bool, at date: Date) {
        if success {
            var background = false
            #if canImport(UIKit)
            background = UIApplication.shared.applicationState == .background
            #endif
            let key = background ? "lastBackgroundRefresh" : "lastForegroundRefresh"
            SharedStore.defaults.set(date, forKey: key)
            if background { lastBackgroundCheck = date } else { lastForegroundCheck = date }
            lastCheck = date
        }
        refreshNextCheck()
    }

    /// Reads the earliest date of the pending background refresh request. Call after scheduling one.
    func refreshNextCheck() {
        BGTaskScheduler.shared.getPendingTaskRequests { requests in
            let next = requests.compactMap(\.earliestBeginDate).min()
            Task { @MainActor in
                self.nextCheckAfter = next
                if let next { SharedStore.defaults.set(next, forKey: "nextBackgroundRefreshAfter") }
            }
        }
    }

    func refresh(id: UUID, force: Bool = false) async {
        // Pull to refresh and "Refresh now" on a demo-trip flight come here too, not only refresh-all.
        guard let old = flight(id), FirstRun.looksUp(id, sampleIDs: sampleTripIDs, providerIsDemo: provider.isDemo) else { return }
        var f = old
        let p = provider
        // What the source listed this time, before merging: its scheduled times are the airline's current schedule.
        var sourced: Flight?
        do {
            if old.source == .live || old.source == .demo || p.isDemo == false {
                let fresh = try await p.refresh(old)
                sourced = fresh
                f = merge(old: old, new: fresh)
            }
        } catch NetError.notFound {
            // Keep what we have; manual and imported flights often aren't in the data source.
        } catch {
            lastError = FriendlyError.message(for: error)
        }

        let hoursToDep = f.departure.best.timeIntervalSinceNow / 3600

        // Aircraft details (age, first flight) once per registration.
        if let reg = f.aircraft?.registration, f.aircraft?.ageYears == nil, !p.isDemo, aircraftLookedUp.insert(reg.uppercased()).inserted,
           let info = try? await p.aircraft(registration: reg) {
            f.aircraft = FlightReconciler.mergeAircraft(f.aircraft, info)
            f.setStamp(.aircraft, source: p.displayName, at: .now, changed: false)
        }
        // Where's my plane: 25 hours before departure until we leave.
        // At most every 10 minutes: the inbound lookup costs up to two requests.
        if hoursToDep < 25 && !FlightClock.phase(f).hasDeparted,
           inboundFetchedAt[id].map({ Date().timeIntervalSince($0) > 10 * 60 }) ?? true {
            inboundFetchedAt[id] = Date()
            if let inb = try? await p.inbound(for: f) {
                var inb = inb
                if inb.position == nil, settings.usesLivePositions, let hex = f.aircraft?.icao24 {
                    inb.position = await LivePositions.fix(hex: hex, settings: settings)?.position
                }
                f.inbound = inb
            }
        }
        // Live position from ADS-B (adsb.fi, then adsb.lol, then OpenSky, as switched on) from just before departure until
        // the landing is seen. Each fix also goes into the flight's thinned track, and the track's takeoff and landing
        // fill the runway times the schedule feed hasn't given yet.
        let landingSeen = ADSBMilestones.observe(TrackStore.shared.track(id), flight: f).landing != nil
        var patternEvent: FlightEvent?
        if settings.usesLivePositions, LivePositions.shouldPoll(f, now: .now, landingSeen: landingSeen), let hex = f.aircraft?.icao24,
           let fix = await LivePositions.fix(hex: hex, settings: settings) {
            OpenSky.apply(fix.position, to: &f)
            detectDiversion(&f)
            let before = TrackPatterns.summary(TrackStore.shared.track(id), flight: f, now: .now)
            TrackStore.shared.record(fix, for: id)
            FlightReconciler.applyADSB(ADSBMilestones.observe(TrackStore.shared.track(id), flight: f), to: &f)
            // Holding, a go-around or a slow stretch near the arrival that this fix revealed.
            let after = TrackPatterns.summary(TrackStore.shared.track(id), flight: f, now: .now)
            patternEvent = TrackPatterns.event(before: before, after: after, flight: f, now: .now)
        }
        // Airport conditions for the next 24 hours.
        if hoursToDep < 24 && !FlightClock.phase(f).isFinished {
            await loadConditions(f.departure.airport)
            await loadConditions(f.arrival.airport)
        }
        // Forecast.
        if !FlightClock.phase(f).hasDeparted && f.phase != .cancelled {
            let inputs = DelayPredictor.Inputs(inbound: f.inbound, departureStats: airportStats[f.departure.airport.code],
                                               arrivalStats: airportStats[f.arrival.airport.code], faa: faaPrograms,
                                               departureWeather: weather[f.departure.airport.code], arrivalWeather: weather[f.arrival.airport.code],
                                               history: histories[f.id] ?? [])
            f.forecast = DelayPredictor.forecast(f, inputs)
        }

        var events = diff(old: old, new: f)
        // Schedule changes against what was booked: one event per change, in place of the delay the same retime causes.
        if let sourced, !old.isFriend, !isSample(old), !FlightClock.phase(f).hasDeparted {
            let (record, change) = ScheduleWatch.update(ScheduleStore.shared.record(id), stored: old, fresh: sourced, merged: f, now: .now)
            ScheduleStore.shared.set(record, for: id)
            if let change { events = ScheduleWatch.combine(events, with: change) }
        }
        if let patternEvent { events.append(patternEvent) }
        f.events.append(contentsOf: events)
        // The lookups above suspend. A flight deleted meanwhile stays deleted: no alerts, and no reminders put back
        // after `delete` took them away.
        guard let i = flights.firstIndex(where: { $0.id == id }) else { return }
        ForecastLedger.record(f)
        ForecastLedger.resolve(f)
        flights[i] = f
        // The demo trip never sends alerts or reminders; a Live Activity you started on one still follows it.
        if !isSample(f) {
            notify(events, for: f, previous: old)
            Notifier.scheduleReminders(for: PlanStore.shared.visible(f), settings: settings, leaveAt: leavePlans[f.id]?.leaveAt, plan: leavePlans[f.id])
        }
        await LiveActivities.update(f)
        persist()
        await TrackStore.shared.save()
    }

    /// Applies a status the sync server fetched as if this device had refreshed: merged, diffed and alerted the same way.
    /// Ignored when this device already holds something newer. The caller persists.
    func applyFetched(_ fresh: Flight, to id: UUID, observedAt: Date) {
        guard let old = flight(id), observedAt > (old.lastUpdated ?? .distantPast) else { return }
        var f = merge(old: old, new: fresh)
        f.lastUpdated = observedAt
        let events = diff(old: old, new: f)
        f.events.append(contentsOf: events)
        guard let i = flights.firstIndex(where: { $0.id == id }) else { return }
        flights[i] = f
        notify(events, for: f, previous: old)
        Notifier.scheduleReminders(for: PlanStore.shared.visible(f), settings: settings, leaveAt: leavePlans[f.id]?.leaveAt, plan: leavePlans[f.id])
        Task { await LiveActivities.update(f) }
    }

    /// An aircraft sitting on the ground at an airport that is neither end of the trip has diverted.
    private func detectDiversion(_ f: inout Flight) {
        guard f.divertedTo == nil, let p = f.position, p.onGround, FlightClock.phase(f).hasDeparted,
              Date().timeIntervalSince(p.reportedAt) < 10 * 60 else { return }
        let here = p.coordinate
        guard GeoMath.distanceKm(here, f.departure.airport.coordinate) > 50 else { return }
        if GeoMath.distanceKm(here, f.arrival.airport.coordinate) < 10 { return }
        let nearest = AirportDatabase.shared.all.filter { !$0.iata.isEmpty }
            .map { ($0, GeoMath.distanceKm(here, $0.coordinate)) }.min { $0.1 < $1.1 }
        if let (a, d) = nearest, d < 10, a.code != f.departure.airport.code, a.code != f.arrival.airport.code { f.divertedTo = a }
    }

    func loadConditions(_ a: AirportRef) async {
        let now = Date()
        if settings.useWeather, weatherFetchedAt[a.code].map({ now.timeIntervalSince($0) > 900 }) ?? true {
            if let w = await AviationWeather.weather(for: a) { weather[a.code] = w }
            weatherFetchedAt[a.code] = now
        }
        if statsFetchedAt[a.code].map({ now.timeIntervalSince($0) > 900 }) ?? true {
            if let s = try? await provider.airportDelays(a) { airportStats[a.code] = s }
            statsFetchedAt[a.code] = now
        }
        // NOTAMs only with the user's own FAA credentials, at most every 30 minutes per airport.
        if let id = notamClientID, let secret = notamClientSecret, !id.isEmpty, !secret.isEmpty,
           notamsFetchedAt[a.code].map({ now.timeIntervalSince($0) > 1800 }) ?? true {
            notamsFetchedAt[a.code] = now
            if let raws = await FAANOTAMs.texts(for: a, clientID: id, clientSecret: secret) {
                notams[a.code] = raws.compactMap { NOTAMDecoder.decode($0, airport: a) }
            }
        }
    }

    /// After a flight's alert level changes: puts back, or takes away, its scheduled reminders.
    func rescheduleReminders(for id: UUID) {
        guard let f = flights.first(where: { $0.id == id }) else { return }
        Notifier.scheduleReminders(for: PlanStore.shared.visible(f), settings: settings, leaveAt: leavePlans[f.id]?.leaveAt, plan: leavePlans[f.id])
    }

    /// Screenshot runs: fixed weather, so the outlook shows the same kind of thing on every run.
    func seedWeather(_ w: AirportWeather, for code: String) {
        weather[code] = w
        weatherFetchedAt[code] = Date()
    }

    func loadHistory(for f: Flight, days: Int = 7) async {
        histories[f.id] = await provider.history(of: f, days: days)
        await refresh(id: f.id)
    }

    func planLeave(for f: Flight) async {
        if let plan = await WhenToLeave.plan(for: f, settings: settings) {
            leavePlans[f.id] = plan
            Notifier.scheduleReminders(for: PlanStore.shared.visible(f), settings: settings, leaveAt: plan.leaveAt, plan: plan)
        }
    }

    // MARK: Merging and change detection

    func merge(old: Flight, new: Flight) -> Flight { FlightReconciler.merge(old: old, new: new) }

    func diff(old o: Flight, new n: Flight) -> [FlightEvent] { FlightReconciler.diff(old: o, new: n, others: flights) }

    /// Whether a friend's alert level lets this event through.
    private func friendAllows(_ ev: FlightEvent, for f: Flight) -> Bool {
        let level = settings.friends.first { $0.name == f.friendName }?.alertLevel ?? .basics
        switch level {
        case .none: return false
        case .everything: return true
        case .justLanded: return ev.kind == .landed || ev.kind == .arrived
        case .basics:
            switch ev.kind {
            case .departed, .takeoff, .landed, .arrived, .cancelled, .diverted: return true
            case .delay: return f.departure.delayMinutes >= 30 || f.arrival.delayMinutes >= 30
            default: return false
            }
        }
    }

    private func notify(_ events: [FlightEvent], for f: Flight, previous: Flight) {
        let s = settings
        // Warnings from before the airline says anything are Premium; everything it has announced is sent to everyone.
        let early = !PlanStore.shared.isLocked(.earlyWarnings)
        let events = PlanGate.alerts(events, earlyWarnings: early)
        let f = PlanGate.visible(f, earlyWarnings: early)
        if f.isFriend && (!s.alertFriends || !focusFilter.allowsFriendAlert()) { return }
        // Crew (global or per flight) don't need passenger-only alerts such as baggage.
        let crew = s.crewMode || f.travelReason == .crew
        let hasTail = events.contains { $0.kind == .tailAssigned }
        var toSend: [FlightEvent] = []
        for ev in events {
            if f.isFriend && !friendAllows(ev, for: f) { continue }
            let allowed: Bool
            switch ev.kind {
            case .gateChange, .terminalChange: allowed = s.alertGates
            case .delay, .earlier: allowed = s.alertDelays
            case .cancelled, .diverted: allowed = true
            // A swap also produces a tail event that says more, so only one of the two is shown.
            case .aircraftChange: allowed = s.alertAircraftSwap && !hasTail
            case .tailAssigned: allowed = s.alertAircraftSwap
            case .baggageBelt: allowed = s.alertBaggage && !crew
            case .departed, .takeoff, .landed, .arrived: allowed = s.alertTakeoffLanding
            case .inboundLate: allowed = s.alertInbound
            case .scheduleChange: allowed = s.alertScheduleChanges
            case .arrivalPattern: allowed = s.alertArrivalPatterns
            case .checkInOpen: allowed = s.alertCheckIn && !crew
            case .boarding: allowed = s.alertBoarding && !crew
            default: allowed = false
            }
            if allowed { toSend.append(ev) }
        }
        // One notification per flight per refresh, however many things changed; facts already sent are dropped.
        var last = Notifier.lastSent()
        let fresh = NotificationPolicy.apply(toSend, flight: f, lastSent: &last)
        Notifier.saveLastSent(last)
        if let m = NotificationPolicy.message(events: fresh, flight: f, previous: previous) { Notifier.post(m, flight: f) }
        if !f.isFriend, s.alertConnections, let c = connection(after: f), c.rating == .risky || c.rating == .tight,
           let old = ConnectionAnalyzer.plans(for: active().map { $0.id == f.id ? previous : $0 }, citizenship: s.citizenship).first(where: { $0.first.id == f.id }),
           old.rating != c.rating {
            let title = c.rating == .risky ? String(localized: "Connection now risky") : String(localized: "Connection now tight")
            let body = String(localized: "\(c.layoverMinutes) min at \(c.first.arrival.airport.code) to make \(c.next.number). You need about \(c.neededMinutes) min.")
            Notifier.post(.init(title: title, body: body, level: .active, category: .general,
                                relevance: NotificationPolicy.relevance(level: .active, flight: f), critical: false), flight: f)
        }
    }

    // MARK: Favorite airport disruptions

    /// Posts one notification per favorite airport, day and kind of disruption (ground stop, ground delay program, high disruption index).
    func checkAirportDisruptions(now: Date = .now) {
        guard settings.alertAirportDisruptions else { return }
        let defaults = SharedStore.defaults
        for code in settings.favoriteAirports {
            guard let a = AirportDatabase.shared.airport(code) else { continue }
            let day = DateParse.localDay(now, tz: a.timeZone)
            var found: [(kind: String, text: String)] = []
            for p in faaPrograms where !a.iata.isEmpty && p.airport == a.iata {
                if p.kind == "Ground stop" { found.append(("groundStop", p.plain)) }
                else if p.kind == "Ground delay program" { found.append(("groundDelay", p.plain)) }
            }
            if let st = airportStats[a.code], let idx = [st.departureIndex, st.arrivalIndex].compactMap({ $0 }).max(), idx >= 3 {
                found.append(("highDisruption", String(localized: "Disruption index \(Fmt.number(idx, digits: 1)) out of 5. Expect delays and cancellations.")))
            }
            for item in found {
                let key = "airportDisruption.\(a.code).\(day).\(item.kind)"
                guard !defaults.bool(forKey: key) else { continue }
                defaults.set(true, forKey: key)
                let title = item.kind == "groundStop" ? String(localized: "Ground stop at \(a.code)") : (item.kind == "groundDelay" ? String(localized: "Ground delay program at \(a.code)") : String(localized: "Heavy disruption at \(a.code)"))
                Notifier.postGeneral(title, item.text, thread: "airport-\(a.code)")
                for i in flights.indices where !flights[i].isFriend && flights[i].arrival.best > now
                    && (flights[i].departure.airport.code == a.code || flights[i].arrival.airport.code == a.code) {
                    flights[i].events.append(FlightEvent(date: now, kind: .airportDisruption, message: "\(title). \(item.text)"))
                }
                persist()
            }
        }
    }

    // MARK: Friends (share links)

    func shareURL(for f: Flight, from name: String) -> URL {
        var c = URLComponents()
        c.scheme = "contrail"
        c.host = "flight"
        c.queryItems = [
            .init(name: "n", value: f.number), .init(name: "from", value: f.departure.airport.code), .init(name: "to", value: f.arrival.airport.code),
            .init(name: "dep", value: "\(Int(f.departure.scheduled.timeIntervalSince1970))"), .init(name: "arr", value: "\(Int(f.arrival.scheduled.timeIntervalSince1970))"),
            .init(name: "by", value: name.isEmpty ? String(localized: "A friend") : name)
        ]
        return c.url!
    }

    func handle(url: URL) {
        if url.isFileURL {
            // A flight sent from another Contrail: offer to follow it. One that can't be read falls through to the import.
            if FlightFile.isFlightFile(url), let offer = FlightFile.read(url)?.offer(isDemo: provider.isDemo) {
                pendingFlightOffer = offer
                return
            }
            // Pulling the text out of a booking PDF and looking through it can take a moment, so it runs off the main
            // thread and the screen keeps responding; the list of flights opens when it is ready.
            let name = url.lastPathComponent
            Task {
                let found = await Task.detached(priority: .userInitiated) { SharedFileImport.read(url) }.value
                pendingSharedImport = found ?? SharedImport(fileName: name, candidates: [])
            }
            return
        }
        guard url.scheme == "contrail", let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let q = Dictionary((c.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        if c.host == "open" {
            if let id = q["id"].flatMap(UUID.init(uuidString:)), flight(id) != nil {
                selectedFlightID = id
                if q["gate"] == "1" { pendingGateFocus = id }
            }
            return
        }
        // The link is untrusted input: check every field before it becomes a flight.
        guard let n = q["n"], n.count <= 12, FlightNumber.parse(n) != nil,
              let a = q["from"].flatMap(AirportDatabase.shared.airport), let b = q["to"].flatMap(AirportDatabase.shared.airport),
              let dep = q["dep"].flatMap(Double.init), let arr = q["arr"].flatMap(Double.init),
              dep.isFinite, arr.isFinite, abs(dep) < 4_102_444_800, abs(arr) < 4_102_444_800,
              arr > dep, arr - dep < FlightSanity.maxBlock else { return }
        var f = Flight(number: n, airlineName: "", airlineIATA: FlightNumber.parse(n)?.airline ?? "",
                       departure: FlightEndpoint(airport: a, scheduled: Date(timeIntervalSince1970: dep)),
                       arrival: FlightEndpoint(airport: b, scheduled: Date(timeIntervalSince1970: arr)))
        f.friendName = q["by"].map { String($0.prefix(40)) }.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "A friend")
        f.source = provider.isDemo ? .manual : .live
        pendingFriendImport = f
    }

    // MARK: Import

    func flight(from c: ImportCandidate) -> Flight? {
        guard let a = c.from, let b = c.to else { return nil }
        let dep = c.departureTime ?? c.date ?? .now
        let km = GeoMath.distanceKm(a.coordinate, b.coordinate)
        let arr = c.arrivalTime ?? dep.addingTimeInterval(Double(GeoMath.typicalBlockMinutes(distanceKm: km)) * 60)
        var f = Flight(number: c.number, airlineName: c.airlineName ?? "", airlineIATA: FlightNumber.parse(c.number)?.airline ?? "",
                       departure: FlightEndpoint(airport: a, scheduled: dep), arrival: FlightEndpoint(airport: b, scheduled: arr))
        f.seat = c.seat; f.cabin = c.cabin; f.bookingCode = c.bookingCode; f.notes = c.notes
        f.travelReason = c.travelReason
        if c.aircraft != nil || c.registration != nil { f.aircraft = AircraftInfo(registration: c.registration, model: c.aircraft) }
        f.source = c.source == "CSV import" ? .imported : .manual
        // Only times the file or pass actually gave us are stamped; a bare date isn't a time.
        if c.departureTime != nil { f.setStamp(.depTime, source: c.source, at: .now, changed: true) }
        if c.arrivalTime != nil { f.setStamp(.arrTime, source: c.source, at: .now, changed: true) }
        if f.aircraft != nil { f.setStamp(.aircraft, source: c.source, at: .now, changed: true) }
        return f
    }

    /// Look the candidate up in the live source; fall back to what we parsed.
    func resolve(_ c: ImportCandidate) async -> Flight? {
        if c.number != "—", let d = c.date ?? c.departureTime {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = c.from?.timeZone ?? .current
            let day = cal.dateComponents([.year, .month, .day], from: d)
            // All legs of the number that day; prefer the one leaving from the airport we parsed.
            if let hits = try? await provider.lookupAll(number: c.number, day: day, origin: c.from), !provider.isDemo || c.from == nil {
                var best = hits.first { $0.departure.airport.code == c.from?.code } ?? hits.first
                best?.seat = c.seat; best?.cabin = c.cabin; best?.bookingCode = c.bookingCode; best?.notes = c.notes
                if let best { return best }
            }
        }
        return flight(from: c)
    }
}

/// Writes the flight list off the main actor. Saves can reach it out of order; an older one is dropped.
actor FlightWriter {
    static let shared = FlightWriter()
    private var written = 0

    func write(_ flights: [Flight], generation: Int) {
        guard generation > written else { return }
        written = generation
        SharedStore.saveFlights(flights)
    }
}
