package app.contrail.core.flight

import app.contrail.core.i18n.tr
import app.contrail.core.model.Confidence
import app.contrail.core.model.DelayForecast
import app.contrail.core.model.Flight
import java.time.Duration
import java.time.Instant
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/** Our own delay estimate, read from where the plane is. Every minute it adds comes with a reason the traveller can check. */
object DelayPredictor {
    private const val CANCEL_RISK = 0.01

    /** The shortest time between a plane arriving and leaving again. */
    fun minimumTurn(f: Flight): Duration = Duration.ofMinutes(if (f.aircraft?.isWidebody == true) 60 else 35)

    /** The earliest the inbound plane can leave as your flight; null while we don't know where it is. */
    fun readyAt(f: Flight): Instant? = f.inbound?.let { it.leg.arrival + minimumTurn(f) }

    /** Null when we don't know which plane is coming: a guess from nothing would be made up. */
    fun forecast(f: Flight, now: Instant): DelayForecast? {
        val leg = f.inbound?.leg ?: return null
        val ready = readyAt(f) ?: return null
        val reasons = mutableListOf<String>()
        val airline = max(0, f.departure.delayMinutes)
        if (airline >= 5) reasons += tr("The airline already shows %@ min late.", airline)

        val waiting = max(0.0, Duration.between(f.departure.scheduled, ready).seconds / 60.0)
        if (waiting >= 5) {
            reasons += tr(
                "Your plane lands from %@ at %@ and needs about %@ min to turn around.",
                leg.from.place, Fmt.time(leg.arrival, f.departure.airport.zone), minimumTurn(f).toMinutes(),
            )
        } else if (leg.arrivalDelayMinutes >= 15) {
            reasons += tr("Your plane is running %@ min late, but the scheduled turnaround absorbs it.", leg.arrivalDelayMinutes)
        }
        if (reasons.isEmpty()) reasons += tr("No warning signs: your plane is due in with time to spare.")

        val expected = max(airline.toDouble(), waiting)
        val hoursOut = max(0.0, Duration.between(now, f.departure.scheduled).seconds / 3600.0)
        // The further out, the less today's picture says.
        val spread = 8 + 0.35 * expected + min(25.0, hoursOut * 1.5)
        fun under(minutes: Int) = normalCdf((minutes - expected) / spread)
        val shares = listOf(under(15), under(30) - under(15), under(60) - under(30), 1 - under(60))
        return DelayForecast(
            expectedMinutes = expected.roundToInt(),
            buckets = shares.map { it * (1 - CANCEL_RISK) } + CANCEL_RISK,
            reasons = reasons,
            confidence = if (hoursOut < 4) Confidence.High else Confidence.Medium,
            computedAt = now,
        )
    }

    /** Abramowitz and Stegun 7.1.26, good to 1e-7. */
    private fun normalCdf(z: Double): Double {
        val x = abs(z) / sqrt(2.0)
        val t = 1 / (1 + 0.3275911 * x)
        val poly = t * (0.254829592 + t * (-0.284496736 + t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))))
        val erf = 1 - poly * exp(-x * x)
        return if (z >= 0) (1 + erf) / 2 else (1 - erf) / 2
    }
}
