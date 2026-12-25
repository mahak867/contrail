package app.contrail.core.flight

import app.contrail.core.data.AirportDatabase
import app.contrail.core.data.FlightDataException
import app.contrail.core.data.FlightDataSource
import app.contrail.core.data.PositionSource
import app.contrail.core.model.Aircraft
import app.contrail.core.model.AlertLevel
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.core.model.Inbound
import app.contrail.core.model.LivePosition
import app.contrail.core.store.FileStore
import app.contrail.core.store.MemoryFileStore
import app.contrail.core.store.MemorySecretStore
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime

@OptIn(ExperimentalCoroutinesApi::class)
class FlightStoreTest {
    /** Answers with what a test puts in [answers], by number, and counts what it was asked. */
    private class FakeSource : FlightDataSource {
        override val name = "AeroDataBox"
        override val isSample = false
        val answers = mutableMapOf<String, Flight>()
        val refreshed = mutableListOf<String>()
        var inboundAsked = 0
        var problem: FlightProblem.Kind? = null
        var checkProblem: FlightProblem.Kind? = null
        var brings: Inbound? = null
        /** Holds every refresh until it is completed. */
        var gate: CompletableDeferred<Unit>? = null

        private fun fail(kind: FlightProblem.Kind): Nothing = throw FlightDataException(FlightProblem(kind, "$kind"))
        override suspend fun check() { checkProblem?.let { fail(it) } }
        override suspend fun flights(number: String, day: LocalDate): List<Flight> {
            problem?.let { fail(it) }
            return listOf(answers[FlightNumber.display(number)] ?: fail(FlightProblem.Kind.NotFound))
        }
        override suspend fun refresh(flight: Flight): Flight {
            refreshed += flight.number
            gate?.await()
            return flights(flight.number, LocalDate.EPOCH).single()
        }
        override suspend fun inbound(flight: Flight): Inbound? {
            inboundAsked++
            return brings
        }
    }

    private val files = MemoryFileStore()
    private val secrets = MemorySecretStore()
    private val source = FakeSource()
    private val alerts = mutableListOf<Alert>()
    private var now: Instant = T0 - hours(2)
    private var online = true
    private var unlocked = true
    private var positions: PositionSource? = null

    private fun TestScope.store(key: String? = "good", files: FileStore = this@FlightStoreTest.files): FlightStore {
        secrets.write("flight_data_key", key)
        return FlightStore(
            scope = backgroundScope, files = files, secrets = secrets, clock = { now }, connectivity = { online }, airports = AirportDatabase.shared,
            source = { source }, positionSource = positions, isEarlyWarningsUnlocked = { unlocked }, onAlerts = { alerts += it },
            io = StandardTestDispatcher(testScheduler),
        ).also { runCurrent() }
    }

    private fun live(number: String = "BA 117", departs: Instant = T0, id: String = number, change: Flight.() -> Flight = { this }): Flight {
        val db = AirportDatabase.shared.value
        val f = flight(number, db.airport("LHR")!!, db.airport("JFK")!!, departs, id = id).copy(sourceName = "AeroDataBox", lastUpdated = now).change()
        source.answers[f.number] = f
        return f
    }

    private val manual = ManualFlight("ai 101", "Air India", DEL, JFK, LocalDateTime.of(2026, 6, 3, 2, 0), LocalDateTime.of(2026, 6, 3, 8, 0))
    private val FlightStore.flights get() = state.value.flights
    private val FlightStore.problem get() = state.value.problem?.kind

    // Yours, kept

    @Test fun `flights and settings come back after a restart`() = runTest {
        val first = store()
        first.add(live(departs = T0 + hours(20)))
        first.add(live("BA 5", T0 + hours(4)))
        first.setDetails("BA 5", " 31K ", "ABC123", "")
        first.setAlerts("BA 5", AlertLevel.Important)
        first.updateSettings { it.copy(useMiles = true) }
        runCurrent()
        val again = store()
        assertTrue(again.state.value.loaded)
        assertEquals("sorted by departure", listOf("BA 5", "BA 117"), again.flights.map { it.number })
        val f = again.flights.first()
        assertEquals(listOf("31K", "ABC123", null), listOf(f.seat, f.bookingCode, f.notes))
        assertEquals(AlertLevel.Important, f.alerts)
        assertTrue(again.state.value.settings.useMiles)
        assertEquals(EventKind.Added, f.events.first().kind)
    }

