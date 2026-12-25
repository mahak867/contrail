package app.contrail.core.data

import app.contrail.core.model.Flight
import app.contrail.core.model.LivePosition
import app.contrail.core.net.answer
import app.contrail.core.net.flag
import app.contrail.core.net.list
import app.contrail.core.net.num
import app.contrail.core.net.obj
import app.contrail.core.net.str
import app.contrail.core.store.Clock
import kotlinx.coroutines.delay
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.io.IOException
import java.time.Duration
import java.time.Instant

/** Somewhere that knows where a plane is now. */
interface PositionSource {
    /** Null when nobody hears the plane or the source can't be reached. Never a guess. */
    suspend fun position(flight: Flight): LivePosition?
}

/** adsb.fi's open data. Its terms allow personal, non-commercial use only, so it is wired into test builds and nothing else. */
class AdsbFiSource(
    client: OkHttpClient = OkHttpClient(),
    private val baseUrl: HttpUrl = "https://opendata.adsb.fi/".toHttpUrl(),
    private val clock: Clock = Clock.system,
    /** They allow one request a second. */
    private val spacing: Duration = Duration.ofMillis(1100),
) : PositionSource {
    private val client = client.newBuilder().callTimeout(Duration.ofSeconds(15)).build()
    private val turn = Mutex()
    private var lastAsked: Instant? = null

    override suspend fun position(flight: Flight): LivePosition? {
        val hex = flight.aircraft?.icao24?.lowercase()?.takeIf { address.matches(it) } ?: return null
        val url = baseUrl.newBuilder().addPathSegments("api/v2/hex").addPathSegment(hex).build()
        val request = Request.Builder().url(url).header("User-Agent", "Contrail-Android/1.0").build()
        waitForTurn()
        val answer = try {
            client.newCall(request).answer()
        } catch (_: IOException) {
            return null
        }
        if (answer.code != 200) return null
        return runCatching { Json.parseToJsonElement(answer.body) }.getOrNull()?.let { read(it, hex, clock.now()) }
    }

    private suspend fun waitForTurn() = turn.withLock {
        lastAsked?.let { delay(Duration.between(clock.now(), it + spacing).toMillis().coerceIn(0, spacing.toMillis())) }
        lastAsked = clock.now()
    }

    internal companion object {
        private val address = Regex("[0-9a-f]{6}")
        private const val OLDEST_SECONDS = 3600.0

        /** Reads the plane out of an ADSBexchange v2 style answer. Null when it isn't there or was heard over an hour ago. */
        fun read(json: JsonElement, hex: String, received: Instant): LivePosition? {
            val plane = json.list("ac").firstOrNull { it.str("hex")?.lowercase()?.removePrefix("~") == hex } ?: return null
            // The answer's own clock, in milliseconds or seconds.
            val asOf = json.num("now")?.takeIf { it > 0 }?.let { Instant.ofEpochMilli((if (it > 1e11) it else it * 1000).toLong()) } ?: received
            val last = if (plane.num("lat") == null || plane.num("lon") == null) plane.obj("lastPosition") else plane
            val lat = last.num("lat") ?: return null
            val lon = last.num("lon") ?: return null
            val seen = last.num("seen_pos") ?: plane.num("seen_pos") ?: plane.num("seen") ?: 0.0
            if (lat !in -90.0..90.0 || lon !in -180.0..180.0 || (lat == 0.0 && lon == 0.0) || seen !in 0.0..OLDEST_SECONDS) return null
            val onGround = plane.str("alt_baro")?.lowercase() == "ground" || plane.flag("gnd")
            return LivePosition(
                lat = lat, lon = lon,
                altitudeFt = if (onGround) null else plane.num("alt_baro") ?: plane.num("alt_geom"),
                groundSpeedKt = plane.num("gs"), trackDeg = plane.num("track") ?: plane.num("true_heading"),
                verticalRateFpm = plane.num("baro_rate") ?: plane.num("geom_rate"), onGround = onGround,
                reportedAt = asOf.minusMillis((seen * 1000).toLong()), source = "adsb.fi",
            )
        }
    }
}
