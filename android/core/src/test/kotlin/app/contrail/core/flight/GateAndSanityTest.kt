package app.contrail.core.flight

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class GateAndSanityTest {
    @Test fun `one gate written several ways is one gate`() {
        assertEquals("36", GateNormalizer.normalize("A36", "A"))
        assertEquals("36", GateNormalizer.normalize("a36", "Terminal A"))
        assertEquals("B12", GateNormalizer.normalize("  gate b 12 "))
        assertEquals("B5", GateNormalizer.normalize("B05"))
        assertEquals("5", GateNormalizer.normalize("005"))
        assertEquals("", GateNormalizer.normalize(null))
        assertTrue(GateNormalizer.same("A36", "A", "36", "A"))
    }

    @Test fun `a letter that isn't the terminal's stays`() {
        assertEquals("B12", GateNormalizer.normalize("B12", "A"))
        assertEquals("B12", GateNormalizer.normalize("B12"))
        assertEquals("12", GateNormalizer.normalize("12", "1"))
        assertFalse(GateNormalizer.same("B12", "A", "12", "A"))
        assertEquals("5", GateNormalizer.normalizeTerminal("Terminal 5"))
    }

    @Test fun `impossible times are caught`() {
        assertTrue(FlightSanity.check(flight()).isEmpty())
        assertTrue(FlightSanity.check(flight(block = hours(21))).isEmpty())
        assertEquals(1, FlightSanity.check(flight(block = hours(-1))).size)
        assertEquals(1, FlightSanity.check(flight(block = min(10))).size)
        assertEquals(1, FlightSanity.check(flight(block = hours(23))).size)
    }

    @Test fun `another day's flight is caught`() {
        assertEquals(1, FlightSanity.check(flight(), flight(departs = T0 + hours(48))).size)
        assertTrue(FlightSanity.check(flight(), flight(departs = T0 + hours(2))).isEmpty())
    }
}
