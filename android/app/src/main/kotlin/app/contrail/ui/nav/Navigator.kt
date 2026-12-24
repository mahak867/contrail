package app.contrail.ui.nav

import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.setValue

enum class Tab { Flights, Feed, Passport }

/** A screen on top of a tab. Each one is a line of text, so the stack survives the app being closed by the system. */
sealed class Screen(val key: String) {
    data class FlightDetail(val id: String) : Screen("flight/$id")
    data object AddFlight : Screen("add")
    data class Post(val id: String) : Screen("post/$id")
    /** [flightId] fills the flight in, when the post starts from one. */
    data class NewPost(val flightId: String? = null) : Screen("compose/${flightId.orEmpty()}")
    /** "me" is your own. */
    data class Profile(val id: String) : Screen("profile/$id")
    data class People(val id: String, val followers: Boolean) : Screen("people/$id/$followers")
    data object EditProfile : Screen("edit-profile")
    data object Activity : Screen("activity")
    data object Settings : Screen("settings")
    data object FlightData : Screen("settings/data")
    data object Alerts : Screen("settings/alerts")
    data object FeedAccount : Screen("settings/feed")
    data object Devices : Screen("settings/devices")
    data object Blocked : Screen("settings/blocked")
    data object About : Screen("settings/about")
    data object Premium : Screen("premium")
    data object Stats : Screen("stats")

    companion object {
        fun parse(key: String): Screen? {
            val p = key.split('/')
            return when (p[0]) {
                "flight" -> FlightDetail(p.getOrNull(1) ?: return null)
                "add" -> AddFlight
                "post" -> Post(p.getOrNull(1) ?: return null)
                "compose" -> NewPost(p.getOrNull(1)?.ifEmpty { null })
                "profile" -> Profile(p.getOrNull(1) ?: return null)
                "people" -> People(p.getOrNull(1) ?: return null, p.getOrNull(2) == "true")
                "edit-profile" -> EditProfile
                "activity" -> Activity
                "settings" -> when (p.getOrNull(1)) {
                    null -> Settings
                    "data" -> FlightData
                    "alerts" -> Alerts
                    "feed" -> FeedAccount
                    "devices" -> Devices
                    "blocked" -> Blocked
                    "about" -> About
                    else -> null
                }
                "premium" -> Premium
                "stats" -> Stats
                else -> null
            }
        }
    }
}

/** Where the reader is: a tab, and the screens opened on top of it. */
class Navigator(tab: Tab = Tab.Flights, screens: List<Screen> = emptyList()) {
    var tab by mutableStateOf(tab)
        private set
    private val stack = mutableStateListOf<Screen>().apply { addAll(screens) }
    val screens: List<Screen> get() = stack
    val top: Screen? get() = stack.lastOrNull()
    /** Back leaves a screen, then a tab for Flights, then the app. */
    val canGoBack: Boolean get() = stack.isNotEmpty() || tab != Tab.Flights
    /** Which way the last move went, for the transition. */
    var forward by mutableStateOf(true)
        private set

    fun open(screen: Screen) {
        if (stack.lastOrNull() == screen) return
        forward = true
        stack.add(screen)
    }

    /** Takes the place of the open screen, so Back doesn't return to a finished form. */
    fun replace(screen: Screen) {
        forward = true
        if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex)
        stack.add(screen)
    }

    fun back(): Boolean {
        forward = false
        if (stack.isNotEmpty()) { stack.removeAt(stack.lastIndex); return true }
        if (tab != Tab.Flights) { tab = Tab.Flights; return true }
        return false
    }

    fun select(next: Tab) {
        forward = true
        stack.clear()
        tab = next
    }

    companion object {
        val Saver = Saver<Navigator, List<String>>(
            save = { n -> listOf(n.tab.name) + n.stack.map { it.key } },
            restore = { saved ->
                Navigator(Tab.entries.firstOrNull { it.name == saved.firstOrNull() } ?: Tab.Flights, saved.drop(1).mapNotNull(Screen::parse))
            },
        )
    }
}
