package app.contrail.core.flight

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class FlightNumberTest {
    @Test fun `reads the ways people write a flight number`() {
        val expected = mapOf(
            "ua841" to "UA 841", "UA 0841" to "UA 841", " BA-117 " to "BA 117", "6E 2045" to "6E 2045", "6e2045" to "6E 2045", "9W 1" to "9W 1",
            "3K 512" to "3K 512", "U2 8345" to "U2 8345", "5J0123" to "5J 123", "BAW117" to "BAW 117", "BA 12A" to "BA 12", "LH 000" to "LH 0",
        )
        expected.forEach { (typed, shown) -> assertEquals(typed, shown, FlightNumber.display(typed)) }
    }

    @Test fun `leaves alone what isn't one`() {
        listOf("", "1234", "12 345", "BA", "BA 12345", "HELLO 12").forEach { assertNull(it, FlightNumber.parse(it)) }
        assertEquals("HELLO", FlightNumber.display(" hello "))
    }

    @Test fun `compact form compares numbers`() {
        assertEquals("6E45", FlightNumber.compact("6e 0045"))
        assertEquals(FlightNumber.compact("BA117"), FlightNumber.compact("ba 0117"))
    }
}
