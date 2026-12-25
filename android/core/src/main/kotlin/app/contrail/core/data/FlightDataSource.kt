package app.contrail.core.data

import app.contrail.core.flight.FlightProblem
import app.contrail.core.i18n.tr
import app.contrail.core.model.Flight
import app.contrail.core.model.Inbound
import java.time.LocalDate

/** Somewhere flight details come from. Every call throws [FlightDataException] when it has no answer. */
interface FlightDataSource {
    /** Shown to the reader: "AeroDataBox". */
    val name: String
    val isSample: Boolean

    /** Every leg flown under [number] that leaves on [day], by the local date at its departure airport. Earliest first. */
    suspend fun flights(number: String, day: LocalDate): List<Flight>
    suspend fun refresh(flight: Flight): Flight
    /** The flight that brings the plane, or null when that isn't known. */
    suspend fun inbound(flight: Flight): Inbound?
    /** One small request that fails when the source can't be used. */
    suspend fun check() {}
}

class FlightDataException(val problem: FlightProblem) : Exception(problem.message)

/** The words for each way a lookup can fail. */
internal object Problems {
    fun offline() = FlightProblem(FlightProblem.Kind.Offline, tr("You're offline. Contrail will update your flights when you're back online."))
    fun unreachable() = FlightProblem(FlightProblem.Kind.Offline, tr("Contrail couldn't reach the flight-data service. Check your connection and try again."))
    fun timedOut() = FlightProblem(FlightProblem.Kind.Offline, tr("The flight-data service took too long to answer. Try again in a moment."))
    fun noKey() = FlightProblem(FlightProblem.Kind.NoKey, tr("Add a flight-data API key in Settings to get live data."))
    fun badKey() = FlightProblem(FlightProblem.Kind.BadKey, tr("Your flight-data key wasn't accepted. Check it in Settings > Flight data."))
    fun overLimit() = FlightProblem(FlightProblem.Kind.OverLimit, tr("The flight-data service's rate limit was reached. Try again in a minute."))
    fun notFound() = FlightProblem(FlightProblem.Kind.NotFound, tr("No flight found for that number and date."))
    fun badNumber() = FlightProblem(FlightProblem.Kind.NotFound, tr("Enter an airline code and number, like BA 117"))
    fun server() = FlightProblem(FlightProblem.Kind.Server, tr("The flight-data service isn't answering right now. Contrail will try again shortly."))
    fun unreadable() = FlightProblem(FlightProblem.Kind.Server, tr("The flight-data service sent an answer Contrail couldn't read. Try again in a few minutes."))
    fun unexpected() = FlightProblem(FlightProblem.Kind.Server, tr("Something went wrong getting flight data. Try again in a few minutes."))
}