    @Test fun `what you do before the files are read is not lost, nor are they`() = runTest {
        store().add(live())
        runCurrent()
        val early = FlightStore(backgroundScope, files, secrets, { now }, { online }, AirportDatabase.shared, { source }, io = StandardTestDispatcher(testScheduler))
        assertFalse(early.state.value.loaded)
        early.add(live("BA 5", T0 + hours(4)))
        early.updateSettings { it.copy(onboarded = true) }
        runCurrent()
        assertEquals(listOf("BA 117", "BA 5"), early.flights.map { it.number })
        assertEquals(2, store().flights.size)
        assertTrue(store().state.value.settings.onboarded)
    }

    @Test fun `a file that can't be read is set aside and the app starts clean`() = runTest {
        files.write("flights.json", "{\"flights\":[{oops")
        files.write("settings.json", "17")
        val s = store()
        assertTrue(s.state.value.loaded && s.flights.isEmpty())
        assertEquals("{\"flights\":[{oops", files.read("flights.json.bad"))
        assertEquals("17", files.read("settings.json.bad"))
        s.add(live())
        runCurrent()
        assertEquals(1, store().flights.size)
        assertNotNull(files.read("flights.json.bad"))
    }

    @Test fun `one bad flight doesn't take the others with it`() = runTest {
        store().add(live())
        runCurrent()
        val text = files.read("flights.json")!!
        files.write("flights.json", text.replace("\"flights\":[", "\"added_later\":true,\"flights\":[{\"id\":\"broken\"},"))
        assertEquals(listOf("BA 117"), store().flights.map { it.number })
        assertTrue("broken" in files.read("flights.json.bad")!!)
    }

    @Test fun `a full disk doesn't stop the app, and the next change is saved`() = runTest {
        var full = true
        val disk = object : FileStore by files {
            override fun write(name: String, text: String) = if (full) throw java.io.IOException("full") else files.write(name, text)
        }
        val s = store(files = disk)
        s.add(live())
        runCurrent()
        assertEquals(1, s.flights.size)
        full = false
        s.setAlerts("BA 117", AlertLevel.Off)
        runCurrent()
        assertEquals(1, store().flights.size)
    }

    // Adding

    @Test fun `the same flight added twice is one flight`() = runTest {
        val s = store()
        s.add(live(id = "a"))
        s.setDetails("a", "1A", null, null)
        s.add(live(id = "b") { departure { copy(gate = "C3") } })
        s.add(live(id = "c", departs = T0 + hours(24)))
        assertEquals(listOf("a", "c"), s.flights.map { it.id })
        assertEquals("1A" to "C3", s.flights.first().let { it.seat to it.departure.gate })
    }

    @Test fun `a typed flight is checked before it is kept`() = runTest {
        val s = store(key = null)
        fun refused(input: ManualFlight) = s.addManual(input)?.message
        assertEquals("Enter an airline code and number, like BA 117", refused(manual.copy(number = "plane")))
        assertEquals("Choose two different airports", refused(manual.copy(to = DEL)))
        assertEquals("Arrival must be after departure", refused(manual.copy(arrival = manual.departure.minusHours(12))))
        assertNotNull(refused(manual.copy(arrival = manual.arrival.plusDays(1))))
        assertTrue(s.flights.isEmpty())
        assertNull(refused(manual))
        val f = s.flights.single()
        assertEquals("AI 101", f.number)
        assertEquals("local to each airport", at("2026-06-02T20:30:00Z") to at("2026-06-03T12:00:00Z"), f.departure.scheduled to f.arrival.scheduled)
        assertEquals(FlightSource.Manual to "You", f.source to f.sourceName)
        assertEquals("Already in your flights", refused(manual))
        assertEquals(1, s.flights.size)
    }

    @Test fun `removing can be undone`() = runTest {
        val s = store()
        s.add(live { copy(seat = "2F") })
        val f = s.flights.single()
        s.remove(f.id)
        assertTrue(s.flights.isEmpty())
        s.restore(f)
        assertEquals("2F", s.flights.single().seat)
    }

    // The key

