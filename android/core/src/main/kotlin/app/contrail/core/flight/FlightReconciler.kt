package app.contrail.core.flight

import app.contrail.core.i18n.tr
import app.contrail.core.model.Aircraft
import app.contrail.core.model.Endpoint
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightEvent
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import java.time.Duration
import java.time.Instant

/**
 * Merges fresh data into a flight you hold and works out what changed.
 *
 * - A source that lacks a field never wipes one we have.
 * - A schedule from a source is kept: a new one shows as a revised time and a note.
 * - An update that can't be true, or is another day's flight, is ignored with a note.
 * - Your number, seat, booking code, notes and alert choice are never touched.
 */
object FlightReconciler {
    private const val UNKNOWN_AIRPORT = "???"
    private const val MAX_EVENTS = 60

    // Merge

    fun merge(old: Flight, new: Flight, now: Instant): Flight {
        val problems = FlightSanity.check(old, new)
        if (problems.isNotEmpty() && FlightSanity.check(old).isEmpty()) {
            return old.withNote(tr("Ignored an update that didn't add up: %@. Kept the previous times.", problems.joinToString("; ")), now)
        }
        // What you typed can add to what a source told us, but never replaces it.
        if (old.source != FlightSource.Manual && new.source == FlightSource.Manual) return fillGaps(old, new)

        val lockSchedule = old.source != FlightSource.Manual
        val operating = new.operatingNumber ?: old.operatingNumber
            ?: new.number.takeIf { it.isNotEmpty() && FlightNumber.compact(it) != FlightNumber.compact(old.number) }
        // Where another plane was coming from says nothing about this one.
        val swapped = isSwap(old.aircraft, new.aircraft)
        var merged = new.copy(
            id = old.id,
            number = old.number,
            operatingNumber = operating,
            airlineName = new.airlineName.ifEmpty { old.airlineName },
            airlineIata = new.airlineIata.ifEmpty { old.airlineIata },
            departure = mergeEndpoint(old.departure, new.departure, lockSchedule, clearRevised = new.source == FlightSource.Live),
            arrival = mergeEndpoint(old.arrival, new.arrival, lockSchedule, clearRevised = new.source == FlightSource.Live),
            phase = if (new.phaseIsReported) new.phase else old.phase,
            phaseIsReported = new.phaseIsReported || old.phaseIsReported,
            aircraft = mergeAircraft(old.aircraft, new.aircraft),
            position = listOfNotNull(old.position, new.position).maxByOrNull { it.reportedAt },
            inbound = new.inbound ?: old.inbound.takeUnless { swapped },
            forecast = new.forecast ?: old.forecast.takeUnless { swapped },
            events = old.events,
            seat = old.seat ?: new.seat,
            cabin = old.cabin ?: new.cabin,
            bookingCode = old.bookingCode ?: new.bookingCode,
            notes = old.notes ?: new.notes,
            alerts = old.alerts,
            divertedTo = new.divertedTo ?: old.divertedTo,
        )
        new.events.filter { it.kind == EventKind.Note }.forEach { merged = merged.withNote(it.message, now) }
        if (lockSchedule) merged = noteRetimes(merged, old, new, now)
        return settleAirports(merged, old, new, now)
    }

    /** The leg you added keeps its airports. Somewhere else to land is a diversion once the plane has left, and only a note before. */
    private fun settleAirports(merged: Flight, old: Flight, new: Flight, now: Instant): Flight {
        var m = merged
        if (old.departure.airport.code != UNKNOWN_AIRPORT) m = m.copy(departure = m.departure.copy(airport = old.departure.airport))
        val was = old.arrival.airport
        val listed = new.arrival.airport
        // A destination typed by hand is simply corrected by a source.
        if (old.source == FlightSource.Manual || was.code == UNKNOWN_AIRPORT || listed.code == UNKNOWN_AIRPORT) return dropSameDiversion(m)
        if (listed.code != was.code) {
            m = if (new.phaseIsReported && new.phase.hasDeparted) {
                m.copy(divertedTo = new.divertedTo ?: listed)
            } else {
                m.withNote(tr("The data source lists %@ as the destination; kept the filed %@.", listed.code, was.code), now)
            }
        }
        return dropSameDiversion(m.copy(arrival = m.arrival.copy(airport = was)))
    }

    private fun dropSameDiversion(f: Flight): Flight = if (f.divertedTo?.code == f.arrival.airport.code) f.copy(divertedTo = null) else f

    private fun fillGaps(old: Flight, new: Flight): Flight = old.copy(
        departure = old.departure.copy(gate = old.departure.gate ?: new.departure.gate, terminal = old.departure.terminal ?: new.departure.terminal),
        arrival = old.arrival.copy(gate = old.arrival.gate ?: new.arrival.gate, terminal = old.arrival.terminal ?: new.arrival.terminal),
        seat = old.seat ?: new.seat,
        cabin = old.cabin ?: new.cabin,
        bookingCode = old.bookingCode ?: new.bookingCode,
        notes = old.notes ?: new.notes,
    )

