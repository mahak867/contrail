package app.contrail.core.geo

import app.contrail.core.flight.JFK
import app.contrail.core.flight.LHR
import app.contrail.core.model.Coord
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import kotlin.math.abs

class GeoTest {
    @Test fun `distance and bearing from London to New York`() {
        assertEquals(5540.0, GeoMath.distanceKm(LHR.coord, JFK.coord), 55.0)
        assertEquals(288.0, GeoMath.bearing(LHR.coord, JFK.coord), 1.0)
        assertEquals(0.0, GeoMath.bearing(Coord(0.0, 0.0), Coord(10.0, 0.0)), 0.01)
        assertEquals(90.0, GeoMath.bearing(Coord(0.0, 0.0), Coord(0.0, 10.0)), 0.01)
    }

    @Test fun `the middle of a great circle is as far from both ends`() {
        val quarter = GeoMath.interpolate(Coord(0.0, 0.0), Coord(0.0, 90.0), 0.5)
        assertEquals(45.0, quarter.lon, 0.001)
        val middle = GeoMath.interpolate(LHR.coord, JFK.coord, 0.5)
        assertEquals(GeoMath.distanceKm(LHR.coord, middle), GeoMath.distanceKm(middle, JFK.coord), 1.0)
        assertEquals(LHR.coord, GeoMath.interpolate(LHR.coord, LHR.coord, 0.5))
        val line = GeoMath.greatCircle(LHR.coord, JFK.coord, 10)
        assertEquals(11, line.size)
        assertEquals(JFK.lon, line.last().lon, 1e-6)
    }

    @Test fun `a destination stays on the map across the date line`() {
        val east = GeoMath.destination(Coord(0.0, 0.0), 90.0, 111.195)
        assertEquals(1.0, east.lon, 0.01)
        val across = GeoMath.destination(Coord(0.0, 179.5), 90.0, 111.195)
        assertEquals(-179.5, across.lon, 0.01)
    }

    @Test fun `block time grows with distance`() {
        assertEquals(32, GeoMath.typicalBlockMinutes(0.0))
        assertEquals(92, GeoMath.typicalBlockMinutes(820.0))
    }

    @Test fun `the sun is over the tropic at the solstice and the equator at the equinox`() {
        val june = SunMath.subsolarPoint(Instant.parse("2026-06-21T12:00:00Z"))
        assertEquals(23.4, june.lat, 0.1)
        assertTrue("near Greenwich at noon", abs(june.lon) < 1.5)
        assertEquals(0.0, SunMath.subsolarPoint(Instant.parse("2026-03-20T14:46:00Z")).lat, 0.1)
    }

    @Test fun `it is light in London at noon and dark at midnight`() {
        assertEquals(62.0, SunMath.elevation(LHR.coord, Instant.parse("2026-06-21T12:00:00Z")), 1.0)
        assertTrue(SunMath.elevation(LHR.coord, Instant.parse("2026-06-21T00:00:00Z")) < -10)
    }
}
