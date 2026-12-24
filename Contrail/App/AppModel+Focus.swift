import Foundation

/// What a change of Focus filter sets off: reminders at the new alert level, the next flight's Live Activity, and the
/// morning brief when a Sleep Focus that held it back has ended.
extension AppModel {
    func focusFilterChanged(from old: FocusFilterState, now: Date = .now) {
        let new = focusFilter
        if old.quietRoutine != new.quietRoutine {
            for f in active(now: now) { rescheduleReminders(for: f.id) }
        }
        startFocusLiveActivity(now: now)
        if new.endsBriefHold(from: old) { deliverMorningBriefsOnWake(now: now) }
    }

    /// "Start Live Activity for my next flight": starts it if it isn't running yet. Runs again on every refresh, so a
    /// flight that comes within 6 hours while the Focus stays on gets its activity too.
    func startFocusLiveActivity(now: Date = .now) {
        guard let f = focusFilter.liveActivityFlight(in: flights, now: now, excluding: sampleTripIDs) else { return }
        LiveActivities.start(f)
    }

    /// Sleep has ended on departure day: the morning brief goes out now instead of waiting for (or having gone out
    /// during) the night. Only for flights whose brief is on and whose alert level allows it.
    func deliverMorningBriefsOnWake(now: Date = .now) {
        guard settings.alertMorningBrief else { return }
        for f in active(now: now) where !isSample(f) && !SleepBrief.deliveredToday(f, now: now)
            && SleepBrief.deliversOnWake(departure: f.departure.best, departureTZ: f.departure.airport.timeZone, now: now) {
            if Notifier.deliverBriefNow(for: PlanStore.shared.visible(f), leaveAt: leavePlans[f.id]?.leaveAt, plan: leavePlans[f.id]) {
                SleepBrief.markDelivered(f, now: now)
            }
        }
    }
}
