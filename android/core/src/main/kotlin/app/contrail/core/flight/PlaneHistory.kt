package app.contrail.core.flight

import app.contrail.core.i18n.tr
import app.contrail.core.model.Flight
import app.contrail.core.model.Inbound
import app.contrail.core.model.PlaneLeg
import java.time.Duration

/** The day so far of the plane that will fly yours: its flights, and whether it is losing or making up time. */
object PlaneHistory {
    enum class Trend {
        /** Every flight within 15 minutes of schedule. */
        OnTime,
        /** Later with each flight, by 10 minutes or more overall. */
        Slipping,
        /** Started late and has made up 10 minutes or more. */
        CatchingUp,
        /** Late on every flight by about the same. */
        SteadyLate,
        /** Too few flights, or no clear pattern. */
        Mixed,
    }

    /** All its flights we know of, oldest first, ending with the one that brings it to you. */
    fun legs(inbound: Inbound): List<PlaneLeg> = inbound.earlier + inbound.leg

    fun trend(legs: List<PlaneLeg>): Trend {
        val delays = legs.map { maxOf(0, it.arrivalDelayMinutes) }
        if (delays.size < 2) return Trend.Mixed
        val change = delays.last() - delays.first()
        val steps = delays.zipWithNext()
        return when {
            delays.all { it < 15 } -> Trend.OnTime
            steps.all { (a, b) -> b >= a } && delays.last() >= 15 && change >= 10 -> Trend.Slipping
            steps.all { (a, b) -> b <= a } && delays.first() >= 15 && change <= -10 -> Trend.CatchingUp
            delays.all { it >= 15 } -> Trend.SteadyLate
            else -> Trend.Mixed
        }
    }

    /** One sentence about the pattern, or null when there is nothing useful to say. */
    fun sentence(inbound: Inbound): String? {
        val legs = legs(inbound)
        return when (trend(legs)) {
            Trend.OnTime -> tr("Your plane has been on time on its %@ flights so far.", legs.size)
            Trend.Slipping -> tr("Your plane is getting later with each flight. Delays like this often carry on to yours.")
            Trend.CatchingUp -> tr("Your plane is making up time on each flight.")
            Trend.SteadyLate -> tr("Your plane has been running late all day.")
            Trend.Mixed -> null
        }
    }

    internal fun leg(f: Flight) = PlaneLeg(
        number = f.number, from = f.departure.airport, to = f.arrival.airport,
        departureScheduled = f.departure.scheduled, departure = f.departure.best,
        arrivalScheduled = f.arrival.scheduled, arrival = f.arrival.best, phase = f.phase,
    )

    /** The last [limit] flights the plane made in the day before [inbound], oldest first, each listed once. */
    internal fun earlierLegs(flights: List<Flight>, inbound: Flight, limit: Int = 4): List<PlaneLeg> = flights
        .filter {
            val gap = Duration.between(it.departure.scheduled, inbound.departure.scheduled)
            gap >= Duration.ofMinutes(30) && gap <= Duration.ofHours(24)
        }
        .sortedBy { it.departure.scheduled }
        .distinctBy { it.departure.airport.code to it.departure.scheduled }
        .takeLast(limit)
        .map(::leg)
}
