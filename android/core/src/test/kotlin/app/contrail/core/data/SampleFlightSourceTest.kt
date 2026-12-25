package app.contrail.core.data

import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.FlightSanity
import app.contrail.core.flight.PlaneHistory
import app.contrail.core.flight.T0
import app.contrail.core.flight.hours
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate

class SampleFlightSourceTest {
    private val source = SampleFlightSource(clock = { T0 })

    @Test fun `every sample says it is one`() {
        val trips = source.sampleTrips(T0)
        assertEquals(15, trips.size)
        trips.forEach {
            assertEquals(FlightSource.Sample, it.source)
            assertEquals("Sample data", it.sourceName)
            assertNull("no made-up live position", it.position)
            assertTrue(FlightSanity.check(it).isEmpty())
        }
        assertEquals(15, trips.map { it.id }.toSet().size)
        assertEquals("ids stay", trips.map { it.id }.toSet(), source.sampleTrips(T0 + hours(50)).map { it.id }.toSet())
    }

    @Test fun `the trips cover what there is to see`() {
        val trips = source.sampleTrips(T0).associateBy { it.number }
        fun phase(number: String) = FlightClock.phase(trips.getValue(number), T0)
        assertEquals(FlightPhase.EnRoute, phase("VL 12"))
        assertEquals(FlightPhase.CheckIn, phase("HY 431"))
        assertEquals(FlightPhase.Cancelled, phase("CB 515"))
        assertEquals(FlightPhase.Arrived, phase("CB 907"))
        assertEquals(FlightPhase.Scheduled, phase("VL 3"))
        val soon = trips.getValue("HY 431")
        assertNotNull(soon.forecast)
        assertEquals(3, PlaneHistory.legs(soon.inbound!!).size)
        assertEquals("SFO", soon.inbound?.leg?.to?.code)
        PlaneHistory.legs(soon.inbound!!).zipWithNext { a, b ->
            assertEquals(a.to, b.from)
            assertTrue(a.arrival < b.departure)
        }
    }

    @Test fun `the clock moves a sample on`() {
        val soon = source.sampleTrips(T0).first { it.number == "HY 431" }
        assertNull(soon.departure.actual)
        val later = source.settle(soon, T0 + hours(9))
        assertEquals(soon.departure.best, later.departure.actual)
        assertEquals(soon.arrival.best, later.arrival.actual)
        assertEquals(FlightPhase.Arrived, FlightClock.phase(later, T0 + hours(9)))
    }

    @Test fun `any number gives the same made-up flight each time`() = runTest {
        val day = LocalDate.of(2026, 6, 3)
        val a = source.flights("ZZ 123", day).single()
        assertEquals(a, source.flights("zz0123", day).single())
        assertEquals("Demo Air", a.airlineName)
        assertEquals(day, a.departure.scheduled.atZone(a.departure.airport.zone).toLocalDate())
        val trip = source.flights("VL12", day).single()
        assertEquals("LHR-JFK", trip.routeKey)
    }
}
