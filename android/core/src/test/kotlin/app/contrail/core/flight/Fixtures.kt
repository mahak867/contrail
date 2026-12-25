package app.contrail.core.flight

import app.contrail.core.model.Aircraft
import app.contrail.core.model.Airport
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightSource
import app.contrail.core.model.Inbound
import app.contrail.core.model.PlaneLeg
import app.contrail.core.model.FlightPhase
import java.time.Duration
import java.time.Instant

fun airport(code: String, lat: Double, lon: Double, tz: String, city: String = code, country: String = "") =
    Airport(iata = code, name = code, city = city, country = country, lat = lat, lon = lon, tz = tz)

val LHR = airport("LHR", 51.4700, -0.4543, "Europe/London", "London", "United Kingdom")
val JFK = airport("JFK", 40.6398, -73.7789, "America/New_York", "New York", "United States")
val BOS = airport("BOS", 42.36, -71.01, "America/New_York", "Boston", "United States")
val DEL = airport("DEL", 28.5665, 77.1031, "Asia/Kolkata", "Delhi", "India")

fun at(text: String): Instant = Instant.parse(text)
fun min(count: Int): Duration = Duration.ofMinutes(count.toLong())
fun hours(count: Int): Duration = Duration.ofHours(count.toLong())

val T0: Instant = at("2026-06-01T10:00:00Z")

fun flight(
    number: String = "BA 117", from: Airport = LHR, to: Airport = JFK, departs: Instant = T0, block: Duration = hours(8),
    source: FlightSource = FlightSource.Live, delay: Int = 0, gate: String? = null, id: String = "f1",
) = Flight(
    id = id, number = number, airlineName = "Test Air", airlineIata = "BA", source = source,
    departure = Endpoint(from, departs, revised = if (delay == 0) null else departs + min(delay), gate = gate),
    arrival = Endpoint(to, departs + block),
)

fun Flight.departure(change: Endpoint.() -> Endpoint) = copy(departure = departure.change())
fun Flight.arrival(change: Endpoint.() -> Endpoint) = copy(arrival = arrival.change())
fun Flight.reported(phase: FlightPhase) = copy(phase = phase, phaseIsReported = true)

/** A plane from Boston that lands [before] the flight leaves, [late] minutes behind its own schedule. */
fun Flight.withInbound(late: Int, before: Duration = min(120)): Flight {
    val scheduled = departure.scheduled - before
    val leg = PlaneLeg("BA 212", BOS, departure.airport, scheduled - hours(7), scheduled - hours(7) + min(late), scheduled, scheduled + min(late), FlightPhase.EnRoute)
    return copy(inbound = Inbound(leg), aircraft = aircraft ?: Aircraft(registration = "G-TEST"))
}
