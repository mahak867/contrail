package app.contrail.core.flight

import app.contrail.core.geo.GeoMath
import app.contrail.core.geo.distanceKm
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import java.time.Duration
import java.time.Instant

/** Totals over the flights you have finished. */
data class Logbook(
    /** Newest first. */
    val flights: List<Flight>,
    /** True when these are the sample trips, because there are no flights of your own yet. The two are never mixed. */
    val isSample: Boolean,
    val distanceKm: Double,
    /** Takeoff to landing. */
    val airborne: Duration,
    val airports: List<Entry>,
    val countries: List<Entry>,
    val airlines: List<Entry>,
    /** Either direction counts as the same route, "JFK–LHR". */
    val routes: List<Entry>,
    val longest: Flight?,

    // Premium pages
    /** How many of [flights] had their real times reported. Delays are only worked out from these. */
    val timedFlights: Int,
    /** Arrival delays added up; early ones count as zero. */
    val totalDelayMinutes: Int,
    /** Null when no flight had its real times reported. */
    val averageDelayMinutes: Double?,
    /** Share that arrived less than 15 minutes late, 0 to 1. */
    val onTimeShare: Double?,
    val aircraft: List<Entry>,
    /** Flights per calendar month, January first: always twelve. */
    val months: List<Int>,
    /** Flights per year, oldest first. */
    val years: List<YearCount>,
) {
    /** [name] is what is counted, [detail] a line about it (an airport's city, an airline's code). Most flown first. */
    data class Entry(val name: String, val detail: String, val count: Int)
    data class YearCount(val year: Int, val count: Int)

    val count: Int get() = flights.size
    val earthLaps: Double get() = distanceKm / GeoMath.EARTH_CIRCUMFERENCE_KM

    companion object {
        /** The whole book, or one [year] of it, by the local date each flight left. */
        fun of(all: List<Flight>, now: Instant, year: Int? = null): Logbook {
            val (finished, isSample) = finished(all, now)
            val flights = finished.filter { year == null || localYear(it) == year }.sortedByDescending { it.departure.scheduled }
            val timed = flights.filter { it.source != FlightSource.Manual }
            val delays = timed.map { maxOf(0, it.arrival.delayMinutes) }
            val airports = flights.flatMap { listOf(it.departure.airport, it.arrival.airport) }
            return Logbook(
                flights = flights,
                isSample = isSample,
                distanceKm = flights.sumOf { it.distanceKm },
                airborne = flights.fold(Duration.ZERO) { sum, f -> sum + airborne(f) },
                airports = tally(airports.map { it.code to it.city }),
                countries = tally(flights.flatMap { f -> setOf(f.departure.airport.country, f.arrival.airport.country) }.map { it to "" }),
                airlines = tally(flights.map { it.airlineName.ifEmpty { it.airlineIata } to it.airlineIata }),
                routes = tally(flights.map { f ->
                    val ends = listOf(f.departure.airport, f.arrival.airport).sortedBy { it.code }
                    ends.joinToString("–") { it.code } to ends.joinToString("–") { it.place }
                }),
                longest = flights.maxByOrNull { it.distanceKm },
                timedFlights = timed.size,
                totalDelayMinutes = delays.sum(),
                averageDelayMinutes = if (timed.isEmpty()) null else delays.average(),
                onTimeShare = if (timed.isEmpty()) null else delays.count { it < 15 }.toDouble() / timed.size,
                aircraft = tally(flights.map { it.aircraft?.model.orEmpty() to "" }),
                months = flights.groupingBy { it.departure.scheduled.atZone(it.departure.airport.zone).monthValue }.eachCount()
                    .let { byMonth -> (1..12).map { byMonth[it] ?: 0 } },
                years = flights.groupingBy(::localYear).eachCount().map { YearCount(it.key, it.value) }.sortedBy { it.year },
            )
        }

        /** Years with a finished flight, newest first. */
        fun years(all: List<Flight>, now: Instant): List<Int> = finished(all, now).first.map(::localYear).distinct().sortedDescending()

        private fun finished(all: List<Flight>, now: Instant): Pair<List<Flight>, Boolean> {
            val (samples, own) = all.filter { it.phase != FlightPhase.Cancelled && it.arrival.best <= now }.partition { it.isSample }
            return if (own.isEmpty() && samples.isNotEmpty()) samples to true else own to false
        }

        private fun localYear(f: Flight): Int = f.departure.scheduled.atZone(f.departure.airport.zone).year

        private fun airborne(f: Flight): Duration = maxOf(Duration.ZERO, Duration.between(FlightClock.takeoff(f), FlightClock.landing(f)))

        private fun tally(items: List<Pair<String, String>>): List<Entry> = items
            .filter { it.first.isNotBlank() }
            .groupBy({ it.first }, { it.second })
            .map { (name, details) -> Entry(name, details.first(), details.size) }
            .sortedWith(compareByDescending(Entry::count).thenBy(Entry::name))
    }
}
