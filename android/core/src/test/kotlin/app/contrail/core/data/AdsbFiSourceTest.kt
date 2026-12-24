package app.contrail.core.data

import app.contrail.core.flight.at
import app.contrail.core.flight.flight
import app.contrail.core.model.Aircraft
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.Json
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration

class AdsbFiSourceTest {
    private val now = at("2025-12-20T12:20:00Z")
    private fun read(json: String) = AdsbFiSource.read(Json.parseToJsonElement(json), "4ca7b5", now)

    @Test fun `reads a plane in the air`() {
        val p = read("""{"ac":[{"hex":"4CA7B5","flight":"EIN123 ","alt_baro":36000,"alt_geom":36500,"gs":451.2,"track":271.4,"baro_rate":-64,"lat":51.9,"lon":1.2,"seen_pos":3.5}],"now":1766233200000}""")!!
        assertEquals(36_000.0, p.altitudeFt!!, 0.0)
        assertEquals(451.2, p.groundSpeedKt!!, 0.0)
        assertEquals("adsb.fi", p.source)
        assertEquals(at("2025-12-20T12:19:56.500Z"), p.reportedAt)
    }

    @Test fun `reads a plane on the ground, last heard a while ago`() {
        val p = read("""{"ac":[{"hex":"~4ca7b5","alt_baro":"ground","seen":2,"lastPosition":{"lat":52.309,"lon":4.76,"seen_pos":95}}],"now":1766236800}""")!!
        assertTrue(p.onGround)
        assertNull(p.altitudeFt)
        assertEquals(at("2025-12-20T13:18:25Z"), p.reportedAt)
    }

    @Test fun `nothing rather than something wrong`() {
        listOf(
            """{"ac":[],"now":1766233200000}""", "[]", """{"ac":[{"hex":"abcdef","lat":1,"lon":1}]}""",
            """{"ac":[{"hex":"4ca7b5","lat":51.9,"lon":1.2,"seen_pos":4000}]}""", """{"ac":[{"hex":"4ca7b5","seen":1}]}""",
            """{"ac":[{"hex":"4ca7b5","lat":0,"lon":0}]}""", """{"ac":[{"hex":"4ca7b5","lat":95,"lon":0}]}""",
        ).forEach { assertNull(it, read(it)) }
    }

    @Test fun `asks by the plane's address, one request at a time`(): Unit = runBlocking {
        val server = MockWebServer()
        repeat(2) { server.enqueue(MockResponse().setBody("""{"ac":[{"hex":"4ca7b5","lat":51.9,"lon":1.2}]}""")) }
        server.enqueue(MockResponse().setResponseCode(500))
        val source = AdsbFiSource(baseUrl = server.url("/"), spacing = Duration.ofMillis(200))
        val f = flight().copy(aircraft = Aircraft(icao24 = "4CA7B5"))
        val started = System.nanoTime()
        assertEquals(51.9, source.position(f)!!.lat, 0.0)
        source.position(f)
        assertTrue(System.nanoTime() - started >= 190_000_000)
        assertEquals("/api/v2/hex/4ca7b5", server.takeRequest().path)
        assertNull("an error is no position", source.position(f))
        assertNull(source.position(flight()))
        assertNull(source.position(flight().copy(aircraft = Aircraft(icao24 = "../x"))))
        assertEquals(3, server.requestCount)
        server.shutdown()
        assertNull(source.position(f))
    }
}
