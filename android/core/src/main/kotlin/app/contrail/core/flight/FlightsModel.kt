package app.contrail.core.flight

import app.contrail.core.model.Airport
import app.contrail.core.model.AlertLevel
import app.contrail.core.model.Flight
import kotlinx.coroutines.flow.StateFlow
import kotlinx.serialization.Serializable
import java.time.Instant
import java.time.LocalDate

/** Settings kept on the device. */
@Serializable
data class Settings(
    val useMiles: Boolean = false,
    val alertsOn: Boolean = true,
    val boardingReminder: Boolean = true,
    val checkInReminder: Boolean = true,
    val earlyWarnings: Boolean = true,
    val feedAlerts: Boolean = true,
    /** "system", "light" or "dark". */
    val appearance: String = "system",
    val sampleTrips: Boolean = false,
    val onboarded: Boolean = false,
    /** Overrides the address built into the app; empty uses the built-in one. */
    val serverUrl: String = "",
)

/** Where flight data comes from right now, in words for the screen. */
data class SourceStatus(val name: String, val isSample: Boolean, val hasKey: Boolean, val canLookUp: Boolean)

data class FlightProblem(val kind: Kind, val message: String) {
    enum class Kind { Offline, NoKey, BadKey, OverLimit, NotFound, Server }
}

data class FlightsState(
    val loaded: Boolean = false,
    /** Yours, sorted by departure. Includes sample trips while they are on, each with `isSample`. */
    val flights: List<Flight> = emptyList(),
    val refreshing: Boolean = false,
    val lastRefresh: Instant? = null,
    val problem: FlightProblem? = null,
    val online: Boolean = true,
    val source: SourceStatus = SourceStatus("", isSample = false, hasKey = false, canLookUp = false),
    val settings: Settings = Settings(),
)

/** What you type for a flight no source can look up. Times are local to each airport. */
data class ManualFlight(
    val number: String,
    val airline: String,
    val from: Airport,
    val to: Airport,
    val departure: java.time.LocalDateTime,
    val arrival: java.time.LocalDateTime,
)

sealed interface LookupResult {
    /** More than one when the number flies several legs that day. */
    data class Found(val flights: List<Flight>) : LookupResult
    data class Failed(val problem: FlightProblem) : LookupResult
}

/** Everything the flight screens read and do. `FlightStore` is the real one. */
interface FlightsModel {
    val state: StateFlow<FlightsState>

    fun refresh()
    suspend fun refreshOne(id: String)
    suspend fun lookUp(number: String, day: LocalDate): LookupResult
    fun add(flight: Flight)
    fun addManual(input: ManualFlight): FlightProblem?
    fun remove(id: String)
    fun restore(flight: Flight)
    fun setDetails(id: String, seat: String?, bookingCode: String?, notes: String?)
    fun setAlerts(id: String, level: AlertLevel)
    fun searchAirports(query: String, limit: Int = 8): List<Airport>
    fun airport(code: String): Airport?

    fun updateSettings(change: (Settings) -> Settings)
    /** Checks the key with one small request before keeping it. Null when it worked. */
    suspend fun setDataKey(key: String?): FlightProblem?
}
