package app.contrail.core.data

import app.contrail.core.flight.DelayPredictor
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.FlightNumber
import app.contrail.core.flight.Fmt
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
import app.contrail.core.model.PlaneLeg
import app.contrail.core.store.Clock
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.LocalTime

/** Made-up flights on invented airlines that follow the real clock, so every screen can be tried. All of them say so. */
class SampleFlightSource(
    private val airports: Lazy<AirportDatabase> = AirportDatabase.shared,
    private val clock: Clock = Clock.system,
) : FlightDataSource {
    override val name: String get() = tr("Sample data")
    override val isSample = true

    override suspend fun flights(number: String, day: LocalDate): List<Flight> {
        val code = FlightNumber.parse(number)?.let { it.airline + it.number } ?: throw FlightDataException(Problems.badNumber())
        val seed = hash(code)
        // The delay changes from day to day.
        val daySeed = hash(code + day)
        val delay = if (daySeed % 3u == 0uL) 15 + (daySeed % 50u).toInt() else (daySeed % 9u).toInt()
        // A sample trip keeps its route and clock time on other days.
        val trip = sampleTrips(clock.now()).firstOrNull { FlightNumber.compact(it.number) == code }
        if (trip != null) {
            val from = trip.departure.airport
            val departs = day.atTime(trip.departure.scheduled.atZone(from.zone).toLocalTime()).atZone(from.zone).toInstant()
            return listOf(make(trip.number, trip.airlineName, from, trip.arrival.airport, departs, delay, seed))
        }
        val (from, to) = routes[(seed % routes.size.toUInt()).toInt()]
        val at = LocalTime.of(6 + (seed % 16u).toInt(), clockMinutes[(seed % 5u).toInt()])
        val origin = airport(from)
        return listOf(make(code, "Demo Air", origin, airport(to), day.atTime(at).atZone(origin.zone).toInstant(), delay, seed))
    }

    override suspend fun refresh(flight: Flight): Flight = settle(flight, clock.now())

    override suspend fun inbound(flight: Flight): Inbound? = inbound(flight, clock.now())

    /** The trips that show on screen while sample trips are on, placed around [now]. Ids stay the same each time. */
    fun sampleTrips(now: Instant): List<Flight> {
        val base = Instant.ofEpochSecond((now.epochSecond + 150) / 300 * 300)
        fun trip(number: String, airline: String, from: String, to: String, departs: Instant, delay: Int = 0, seat: String? = null) =
            make(number, airline, airport(from), airport(to), departs, delay, hash(number), now).copy(id = "sample-$number", seat = seat, cabin = "Economy")

        val inTheAir = trip("VL 12", "Vela Airlines", "LHR", "JFK", base - minutes(190), delay = 18, seat = "31K")
        val boardingSoon = trip("HY 431", "Halcyon", "SFO", "ORD", base + minutes(55), delay = 25, seat = "14A").let {
            it.copy(arrival = it.arrival.copy(terminal = "1", gate = "C18"))
        }
        val connection = trip("HY 88", "Halcyon", "ORD", "FRA", boardingSoon.arrival.scheduled + minutes(95), seat = "22C").let {
            it.copy(departure = it.departure.copy(terminal = "5", gate = "M11"))
        }
        val cancelled = trip("CB 515", "Cobalt Air", "BLR", "DEL", base + minutes(300), seat = "12C").let {
            it.copy(
                phase = FlightPhase.Cancelled, phaseIsReported = true, departure = it.departure.copy(revised = null), arrival = it.arrival.copy(revised = null),
                events = listOf(FlightEvent(base - minutes(20), EventKind.Cancelled, tr("%@ is cancelled", it.number), tr("Cancelled"), id = "sample-event-${it.id}")),
            )
        }
        val veryLate = trip("HY 702", "Halcyon", "AMS", "BCN", base + minutes(120), delay = 205, seat = "8F")
        val landed = trip("CB 907", "Cobalt Air", "SIN", "SYD", base - minutes(600), seat = "41D")
        val tomorrow = trip("VL 3", "Vela Airlines", "JFK", "HND", base + minutes(26 * 60), seat = "54A")
        val past = listOf(
            listOf("CT 211", "BLR", "DXB") to 18.0, listOf("CT 4", "DXB", "LHR") to 17.7, listOf("CT 77", "DEL", "BOM") to 40.0,
            listOf("CT 610", "BOM", "SIN") to 75.0, listOf("CT 19", "LHR", "SFO") to 120.0, listOf("CT 905", "SFO", "HNL") to 200.0,
            listOf("CT 300", "CDG", "FCO") to 260.0, listOf("CT 52", "HKG", "NRT") to 330.0,
        ).map { (f, daysAgo) -> trip(f[0], "Contrail Demo", f[1], f[2], base - minutes((daysAgo * 24 * 60).toLong())) }

        return (listOf(withDelayEvent(inTheAir, minutes(120)), boardingSoon, connection, cancelled, withDelayEvent(veryLate, minutes(150)), landed, tomorrow) + past)
            .map { withPlane(it, now) }
            .sortedBy { it.departure.scheduled }
    }

    /** Lets the clock move a sample flight on: times that have passed become actual ones. */
    fun settle(f: Flight, now: Instant): Flight {
        if (f.phase == FlightPhase.Cancelled) return f.copy(lastUpdated = now)
        fun past(e: Endpoint, runway: Instant) = if (now > e.best && e.actual == null) e.copy(actual = e.best, runway = runway) else e
        return f.copy(
            departure = past(f.departure, f.departure.best + minutes(14)),
            arrival = past(f.arrival, f.arrival.best - minutes(7)),
            lastUpdated = now,
        )
    }

    // Making one

    private fun make(number: String, airline: String, from: Airport, to: Airport, departs: Instant, delay: Int, seed: ULong, now: Instant = clock.now()): Flight {
        fun pick(shift: Int, count: Int) = ((seed shr shift) % count.toUInt()).toInt()
        val km = GeoMath.distanceKm(from.coord, to.coord)
        val arrives = departs + minutes(GeoMath.typicalBlockMinutes(km).toLong())
        val wide = km > 4500
        val display = FlightNumber.display(number)
        val flight = Flight(
            id = "sample-$display-${departs.atZone(from.zone).toLocalDate()}",
            number = display,
            airlineName = airline,
            airlineIata = FlightNumber.parse(number)?.airline.orEmpty(),
            departure = Endpoint(
                from, departs, revised = if (delay > 0) departs + minutes(delay.toLong()) else null,
                terminal = "${1 + pick(0, 3)}", gate = "${"ABCDEFG"[pick(0, 7)]}${2 + pick(0, 40)}",
            ),
            arrival = Endpoint(
                to, arrives, revised = arrives + minutes(maxOf(0, delay - 8).toLong()),
                terminal = "${1 + pick(3, 4)}", gate = "${"BCDMZ"[pick(5, 5)]}${3 + pick(7, 50)}", baggageBelt = "${1 + pick(9, 14)}",
            ),
            aircraft = Aircraft(
                registration = "N${100 + pick(0, 899)}${listOf("CT", "DM", "QX")[pick(0, 3)]}",
                model = (if (wide) listOf("Boeing 787-9", "Airbus A350-900", "Boeing 777-300ER") else listOf("Airbus A321neo", "Boeing 737 MAX 8", "Airbus A320neo"))[pick(0, 3)],
                ageYears = 1 + pick(0, 18) + 0.4,
                seats = if (wide) 296 else 190,
                operatorName = airline,
            ),
            source = FlightSource.Sample,
            sourceName = name,
        )
        return settle(flight, now)
    }

    private fun withDelayEvent(f: Flight, before: Duration): Flight {
        val late = f.departure.delayMinutes
        val message = tr("Departure moved %@ min later, now %@", late, Fmt.time(f.departure.best, f.departure.airport.zone))
        return f.copy(events = listOf(FlightEvent(f.departure.scheduled - before, EventKind.Delay, message, tr("Delayed %@ min", late), id = "sample-event-${f.id}")))
    }

    /** Where the plane is and what that means, for the flights that leave within a day. */
    private fun withPlane(f: Flight, now: Instant): Flight {
        if (f.phase == FlightPhase.Cancelled || FlightClock.phase(f, now).hasDeparted || f.departure.best > now + minutes(25 * 60)) return f
        val coming = f.copy(inbound = inbound(f, now))
        return coming.copy(forecast = DelayPredictor.forecast(coming, now))
    }

    private fun inbound(f: Flight, now: Instant): Inbound? {
        val seed = hash(f.number + "in")
        val here = f.departure.airport
        val turn = minutes(if (f.aircraft?.isWidebody == true) 110 else 70)
        val late = minutes(if (f.departure.delayMinutes > 0) f.departure.delayMinutes + 25L else (seed % 20u).toLong())
        val used = mutableSetOf(here.code)

        // Backwards from your departure: the flight that brings the plane, and two before it, each a little less late.
        val legs = mutableListOf<PlaneLeg>()
        var to = here
        var nextDeparture = f.departure.scheduled
        for (step in 0..2) {
            val first = ((seed shr (step * 4)) % planeStops.size.toUInt()).toInt()
            val from = airport(planeStops.indices.map { planeStops[(first + it) % planeStops.size] }.firstOrNull(used::add) ?: return null)
            val arrives = nextDeparture - turn
            val departs = arrives - minutes(GeoMath.typicalBlockMinutes(GeoMath.distanceKm(from.coord, to.coord)).toLong())
            val behind = maxOf(Duration.ZERO, late - minutes(step * 12L))
            val phase = if (arrives + behind <= now) FlightPhase.Arrived else if (departs + behind <= now) FlightPhase.EnRoute else FlightPhase.Scheduled
            legs += PlaneLeg("${f.airlineIata} ${1000 + ((seed shr (step + 3)) % 8000u).toInt()}", from, to, departs, departs + behind, arrives, arrives + behind, phase)
            to = from
            nextDeparture = departs
        }
        return Inbound(legs.first(), legs.drop(1).asReversed().toList())
    }

    private fun airport(code: String): Airport = airports.value.airport(code) ?: airports.value.resolve(code, null)

    private companion object {
        fun minutes(count: Long): Duration = Duration.ofMinutes(count)

        /** FNV-1a, so a number always gives the same made-up flight. */
        fun hash(text: String): ULong = text.encodeToByteArray().fold(1469598103934665603uL) { h, b -> (h xor b.toUByte().toULong()) * 1099511628211uL }

        val clockMinutes = listOf(0, 10, 25, 40, 55)
        val planeStops = listOf("SEA", "DEN", "BOS", "CDG", "AMS", "BKK", "MUC", "DOH", "HYD", "MAA")
        val routes = listOf(
            "SFO" to "ORD", "JFK" to "LHR", "LHR" to "JFK", "DXB" to "BOM", "SIN" to "SYD", "BLR" to "DEL", "DEL" to "DXB", "CDG" to "FRA",
            "LAX" to "HND", "SEA" to "SFO", "ORD" to "FRA", "BOS" to "MIA", "AMS" to "BCN", "ICN" to "SIN", "YYZ" to "YVR", "DOH" to "LHR",
            "HKG" to "NRT", "MAD" to "MEX", "ATL" to "DFW", "BOM" to "BLR",
        )
    }
}
