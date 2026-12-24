package app.contrail.core.flight

import app.contrail.core.i18n.tr
import app.contrail.core.model.AlertLevel
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightEvent
import app.contrail.core.model.FlightPhase
import java.time.Duration
import java.time.Instant
import java.time.ZoneId

/** One notification channel each, so the phone's own settings can turn any of them down. */
enum class AlertChannel { Status, Gate, Time, Early, Reminder }

enum class Urgency { Quiet, Normal, Urgent }

/** A notification to show now. */
data class Alert(
    val flightId: String,
    val title: String,
    val body: String,
    val channel: AlertChannel,
    val urgency: Urgency,
)

/** A notification to show later. Schedule it again after every change; [id] stays the same, so it replaces the last one. */
data class Reminder(
    val id: String,
    val flightId: String,
    val at: Instant,
    val title: String,
    val body: String,
    val urgency: Urgency,
)

/** What each choice lets through, for the screen where you pick it. */
val AlertLevel.detail: String
    get() = when (this) {
        AlertLevel.All -> tr("Every change and reminder you've switched on in Settings.")
        AlertLevel.Important -> tr("Gate changes near departure, boarding, big delays, cancellations and diversions.")
        AlertLevel.Off -> tr("Only cancellations and diversions.")
    }

/** Decides what is worth interrupting you for, how loudly, and in which words. */
object AlertPolicy {
    /** News of a takeoff or landing older than this is no news. */
    private val staleStatus: Duration = Duration.ofMinutes(60)

    /**
     * One alert for everything that changed in one check, or null when nothing should be said.
     *
     * [lastSent] holds the last fact told per flight and subject, so the same gate or time is never announced twice.
     * It is updated only when an alert is returned. [earlyWarnings] covers our own warnings, given before the airline
     * says anything; what the airline announced never depends on it.
     */
    fun alert(
        events: List<FlightEvent>,
        flight: Flight,
        previous: Flight,
        settings: Settings,
        earlyWarnings: Boolean,
        lastSent: MutableMap<String, String>,
        now: Instant,
        device: ZoneId = ZoneId.systemDefault(),
    ): Alert? {
        if (flight.isSample || !settings.alertsOn) return null
        // A flight that was reinstated and is cancelled again is news.
        if (flight.phase != FlightPhase.Cancelled) lastSent.remove(key(flight, EventKind.Cancelled))

        val fresh = events
            .filter { isAlert(it.kind, flight, now) && (it.kind != EventKind.InboundLate || earlyWarnings) }
            .distinctBy { it.kind }
            .filter { lastSent[key(flight, it.kind)] != fact(it.kind, flight) }
            .sortedBy { rank(it.kind) }
        val top = fresh.firstOrNull() ?: return null
        val urgency = fresh.maxOf { urgency(it.kind, flight, now) }
        val critical = fresh.any { it.kind == EventKind.Cancelled || it.kind == EventKind.Diverted }
        val allowed = when (flight.alerts) {
            AlertLevel.All -> true
            AlertLevel.Important -> critical || urgency == Urgency.Urgent
            AlertLevel.Off -> critical
        }
        if (!allowed) return null

        fresh.forEach { lastSent[key(flight, it.kind)] = fact(it.kind, flight) }
        val headline = headline(top, flight, previous)
        return Alert(
            flightId = flight.id,
            title = if (fresh.size == 1) headline else tr("%@ (+%@)", headline, fresh.size - 1),
            body = if (fresh.size == 1) singleBody(top, flight, previous, now, device) else combinedBody(fresh, flight, now, device, critical),
            channel = channel(top.kind),
            urgency = urgency,
        )
    }

    /** Gate and terminal changes within two hours of leaving, and delays of 30 minutes or more within six, can't wait. */
    fun urgency(kind: EventKind, f: Flight, now: Instant): Urgency {
        val left = Duration.between(now, f.departure.best)
        val leaving = !FlightClock.phase(f, now).hasDeparted
        return when (kind) {
            EventKind.Cancelled, EventKind.Diverted, EventKind.Boarding -> Urgency.Urgent
            EventKind.GateChange, EventKind.TerminalChange -> if (leaving && left <= Duration.ofHours(2)) Urgency.Urgent else Urgency.Normal
            EventKind.Delay -> if (leaving && left <= Duration.ofHours(6) && f.departure.delayMinutes >= 30) Urgency.Urgent else Urgency.Normal
            EventKind.Earlier -> if (leaving && left <= Duration.ofHours(6)) Urgency.Normal else Urgency.Quiet
            EventKind.Departed, EventKind.Takeoff, EventKind.Added, EventKind.Note -> Urgency.Quiet
            else -> Urgency.Normal
        }
    }

