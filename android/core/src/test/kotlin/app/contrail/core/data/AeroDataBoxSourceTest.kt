package app.contrail.core.data

import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.at
import app.contrail.core.flight.flight
import app.contrail.core.flight.hours
import app.contrail.core.model.Aircraft
import app.contrail.core.model.EventKind
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.core.store.Clock
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import okhttp3.mockwebserver.Dispatcher
import okhttp3.mockwebserver.MockResponse
import okhttp3.mockwebserver.MockWebServer
import okhttp3.mockwebserver.RecordedRequest
import okhttp3.mockwebserver.SocketPolicy
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.util.concurrent.TimeUnit

class AeroDataBoxSourceTest {
    private val server = MockWebServer()
    private val day = LocalDate.of(2026, 6, 1)
    private var now = at("2026-06-01T09:00:00Z")
    private val source by lazy { source("test-key") }

    private fun source(key: String) = AeroDataBoxSource(
        key, client = OkHttpClient.Builder().readTimeout(300, TimeUnit.MILLISECONDS).build(), baseUrl = server.url("/"), clock = Clock { now },
    )

    @After fun stop() = server.shutdown()

    private fun answer(body: String, code: Int = 200) = server.enqueue(MockResponse().setResponseCode(code).setBody(body))

    /** Answers by the end of the path, so a test says what the service knows and not in which order it is asked. */
    private fun knows(vararg answers: Pair<String, String>) {
        server.dispatcher = object : Dispatcher() {
            override fun dispatch(request: RecordedRequest): MockResponse {
                val path = request.requestUrl!!.encodedPath
                val body = answers.firstOrNull { path.endsWith(it.first) }?.second ?: return MockResponse().setResponseCode(204)
                return MockResponse().setBody(body)
            }
        }
    }

    private fun listing(
        number: String = "BA 117", from: String = "LHR", to: String = "JFK", departs: String = "2026-06-01 10:00Z", arrives: String = "2026-06-01 18:00Z",
        status: String = "Expected", codeshare: String = "IsOperator", more: String = "", departure: String = "",
    ) = """
        {"greatCircleDistance":{"meter":5540000.0,"km":5540.0,"mile":3442.0},
         "departure":{"airport":{"icao":"","iata":"$from","name":"$from","municipalityName":"$from"},
           "scheduledTime":{"utc":"$departs","local":"2026-06-01 11:00+01:00"},"terminal":"5","quality":["Basic","Live"]$departure},
         "arrival":{"airport":{"iata":"$to","name":"$to"},"scheduledTime":{"utc":"$arrives"},"terminal":"8","baggageBelt":"4","quality":["Basic"]},
         "lastUpdatedUtc":"2026-06-01 08:58Z","number":"$number","callSign":"BAW117","status":"$status","codeshareStatus":"$codeshare","isCargo":false,
         "aircraft":{"reg":"G-STBA","modeS":"4007F0","model":"Boeing 777-300ER"},"airline":{"name":"British Airways","iata":"BA","icao":"BAW"}$more}
    """.trimIndent()

    private suspend fun problem(call: suspend () -> Unit): FlightProblem.Kind? = try {
        call()
        null
    } catch (e: FlightDataException) {
        assertFalse("the key is never in a message", "test-key" in e.message.orEmpty())
        e.problem.kind
    }