    @Test fun `without a key nothing is looked up, and it says why`() = runTest {
        val s = store(key = null)
        assertEquals(SourceStatus("You", isSample = false, hasKey = false, canLookUp = false), s.state.value.source)
        val failed = s.lookUp("BA117", LocalDate.of(2026, 6, 1)) as LookupResult.Failed
        assertEquals(FlightProblem.Kind.NoKey, failed.problem.kind)
        assertEquals("Add a flight-data API key in Settings to get live data.", failed.problem.message)
        s.addManual(manual.copy(departure = LocalDateTime.of(2026, 6, 1, 18, 0), arrival = LocalDateTime.of(2026, 6, 2, 0, 0)))
        s.refresh()
        runCurrent()
        assertNull("a refresh with nothing to ask is no failure", s.state.value.problem)
        s.refreshOne(s.flights.single().id)
        assertEquals(FlightProblem.Kind.NoKey, s.problem)
        assertTrue(source.refreshed.isEmpty())
    }

    @Test fun `a key is kept only when it works`() = runTest {
        val s = store(key = null)
        source.checkProblem = FlightProblem.Kind.BadKey
        assertEquals(FlightProblem.Kind.BadKey, s.setDataKey(" bad ")?.kind)
        assertNull(secrets.read("flight_data_key"))
        assertFalse(s.state.value.source.canLookUp)
        source.checkProblem = null
        assertNull(s.setDataKey(" good "))
        assertEquals("good", secrets.read("flight_data_key"))
        assertEquals(SourceStatus("AeroDataBox", isSample = false, hasKey = true, canLookUp = true), s.state.value.source)
        source.checkProblem = FlightProblem.Kind.OverLimit
        assertEquals(FlightProblem.Kind.OverLimit, s.setDataKey("other")?.kind)
        assertEquals("the one that worked stays", "good", secrets.read("flight_data_key"))
        assertNull(s.setDataKey(null))
        assertNull(secrets.read("flight_data_key"))
        assertFalse(s.state.value.source.hasKey)
        assertFalse("the key is in no file", listOf("flights.json", "settings.json", "alerts.json").any { "good" in files.read(it).orEmpty() })
    }

    @Test fun `a lookup answers or says what went wrong`() = runTest {
        val s = store()
        live()
        val day = LocalDate.of(2026, 6, 1)
        assertEquals("BA 117", (s.lookUp("ba117", day) as LookupResult.Found).flights.single().number)
        suspend fun kind(number: String) = (s.lookUp(number, day) as LookupResult.Failed).problem.kind
        assertEquals(FlightProblem.Kind.NotFound, kind("BA 999"))
        assertEquals(FlightProblem.Kind.NotFound, kind("hello"))
        online = false
        assertEquals(FlightProblem.Kind.Offline, kind("BA 117"))
        assertTrue("looking isn't adding", s.flights.isEmpty())
    }

    // Refreshing

    @Test fun `looks up a flight at most once in ten minutes unless asked`() = runTest {
        val s = store()
        s.add(live())
        runCurrent()
        assertEquals("just looked up", 0, source.refreshed.size)
        now += min(9)
        s.refreshIfDue(); runCurrent()
        assertEquals(0, source.refreshed.size)
        now += min(1)
        s.refreshIfDue(); runCurrent()
        s.refreshInBackground()
        assertEquals(1, source.refreshed.size)
        now += min(2)
        s.refresh(); runCurrent()
        assertEquals("the reader asked", 2, source.refreshed.size)
        s.refresh(); s.refresh(); runCurrent()
        assertEquals("three pulls in a row are one question", 2, source.refreshed.size)
        assertEquals(now, s.state.value.lastRefresh)
        val again = store()
        assertEquals("a restart doesn't ask again", 2, source.refreshed.size)
        assertEquals(now, again.state.value.lastRefresh)
    }

    @Test fun `only flights near now are looked up`() = runTest {
        val s = store()
        s.add(live("BA 1", now + hours(49)))
        s.add(live("BA 2", now + hours(47)))
        s.add(live("BA 3", now - hours(13)))
        s.add(live("BA 4", now - hours(15)))
        runCurrent()
        now += min(2)
        s.refresh(); runCurrent()
        assertEquals("nearest first", listOf("BA 3", "BA 2"), source.refreshed)
        now += hours(1)
        s.refreshIfDue(); runCurrent()
        assertEquals("two days ahead, an hour is too soon", 0, source.refreshed.drop(2).count { it == "BA 2" })
        s.refreshOne("BA 1")
        assertEquals("BA 1", source.refreshed.last())
    }

    @Test fun `a finished flight is left alone`() = runTest {
        val s = store()
        s.add(live(departs = now - hours(8)) { reported(FlightPhase.Arrived).arrival { copy(actual = scheduled) } })
        runCurrent()
        now += hours(2)
        s.refreshIfDue(); runCurrent()
        assertTrue(source.refreshed.isEmpty())
    }

