package app.contrail.core.flight

import app.contrail.core.geo.GeoMath
import app.contrail.core.geo.distanceKm
import app.contrail.core.i18n.tr
import app.contrail.core.model.Coord
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import java.time.Duration
import java.time.Instant
import kotlin.math.max
import kotlin.math.min

/** What a countdown counts to: "Boarding in", and when. */
data class Milestone(val label: String, val at: Instant)

/** Where to draw the plane, and how sure that is. Anything but [isLive] must look like an estimate. */
data class PositionEstimate(
    val coord: Coord,
    /** A real report under five minutes old. */
    val isLive: Boolean,
    /** Carried on from the last report by its speed and direction. */
    val isDeadReckoned: Boolean = false,
    /** Age of the last real report, when there is one. */
    val age: Duration? = null,
    val lastFix: Coord? = null,
) {
    val isEstimated: Boolean get() = !isLive
}

data class Telemetry(val altitudeFt: Double, val speedKt: Double, val isEstimated: Boolean)

/** A flight's timeline, worked out from its times and the clock. */
object FlightClock {
    private val typicalTaxiOut: Duration = Duration.ofMinutes(16)
    private val typicalTaxiIn: Duration = Duration.ofMinutes(8)
    private val freshReport: Duration = Duration.ofMinutes(20)
    private val liveFix: Duration = Duration.ofMinutes(5)
    private val progressFix: Duration = Duration.ofMinutes(15)
    private val maxDeadReckon: Duration = Duration.ofMinutes(90)

    fun takeoff(f: Flight): Instant = f.departure.runway ?: (f.departure.best + typicalTaxiOut)
    fun landing(f: Flight): Instant = f.arrival.runway ?: (f.arrival.best - typicalTaxiIn)
    fun boardingStart(f: Flight): Instant = f.departure.best - Duration.ofMinutes(if (f.aircraft?.isWidebody == true) 50 else 35)
    fun checkInOpens(f: Flight): Instant = f.departure.scheduled - Duration.ofHours(24)
    fun doorsClose(f: Flight): Instant = f.departure.best - Duration.ofMinutes(10)

    /** The reported phase while it is fresh, moved on by the clock when it lags behind; otherwise the clock's. */
    fun phase(f: Flight, now: Instant): FlightPhase {
        if (f.phase == FlightPhase.Cancelled || f.phase == FlightPhase.Diverted) return f.phase
        val derived = derivedPhase(f, now)
        val fresh = f.phaseIsReported && f.phase != FlightPhase.Unknown &&
            f.lastUpdated?.let { Duration.between(it, now) < freshReport } == true
        return when {
            !fresh -> derived
            derived > f.phase && f.phase != FlightPhase.EnRoute -> derived
            else -> f.phase
        }
    }

    fun derivedPhase(f: Flight, now: Instant): FlightPhase = when {
        f.arrival.actual != null || now >= f.arrival.best -> FlightPhase.Arrived
        now >= landing(f) -> FlightPhase.Landed
        now >= takeoff(f) -> FlightPhase.EnRoute
        now >= f.departure.best || f.departure.actual != null -> FlightPhase.TaxiOut
        now >= doorsClose(f) -> FlightPhase.GateClosed
        now >= boardingStart(f) -> FlightPhase.Boarding
        now >= checkInOpens(f) -> FlightPhase.CheckIn
        else -> FlightPhase.Scheduled
    }

    /** How much of the time in the air is behind you, 0 to 1. */
    fun airProgress(f: Flight, now: Instant): Double {
        val phase = phase(f, now)
        if (phase == FlightPhase.Arrived || phase == FlightPhase.Landed) return 1.0
        if (!phase.hasDeparted) return 0.0
        val fix = f.position
        if (fix != null && !fix.onGround && Duration.between(fix.reportedAt, now) < progressFix) {
            val flown = GeoMath.distanceKm(f.departure.airport.coord, fix.coord)
            val left = GeoMath.distanceKm(fix.coord, f.arrival.airport.coord)
            if (flown + left > 0) return flown / (flown + left)
        }
        return fraction(takeoff(f), landing(f), now)
    }