    /** Check-in and boarding, for as long as they are still ahead. */
    fun reminders(f: Flight, settings: Settings, now: Instant, device: ZoneId = ZoneId.systemDefault()): List<Reminder> {
        if (f.isSample || !settings.alertsOn || f.alerts == AlertLevel.Off || FlightClock.phase(f, now).let { it.isFinished || it.hasDeparted }) return emptyList()
        val departs = timeText(f.departure.best, f, device)
        return buildList {
            if (settings.checkInReminder && f.alerts == AlertLevel.All) {
                add(
                    Reminder(
                        "${f.id}-checkin", f.id, FlightClock.checkInOpens(f), tr("Check-in is open for %@", f.number),
                        tr("%@, departs %@.", "${f.departure.airport.code} → ${f.arrival.airport.code}", departs), Urgency.Normal,
                    ),
                )
            }
            if (settings.boardingReminder) {
                add(
                    Reminder(
                        "${f.id}-boarding", f.id, FlightClock.boardingStart(f), tr("Boarding soon: %@", f.number),
                        tr("Gate %@. Departs %@.", f.departure.gate ?: tr("not yet assigned"), departs), Urgency.Urgent,
                    ),
                )
            }
        }.filter { it.at > now }
    }

    // Once per fact

    private fun isAlert(kind: EventKind, f: Flight, now: Instant): Boolean = when (kind) {
        EventKind.Added, EventKind.Note -> false
        EventKind.Departed, EventKind.Takeoff -> Duration.between(FlightClock.takeoff(f), now) < staleStatus
        EventKind.Landed, EventKind.Arrived, EventKind.BaggageBelt -> Duration.between(f.arrival.best, now) < staleStatus
        else -> true
    }

    /** A move later and a move earlier are news about one thing, the departure time. */
    private fun key(f: Flight, kind: EventKind): String = "${f.id}|${if (kind == EventKind.Earlier) EventKind.Delay else kind}"

    private fun fact(kind: EventKind, f: Flight): String = when (kind) {
        EventKind.GateChange -> GateNormalizer.normalize(f.departure.gate, f.departure.terminal)
        EventKind.TerminalChange -> GateNormalizer.normalizeTerminal(f.departure.terminal)
        EventKind.Delay, EventKind.Earlier -> (f.departure.best.epochSecond / 60).toString()
        EventKind.Diverted -> f.divertedTo?.code ?: "1"
        EventKind.AircraftChange -> f.aircraft?.registration.orEmpty()
        EventKind.BaggageBelt -> f.arrival.baggageBelt.orEmpty()
        else -> "1"
    }

    private fun rank(kind: EventKind): Int = when (kind) {
        EventKind.Cancelled -> 0
        EventKind.Diverted -> 1
        EventKind.GateChange -> 2
        EventKind.TerminalChange -> 3
        EventKind.Delay, EventKind.Earlier -> 4
        EventKind.AircraftChange -> 5
        EventKind.BaggageBelt -> 6
        else -> 7
    }

    private fun channel(kind: EventKind): AlertChannel = when (kind) {
        EventKind.GateChange, EventKind.TerminalChange -> AlertChannel.Gate
        EventKind.Delay, EventKind.Earlier -> AlertChannel.Time
        EventKind.InboundLate -> AlertChannel.Early
        EventKind.CheckInOpen, EventKind.Boarding -> AlertChannel.Reminder
        else -> AlertChannel.Status
    }

    // Words

    private fun timeText(at: Instant, f: Flight, device: ZoneId): String =
        Fmt.timeNamingZone(at, f.departure.airport.zone, f.departure.airport.city, device)