    private fun mergeEndpoint(old: Endpoint, new: Endpoint, lockSchedule: Boolean, clearRevised: Boolean): Endpoint {
        val retimed = lockSchedule && Duration.between(old.scheduled, new.scheduled).abs() >= Duration.ofMinutes(1)
        val terminal = keep(old.terminal, new.terminal) { a, b -> GateNormalizer.normalizeTerminal(a) == GateNormalizer.normalizeTerminal(b) }
        return new.copy(
            airport = if (new.airport.code == UNKNOWN_AIRPORT) old.airport else new.airport,
            scheduled = if (lockSchedule) old.scheduled else new.scheduled,
            revised = new.revised ?: new.scheduled.takeIf { retimed } ?: old.revised.takeIf { !clearRevised },
            actual = new.actual ?: old.actual,
            runway = new.runway ?: old.runway,
            terminal = terminal,
            gate = keep(old.gate, new.gate) { a, b -> GateNormalizer.same(a, terminal, b, terminal) },
            baggageBelt = keep(old.baggageBelt, new.baggageBelt) { a, b -> a.equals(b, ignoreCase = true) },
            checkInDesk = new.checkInDesk ?: old.checkInDesk,
        )
    }

    /** The new value when it says something else, so "A36" and "36" don't flip on screen. */
    private fun keep(old: String?, new: String?, same: (String, String) -> Boolean): String? {
        val n = new?.trim()
        return if (n.isNullOrEmpty() || (old != null && same(old, n))) old else n
    }

    private fun isSwap(old: Aircraft?, new: Aircraft?): Boolean =
        old?.registration != null && new?.registration != null && !old.registration.equals(new.registration, ignoreCase = true)

    private fun mergeAircraft(old: Aircraft?, new: Aircraft?): Aircraft? {
        if (old == null || new == null) return new ?: old
        if (isSwap(old, new)) return new
        return Aircraft(
            registration = new.registration ?: old.registration,
            icao24 = new.icao24 ?: old.icao24,
            model = new.model ?: old.model,
            typeCode = new.typeCode ?: old.typeCode,
            ageYears = new.ageYears ?: old.ageYears,
            seats = new.seats ?: old.seats,
            operatorName = new.operatorName ?: old.operatorName,
        )
    }

    private fun noteRetimes(merged: Flight, old: Flight, new: Flight, now: Instant): Flight {
        fun moved(a: Endpoint, b: Endpoint) = Duration.between(a.scheduled, b.scheduled).abs() >= Duration.ofMinutes(5)
        fun times(a: Endpoint, b: Endpoint) = arrayOf(Fmt.time(b.scheduled, a.airport.zone), Fmt.time(a.scheduled, a.airport.zone))
        var m = merged
        if (moved(old.departure, new.departure)) {
            val note = "The source now lists the departure at %@ instead of the %@ we had. Kept the original schedule and treated the new time as a revision."
            m = m.withNote(tr(note, *times(old.departure, new.departure)), now)
        }
        if (moved(old.arrival, new.arrival)) {
            val note = "The source now lists the arrival at %@ instead of the %@ we had. Kept the original schedule and treated the new time as a revision."
            m = m.withNote(tr(note, *times(old.arrival, new.arrival)), now)
        }
        return m
    }

    private fun Flight.withNote(message: String, now: Instant): Flight {
        if (events.takeLast(6).any { it.kind == EventKind.Note && it.message == message }) return this
        return withEvents(listOf(FlightEvent(now, EventKind.Note, message)))
    }

    /** Adds to the flight's change log, keeping the newest. */
    fun Flight.withEvents(added: List<FlightEvent>): Flight = if (added.isEmpty()) this else copy(events = (events + added).takeLast(MAX_EVENTS))

    // Diff

