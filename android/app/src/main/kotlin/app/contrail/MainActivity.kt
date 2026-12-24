package app.contrail

import android.content.Intent
import android.graphics.drawable.ColorDrawable
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.Settings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.core.splashscreen.SplashScreen.Companion.installSplashScreen
import androidx.core.view.WindowCompat
import app.contrail.platform.Alerts
import app.contrail.platform.AndroidDevice
import app.contrail.platform.FeedPhotos
import app.contrail.ui.AppShell
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.LocalPhotos
import app.contrail.ui.kit.LocalPickedPhotos
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.ContrailColors
import app.contrail.ui.theme.ContrailTheme
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

private val Nunito = FontFamily(Font(R.font.nunito_bold, FontWeight.Bold), Font(R.font.nunito_extrabold, FontWeight.ExtraBold))

/** The app's one activity. The screens are plain Compose and hold nothing from Android; what they need comes from here. */
class MainActivity : ComponentActivity() {
    private lateinit var device: AndroidDevice
    private var reduceMotion by mutableStateOf(false)
    /** What a tapped notification asks for, until the app has shown it. */
    private var asked by mutableStateOf<Screen?>(null)

    override fun onCreate(savedInstanceState: Bundle?) {
        val splash = installSplashScreen()
        super.onCreate(savedInstanceState)
        val flights = graph.flights
        val giveUp = SystemClock.uptimeMillis() + LONGEST_SPLASH_MILLIS
        splash.setKeepOnScreenCondition { !flights.state.value.loaded && SystemClock.uptimeMillis() < giveUp }

        enableEdgeToEdge()
        // The app draws its own ground under the buttons, so the system needn't add a veil.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) window.isNavigationBarContrastEnforced = false

        device = AndroidDevice(this, graph.alerts)
        // Made again after the system closed it, the activity still has the old intent.
        if (savedInstanceState == null) asked = wanted(intent)
        setContent { Content() }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        wanted(intent)?.let { asked = it }
    }

    override fun onStart() {
        super.onStart()
        graph.visible = true
    }

    override fun onResume() {
        super.onResume()
        reduceMotion = Settings.Global.getFloat(contentResolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
        device.returned()
        graph.billing.onScreen(this)
        graph.resumed()
    }

    override fun onStop() {
        super.onStop()
        graph.visible = false
    }

    /** Any app can start this activity with anything in it, so only the two screens a notification opens are taken. */
    private fun wanted(intent: Intent?): Screen? {
        if (intent == null || intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return null
        val key = runCatching { intent.getStringExtra(Alerts.EXTRA_OPEN) }.getOrNull()?.takeIf { it.length <= 200 } ?: return null
        return Screen.parse(key)?.takeIf { it is Screen.FlightDetail || it == Screen.Activity }
    }

    @Composable
    private fun Content() {
        val graph = this@MainActivity.graph
        val appearance by remember { graph.flights.state.map { it.settings.appearance }.distinctUntilChanged() }
            .collectAsState(graph.flights.state.value.settings.appearance)
        val dark = when (appearance) {
            "light" -> false
            "dark" -> true
            else -> isSystemInDarkTheme()
        }
        var overGlobe by remember { mutableStateOf(false) }
        SideEffect {
            val bars = WindowCompat.getInsetsController(window, window.decorView)
            // The globe is a night sky in both appearances.
            bars.isAppearanceLightStatusBars = !dark && !overGlobe
            bars.isAppearanceLightNavigationBars = !dark
            window.setBackgroundDrawable(ColorDrawable((if (dark) ContrailColors.Dark else ContrailColors.Light).ground.toArgb()))
        }
        val photos = remember { FeedPhotos(graph.feed, graph.photoLoader) }
        ContrailTheme(dark, Nunito, reduceMotion) {
            CompositionLocalProvider(LocalDevice provides device, LocalPhotos provides photos, LocalPickedPhotos provides photos) {
                AppShell(
                    flights = graph.flights, feed = graph.feed, plan = graph.plan, version = BuildConfig.VERSION_NAME,
                    asked = asked, onShown = { asked = null },
                    onTop = { screen, isGlobe ->
                        overGlobe = isGlobe
                        graph.alerts.seen(screen)
                    },
                    backHandler = { enabled, onBack -> BackHandler(enabled, onBack) },
                )
            }
        }
    }

    private companion object {
        const val LONGEST_SPLASH_MILLIS = 2_000L
    }
}
