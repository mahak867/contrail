package app.contrail.core.flight

import app.contrail.core.i18n.tr
import app.contrail.core.model.Flight
import java.time.Duration

/** Catches times that can't be true before they reach the screen. */
object FlightSanity {
    private val minBlock: Duration = Duration.ofMinutes(15)
    private val maxBlock: Duration = Duration.ofHours(22)
    private val maxScheduleShift: Duration = Duration.ofHours(36)

    /** What is wrong with a flight's own times. Empty when they are plausible. */
    fun check(f: Flight): List<String> {
        val block = Duration.between(f.departure.best, f.arrival.best)
        return when {
            block.isNegative -> listOf(tr("Arrival is before departure"))
            block < minBlock -> listOf(tr("Flight time of %@ min is implausibly short", block.toMinutes()))
            block > maxBlock -> listOf(tr("Flight time of %@ h is implausibly long", block.toHours()))
            else -> emptyList()
        }
    }

    /** The same for an update to a flight we hold, including one that is really another day's flight. */
    fun check(old: Flight, new: Flight): List<String> {
        val shifted = Duration.between(old.departure.scheduled, new.departure.scheduled).abs() > maxScheduleShift ||
            Duration.between(old.arrival.scheduled, new.arrival.scheduled).abs() > maxScheduleShift
        return if (shifted) check(new) + tr("Scheduled time moved by more than 36 h, likely a different day's flight") else check(new)
    }
}
