package app.contrail.core.flight

import app.contrail.core.model.AlertLevel
import app.contrail.core.model.Aircraft
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.core.model.LivePosition
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class FlightReconcilerTest {
    private val now = T0 - hours(3)
    private fun merge(old: Flight, new: Flight) = FlightReconciler.merge(old, new, now)
    private fun kinds(old: Flight, new: Flight) = FlightReconciler.diff(old, new, now).map { it.kind }
    private val Flight.noteCount get() = events.count { it.kind == EventKind.Note }

    // Merge

    @Test fun `a new schedule becomes a revision and nothing known is wiped`() {
        val old = flight(gate = "B12").departure { copy(terminal = "5") }.arrival { copy(baggageBelt = "7") }
        val m = merge(old, flight(departs = T0 + hours(1)))
        assertEquals(T0, m.departure.scheduled)
        assertEquals(T0 + hours(1), m.departure.revised)
        assertEquals("B12", m.departure.gate)
        assertEquals("5", m.departure.terminal)
        assertEquals("7", m.arrival.baggageBelt)
        assertEquals("one note for each end", 2, m.noteCount)
        assertEquals("said once", 2, merge(m, flight(departs = T0 + hours(1))).noteCount)
    }

    @Test fun `an actual time is never invented or lost`() {
        val old = flight().departure { copy(actual = T0 + min(10)) }
        assertEquals(T0 + min(10), merge(old, flight()).departure.actual)
        assertNull(merge(flight(), flight(delay = 20)).departure.actual)
    }

    @Test fun `a delay the source takes back goes away`() {
        assertEquals(T0, merge(flight(delay = 40), flight()).departure.best)
    }

    @Test fun `another day's flight is ignored`() {
        val m = merge(flight(), flight(departs = T0 + hours(48)))
        assertEquals(T0, m.departure.best)
        assertEquals(1, m.noteCount)
    }

    @Test fun `what is yours survives any update`() {
        val old = flight().copy(seat = "31K", bookingCode = "ABC123", notes = "window", alerts = AlertLevel.Important)
        val m = merge(old, flight(number = "AA 6155", id = "other"))
        assertEquals(listOf("f1", "BA 117", "31K", "ABC123", "window"), listOf(m.id, m.number, m.seat, m.bookingCode, m.notes))
        assertEquals(AlertLevel.Important, m.alerts)
        assertEquals("AA 6155", m.operatingNumber)
    }

    @Test fun `a source replaces what was typed, but typing never replaces a source`() {
        val typed = flight(source = FlightSource.Manual, departs = T0 + min(5))
        val live = merge(typed, flight(gate = "A1").arrival { copy(airport = BOS) }.reported(FlightPhase.EnRoute))
        assertEquals(FlightSource.Live, live.source)
        assertEquals(T0, live.departure.scheduled)
        assertEquals("simply corrected", "BOS", live.arrival.airport.code)
        assertNull(live.divertedTo)
        val kept = merge(flight(delay = 30), typed.departure { copy(gate = "C9") })
        assertEquals(T0 + min(30), kept.departure.best)
        assertEquals("fills a gap", "C9", kept.departure.gate)
    }

    @Test fun `landing somewhere else is a diversion once it has left, a note before`() {
        val old = flight()
        val diverted = merge(old, flight().arrival { copy(airport = BOS) }.reported(FlightPhase.Diverted))
        assertEquals("JFK", diverted.arrival.airport.code)
        assertEquals("BOS", diverted.divertedTo?.code)
        assertEquals(1, kinds(old, diverted).count { it == EventKind.Diverted })
        assertTrue(EventKind.Diverted !in kinds(diverted, diverted))
        val before = merge(old, flight().arrival { copy(airport = BOS) }.reported(FlightPhase.Scheduled))
        assertNull(before.divertedTo)
        assertEquals(1, before.noteCount)
    }

    @Test fun `a phase the source doesn't know leaves the last report`() {
        val m = merge(flight().reported(FlightPhase.EnRoute), flight())
        assertEquals(FlightPhase.EnRoute, m.phase)
    }

    @Test fun `the newest position and the details of the same plane stay`() {
        val plane = Aircraft(registration = "G-ABCD", model = "Boeing 777", ageYears = 12.0)
        val fix = LivePosition(1.0, 1.0, reportedAt = now, source = "a")
        val old = flight().copy(aircraft = plane, position = fix)
        val same = merge(old, flight().copy(aircraft = Aircraft(registration = "g-abcd", icao24 = "400001"), position = fix.copy(reportedAt = now - min(9))))
        assertEquals(12.0, same.aircraft?.ageYears)
        assertEquals("400001", same.aircraft?.icao24)
        assertEquals(now, same.position?.reportedAt)
    }

    @Test fun `a swapped plane takes its own history with it`() {
        val old = flight().copy(aircraft = Aircraft(registration = "G-ABCD", ageYears = 12.0)).withInbound(late = 40)
        val swapped = merge(old, flight().copy(aircraft = Aircraft(registration = "G-WXYZ")))
        assertNull(swapped.aircraft?.ageYears)
        assertNull(swapped.inbound)
        assertEquals(listOf(EventKind.AircraftChange), kinds(old, swapped))
    }

    // Diff

    @Test fun `every announced gate change is one event, there and back`() {
        val b12 = flight(gate = "B12")
        val c3 = flight(gate = "C3")
        val first = FlightReconciler.diff(b12, merge(b12, c3), now).single()
        assertEquals(EventKind.GateChange, first.kind)
        assertEquals("Gate changed from B12 to C3", first.message)
        assertEquals("Gate B12 → C3", first.short)
        assertEquals(listOf(EventKind.GateChange), kinds(c3, merge(c3, b12)))
        assertEquals("Departure gate assigned: C3", FlightReconciler.diff(flight(), c3, now).single().message)
    }

    @Test fun `the same gate written differently is no event`() {
        val old = flight(gate = "A36").departure { copy(terminal = "A") }
        val m = merge(old, flight(gate = "36").departure { copy(terminal = "Terminal A") })
        assertEquals("A36", m.departure.gate)
        assertTrue(FlightReconciler.diff(old, m, now).isEmpty())
    }

    @Test fun `delays are told, also when they creep`() {
        assertEquals(listOf(EventKind.Delay), kinds(flight(), flight(delay = 25)))
        assertEquals(listOf(EventKind.Earlier), kinds(flight(delay = 40), flight(delay = 10)))
        assertTrue(kinds(flight(), flight(delay = 9)).isEmpty())
        val told = (0..40 step 5).map { flight(delay = it) }.zipWithNext().sumOf { (a, b) -> kinds(a, b).size }
        assertEquals("at 15 and at 30", 2, told)
    }

    @Test fun `takeoff and landing come only from a report`() {
        val scheduled = flight().reported(FlightPhase.Scheduled)
        val midair = T0 + hours(4)
        assertTrue("the clock alone says nothing", FlightReconciler.diff(scheduled.copy(lastUpdated = T0 - hours(1)), scheduled.copy(lastUpdated = midair), midair).isEmpty())
        val flying = flight().reported(FlightPhase.EnRoute)
        assertEquals(EventKind.Takeoff, FlightReconciler.diff(scheduled, flying, midair).single().kind)
        val landed = flight().arrival { copy(runway = T0 + hours(8), gate = "7") }.reported(FlightPhase.EnRoute)
        assertEquals("Landed at JFK", FlightReconciler.diff(flying, landed, T0 + hours(8) + min(1)).single().message)
        val arrived = landed.reported(FlightPhase.Arrived).arrival { copy(baggageBelt = "4") }
        val end = FlightReconciler.diff(landed, arrived, T0 + hours(8) + min(9))
        assertEquals(listOf(EventKind.Arrived, EventKind.BaggageBelt), end.map { it.kind })
        assertEquals("Arrived at the gate 7", end.first().message)
    }

    @Test fun `an early warning comes once and only before the airline speaks`() {
        val fine = flight().withInbound(late = 0)
        val late = flight().withInbound(late = 45)
        val warning = FlightReconciler.diff(fine, late, now).single()
        assertEquals(EventKind.InboundLate, warning.kind)
        assertEquals("Your plane is coming from BOS 45 min late", warning.message)
        assertTrue(kinds(late, late).isEmpty())
        assertEquals("the airline's own news is enough", listOf(EventKind.Delay), kinds(fine, flight(delay = 40).withInbound(late = 45)))
        val tight = flight().withInbound(late = 15, before = min(25))
        val forecast = tight.copy(forecast = DelayPredictor.forecast(tight, now))
        assertEquals("Likely delay of about 25 min before the airline says so", FlightReconciler.diff(tight, forecast, now).single().message)
    }

    @Test fun `cancelling is one event`() {
        assertEquals(listOf(EventKind.Cancelled), kinds(flight(), flight().reported(FlightPhase.Cancelled)))
        assertTrue(kinds(flight().reported(FlightPhase.Cancelled), flight().reported(FlightPhase.Cancelled)).isEmpty())
    }
}