    @Test fun `running into the limit stops the round and keeps everything on screen`() = runTest {
        val s = store()
        s.add(live("BA 1", T0) { departure { copy(gate = "B12") } })
        s.add(live("BA 2", T0 + hours(1)))
        runCurrent()
        now += min(11)
        source.problem = FlightProblem.Kind.OverLimit
        val before = s.state.value.lastRefresh
        s.refresh(); runCurrent()
        assertEquals(listOf("BA 1"), source.refreshed)
        assertEquals(FlightProblem.Kind.OverLimit, s.problem)
        assertEquals("B12", s.flights.first().departure.gate)
        assertEquals(before, s.state.value.lastRefresh)
        assertFalse(s.state.value.refreshing)
        s.refreshIfDue(); runCurrent()
        assertEquals("nothing more by itself for ten minutes", listOf("BA 1"), source.refreshed)
        now += min(10)
        s.refreshIfDue(); runCurrent()
        assertEquals("then one try", listOf("BA 1", "BA 1"), source.refreshed)
        source.problem = null
        s.refresh(); runCurrent()
        assertNull("a success clears it", s.state.value.problem)
    }

    @Test fun `offline keeps the flights and says so`() = runTest {
        val s = store()
        s.add(live())
        runCurrent()
        now += min(11)
        online = false
        s.refresh(); runCurrent()
        assertEquals(FlightProblem.Kind.Offline, s.problem)
        assertFalse(s.state.value.online)
        assertEquals(1, s.flights.size)
        assertTrue(source.refreshed.isEmpty())
        online = true
        s.refreshIfDue(); runCurrent()
        assertTrue(s.state.value.online && s.state.value.problem == null)
        assertEquals(1, source.refreshed.size)
    }

    @Test fun `a typed flight becomes live when the source knows it, and stays when it doesn't`() = runTest {
        val s = store()
        val typed = manual.copy(number = "BA 117", from = LHR, departure = LocalDateTime.of(2026, 6, 1, 11, 0), arrival = LocalDateTime.of(2026, 6, 1, 14, 0))
        assertNull(s.addManual(typed))
        assertNull(s.addManual(typed.copy(number = "BA 999")))
        live { departure { copy(gate = "A10") } }
        runCurrent()
        val (known, unknown) = s.flights.partition { it.number == "BA 117" }
        assertEquals(FlightSource.Live to "A10", known.single().source to known.single().departure.gate)
        assertEquals(FlightSource.Manual, unknown.single().source)
        assertNull(s.state.value.problem)
        now += min(2)
        s.refreshOne(unknown.single().id)
        assertEquals("asked about this one", FlightProblem.Kind.NotFound, s.problem)
    }

    @Test fun `what you write or remove during a check wins`() = runTest {
        val s = store()
        s.add(live())
        s.add(live("BA 2", T0 + hours(1)))
        runCurrent()
        now += min(11)
        live { departure { copy(gate = "C3") } }
        source.gate = CompletableDeferred()
        s.refresh(); runCurrent()
        assertTrue(s.state.value.refreshing)
        s.setDetails("BA 117", "9C", null, "aisle")
        s.remove("BA 2")
        source.gate!!.complete(Unit)
        runCurrent()
        val f = s.flights.single()
        assertEquals(listOf("C3", "9C", "aisle"), listOf(f.departure.gate, f.seat, f.notes))
        assertFalse(s.state.value.refreshing)
    }

    @Test fun `a source that breaks is a problem, not a crash`() = runTest {
        val s = store()
        s.add(live())
        runCurrent()
        source.gate = CompletableDeferred<Unit>().apply { completeExceptionally(IllegalStateException("bug")) }
        now += min(11)
        s.refresh(); runCurrent()
        assertEquals(FlightProblem.Kind.Server, s.problem)
        assertEquals(1, s.flights.size)
    }

    // Where the plane is

    @Test fun `a flight just added learns where its plane is without another lookup`() = runTest {
        val s = store()
        source.brings = flight().withInbound(late = 100).inbound
        s.add(live { copy(aircraft = Aircraft(registration = "G-STBA")) })
        runCurrent()
        assertEquals(1 to 0, source.inboundAsked to source.refreshed.size)
        val f = s.flights.single()
        assertEquals("BOS", f.inbound?.leg?.from?.code)
        assertEquals("lands 20 min before, needs 35", 15, f.forecast?.expectedMinutes)
        now += min(2)
        s.refresh(); runCurrent()
        assertEquals("not again so soon", 1, source.inboundAsked)
        assertNotNull("and what is known stays", s.flights.single().inbound)
    }

