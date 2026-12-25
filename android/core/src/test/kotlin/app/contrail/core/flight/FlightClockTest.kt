package app.contrail.core.flight

import app.contrail.core.model.Aircraft
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.LivePosition
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant

class FlightClockTest {
    @Test fun `the clock walks a flight through its phases`() {
        val f = flight()
        val expected = listOf(
            T0 - hours(30) to FlightPhase.Scheduled, T0 - hours(24) to FlightPhase.CheckIn, T0 - min(35) to FlightPhase.Boarding,
            T0 - min(10) to FlightPhase.GateClosed, T0 to FlightPhase.TaxiOut, T0 + min(16) to FlightPhase.EnRoute,
            T0 + hours(8) - min(8) to FlightPhase.Landed, T0 + hours(8) to FlightPhase.Arrived,
        )
        expected.forEach { (at, phase) -> assertEquals(phase, FlightClock.phase(f, at)) }
        assertEquals(T0 - min(50), FlightClock.boardingStart(f.copy(aircraft = Aircraft(model = "Boeing 787-9"))))
    }

    @Test fun `a fresh report wins until the clock has moved past it`() {
        val f = flight().reported(FlightPhase.Boarding).copy(lastUpdated = T0 - min(50))
        assertEquals("boarding early", FlightPhase.Boarding, FlightClock.phase(f, T0 - min(45)))
        assertEquals(FlightPhase.TaxiOut, FlightClock.phase(f.copy(lastUpdated = T0 - min(5)), T0 + min(1)))
        assertEquals("an old report counts for nothing", FlightPhase.CheckIn, FlightClock.phase(f.copy(lastUpdated = T0 - hours(2)), T0 - hours(1)))
        assertEquals("cancelled stays", FlightPhase.Cancelled, FlightClock.phase(f.reported(FlightPhase.Cancelled), T0 + hours(9)))
        val late = flight().reported(FlightPhase.EnRoute).copy(lastUpdated = T0 + hours(8))
        assertEquals("still flying after its time", FlightPhase.EnRoute, FlightClock.phase(late, T0 + hours(8) + min(5)))
    }

    @Test fun `progress follows the clock and then a real position`() {
        val f = flight()
        val halfway = FlightClock.takeoff(f) + Duration.between(FlightClock.takeoff(f), FlightClock.landing(f)).dividedBy(2)
        assertEquals(0.5, FlightClock.airProgress(f, halfway), 0.001)
        assertEquals(0.0, FlightClock.airProgress(f, T0 - min(5)), 0.0)
        assertEquals(1.0, FlightClock.airProgress(f, T0 + hours(9)), 0.0)
        assertEquals(0.5, FlightClock.gateProgress(f, halfway), 0.02)
        val nearLondon = f.copy(position = LivePosition(52.0, -5.0, reportedAt = halfway, source = "test"))
        assertTrue(FlightClock.airProgress(nearLondon, halfway) < 0.1)
        assertTrue("the bar agrees with the map", FlightClock.gateProgress(nearLondon, halfway) < 0.15)
    }

    private fun airborne(fixAge: Duration, speed: Double?): Pair<Flight, Instant> {
        val fixAt = at("2026-06-01T12:00:00Z")
        val now = fixAt + fixAge
        val f = flight(from = airport("AAA", 0.0, -20.0, "UTC"), to = airport("BBB", 0.0, 40.0, "UTC"), departs = fixAt - hours(1), block = hours(6))
            .reported(FlightPhase.EnRoute)
            .copy(lastUpdated = now, position = LivePosition(0.0, 0.0, altitudeFt = 36_000.0, groundSpeedKt = speed, trackDeg = 90.0, reportedAt = fixAt, source = "test"))
        return f to now
    }

    @Test fun `only a position under five minutes old is live`() {
        val (fresh, now) = airborne(min(1), 480.0)
        val live = FlightClock.position(fresh, now)
        assertTrue(live.isLive && !live.isEstimated && !live.isDeadReckoned)
        assertFalse(FlightClock.telemetry(fresh, now).isEstimated)

        val (old, later) = airborne(min(10), 480.0)
        val estimate = FlightClock.position(old, later)
        assertTrue(estimate.isEstimated && estimate.isDeadReckoned)
        assertEquals(min(10), estimate.age)
        assertEquals("80 nautical miles on", 1.332, estimate.coord.lon, 0.02)
        assertTrue(FlightClock.telemetry(old, later).isEstimated)
    }

    @Test fun `without a speed or a recent position the schedule places the plane`() {
        val (noSpeed, now) = airborne(min(10), null)
        assertTrue(FlightClock.position(noSpeed, now).let { it.isEstimated && !it.isDeadReckoned })
        val never = noSpeed.copy(position = null)
        assertNull(FlightClock.position(never, now).age)
        assertEquals(LHR.coord, FlightClock.position(flight(), T0 - hours(1)).coord)
        assertEquals(JFK.coord, FlightClock.position(flight(), T0 + hours(9)).coord)
        assertEquals("a diverted plane ends where it went", BOS.coord, FlightClock.position(flight().copy(divertedTo = BOS), T0 + hours(9)).coord)
    }

    @Test fun `estimated height climbs, holds and comes down`() {
        val f = flight()
        val up = FlightClock.estimatedTelemetry(f, FlightClock.takeoff(f) + min(11))
        assertEquals(18_500.0, up.altitudeFt, 1.0)
        assertEquals(37_000.0, FlightClock.estimatedTelemetry(f, T0 + hours(4)).altitudeFt, 0.0)
        assertEquals(18_500.0, FlightClock.estimatedTelemetry(f, FlightClock.landing(f) - min(14)).altitudeFt, 1.0)
        assertEquals(0.0, FlightClock.estimatedTelemetry(f, T0 - hours(1)).altitudeFt, 0.0)
    }

    @Test fun `the countdown always points at the next thing`() {
        val f = flight()
        fun next(now: Instant) = FlightClock.nextMilestone(f, now)
        assertEquals(Milestone("Departs in", T0), next(T0 - hours(40)))
        assertEquals(Milestone("Boarding in", T0 - min(35)), next(T0 - hours(3)))
        assertEquals(Milestone("Departs in", T0), next(T0 - min(20)))
        assertEquals(Milestone("Takeoff in", T0 + min(16)), next(T0 + min(2)))
        assertEquals(Milestone("Lands in", T0 + hours(8) - min(8)), next(T0 + hours(3)))
        assertEquals(Milestone("At the gate in", T0 + hours(8)), next(T0 + hours(8) - min(2)))
        assertNull(next(T0 + hours(8)))
        assertNull(FlightClock.nextMilestone(f.reported(FlightPhase.Cancelled), T0 - hours(3)))
        val overdue = f.reported(FlightPhase.EnRoute).copy(lastUpdated = T0 + hours(8))
        assertEquals("never in the past", T0 + hours(9) - min(50), FlightClock.nextMilestone(overdue, T0 + hours(8) + min(10))?.at)
    }
}