    /** From leaving the gate to reaching the next one, 0 to 1, for progress bars. */
    fun gateProgress(f: Flight, now: Instant): Double {
        val out = f.departure.best
        val into = f.arrival.best
        if (into <= out) return 0.0
        if (phase(f, now) != FlightPhase.EnRoute) return fraction(out, into, now)
        // In the air the bar follows the plane, so it agrees with the map.
        val a = fraction(out, into, takeoff(f))
        val b = fraction(out, into, landing(f))
        return a + airProgress(f, now) * (b - a)
    }

    private fun fraction(from: Instant, to: Instant, at: Instant): Double {
        if (to <= from) return 0.0
        return (Duration.between(from, at).toMillis().toDouble() / Duration.between(from, to).toMillis()).coerceIn(0.0, 1.0)
    }

    fun position(f: Flight, now: Instant): PositionEstimate {
        val fix = f.position
        val age = fix?.let { maxOf(Duration.between(it.reportedAt, now), Duration.ZERO) }
        if (fix != null && age != null && age < liveFix) return PositionEstimate(fix.coord, isLive = true, age = age, lastFix = fix.coord)

        val phase = phase(f, now)
        val end = (f.divertedTo ?: f.arrival.airport).coord
        val speed = fix?.groundSpeedKt ?: 0.0
        if (fix != null && age != null && age <= maxDeadReckon && !fix.onGround && phase == FlightPhase.EnRoute && speed >= 60) {
            val travelled = min(speed * 1.852 * age.seconds / 3600, GeoMath.distanceKm(fix.coord, end))
            val coord = GeoMath.destination(fix.coord, fix.trackDeg ?: GeoMath.bearing(fix.coord, end), travelled)
            return PositionEstimate(coord, isLive = false, isDeadReckoned = true, age = age, lastFix = fix.coord)
        }
        val coord = when {
            !phase.hasDeparted || phase == FlightPhase.TaxiOut -> f.departure.airport.coord
            phase == FlightPhase.Arrived || phase == FlightPhase.Landed -> end
            else -> GeoMath.interpolate(f.departure.airport.coord, f.arrival.airport.coord, airProgress(f, now))
        }
        return PositionEstimate(coord, isLive = false, age = age, lastFix = fix?.coord)
    }

    /** Height and speed: the plane's own while its report is live, otherwise a typical climb, cruise and descent. */
    fun telemetry(f: Flight, now: Instant): Telemetry {
        val fix = f.position
        if (fix != null && Duration.between(fix.reportedAt, now) < liveFix) {
            return Telemetry(fix.altitudeFt ?: 0.0, fix.groundSpeedKt ?: 0.0, isEstimated = false)
        }
        return estimatedTelemetry(f, now)
    }

    fun estimatedTelemetry(f: Flight, now: Instant): Telemetry {
        if (phase(f, now) != FlightPhase.EnRoute) return Telemetry(0.0, 0.0, isEstimated = true)
        val total = Duration.between(takeoff(f), landing(f)).seconds / 60.0
        val flown = max(0.0, Duration.between(takeoff(f), now).seconds / 60.0)
        val cruise = if (f.distanceKm > 1500) 37_000.0 else if (f.distanceKm > 600) 33_000.0 else 24_000.0
        val climb = min(22.0, total * 0.35)
        val descent = min(28.0, total * 0.45)
        return when {
            flown < climb -> Telemetry(cruise * flown / climb, 250 + 220 * flown / climb, isEstimated = true)
            flown > total - descent -> {
                val left = if (descent > 0) max(0.0, (total - flown) / descent) else 0.0
                Telemetry(cruise * left, 150 + 320 * left, isEstimated = true)
            }
            else -> Telemetry(cruise, 470.0, isEstimated = true)
        }
    }

    /** The next thing worth counting down to; null once the flight is over. Never in the past: a late report reads as "now". */
    fun nextMilestone(f: Flight, now: Instant): Milestone? {
        val (label, at) = when (phase(f, now)) {
            FlightPhase.CheckIn -> tr("Boarding in") to boardingStart(f)
            FlightPhase.TaxiOut -> tr("Takeoff in") to takeoff(f)
            FlightPhase.EnRoute -> tr("Lands in") to landing(f)
            FlightPhase.Landed -> tr("At the gate in") to f.arrival.best
            FlightPhase.Arrived, FlightPhase.Cancelled, FlightPhase.Diverted -> return null
            else -> tr("Departs in") to f.departure.best
        }
        return Milestone(label, maxOf(at, now))
    }
}