    private fun headline(ev: FlightEvent, f: Flight, p: Flight): String {
        val n = f.number
        return when (ev.kind) {
            EventKind.GateChange -> tr("%@ gate now %@", n, f.departure.gate)
            EventKind.TerminalChange -> tr("%@ terminal now %@", n, f.departure.terminal)
            EventKind.Delay ->
                if (f.departure.delayMinutes >= 10) tr("%@ delayed %@ min", n, f.departure.delayMinutes) else tr("%@ leaving %@ min later", n, minutesMoved(p, f))
            EventKind.Earlier -> tr("%@ leaving %@ min earlier", n, minutesMoved(f, p))
            EventKind.Cancelled -> tr("%@ cancelled", n)
            EventKind.Diverted -> f.divertedTo?.let { tr("%@ diverted to %@", n, it.code) } ?: tr("%@ diverted", n)
            EventKind.AircraftChange -> tr("%@ aircraft swapped", n)
            EventKind.BaggageBelt -> tr("%@ bags on belt %@", n, f.arrival.baggageBelt)
            EventKind.Departed -> tr("%@ left the gate", n)
            EventKind.Takeoff -> tr("%@ took off", n)
            EventKind.Landed -> tr("%@ landed", n)
            EventKind.Arrived -> tr("%@ at the gate", n)
            EventKind.InboundLate -> tr("%@ may be delayed", n)
            EventKind.CheckInOpen -> tr("%@ check-in is open", n)
            EventKind.Boarding -> tr("%@ boarding now", n)
            EventKind.Added, EventKind.Note -> tr("%@ update", n)
        }
    }

    private fun minutesMoved(from: Flight, to: Flight): Int =
        maxOf(1, (Duration.between(from.departure.best, to.departure.best).seconds / 60).toInt())

    private fun singleBody(ev: FlightEvent, f: Flight, p: Flight, now: Instant, device: ZoneId): String {
        val nowAt = timeText(f.departure.best, f, device)
        val wasAt = timeText(p.departure.best, f, device)
        val parts = when (ev.kind) {
            EventKind.GateChange -> {
                val was = p.departure.gate?.takeIf { GateNormalizer.normalize(it, p.departure.terminal).isNotEmpty() }
                listOf(if (was != null) tr("Gate %@ → %@", was, f.departure.gate) else tr("Gate %@ assigned", f.departure.gate), nextStep(f, now, device))
            }
            EventKind.TerminalChange -> listOf(
                p.departure.terminal?.let { tr("Terminal %@ → %@", it, f.departure.terminal) } ?: tr("Terminal %@", f.departure.terminal),
                f.departure.gate?.let { tr("gate %@", it) },
            )
            EventKind.Delay -> listOf(tr("Now %@, was %@", nowAt, wasAt), f.departure.gate?.let { tr("gate %@", it) }, nextStep(f, now, device))
            EventKind.Earlier -> listOf(tr("Now %@, was %@", nowAt, wasAt), nextStep(f, now, device))
            EventKind.Cancelled -> listOf(tr("Was %@ to %@", wasAt, f.arrival.airport.code), tr("contact the airline to rebook"))
            EventKind.Diverted -> listOf(
                f.divertedTo?.let { tr("Heading to %@, not %@", it.code, f.arrival.airport.code) } ?: tr("Not going to %@", f.arrival.airport.code),
                tr("ask the airline about next steps"),
            )
            EventKind.InboundLate -> listOf(ev.message, tr("the airline has not said so yet"))
            else -> listOf(ev.message)
        }
        return parts.filterNotNull().joinToString(" · ")
    }

    private fun combinedBody(events: List<FlightEvent>, f: Flight, now: Instant, device: ZoneId, critical: Boolean): String {
        val said = events.map { it.short ?: it.message }.distinct()
        val shown = if (said.size > 4) said.take(3) + tr("+%@ more", said.size - 3) else said
        val movesYou = events.any { it.kind in setOf(EventKind.GateChange, EventKind.TerminalChange, EventKind.Delay, EventKind.Earlier) }
        val next = if (movesYou && !critical) nextStep(f, now, device) else null
        return (shown + listOfNotNull(next)).joinToString(" · ")
    }

    private fun nextStep(f: Flight, now: Instant, device: ZoneId): String? {
        val boarding = FlightClock.boardingStart(f)
        return when {
            boarding > now -> tr("boarding %@", timeText(boarding, f, device))
            !FlightClock.phase(f, now).hasDeparted -> tr("departs %@", timeText(f.departure.best, f, device))
            else -> null
        }
    }
}