    @Test fun `reads a flight as the service sends it`(): Unit = runBlocking {
        answer("[" + listing(
            status = "EnRoute",
            departure = ""","revisedTime":{"utc":"2026-06-01 08:12Z"},"runwayTime":{"utc":"2026-06-01 08:31Z"},"gate":"B36","checkInDesk":"E"""",
            departs = "2026-06-01 08:00Z",
            more = ""","location":{"pressureAltitude":{"feet":35000},"altitude":{"feet":36000.0},"groundSpeed":{"kt":487.0},"trueTrack":{"deg":291.5},"reportedAtUtc":"2026-06-01T08:59:10Z","lat":51.9,"lon":-3.2}""",
        ) + "]")
        val f = source.flights("ba 0117", day).single()
        val request = server.takeRequest()
        assertEquals("/flights/number/BA117/2026-06-01", request.requestUrl!!.encodedPath)
        assertEquals("Departure", request.requestUrl!!.queryParameter("dateLocalRole"))
        assertEquals("test-key", request.getHeader("X-RapidAPI-Key"))
        assertFalse("test-key" in request.requestLine)

        assertEquals("BA 117", f.number)
        assertEquals(FlightSource.Live, f.source)
        assertEquals("AeroDataBox", f.sourceName)
        assertEquals(now, f.lastUpdated)
        assertEquals("our own record", "London", f.departure.airport.city)
        assertEquals(at("2026-06-01T08:00:00Z"), f.departure.scheduled)
        assertEquals(at("2026-06-01T08:12:00Z"), f.departure.actual)
        assertEquals(at("2026-06-01T08:31:00Z"), f.departure.runway)
        assertEquals(listOf("5", "B36", "E"), listOf(f.departure.terminal, f.departure.gate, f.departure.checkInDesk))
        assertEquals("4", f.arrival.baggageBelt)
        assertNull(f.arrival.actual)
        assertEquals(FlightPhase.EnRoute, f.phase)
        assertTrue(f.phaseIsReported)
        assertEquals(Aircraft("G-STBA", "4007f0", "Boeing 777-300ER"), f.aircraft)
        assertEquals(36_000.0, f.position!!.altitudeFt!!, 0.0)
        assertEquals(at("2026-06-01T08:59:10Z"), f.position!!.reportedAt)
    }

    @Test fun `what isn't known isn't made up`(): Unit = runBlocking {
        answer("""[{"number":"BA 117","status":"Unknown","departure":{"airport":{"iata":"LHR"},"scheduledTime":{"utc":"2026-06-01 10:00Z"}},"arrival":{"airport":{"iata":"JFK"}},
            "location":{"lat":51.9,"lon":-3.2}},{"departure":{}},17]""")
        val f = source.flights("BA117", day).single()
        assertFalse(f.phaseIsReported)
        assertNull("a position without a time", f.position)
        assertNull(f.aircraft)
        assertEquals("a usual flight time", 437.0, java.time.Duration.between(f.departure.scheduled, f.arrival.scheduled).toMinutes().toDouble(), 3.0)
    }

    @Test fun `a number with several legs gives each once, earliest first`(): Unit = runBlocking {
        answer("[" + listOf(
            listing("UA 841", "NRT", "SIN", "2026-06-02 06:00Z", "2026-06-02 13:00Z"),
            listing("UA 841", "SFO", "NRT", "2026-06-01 17:50Z", "2026-06-02 04:46Z", codeshare = "IsCodeshared", status = "Unknown"),
            listing("UA 841", "SFO", "NRT", "2026-06-01 17:46Z", "2026-06-02 04:46Z", status = "Boarding"),
        ).joinToString() + "]")
        val legs = source.flights("UA841", day)
        assertEquals(listOf("SFO-NRT", "NRT-SIN"), legs.map { it.routeKey })
        assertEquals("the operator's own listing", FlightPhase.Boarding, legs[0].phase)
    }

    @Test fun `each failure says what it is`(): Unit = runBlocking {
        val expected = mapOf(401 to FlightProblem.Kind.BadKey, 403 to FlightProblem.Kind.BadKey, 429 to FlightProblem.Kind.OverLimit, 404 to FlightProblem.Kind.NotFound, 500 to FlightProblem.Kind.Server)
        expected.forEach { (code, kind) ->
            answer("""{"message":"test-key"}""", code)
            assertEquals("$code", kind, problem { source.flights("BA117", day) })
        }
        answer("", 204)
        assertEquals(FlightProblem.Kind.NotFound, problem { source.flights("BA117", day) })
        answer("[]")
        assertEquals(FlightProblem.Kind.NotFound, problem { source.flights("BA117", day) })
        answer("<html>")
        assertEquals(FlightProblem.Kind.Server, problem { source.flights("BA118", day) })
        assertEquals(FlightProblem.Kind.NotFound, problem { source.flights("hello", day) })
        server.enqueue(MockResponse().setSocketPolicy(SocketPolicy.NO_RESPONSE))
        assertEquals("too slow", FlightProblem.Kind.Offline, problem { source.flights("BA119", day) })
        server.shutdown()
        assertEquals("nobody there", FlightProblem.Kind.Offline, problem { source.flights("BA120", day) })
    }