    @Test fun `a live position is asked for only while flying`() = runTest {
        var asked = 0
        positions = object : PositionSource {
            override suspend fun position(flight: Flight): LivePosition {
                asked++
                return LivePosition(52.0, -8.0, reportedAt = now, source = "test")
            }
        }
        val s = store()
        s.add(live { copy(aircraft = Aircraft(icao24 = "4007f0")) })
        runCurrent()
        assertEquals(0, asked)
        now = T0 + hours(1)
        s.refreshIfDue(); runCurrent()
        assertEquals(1, asked)
        assertTrue(FlightClock.position(s.flights.single(), now).isLive)
        now = T0 + hours(10)
        s.refresh(); runCurrent()
        assertEquals(1, asked)
    }

    // Alerts

    @Test fun `news is told once, on screen or by the background worker`() = runTest {
        val s = store()
        s.add(live { departure { copy(gate = "B12") } })
        runCurrent()
        now += min(11)
        live { departure { copy(gate = "C3") } }
        val returned = s.refreshInBackground()
        assertEquals(listOf("BA 117 gate now C3"), returned.map { it.title })
        assertTrue("the worker shows them", alerts.isEmpty())
        assertEquals(EventKind.GateChange, s.flights.single().events.last().kind)
        assertTrue("saved before it ends", "C3" in files.read("flights.json")!! && "C3" in files.read("alerts.json")!!)
        now += min(11)
        live { departure { copy(gate = "D4") } }
        s.refresh(); runCurrent()
        assertEquals(listOf("BA 117 gate now D4"), alerts.map { it.title })
        s.remove("BA 117"); runCurrent()
        assertFalse("nothing kept about it", "BA 117" in files.read("alerts.json")!!)
    }

    @Test fun `early warnings need Premium, announced delays don't`() = runTest {
        unlocked = false
        val s = store()
        s.add(live { copy(aircraft = Aircraft(registration = "G-STBA")) })
        runCurrent()
        now += min(11)
        source.brings = flight().withInbound(late = 45).inbound
        s.refresh(); runCurrent()
        assertTrue(alerts.isEmpty())
        assertTrue("but it is in the flight's log", s.flights.single().events.any { it.kind == EventKind.InboundLate })
        now += min(11)
        live { departure { copy(revised = T0 + min(40)) } }
        s.refresh(); runCurrent()
        assertEquals(listOf(AlertChannel.Time), alerts.map { it.channel })
    }

    // Sample trips

    @Test fun `sample trips come and go without touching yours or the disk`() = runTest {
        val s = store(key = null)
        s.addManual(manual)
        s.updateSettings { it.copy(sampleTrips = true) }
        runCurrent()
        assertEquals(1 to 15, s.flights.count { !it.isSample } to s.flights.count { it.isSample })
        assertTrue(s.state.value.source.isSample)
        assertFalse("Vela" in files.read("flights.json")!!)

        val trip = s.flights.first { it.number == "HY 431" }
        s.setDetails(trip.id, "1A", null, null)
        s.remove("sample-VL 3")
        runCurrent()
        assertEquals("1A", s.flights.first { it.id == trip.id }.seat)
        assertEquals(14, store(key = null).flights.count { it.isSample })
        s.restore(trip.copy(id = "sample-VL 3"))
        assertEquals(15, s.flights.count { it.isSample })

        now += hours(9)
        s.refresh(); runCurrent()
        val later = s.flights.first { it.id == trip.id }
        assertTrue("made again around the clock", later.departure.best > now)
        assertEquals("1A", later.seat)
        assertTrue(alerts.isEmpty())

        s.updateSettings { it.copy(sampleTrips = false) }
        assertEquals(listOf("AI 101"), s.flights.map { it.number })
    }

    @Test fun `made-up numbers are never looked up for real`() = runTest {
        val s = store()
        s.updateSettings { it.copy(sampleTrips = true) }
        now += min(11)
        s.refresh(); runCurrent()
        s.refreshOne("sample-VL 12")
        assertTrue(source.refreshed.isEmpty())
        assertEquals(0, source.inboundAsked)
        assertEquals("AeroDataBox", s.state.value.source.name)
    }

    @Test fun `airports can be searched`() = runTest {
        val s = store()
        assertEquals("LHR", s.airport("egll")?.iata)
        assertEquals("BLR", s.searchAirports("bengaluru", 3).first().iata)
    }
}
