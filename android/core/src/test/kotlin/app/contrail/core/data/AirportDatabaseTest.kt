package app.contrail.core.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Instant
import java.time.ZoneId

class AirportDatabaseTest {
    private val db = AirportDatabase.shared.value

    @Test fun `every record is usable`() {
        assertTrue(db.all.size > 5_000)
        assertEquals(db.all.size, db.all.map { it.iata }.toSet().size)
        db.all.forEach {
            assertTrue(it.iata, it.iata.length == 3 && it.name.isNotEmpty() && it.city.isNotEmpty() && it.country.isNotEmpty())
            assertTrue(it.iata, it.lat in -90.0..90.0 && it.lon in -180.0..180.0)
        }
        db.all.map { it.tz }.toSet().forEach { assertNotNull(it, ZoneId.of(it)) }
    }

    @Test fun `finds an airport by either code`() {
        assertEquals("ZBAD", db.airport("pkx")?.icao)
        assertEquals("GOX", db.airport(" VOGA ")?.iata)
        assertNull(db.airport(""))
        assertNull(db.airport("TXL"))
        assertEquals(19_800, db.airport("DEL")!!.zone.rules.getOffset(Instant.parse("2026-01-01T00:00:00Z")).totalSeconds)
    }

    @Test fun `search finds what people type`() {
        fun found(query: String) = db.search(query, 8).map { it.iata }
        mapOf("bengaluru" to "BLR", "chennai" to "MAA", "doha" to "DOH", "urumqi" to "URC", "malaga" to "AGP", "Düsseldorf" to "DUS", "tromso" to "TOS", "goa" to "GOX", "heathrow" to "LHR")
            .forEach { (typed, code) -> assertTrue("$typed: ${found(typed)}", code in found(typed)) }
        assertEquals("a code comes first", "LHR", found("lhr").first())
        assertEquals("a few letters find the city that starts with them", setOf("London"), db.search("lond", 4).map { it.city }.toSet())
        assertTrue("lon: ${db.search("lon", 6).map { it.city }}", "LHR" in db.search("lon", 6).map { it.iata })
        assertEquals(8, db.search("international", 8).size)
        assertTrue(db.search("  ").isEmpty() && db.search("zzzzzz").isEmpty())
        assertEquals("nothing twice", found("goa").distinct(), found("goa"))
    }

    @Test fun `an airport we don't have is described by the answer`() {
        assertEquals("LHR", db.resolve("lhr", null).iata)
        assertEquals("LHR", db.resolve(null, "EGLL").iata)
        val field = db.resolve(null, "XX99", "Test Field", "Testville", "IN", 1.0, 2.0, "Asia/Kolkata")
        assertEquals(listOf("XX99", "Testville", "India"), listOf(field.code, field.city, field.country))
        assertEquals("???", db.resolve(null, null).code)
    }
}
