package app.contrail.ui.kit

import androidx.compose.runtime.Composable
import androidx.compose.runtime.State
import androidx.compose.runtime.produceState
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import app.contrail.core.feed.PreparedPhoto
import kotlinx.coroutines.delay
import java.time.Instant

/** What a screen may ask of the phone. Screens hold no Android types, so they can also be drawn on a desktop. */
interface Device {
    fun shareText(text: String)
    /** Opens a page in the browser. Only for addresses written in the app. */
    fun openUrl(url: String)
    fun copy(text: String)
    /** The phone's own photo picker, which needs no permission. Null when nothing was picked or it couldn't be read. */
    fun pickPhoto(square: Boolean, onResult: (PreparedPhoto?) -> Unit)
    fun requestAlerts(onResult: (allowed: Boolean) -> Unit)
    fun openAlertSettings()
    val alertsAllowed: State<Boolean>
    /** What this device calls itself, for the list of linked devices. */
    val deviceName: String
    fun tap(kind: Tap = Tap.Light)

    enum class Tap { Light, Success, Warning }
}

val LocalDevice = staticCompositionLocalOf<Device> { error("No device") }

/**
 * Draws a photo by its address: a server photo, `pending:` or `local:` for one still on the phone, `sample:<n>` for
 * the drawn sample scenes. While it loads, or when it can't, whatever is behind it shows.
 */
fun interface Photos {
    @Composable
    fun Photo(url: String, description: String?, scale: ContentScale, modifier: Modifier)
}

val LocalPhotos = staticCompositionLocalOf<Photos> { error("No photos") }

/** The time screens count from. Screenshots stop it. */
val LocalClock = staticCompositionLocalOf<() -> Instant> { { Instant.now() } }
val LocalClockRuns = staticCompositionLocalOf { true }

/** Now, again every [everyMillis] while on screen. */
@Composable
fun rememberNow(everyMillis: Long = 1000): State<Instant> {
    val clock = LocalClock.current
    val runs = LocalClockRuns.current
    return produceState(clock(), everyMillis, runs) {
        while (runs) {
            value = clock()
            delay(everyMillis - System.currentTimeMillis() % everyMillis)
        }
    }
}
