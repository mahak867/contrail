@file:UseSerializers(InstantMillis::class)

package app.contrail.core.model

import app.contrail.core.i18n.tr
import kotlinx.serialization.Serializable
import kotlinx.serialization.UseSerializers
import java.time.Instant
import java.time.ZoneId
import java.time.ZoneOffset
import java.util.UUID
import kotlin.math.roundToInt

@Serializable
data class Coord(val lat: Double, val lon: Double)

@Serializable
data class Airport(
    val iata: String,
    val icao: String = "",
    val name: String,
    val city: String,
    val country: String,
    val lat: Double,
    val lon: Double,
    val tz: String,
) {
    val code: String get() = iata.ifEmpty { icao }
    val zone: ZoneId get() = runCatching { ZoneId.of(tz) }.getOrDefault(ZoneOffset.UTC)
    val coord: Coord get() = Coord(lat, lon)
    /** The city, or the airport's name when it has none. */
    val place: String get() = city.ifEmpty { name }
}

@Serializable
enum class FlightPhase {
    Scheduled, CheckIn, Boarding, GateClosed, TaxiOut, EnRoute, Landed, Arrived, Cancelled, Diverted, Unknown;

    val label: String
        get() = when (this) {
            Scheduled -> tr("Scheduled")
            CheckIn -> tr("Check-in open")
            Boarding -> tr("Boarding")
            GateClosed -> tr("Gate closed")
            TaxiOut -> tr("Taxiing")
            EnRoute -> tr("In the air")
            Landed -> tr("Landed")
            Arrived -> tr("Arrived")
            Cancelled -> tr("Cancelled")
            Diverted -> tr("Diverted")
            Unknown -> tr("Unknown")
        }

    val isFinished: Boolean get() = this == Arrived || this == Cancelled || this == Diverted
    val hasDeparted: Boolean get() = this == TaxiOut || this == EnRoute || this == Landed || this == Arrived || this == Diverted
}

/** One end of a flight. Scheduled, revised and actual are gate times; runway is takeoff or landing. */
@Serializable
data class Endpoint(
    val airport: Airport,
    val scheduled: Instant,
    val revised: Instant? = null,
    val actual: Instant? = null,
    val runway: Instant? = null,
    val terminal: String? = null,
    val gate: String? = null,
    val baggageBelt: String? = null,
    val checkInDesk: String? = null,
) {
    val best: Instant get() = actual ?: revised ?: scheduled
    /** Minutes late against the schedule; negative is early. */
    val delayMinutes: Int get() = ((best.epochSecond - scheduled.epochSecond) / 60.0).roundToInt()
}

@Serializable
data class Aircraft(
    val registration: String? = null,
    val icao24: String? = null,
    val model: String? = null,
    val typeCode: String? = null,
    val ageYears: Double? = null,
    val seats: Int? = null,
    val operatorName: String? = null,
) {
    val isWidebody: Boolean
        get() {
            val m = model.orEmpty().lowercase()
            return WIDE.any { it in m }
        }

    private companion object {
        val WIDE = listOf("777", "787", "747", "767", "a330", "a340", "a350", "a380", "a300", "a310", "md-11", "il-96", "a339", "a359", "b77", "b78", "b74")
    }
}

@Serializable
data class LivePosition(
    val lat: Double,
    val lon: Double,
    val altitudeFt: Double? = null,
    val groundSpeedKt: Double? = null,
    val trackDeg: Double? = null,
    val verticalRateFpm: Double? = null,
    val onGround: Boolean = false,
    val reportedAt: Instant,
    /** Who reported it, shown to the reader: "adsb.fi", "Sample". */
    val source: String,
) {
    val coord: Coord get() = Coord(lat, lon)
}

/** One flight of the aircraft that will fly yours. */
@Serializable
data class PlaneLeg(
    val number: String,
    val from: Airport,
    val to: Airport,
    val departureScheduled: Instant,
    val departure: Instant,
    val arrivalScheduled: Instant,
    val arrival: Instant,
    val phase: FlightPhase,
) {
    val arrivalDelayMinutes: Int get() = ((arrival.epochSecond - arrivalScheduled.epochSecond) / 60.0).roundToInt()
}

/** Where your plane is coming from: [leg] is the flight that brings it, [earlier] its flights before that, oldest first. */
@Serializable
data class Inbound(val leg: PlaneLeg, val earlier: List<PlaneLeg> = emptyList())

@Serializable
enum class EventKind {
    Added, GateChange, TerminalChange, Delay, Earlier, Cancelled, Diverted, AircraftChange, BaggageBelt,
    Departed, Takeoff, Landed, Arrived, InboundLate, CheckInOpen, Boarding, Note,
}

@Serializable
data class FlightEvent(
    val at: Instant,
    val kind: EventKind,
    val message: String,
    /** Compact form for combined alerts, such as "Gate B12 → C3". */
    val short: String? = null,
    val id: String = UUID.randomUUID().toString(),
)

@Serializable
enum class Confidence { Low, Medium, High }

/** Our own estimate of the departure delay, never the airline's. */
@Serializable
data class DelayForecast(
    val expectedMinutes: Int,
    /** On time (under 15), 15 to 29, 30 to 59, 60 or more, cancelled. Adds up to 1. */
    val buckets: List<Double>,
    val reasons: List<String>,
    val confidence: Confidence,
    val computedAt: Instant,
)

/** Where a flight's data came from. [Sample] is always labelled as sample data on screen. */
@Serializable
enum class FlightSource { Live, Manual, Sample }

/** How much this flight may interrupt you. */
@Serializable
enum class AlertLevel { All, Important, Off }

@Serializable
data class Flight(
    val id: String = UUID.randomUUID().toString(),
    /** Display number, such as "VL 12". */
    val number: String,
    val airlineName: String,
    val airlineIata: String,
    val departure: Endpoint,
    val arrival: Endpoint,
    val phase: FlightPhase = FlightPhase.Scheduled,
    /** True when the phase came from the data source; false when it is worked out from the clock. */
    val phaseIsReported: Boolean = false,
    val aircraft: Aircraft? = null,
    val position: LivePosition? = null,
    val inbound: Inbound? = null,
    val forecast: DelayForecast? = null,
    val events: List<FlightEvent> = emptyList(),
    // Yours alone: never part of a post or anything sent to the feed.
    val seat: String? = null,
    val cabin: String? = null,
    val bookingCode: String? = null,
    val notes: String? = null,
    val alerts: AlertLevel = AlertLevel.All,
    val source: FlightSource = FlightSource.Manual,
    /** Shown to the reader beside the time it was last checked: "AeroDataBox", "Sample data", "You". */
    val sourceName: String = "",
    val lastUpdated: Instant? = null,
    val operatingNumber: String? = null,
    val divertedTo: Airport? = null,
) {
    val isSample: Boolean get() = source == FlightSource.Sample
    val routeKey: String get() = "${departure.airport.code}-${arrival.airport.code}"
}
