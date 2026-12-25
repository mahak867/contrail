package app.contrail.core.feed

import app.contrail.core.model.Aircraft
import app.contrail.core.model.Airport
import app.contrail.core.model.ContrailJson
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant

class FeedRulesTest {
    private val now = Instant.parse("2026-12-24T12:00:00Z")

    private fun airport(code: String, tz: String = "UTC") = Airport(code, "", code, code, "XX", 0.0, 0.0, tz)

    private fun flight(from: String, to: String, daysAgo: Long, number: String = "VL 12", source: FlightSource = FlightSource.Manual) = Flight(
        number = number, airlineName = "Vela Airlines", airlineIata = "VL",
        departure = Endpoint(airport(from), now.minus(Duration.ofDays(daysAgo))),
        arrival = Endpoint(airport(to), now.minus(Duration.ofDays(daysAgo)).plusSeconds(7200)),
        source = source,
    )

    @Test fun `text is tidied the way the server does it`() {
        assertEquals("a b\nc\n\nd", FeedRules.tidy("  a \t b \r\n c\n\n\n\n d \u200B\u202E "))
        assertEquals("caf\u00E9", FeedRules.tidy("cafe\u0301"))
    }

    @Test fun `limits count characters, not halves of an emoji`() {
        assertNotNull(FeedRules.cleanComment("\uD83D\uDEEB".repeat(FeedLimits.MAX_COMMENT)))
        assertNull(FeedRules.cleanComment("a".repeat(FeedLimits.MAX_COMMENT + 1)))
        assertNull(FeedRules.cleanComment(" \n "))
        assertNull(FeedRules.cleanName("A"))
        assertNull(FeedRules.cleanName("Ana\nLima"))
        assertEquals("Ana Lima", FeedRules.cleanName(" Ana  Lima "))
        assertNull(FeedRules.cleanBio("1\n2\n3\n4\n5"))
        assertEquals("", FeedRules.cleanBio("  "))
    }

    @Test fun `a post needs a photo or words`() {
        assertFalse(FeedRules.canPost("  ", hasPhoto = false))
        assertTrue(FeedRules.canPost("", hasPhoto = true))
        assertFalse(FeedRules.canPost("a".repeat(501), hasPhoto = true))
    }

    @Test fun `a tag never carries the seat, cabin, booking code or notes`() {
        val tag = FeedRules.tagFor(
            flight("lhr", "del", 1, "vl0012").copy(
                seat = "SEAT12A", cabin = "CABINJ", bookingCode = "PNR123", notes = "NOTESECRET",
                aircraft = Aircraft(registration = " g-vlaa", model = "Airbus A350-900"),
            ),
        )!!
        assertEquals("VL 12", tag.number)
        assertEquals("G-VLAA", tag.registration)
        val sent = ContrailJson.encodeToString(tag)
        for (secret in listOf("SEAT12A", "CABINJ", "PNR123", "NOTESECRET")) assertFalse(sent.contains(secret))
    }

    @Test fun `the tag's day is the local departure day, and numbers with digits in the code work`() {
        val late = flight("SIN", "LHR", 0, "6E 2045").let {
            it.copy(departure = it.departure.copy(airport = airport("SIN", "Asia/Singapore"), scheduled = Instant.parse("2026-12-23T17:00:00Z")))
        }
        assertEquals("2026-12-24", FeedRules.tagFor(late)!!.date)
        assertEquals("6E 2045", FeedRules.tagFor(late)!!.number)
        assertNull(FeedRules.tagFor(flight("LHR", "LHR", 1)))
        assertNull(FeedRules.tagFor(flight("", "DEL", 1)))
        assertNull(FeedRules.tagFor(flight("LHR", "DEL", 1, "my flight")))
    }

    @Test fun `routes are newest first, once whichever way, and never from sample trips`() {
        val flights = listOf(
            flight("LHR", "DEL", 9), flight("DEL", "LHR", 1), flight("BOM", "MAA", 5), flight("JFK", "LAX", 2, source = FlightSource.Sample),
        )
        assertEquals(listOf("DEL-LHR", "BOM-MAA"), FeedRules.routes(flights))
        assertEquals(3, FeedRules.routes(flights, sampleFeed = true).size)
    }

    @Test fun `sample trips can't be posted to a real feed`() {
        val flights = listOf(flight("LHR", "DEL", 9), flight("JFK", "LAX", 2, source = FlightSource.Sample), flight("LHR", "DEL", 400), flight("LHR", "DEL", -3))
        assertEquals(listOf(9L), FeedRules.postable(flights, now).map { Duration.between(it.departure.scheduled, now).toDays() })
        assertEquals(2, FeedRules.postable(flights, now, sampleFeed = true).size)
    }

    @Test fun `photos are sized within the server's caps`() {
        assertEquals(PhotoRules.Size(2048, 1536), PhotoRules.target(8000, 6000))
        assertEquals(PhotoRules.Size(900, 600), PhotoRules.target(900, 600))
        assertEquals(PhotoRules.Size(810, 1080), PhotoRules.thumb(3000, 4000))
        assertEquals(PhotoRules.Size(1638, 1229), PhotoRules.smaller(PhotoRules.Size(2048, 1536)))
        assertNull(PhotoRules.smaller(PhotoRules.Size(640, 480)))
        assertEquals(2, PhotoRules.sampleSize(8000, 6000, PhotoRules.target(8000, 6000)))
        assertEquals(PhotoRules.Crop(500, 0, 3000), PhotoRules.avatarCrop(4000, 3000))
        assertNull(PhotoRules.problem(2048, 1536, 800_000))
        assertEquals(FeedProblem.Kind.Refused, PhotoRules.problem(2048, 200, 80_000)?.kind)
        assertNotNull(PhotoRules.problem(2048, 1536, 1_500_001))
    }

    @Test fun `only https servers are used, and never one with a password or query in its address`() {
        assertEquals("https://feed.example.com", FeedServer.clean(" https://feed.example.com/ "))
        assertEquals("https://example.com/contrail", FeedServer.clean("https://example.com/contrail/"))
        for (bad in listOf("", "feed.example.com", "http://feed.example.com", "https://a:b@example.com", "https://example.com/?x=1")) assertNull(FeedServer.clean(bad))
    }
}
