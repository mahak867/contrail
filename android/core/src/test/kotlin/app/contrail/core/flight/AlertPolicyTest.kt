package app.contrail.core.flight

import app.contrail.core.model.AlertLevel
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightEvent
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class AlertPolicyTest {
    private val sent = mutableMapOf<String, String>()
    private val now = T0 - hours(1)

    @Before fun fixedClock() { Fmt.clock24 = true }
    @After fun languageClock() { Fmt.clock24 = null }

    private fun alert(
        old: Flight, new: Flight, now: Instant = this.now, settings: Settings = Settings(), early: Boolean = true, device: ZoneId = LHR.zone,
        events: List<FlightEvent> = FlightReconciler.diff(old, new, now),
    ) = AlertPolicy.alert(events, new, old, settings, early, sent, now, device)

    @Test fun `a gate change says the old gate, the new one and what is next`() {
        val a = alert(flight(gate = "B12"), flight(gate = "C3"), now = T0 - min(90))!!
        assertEquals("BA 117 gate now C3", a.title)
        assertEquals("Gate B12 → C3 · boarding 10:25", a.body)
        assertEquals(AlertChannel.Gate, a.channel)
        assertEquals(Urgency.Urgent, a.urgency)
        assertEquals("Gate C3 assigned · departs 11:00", alert(flight(id = "x"), flight(gate = "C3", id = "x"), now = T0 - min(20))!!.body)
    }

    @Test fun `urgency depends on how soon you leave`() {
        assertEquals(Urgency.Normal, AlertPolicy.urgency(EventKind.GateChange, flight(), T0 - hours(3)))
        assertEquals(Urgency.Urgent, AlertPolicy.urgency(EventKind.Delay, flight(delay = 30), T0 - hours(4)))
        assertEquals(Urgency.Normal, AlertPolicy.urgency(EventKind.Delay, flight(delay = 29), T0 - hours(4)))
        assertEquals(Urgency.Normal, AlertPolicy.urgency(EventKind.Delay, flight(delay = 60), T0 - hours(8)))
        assertEquals(Urgency.Urgent, AlertPolicy.urgency(EventKind.Cancelled, flight(), T0 - hours(40)))
        assertEquals(Urgency.Quiet, AlertPolicy.urgency(EventKind.Takeoff, flight(), T0))
    }

    @Test fun `a delay gives both times and names the zone away from home`() {
        val home = alert(flight(), flight(delay = 35))!!
        assertEquals("BA 117 delayed 35 min", home.title)
        assertEquals("Now 11:35, was 11:00 · boarding 11:00", home.body)
        assertEquals(AlertChannel.Time, home.channel)
        sent.clear()
        assertTrue(alert(flight(), flight(delay = 35), device = DEL.zone)!!.body.startsWith("Now 11:35 BST, was 11:00 BST"))
        assertEquals("BA 117 leaving 20 min earlier", alert(flight(delay = 40), flight(delay = 20))!!.title)
    }

    @Test fun `several changes are one alert, the most important first`() {
        val a = alert(flight(gate = "B12"), flight(gate = "C3", delay = 25))!!
        assertEquals("BA 117 gate now C3 (+1)", a.title)
        assertEquals("Gate B12 → C3 · Delayed 25 min · boarding 10:50", a.body)
        assertEquals(AlertChannel.Gate, a.channel)
    }

    @Test fun `the same news is told once, and a change back is news again`() {
        val b12 = flight(gate = "B12")
        val c3 = flight(gate = "C3")
        assertNotNull(alert(b12, c3))
        assertNull("the same gate again", alert(b12, c3))
        assertNull("written another way", alert(b12, flight(gate = "c-03")))
        assertNotNull(alert(c3, b12))
        assertNotNull(alert(b12, c3))
        // Later, earlier, later again: the last thing you were told is what counts.
        assertNotNull(alert(flight(), flight(delay = 40)))
        assertNotNull(alert(flight(delay = 40), flight(delay = 20)))
        assertNotNull(alert(flight(delay = 20), flight(delay = 40)))
    }

    @Test fun `cancelled again after being reinstated is told again`() {
        val off = flight().reported(FlightPhase.Cancelled)
        val first = alert(flight(), off)!!
        assertEquals("Was 11:00 to JFK · contact the airline to rebook", first.body)
        assertNull(alert(flight(), off))
        alert(off, flight())
        assertNotNull(alert(flight(), off))
    }

    @Test fun `each flight's own choice is kept`() {
        fun gate(level: AlertLevel, left: Instant) = alert(flight(gate = "B1").copy(alerts = level), flight(gate = "C$level").copy(alerts = level), left)
        assertNull(gate(AlertLevel.Important, T0 - hours(5)))
        assertNotNull(gate(AlertLevel.Important, T0 - hours(1)))
        assertNull(gate(AlertLevel.Off, T0 - hours(1)))
        val off = flight().copy(alerts = AlertLevel.Off)
        assertNotNull("a cancellation always gets through", alert(off, off.reported(FlightPhase.Cancelled)))
        sent.clear()
        assertNull(alert(off, off.reported(FlightPhase.Cancelled), settings = Settings(alertsOn = false)))
        assertTrue("nothing told, nothing remembered", sent.isEmpty())
    }

    @Test fun `early warnings are Premium, what the airline says never is`() {
        val fine = flight().withInbound(late = 0)
        val late = flight().withInbound(late = 45)
        assertNull(alert(fine, late, early = false))
        val a = alert(fine, late)!!
        assertEquals(AlertChannel.Early, a.channel)
        assertEquals("BA 117 may be delayed", a.title)
        assertEquals("Your plane is coming from BOS 45 min late", a.body)
        assertNotNull(alert(late, flight(delay = 45).withInbound(late = 45), early = false))
    }

    @Test fun `samples, notes and old news stay quiet`() {
        assertNull(alert(flight(source = FlightSource.Sample), flight(source = FlightSource.Sample, gate = "C3")))
        assertNull(alert(flight(), flight(), events = listOf(FlightEvent(now, EventKind.Note, "x"), FlightEvent(now, EventKind.Added, "y"))))
        val flying = flight().reported(FlightPhase.EnRoute)
        val arrived = flight().reported(FlightPhase.Arrived)
        assertEquals("BA 117 at the gate", alert(flying, arrived, now = T0 + hours(8) + min(5))!!.title)
        sent.clear()
        assertNull("three hours later", alert(flying, arrived, now = T0 + hours(11)))
    }

    @Test fun `reminders come for what is still ahead`() {
        fun ids(f: Flight, now: Instant = T0 - hours(30), s: Settings = Settings()) = AlertPolicy.reminders(f, s, now, LHR.zone).map { it.id }
        val both = AlertPolicy.reminders(flight(gate = "B12"), Settings(), T0 - hours(30), LHR.zone)
        assertEquals(listOf(T0 - hours(24), T0 - min(35)), both.map { it.at })
        assertEquals("LHR → JFK, departs 11:00.", both[0].body)
        assertEquals("Gate B12. Departs 11:00.", both[1].body)
        assertEquals(listOf("f1-boarding"), ids(flight(), T0 - hours(5)))
        assertEquals(listOf("f1-boarding"), ids(flight().copy(alerts = AlertLevel.Important)))
        assertEquals(listOf("f1-checkin"), ids(flight(), s = Settings(boardingReminder = false)))
        listOf(flight().copy(alerts = AlertLevel.Off), flight(source = FlightSource.Sample), flight().reported(FlightPhase.Cancelled)).forEach { assertTrue(ids(it).isEmpty()) }
        assertTrue(ids(flight(), s = Settings(alertsOn = false)).isEmpty())
        assertEquals("a delay moves boarding", T0 + min(5), AlertPolicy.reminders(flight(delay = 40), Settings(), now, LHR.zone).single().at)
    }

    @Test fun `each choice says what it lets through`() {
        assertFalse(AlertLevel.entries.map { it.detail }.distinct().size < 3)
    }
}
