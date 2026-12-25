package app.contrail.ui.flights

import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import java.time.Duration
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId

/** The time between two flights at the airport where one ends and the other starts. */
data class Connection(val place: String, val minutes: Long, val tight: Boolean) {
    val text: String
        get() = when {
            minutes < 0 -> tr("This now lands after your next flight leaves %@", place)
            tight -> tr("Tight: %@ to change planes in %@", Fmt.duration(Duration.ofMinutes(minutes)), place)
            else -> tr("%@ to change planes in %@", Fmt.duration(Duration.ofMinutes(minutes)), place)
        }
}

/** Your flights in the order you need them: the one that matters now, then by day, then what is over. */
data class HomeList(
    val featured: Flight?,
    val days: List<Day>,
    /** Newest first. */
    val past: List<Flight>,
    /** By the id of the flight that lands first. */
    val connections: Map<String, Connection>,
) {
    data class Day(val key: String, val title: String, val flights: List<Flight>)

    val upcoming: List<Flight> get() = (listOfNotNull(featured) + days.flatMap { it.flights }).sortedBy { it.departure.best }

    companion object {
        fun of(flights: List<Flight>, now: Instant, phone: ZoneId = ZoneId.systemDefault()): HomeList {
            val (past, ahead) = flights.partition { isOver(it, now) }
            val featured = featured(flights, now)
            val today = now.atZone(phone).toLocalDate()
            fun title(day: LocalDate, f: Flight) = when (day) {
                today -> tr("Today")
                today.plusDays(1) -> tr("Tomorrow")
                else -> Fmt.day(f.departure.best, f.departure.airport.zone)
            }
            val days = ahead.filter { it.id != featured?.id }
                .groupBy { maxOf(it.departure.best.atZone(it.departure.airport.zone).toLocalDate(), today) }
                .toSortedMap().map { (day, on) -> Day(day.toString(), title(day, on.first()), on.sortedBy { it.departure.best }) }
            return HomeList(featured, days, past.filter { it.id != featured?.id }.sortedByDescending { it.departure.best }, connections(ahead))
        }

        private fun isOver(f: Flight, now: Instant): Boolean =
            f.arrival.best <= now || f.phase == FlightPhase.Diverted || f.phase == FlightPhase.Cancelled && f.departure.scheduled <= now

        /** In the air first, then the next to leave, then one that landed in the last six hours. */
        fun featured(flights: List<Flight>, now: Instant): Flight? {
            flights.firstOrNull { val p = FlightClock.phase(it, now); p.hasDeparted && !p.isFinished }?.let { return it }
            flights.filter { it.arrival.best > now && it.phase != FlightPhase.Cancelled && it.phase != FlightPhase.Diverted }
                .minByOrNull { it.departure.best }?.let { return it }
            return flights.filter { it.phase != FlightPhase.Cancelled && it.arrival.best <= now && Duration.between(it.arrival.best, now) < Duration.ofHours(6) }
                .maxByOrNull { it.arrival.best }
        }

        private fun connections(ahead: List<Flight>): Map<String, Connection> = ahead
            .filter { it.phase != FlightPhase.Cancelled && it.phase != FlightPhase.Diverted }
            .sortedBy { it.departure.scheduled }.zipWithNext()
            .mapNotNull { (a, b) ->
                val planned = Duration.between(a.arrival.scheduled, b.departure.scheduled)
                if (a.arrival.airport.code != b.departure.airport.code || planned.isNegative || planned > Duration.ofHours(12)) return@mapNotNull null
                val left = Duration.between(a.arrival.best, b.departure.best).toMinutes()
                // Passports and a second security check take longer than a walk between gates.
                val abroad = setOf(a.departure.airport.country, a.arrival.airport.country, b.arrival.airport.country).size > 1
                a.id to Connection(a.arrival.airport.place, left, left < if (abroad) 90 else 60)
            }.toMap()
    }
}
