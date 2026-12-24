package app.contrail.core.flight

import app.contrail.core.model.Aircraft
import app.contrail.core.model.Confidence
import app.contrail.core.model.Inbound
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class PlaneTest {
    // Delay forecast

    @Test fun `no plane, no forecast`() = assertNull(DelayPredictor.forecast(flight(delay = 30), T0 - hours(3)))

    @Test fun `a plane that lands too late to turn around delays yours`() {
        val f = flight().withInbound(late = 60, before = min(70))
        assertEquals("lands ten minutes before, needs 35", T0 + min(25), DelayPredictor.readyAt(f))
        val forecast = DelayPredictor.forecast(f, T0 - hours(3))!!
        assertEquals(25, forecast.expectedMinutes)
        assertEquals(Confidence.High, forecast.confidence)
        assertTrue(forecast.reasons.single().startsWith("Your plane lands from Boston at "))
        assertEquals(1.0, forecast.buckets.sum(), 1e-9)
        assertEquals(5, forecast.buckets.size)
        assertTrue("more likely late than not", forecast.buckets[0] < 0.4)
        val wide = f.copy(aircraft = Aircraft(model = "Airbus A380"))
        assertEquals(50, DelayPredictor.forecast(wide, T0 - hours(3))!!.expectedMinutes)
    }

    @Test fun `a turnaround long enough absorbs a late plane`() {
        val forecast = DelayPredictor.forecast(flight().withInbound(late = 30), T0 - hours(3))!!
        assertEquals(0, forecast.expectedMinutes)
        assertEquals("Your plane is running 30 min late, but the scheduled turnaround absorbs it.", forecast.reasons.single())
        assertTrue(forecast.buckets[0] > 0.8)
    }

    @Test fun `the airline's own delay is the least to expect`() {
        val forecast = DelayPredictor.forecast(flight(delay = 40).withInbound(late = 0), T0 - hours(10))!!
        assertEquals(40, forecast.expectedMinutes)
        assertEquals(Confidence.Medium, forecast.confidence)
        assertEquals(1, DelayPredictor.forecast(flight().withInbound(late = 0), T0 - hours(3))!!.reasons.size)
    }

    // The plane's day

    private fun day(vararg delays: Int): Inbound {
        val legs = delays.mapIndexed { i, late -> flight().withInbound(late, before = hours(30 - i * 8)).inbound!!.leg }
        return Inbound(legs.last(), legs.dropLast(1))
    }

    @Test fun `the pattern of a plane's day`() {
        val expected = mapOf(
            day(0, 5, 10) to PlaneHistory.Trend.OnTime, day(5, 20, 45) to PlaneHistory.Trend.Slipping, day(60, 40, 20) to PlaneHistory.Trend.CatchingUp,
            day(30, 25, 32) to PlaneHistory.Trend.SteadyLate, day(30, 0, 20) to PlaneHistory.Trend.Mixed, day(50) to PlaneHistory.Trend.Mixed,
        )
        expected.forEach { (inbound, trend) -> assertEquals(trend, PlaneHistory.trend(PlaneHistory.legs(inbound))) }
        assertEquals("Your plane has been on time on its 3 flights so far.", PlaneHistory.sentence(day(0, 5, 10)))
        assertNull(PlaneHistory.sentence(day(50)))
        assertEquals("the one that brings it comes last", 20, PlaneHistory.legs(day(60, 40, 20)).last().arrivalDelayMinutes)
    }

    @Test fun `earlier flights are the day before, once each, oldest first`() {
        val inbound = flight("BA 9", departs = T0)
        val flights = listOf(6, 12, 12, 18, 30).mapIndexed { i, back -> flight("BA $i", departs = T0 - hours(back), id = "$i") } + inbound
        assertEquals(listOf("BA 3", "BA 1", "BA 0"), PlaneHistory.earlierLegs(flights, inbound).map { it.number })
        assertEquals(listOf("BA 1", "BA 0"), PlaneHistory.earlierLegs(flights, inbound, limit = 2).map { it.number })
    }
}
