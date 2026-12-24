package app.contrail.core.data

import app.contrail.core.flight.FlightNumber
import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.PlaneHistory
import app.contrail.core.geo.GeoMath
import app.contrail.core.i18n.tr
import app.contrail.core.model.Aircraft
import app.contrail.core.model.Airport
import app.contrail.core.model.Endpoint
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightEvent
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.core.model.Inbound
import app.contrail.core.model.LivePosition
import app.contrail.core.net.answer
import app.contrail.core.net.num
import app.contrail.core.net.obj
import app.contrail.core.net.parseTimestamp
import app.contrail.core.net.str
import app.contrail.core.store.Clock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.io.InterruptedIOException
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import kotlin.math.abs

/**
 * AeroDataBox through RapidAPI, with the reader's own key. The key goes to that one host in a header and nowhere else:
 * not into a message, a log or an address.
 */
class AeroDataBoxSource(
    private val key: String,
    private val airports: Lazy<AirportDatabase> = AirportDatabase.shared,
    client: OkHttpClient = OkHttpClient(),
    private val baseUrl: HttpUrl = "https://aerodatabox.p.rapidapi.com/".toHttpUrl(),
    private val clock: Clock = Clock.system,
) : FlightDataSource {
    override val name = "AeroDataBox"
    override val isSample = false

    // A redirect would carry the key to another host.
    private val client = client.newBuilder().followRedirects(false).callTimeout(Duration.ofSeconds(25)).build()

    // Requests

    private class Kept(val until: Instant, val json: JsonElement)

    /** Answers asked for again within moments (a lookup, then adding that flight) don't spend another request. */
    private val kept = object : LinkedHashMap<HttpUrl, Kept>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<HttpUrl, Kept>) = size > 24
    }

    private suspend fun get(path: List<String>, query: Map<String, String> = emptyMap(), keep: Duration): JsonElement {
        // OkHttp quotes a header it refuses in its error, which would put the key in a log.
        if (key.isBlank() || key.any { it !in '!'..'~' }) fail(Problems.badKey())
        val url = baseUrl.newBuilder().apply {
            path.forEach(::addPathSegment)
            query.forEach(::addQueryParameter)
        }.build()
        synchronized(kept) { kept[url] }?.takeIf { it.until > clock.now() }?.let { return it.json }

        val request = Request.Builder().url(url).header("X-RapidAPI-Key", key).header("X-RapidAPI-Host", "aerodatabox.p.rapidapi.com")
            .header("User-Agent", "Contrail-Android/1.0").build()
        val answer = try {
            client.newCall(request).answer()
        } catch (e: IOException) {
            fail(if (e is InterruptedIOException) Problems.timedOut() else Problems.unreachable())
        }
        when (answer.code) {
            in 200..299 -> Unit
            401, 403 -> fail(Problems.badKey())
            // 400 is a number or a date it has nothing for, such as a day two years ahead.
            400, 404 -> fail(Problems.notFound())
            429 -> fail(Problems.overLimit())
            else -> fail(Problems.server())
        }
        // An empty answer is how this service says "none".
        if (answer.body.isBlank()) fail(Problems.notFound())
        val json = runCatching { Json.parseToJsonElement(answer.body) }.getOrNull()?.takeUnless { it is JsonPrimitive } ?: fail(Problems.unreadable())
        synchronized(kept) { kept[url] = Kept(clock.now() + keep, json) }
        return json
    }

    private fun fail(problem: FlightProblem): Nothing = throw FlightDataException(problem)

    override suspend fun check() {
        get(listOf("airports", "iata", "LHR"), keep = Duration.ZERO)
    }

    // Flights

    /** A listing under a number that may only be sold by that airline and flown by another. */
    private class Listing(val flight: Flight, val isCodeshare: Boolean?)

    override suspend fun flights(number: String, day: LocalDate): List<Flight> = listings(number, day).map { it.flight }

    private suspend fun listings(number: String, day: LocalDate): List<Listing> {
        val code = FlightNumber.parse(number)?.let { it.airline + it.number } ?: fail(Problems.badNumber())
        val json = get(
            listOf("flights", "number", code, day.toString()),
            mapOf("withAircraftImage" to "false", "withLocation" to "true", "dateLocalRole" to "Departure"), keep = Duration.ofSeconds(45),
        )
        // The same leg can be listed twice; the operating airline's own listing knows best.
        val legs = items(json).mapNotNull(::parse).sortedWith(compareBy({ it.isCodeshare == true }, { it.flight.departure.scheduled }))
            .fold(emptyList<Listing>()) { legs, next -> if (legs.any { isSameLeg(it.flight, next.flight) }) legs else legs + next }
            .sortedBy { it.flight.departure.scheduled }
        if (legs.isEmpty()) fail(Problems.notFound())
        return legs
    }

    private fun items(json: JsonElement): List<JsonElement> = json as? JsonArray ?: listOf(json)

    private fun isSameLeg(a: Flight, b: Flight): Boolean =
        a.routeKey == b.routeKey && Duration.between(a.departure.scheduled, b.departure.scheduled).abs() < Duration.ofHours(1)

    /** Follows the operating flight when the reader's number is a codeshare, and keeps the reader's number on it. */
    override suspend fun refresh(flight: Flight): Flight {
        val day = localDay(flight)
        val asked = flight.operatingNumber ?: flight.number
        val listing = try {
            pick(listings(asked, day), flight)
        } catch (e: FlightDataException) {
            if (e.problem.kind != FlightProblem.Kind.NotFound || asked == flight.number) throw e
            pick(listings(flight.number, day), flight)
        }
        val listed = listing.flight
        if (!isSameNumber(listed.number, flight.number)) return listed.copy(number = flight.number, operatingNumber = listed.number)
        if (listing.isCodeshare != true) return listed

        val operating = listed.operatingNumber?.let { number ->
            try {
                pick(listings(number, day), flight).flight
            } catch (e: FlightDataException) {
                if (e.problem.kind == FlightProblem.Kind.OverLimit) throw e
                null
            }
        }
        return when {
            operating != null -> operating.copy(number = flight.number, operatingNumber = operating.number)
            // Only the airline that flies it can cancel it.
            listed.phase == FlightPhase.Cancelled -> listed.copy(
                phaseIsReported = false,
                events = listOf(FlightEvent(clock.now(), EventKind.Note, tr(UNCONFIRMED_CANCELLATION, listed.number))),
            )
            else -> listed
        }
    }

    /** The leg that leaves from the flight's own airport, nearest in time. A number that leaves from elsewhere is another flight. */
    private fun pick(listings: List<Listing>, f: Flight): Listing = listings
        .filter { it.flight.departure.airport.code == f.departure.airport.code }
        .minWithOrNull(
            compareBy(
                { it.flight.arrival.airport.code != f.arrival.airport.code && it.flight.arrival.airport.code != f.divertedTo?.code },
                { abs(Duration.between(f.departure.scheduled, it.flight.departure.scheduled).seconds) },
            ),
        ) ?: fail(Problems.notFound())

    override suspend fun inbound(flight: Flight): Inbound? {
        val registration = flight.aircraft?.registration?.filter { it.isLetterOrDigit() || it == '-' }?.ifEmpty { null } ?: return null
        val legs = mutableListOf<Flight>()
        // The plane usually arrives the same day; an early departure's plane came in the evening before.
        for (day in listOf(localDay(flight), localDay(flight).minusDays(1))) {
            try {
                val query = mapOf("withAircraftImage" to "false", "withLocation" to "false")
                legs += items(get(listOf("flights", "reg", registration, day.toString()), query, keep = Duration.ofMinutes(5))).mapNotNull(::parse).map { it.flight }
            } catch (e: FlightDataException) {
                if (e.problem.kind != FlightProblem.Kind.NotFound) throw e
            }
            if (legs.any { brings(it, flight) }) break
        }
        val last = legs.filter { brings(it, flight) }.maxByOrNull { it.arrival.scheduled } ?: return null
        return Inbound(PlaneHistory.leg(last), PlaneHistory.earlierLegs(legs, last))
    }

    private fun brings(leg: Flight, f: Flight): Boolean {
        val wait = Duration.between(leg.arrival.scheduled, f.departure.scheduled)
        return leg.arrival.airport.code == f.departure.airport.code && leg.phase != FlightPhase.Cancelled &&
            wait > Duration.ZERO && wait < Duration.ofHours(20) && !isSameNumber(leg.number, f.number)
    }

    private fun localDay(f: Flight): LocalDate = f.departure.scheduled.atZone(f.departure.airport.zone).toLocalDate()
    private fun isSameNumber(a: String, b: String) = FlightNumber.compact(a) == FlightNumber.compact(b)

    // Reading an answer

    private fun parse(j: JsonElement): Listing? {
        val d = j.obj("departure") ?: return null
        val a = j.obj("arrival") ?: return null
        val number = FlightNumber.display(j.str("number") ?: return null)
        val from = airport(d.obj("airport"))
        val to = airport(a.obj("airport"))
        val departs = time(d, "scheduledTime") ?: time(d, "revisedTime") ?: return null
        val km = j.obj("greatCircleDistance").num("km") ?: GeoMath.distanceKm(from.coord, to.coord)
        val arrives = time(a, "scheduledTime") ?: (departs + Duration.ofMinutes(GeoMath.typicalBlockMinutes(km).toLong()))
        val phase = phase(j.str("status"))
        val operator = operatingNumber(j)?.takeUnless { isSameNumber(it, number) }
        val flight = Flight(
            number = number,
            airlineName = j.obj("airline").str("name").orEmpty(),
            airlineIata = j.obj("airline").str("iata") ?: FlightNumber.parse(number)?.airline.orEmpty(),
            departure = endpoint(d, from, departs, isPast = phase?.hasDeparted == true),
            arrival = endpoint(a, to, arrives, isPast = phase == FlightPhase.Arrived),
            phase = phase ?: FlightPhase.Scheduled,
            phaseIsReported = phase != null,
            aircraft = j.obj("aircraft")?.let { Aircraft(registration = it.str("reg"), icao24 = it.str("modeS")?.lowercase(), model = it.str("model")) },
            position = position(j.obj("location")),
            source = FlightSource.Live,
            sourceName = name,
            lastUpdated = clock.now(),
            operatingNumber = operator,
        )
        val codeshare = when (j.str("codeshareStatus")?.lowercase()) {
            "iscodeshared" -> true
            "isoperator" -> false
            else -> null
        }
        return Listing(flight, codeshare)
    }

    private fun endpoint(j: JsonObject, airport: Airport, scheduled: Instant, isPast: Boolean): Endpoint {
        val revised = time(j, "revisedTime") ?: time(j, "predictedTime")
        return Endpoint(
            airport = airport, scheduled = scheduled, revised = revised,
            // A time still ahead is an estimate, whatever the status says.
            actual = revised?.takeIf { isPast && it <= clock.now() + Duration.ofMinutes(2) },
            runway = time(j, "runwayTime"),
            terminal = j.str("terminal"), gate = j.str("gate"), baggageBelt = j.str("baggageBelt"), checkInDesk = j.str("checkInDesk"),
        )
    }

    private fun time(j: JsonObject, field: String): Instant? {
        val nested = j.obj(field)
        return if (nested != null) parseTimestamp(nested.str("utc")) ?: parseTimestamp(nested.str("local"))
        else parseTimestamp(j.str(field + "Utc")) ?: parseTimestamp(j.str(field + "Local"))
    }

    private fun airport(j: JsonObject?): Airport = airports.value.resolve(
        iata = j.str("iata"), icao = j.str("icao"), name = j.str("name"), city = j.str("municipalityName") ?: j.str("shortName"),
        countryCode = j.str("countryCode"), lat = j.obj("location").num("lat"), lon = j.obj("location").num("lon"), tz = j.str("timeZone"),
    )

    /** Null when the service doesn't know, which leaves the phase to the clock. */
    private fun phase(status: String?): FlightPhase? = when (status?.lowercase()) {
        "expected", "delayed" -> FlightPhase.Scheduled
        "checkin" -> FlightPhase.CheckIn
        "boarding" -> FlightPhase.Boarding
        "gateclosed" -> FlightPhase.GateClosed
        "departed" -> FlightPhase.TaxiOut
        "enroute", "approaching" -> FlightPhase.EnRoute
        "arrived" -> FlightPhase.Arrived
        "canceled", "cancelled", "canceleduncertain" -> FlightPhase.Cancelled
        "diverted" -> FlightPhase.Diverted
        else -> null
    }

    /** Without the time it was reported a position can't be told from an old one, so it isn't used. */
    private fun position(j: JsonObject?): LivePosition? {
        return LivePosition(
            lat = j.num("lat") ?: return null, lon = j.num("lon") ?: return null,
            altitudeFt = j.obj("altitude").num("feet"), groundSpeedKt = j.obj("groundSpeed").num("kt"), trackDeg = j.obj("trueTrack").num("deg"),
            reportedAt = parseTimestamp(j.str("reportedAtUtc")) ?: return null, source = name,
        )
    }

    private fun operatingNumber(j: JsonElement): String? = listOf("operatingFlight", "operatedBy", "operator", "codeshareOperator").firstNotNullOfOrNull { field ->
        j.str(field)?.takeIf { FlightNumber.parse(it) != null } ?: j.obj(field)?.let { by ->
            val number = by.str("flightNumber") ?: by.str("number") ?: return@let null
            if (number.any(Char::isLetter)) number else (by.obj("airline").str("iata") ?: by.str("airlineIata") ?: by.str("iata"))?.plus(number)
        }
    }?.let(FlightNumber::display)

    private companion object {
        const val UNCONFIRMED_CANCELLATION =
            "%@ shows cancelled for the airline that sells it, but the operating flight hasn't confirmed. Not treating it as cancelled yet."
    }
}