    /** What a reader would want to know between two states of one flight, in the order it is worth telling. */
    fun diff(old: Flight, new: Flight, now: Instant): List<FlightEvent> = buildList {
        fun event(kind: EventKind, message: String, short: String) { add(FlightEvent(now, kind, message, short)) }

        if (old.phase != FlightPhase.Cancelled && new.phase == FlightPhase.Cancelled) {
            event(EventKind.Cancelled, tr("%@ is cancelled", new.number), tr("Cancelled"))
        }
        if (isDiverted(new) && !isDiverted(old)) {
            val to = new.divertedTo?.code
            if (to != null) event(EventKind.Diverted, tr("%@ diverted to %@", new.number, to), tr("Diverted to %@", to))
            else event(EventKind.Diverted, tr("%@ diverted", new.number), tr("Diverted"))
        }

        val gate = new.departure.gate
        if (gate != null && !GateNormalizer.same(old.departure.gate, old.departure.terminal, gate, new.departure.terminal)) {
            val was = old.departure.gate
            if (was != null && GateNormalizer.normalize(was, old.departure.terminal).isNotEmpty()) {
                event(EventKind.GateChange, tr("Gate changed from %@ to %@", was, gate), tr("Gate %@ → %@", was, gate))
            } else {
                event(EventKind.GateChange, tr("Departure gate assigned: %@", gate), tr("Gate %@", gate))
            }
        }
        val terminal = new.departure.terminal
        val oldTerminal = GateNormalizer.normalizeTerminal(old.departure.terminal)
        if (terminal != null && oldTerminal.isNotEmpty() && oldTerminal != GateNormalizer.normalizeTerminal(terminal)) {
            event(EventKind.TerminalChange, tr("Departure terminal changed to %@", terminal), tr("Terminal %@", terminal))
        }

        val moved = (Duration.between(old.departure.best, new.departure.best).seconds / 60).toInt()
        val delay = new.departure.delayMinutes
        // Several small steps add up: each quarter hour of delay is said once, even when no single step was ten minutes.
        val crept = moved > 0 && delay >= 15 && delay / 15 > maxOf(0, old.departure.delayMinutes) / 15
        if (moved >= 10 || crept) {
            event(
                EventKind.Delay, tr("Departure moved %@ min later, now %@", moved, Fmt.time(new.departure.best, new.departure.airport.zone)),
                tr("Delayed %@ min", maxOf(moved, delay)),
            )
        } else if (moved <= -10) {
            event(
                EventKind.Earlier, tr("Departure moved %@ min earlier, now %@", -moved, Fmt.time(new.departure.best, new.departure.airport.zone)),
                tr("%@ min earlier", -moved),
            )
        }

        val plane = new.aircraft?.registration
        val oldPlane = old.aircraft?.registration
        if (!plane.isNullOrEmpty() && !plane.equals(oldPlane, ignoreCase = true)) {
            val model = new.aircraft.model
            if (isSwap(old.aircraft, new.aircraft)) {
                event(EventKind.AircraftChange, if (model != null) tr("Aircraft swapped: %@ (%@)", plane, model) else tr("Aircraft swapped: %@", plane), tr("Aircraft %@", plane))
            } else {
                event(EventKind.Note, if (model != null) tr("Aircraft %@ (%@) assigned", plane, model) else tr("Aircraft %@ assigned", plane), tr("Aircraft %@", plane))
            }
        }

        val stage = stage(new, now)
        if (stage > stage(old, now)) add(stageEvent(stage, new, now))

        val belt = new.arrival.baggageBelt
        if (belt != null && !belt.equals(old.arrival.baggageBelt, ignoreCase = true) && FlightClock.phase(new, now).hasDeparted) {
            event(EventKind.BaggageBelt, tr("Bags on belt %@", belt), tr("Belt %@", belt))
        }

        // Once the airline shows a delay of its own, or the plane has left, there is nothing left to warn about.
        if (delay < 15 && stage == Stage.Waiting && new.phase != FlightPhase.Cancelled) {
            earlyWarning(old, new)?.let { (message, short) -> event(EventKind.InboundLate, message, short) }
        }
    }

    private fun earlyWarning(old: Flight, new: Flight): Pair<String, String>? {
        val leg = new.inbound?.leg
        val late = leg?.arrivalDelayMinutes ?: 0
        val expected = new.forecast?.expectedMinutes ?: 0
        return when {
            leg != null && late >= 20 && (old.inbound?.leg?.arrivalDelayMinutes ?: 0) < 20 ->
                tr("Your plane is coming from %@ %@ min late", leg.from.code, late) to tr("Plane %@ min late", late)
            expected >= 20 && (old.forecast?.expectedMinutes ?: 0) < 20 ->
                tr("Likely delay of about %@ min before the airline says so", expected) to tr("Likely ~%@ min late", expected)
            else -> null
        }
    }

    private fun isDiverted(f: Flight) = f.phase == FlightPhase.Diverted || f.divertedTo != null

    private enum class Stage { Waiting, OffGate, InAir, OnGround, AtGate }

    /** How far the flight has got by what was reported. The clock alone never makes it "took off" or "landed". */
    private fun stage(f: Flight, now: Instant): Stage {
        val reported = f.phase.takeIf { f.phaseIsReported }
        fun past(at: Instant?) = at != null && at <= now
        return when {
            reported == FlightPhase.Arrived || past(f.arrival.actual) -> Stage.AtGate
            reported == FlightPhase.Landed || past(f.arrival.runway) -> Stage.OnGround
            reported == FlightPhase.EnRoute || reported == FlightPhase.Diverted || past(f.departure.runway) -> Stage.InAir
            reported == FlightPhase.TaxiOut || past(f.departure.actual) -> Stage.OffGate
            else -> Stage.Waiting
        }
    }

    private fun stageEvent(stage: Stage, f: Flight, now: Instant): FlightEvent = when (stage) {
        Stage.AtGate -> {
            val message = f.arrival.gate?.let { tr("Arrived at the gate %@", it) } ?: tr("Arrived at the gate")
            FlightEvent(now, EventKind.Arrived, message, tr("At the gate"))
        }
        Stage.OnGround -> FlightEvent(now, EventKind.Landed, tr("Landed at %@", (f.divertedTo ?: f.arrival.airport).code), tr("Landed"))
        Stage.InAir -> FlightEvent(now, EventKind.Takeoff, tr("Took off from %@", f.departure.airport.code), tr("Took off"))
        Stage.OffGate, Stage.Waiting -> FlightEvent(now, EventKind.Departed, tr("Left the gate"), tr("Left the gate"))
    }
}