    @Test fun `a key that can't be one is refused without being sent or quoted`(): Unit = runBlocking {
        listOf("test-key\nx", "tést", " ").forEach { assertEquals(FlightProblem.Kind.BadKey, problem { source(it).check() }) }
        assertEquals(0, server.requestCount)
        answer("""{"icao":"EGLL"}""")
        assertNull(problem { source.check() })
        assertEquals("/airports/iata/LHR", server.takeRequest().requestUrl!!.encodedPath)
    }

    @Test fun `a redirect is not followed with the key`(): Unit = runBlocking {
        server.enqueue(MockResponse().setResponseCode(302).setHeader("Location", server.url("/elsewhere")))
        assertEquals(FlightProblem.Kind.Server, problem { source.flights("BA117", day) })
        assertEquals(1, server.requestCount)
    }

    @Test fun `asking again at once is answered from memory`(): Unit = runBlocking {
        knows("BA117/2026-06-01" to "[${listing()}]")
        source.flights("BA117", day)
        source.flights("BA 0117", day)
        assertEquals(1, server.requestCount)
        now += java.time.Duration.ofSeconds(46)
        source.flights("BA117", day)
        assertEquals(2, server.requestCount)
    }

    @Test fun `a refresh finds the reader's own leg`(): Unit = runBlocking {
        knows("UA841/2026-06-01" to "[${listing("UA 841", "SFO", "NRT", "2026-06-01 17:46Z", "2026-06-02 04:46Z")},${listing("UA 841", "NRT", "SIN", "2026-06-01 06:00Z", "2026-06-01 13:00Z", status = "Delayed")}]")
        val db = AirportDatabase.shared.value
        val mine = flight("UA 841", db.airport("NRT")!!, db.airport("SIN")!!, at("2026-06-01T06:00:00Z"), hours(7))
        assertEquals("NRT-SIN", source.refresh(mine).routeKey)
        val elsewhere = flight("UA 841", db.airport("LHR")!!, db.airport("SIN")!!, at("2026-06-01T06:00:00Z"), hours(13))
        assertEquals("another flight with that number", FlightProblem.Kind.NotFound, problem { source.refresh(elsewhere) })
    }

    @Test fun `a codeshare follows the airline that flies it`(): Unit = runBlocking {
        knows(
            "AA6155/2026-06-01" to "[${listing("AA 6155", codeshare = "IsCodeshared", status = "Canceled", more = ""","operatingFlight":{"number":"117","airline":{"iata":"BA"}}""")}]",
            "BA117/2026-06-01" to "[${listing(status = "Boarding")}]",
        )
        val f = source.refresh(flight("AA 6155", id = "x"))
        assertEquals("AA 6155" to "BA 117", f.number to f.operatingNumber)
        assertEquals(FlightPhase.Boarding, f.phase)
    }

    @Test fun `a codeshare's own cancellation waits for the operator`(): Unit = runBlocking {
        knows("AA6155/2026-06-01" to "[${listing("AA 6155", codeshare = "IsCodeshared", status = "Canceled")}]")
        val f = source.refresh(flight("AA 6155"))
        assertFalse(f.phaseIsReported)
        assertEquals(EventKind.Note, f.events.single().kind)
    }

    @Test fun `finds the flight that brings the plane, and its day before that`(): Unit = runBlocking {
        val mine = flight().copy(aircraft = Aircraft(registration = "G-STBA"))
        assertNull("no plane named yet", source.inbound(flight()))
        knows(
            "/G-STBA/2026-06-01" to "[${listing()}]",
            "/G-STBA/2026-05-31" to "[" + listOf(
                listing("BA 212", "BOS", "LHR", "2026-05-31 23:00Z", "2026-06-01 06:00Z", status = "EnRoute"),
                listing("BA 213", "LHR", "BOS", "2026-05-31 10:00Z", "2026-05-31 18:00Z", status = "Arrived"),
                listing("BA 9", "CDG", "LHR", "2026-06-01 07:00Z", "2026-06-01 08:00Z", status = "Canceled"),
            ).joinToString() + "]",
        )
        val inbound = source.inbound(mine)!!
        assertEquals("BA 212", inbound.leg.number)
        assertEquals("BOS", inbound.leg.from.code)
        assertEquals(listOf("BA 213"), inbound.earlier.map { it.number })
    }

    @Test fun `running out of requests while looking for the plane is reported`(): Unit = runBlocking {
        answer("", 429)
        assertEquals(FlightProblem.Kind.OverLimit, problem { source.inbound(flight().copy(aircraft = Aircraft(registration = "G-STBA"))) })
    }
}
