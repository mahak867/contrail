import Foundation
import WatchConnectivity

/// Sends the flight list to the Apple Watch app, and wakes the watch for the featured flight's news.
///
/// Two channels: the application context carries the whole list and is read whenever the watch app next runs;
/// a complication wake-up (`transferCurrentComplicationUserInfo`, about 50 a day while a Contrail complication is
/// on the face) carries just the featured flight when its gate, phase or delay band changes, so the face and the
/// Smart Stack update within seconds. `WatchPushPolicy` decides when a wake-up is worth spending.
final class WatchBridge: NSObject, WCSessionDelegate {
    static let shared = WatchBridge()

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    private var isReady: Bool {
        WCSession.isSupported() && WCSession.default.activationState == .activated && WCSession.default.isPaired && WCSession.default.isWatchAppInstalled
    }

    /// Sends the flights plus the connection and passenger-rights facts the watch shows (it lacks the airport and
    /// airline data to work them out). A connection whose two gates are known gets its walk timed from the gates'
    /// map positions in the background (one cached OpenStreetMap lookup per airport), then the context goes again.
    @MainActor func send(_ flights: [Flight], citizenship: String) {
        lastFlights = flights
        lastCitizenship = citizenship
        guard isReady else { return }
        let now = Date()
        let relevant = flights.filter { $0.arrival.best > now.addingTimeInterval(-12 * 3600) && $0.departure.best < now.addingTimeInterval(14 * 86400) }
        let plans = ConnectionAnalyzer.plans(for: relevant, citizenship: citizenship)
        var known: [UUID: GateWalk.Estimate] = [:]
        for p in plans {
            guard let key = WatchPayload.walkKey(p) else { continue }
            if let w = walks[key] { known[p.id] = w } else { measureWalk(p, key: key) }
        }
        let infoMap = WatchPayload.info(flights: relevant, plans: plans, walks: known)
        let info = (try? SharedStore.encoder.encode(infoMap)) ?? Data()
        // Stay under WatchConnectivity's size limit: slim the flights, then leave out the furthest, if needed.
        let data = WatchSync.fit(relevant, now: now).data
        let miles = SharedStore.usesMiles
        pushFeatured(relevant, info: infoMap, miles: miles, now: now)
        // Every save called this; the watch only needs a new context when what it shows changed.
        guard data != lastPayload || info != lastInfo || miles != lastMiles else { return }
        let context: [String: Any] = [WatchSync.flightsKey: data, WatchSync.infoKey: info, WatchSync.milesKey: miles,
                                      WatchSync.sentAtKey: now.timeIntervalSince1970]
        if (try? WCSession.default.updateApplicationContext(context)) != nil {
            lastPayload = data
            lastInfo = info
            lastMiles = miles
        }
    }

    /// Wakes the watch with the featured flight when it changed in a way the wrist should know about.
    @MainActor private func pushFeatured(_ flights: [Flight], info: [String: WatchFlightInfo], miles: Bool, now: Date) {
        guard let f = SharedStore.featuredFlight(in: flights, now: now) else { return }
        let snap = WatchPushSnapshot(f, now: now)
        let old = lastPushed
        guard old != snap else { return }
        let session = WCSession.default
        // Without a Contrail complication on the face there is no wake-up budget; the context covers it.
        guard session.isComplicationEnabled else { lastPushed = snap; return }
        guard WatchPushPolicy.shouldPush(old: old, new: snap, remaining: session.remainingComplicationUserInfoTransfers, now: now) else {
            // Nothing worth a wake-up: remember it only when it isn't a change still waiting to be pushed.
            if WatchPushPolicy.changes(from: old, to: snap).isEmpty || old == nil { lastPushed = snap }
            return
        }
        let alert = WatchHaptics.alert(from: old, to: snap)
        guard let payload = WatchSync.featuredPayload(f, info: info[f.id.uuidString], alert: alert, miles: miles, sentAt: now) else { return }
        _ = session.transferCurrentComplicationUserInfo(payload)
        lastPushed = snap
    }

    /// The featured flight as the watch was last woken with it; kept across launches so a relaunch doesn't push again.
    private var lastPushed: WatchPushSnapshot? {
        get {
            guard let d = SharedStore.defaults.data(forKey: Self.pushedKey) else { return nil }
            return try? SharedStore.decoder.decode(WatchPushSnapshot.self, from: d)
        }
        set {
            if let newValue, let d = try? SharedStore.encoder.encode(newValue) { SharedStore.defaults.set(d, forKey: Self.pushedKey) }
            else { SharedStore.defaults.removeObject(forKey: Self.pushedKey) }
        }
    }
    private static let pushedKey = "watch.lastPushed"

    @MainActor private func measureWalk(_ p: ConnectionPlan, key: String) {
        guard !measuring.contains(key), let g1 = p.first.arrival.gate, let g2 = p.next.departure.gate else { return }
        measuring.insert(key)
        let hub = p.first.arrival.airport
        let t1 = p.first.arrival.terminal, t2 = p.next.departure.terminal
        let change = GateWalk.terminalChange(p)
        Task { @MainActor in
            async let a = GateLocator.shared.coordinate(forGate: g1, terminal: t1, airportCode: hub.code, near: hub.coordinate)
            async let b = GateLocator.shared.coordinate(forGate: g2, terminal: t2, airportCode: hub.code, near: hub.coordinate)
            let from = await a
            let to = await b
            // Not found (unmapped gates or offline): keep the usual guess and don't ask again until the app restarts.
            guard let from, let to else { return }
            self.walks[key] = GateWalk.estimate(from: from, to: to, terminalChange: change)
            self.measuring.remove(key)
            self.send(self.lastFlights, citizenship: self.lastCitizenship)
        }
    }

    private var lastPayload: Data?
    private var lastInfo: Data?
    private var lastMiles: Bool?
    private var lastFlights: [Flight] = []
    private var lastCitizenship = ""
    /// Gate-to-gate estimates by `WatchPayload.walkKey`, and the lookups still running.
    private var walks: [String: GateWalk.Estimate] = [:]
    private var measuring: Set<String> = []

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.send(AppModel.shared.flights, citizenship: AppModel.shared.settings.citizenship) }
    }
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { WCSession.default.activate() }

    /// The watch asks for a refresh (its Refresh button, Double Tap on the detail page or the watch control). iOS
    /// wakes Contrail in the background for this; the fresh list goes back as a new context, and the reply says
    /// when it was sent.
    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        guard message[WatchSync.requestKey] as? String == WatchSync.refreshRequest else { replyHandler([:]); return }
        Task { @MainActor in
            await AppModel.shared.refreshAll()
            // The refresh saves, and the save sends; send again in case nothing changed so the watch still hears back.
            self.lastPayload = nil
            self.send(AppModel.shared.flights, citizenship: AppModel.shared.settings.citizenship)
            replyHandler([WatchSync.sentAtKey: Date().timeIntervalSince1970])
        }
    }
}
