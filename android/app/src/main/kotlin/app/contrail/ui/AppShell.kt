package app.contrail.ui

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.ContentTransform
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DynamicFeed
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.NavigationRail
import androidx.compose.material3.NavigationRailItem
import androidx.compose.material3.NavigationRailItemDefaults
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.State
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.ActivityUnread
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.FeedText
import app.contrail.core.flight.FlightsModel
import app.contrail.core.i18n.tr
import app.contrail.core.plan.PlanModel
import app.contrail.ui.detail.FlightDetailScreen
import app.contrail.ui.profile.ActivityScreen
import app.contrail.ui.feed.FeedHome
import app.contrail.ui.feed.NewPostScreen
import app.contrail.ui.feed.PostScreen
import app.contrail.ui.flights.AddFlightScreen
import app.contrail.ui.flights.FlightsHome
import app.contrail.ui.kit.BackGuards
import app.contrail.ui.kit.LocalBackGuards
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.nav.Tab
import app.contrail.ui.onboarding.OnboardingScreen
import app.contrail.ui.passport.PassportHome
import app.contrail.ui.passport.StatsScreen
import app.contrail.ui.premium.PremiumScreen
import app.contrail.ui.profile.EditProfileScreen
import app.contrail.ui.profile.PeopleScreen
import app.contrail.ui.profile.ProfileScreen
import app.contrail.ui.settings.AboutScreen
import app.contrail.ui.settings.AlertsScreen
import app.contrail.ui.settings.BlockedScreen
import app.contrail.ui.settings.DevicesScreen
import app.contrail.ui.settings.FeedAccountScreen
import app.contrail.ui.settings.FlightDataScreen
import app.contrail.ui.settings.SettingsScreen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.filterNotNull
import kotlinx.coroutines.flow.map

/** From here on there is room for the tabs at the side. */
private val RAIL_FROM = 600.dp
private const val LARGEST_LABEL = 1.3f

/** One stop of the navigator: a tab when [screen] is null. [key] keeps what was typed or scrolled there apart from the others. */
private data class Place(val tab: Tab, val depth: Int, val screen: Screen?) {
    val key: String get() = if (screen == null) "tab:${tab.name}" else "$depth:${screen.key}"
    /** Shows the night sky under the status bar. */
    val isGlobe: Boolean get() = if (screen == null) tab != Tab.Feed else screen is Screen.FlightDetail
}

private val Navigator.place: Place get() = Place(tab, screens.size, top)

/** One part of a store's state, so what shows it isn't drawn again when another part changes. */
@Composable
internal fun <S, T> StateFlow<S>.pick(read: (S) -> T): State<T> {
    val whole = collectAsState()
    return remember(this) { derivedStateOf { read(whole.value) } }
}

/**
 * The tabs, the screen on top of them, the way between them, and short messages at the bottom.
 *
 * [asked] is a screen a notification opens, and [onShown] says it was dealt with. [onTop] tells the activity what is
 * on top, for the status bar and for notifications that are no longer needed. [backHandler] is the phone's Back.
 */
@Composable
fun AppShell(
    flights: FlightsModel,
    feed: FeedModel,
    plan: PlanModel,
    version: String,
    backHandler: @Composable (enabled: Boolean, onBack: () -> Unit) -> Unit,
    asked: Screen? = null,
    onShown: () -> Unit = {},
    onTop: (screen: Screen?, isGlobe: Boolean) -> Unit = { _, _ -> },
) {
    val loaded by flights.state.pick { it.loaded }
    val onboarded by flights.state.pick { it.settings.onboarded }
    // "Add a flight" on the last welcome page: the add screen opens once the tabs are there.
    var first by remember { mutableStateOf<Screen?>(null) }
    Box(Modifier.fillMaxSize().background(Contrail.colors.ground)) {
        when {
            // The splash screen covers this moment.
            !loaded -> Unit
            !onboarded -> OnboardingScreen(flights = flights, onDone = {}, onAddFlight = { first = Screen.AddFlight })
            else -> Tabs(flights, feed, plan, version, backHandler, first ?: asked, { if (first != null) first = null else onShown() }, onTop)
        }
    }
    if (loaded && !onboarded) LaunchedEffect(Unit) { onTop(null, false) }
}

@Composable
private fun Tabs(
    flights: FlightsModel, feed: FeedModel, plan: PlanModel, version: String,
    backHandler: @Composable (enabled: Boolean, onBack: () -> Unit) -> Unit,
    asked: Screen?, onShown: () -> Unit, onTop: (Screen?, Boolean) -> Unit,
) {
    val nav = rememberSaveable(saver = Navigator.Saver) { Navigator() }
    val guards = remember { BackGuards() }
    val snackbars = remember { SnackbarHostState() }
    val place = nav.place

    // First, so that a dialog or a sheet inside a screen hears about Back before this does.
    backHandler(nav.canGoBack) { if (!guards.handle()) nav.back() }

    val tell by rememberUpdatedState(onTop)
    LaunchedEffect(place) { tell(place.screen, place.isGlobe) }
    LaunchedEffect(asked) {
        if (asked == null) return@LaunchedEffect
        nav.show(asked, flights)
        onShown()
    }
    Messages(feed, plan, nav, snackbars)

    CompositionLocalProvider(LocalBackGuards provides guards) {
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val underBars = WindowInsets.navigationBars.asPaddingValues().calculateBottomPadding()
            if (maxWidth >= RAIL_FROM) {
                Row(Modifier.fillMaxSize()) {
                    Rail(nav, feed)
                    Box(Modifier.weight(1f).fillMaxHeight().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.End))) {
                        Places(place, nav, flights, feed, plan, version, underBars)
                        Snackbars(snackbars, underBars)
                    }
                }
            } else {
                val density = LocalDensity.current
                var barHeight by remember { mutableStateOf(80.dp + underBars) }
                Places(place, nav, flights, feed, plan, version, barHeight)
                Bar(place.screen == null, nav, feed, Modifier.align(Alignment.BottomCenter).onSizeChanged { if (it.height > 0) barHeight = with(density) { it.height.toDp() } })
                Snackbars(snackbars, if (place.screen == null) barHeight else underBars)
            }
        }
    }
}

/** Opens what a notification is about, in the tab it belongs to. A flight you removed since then only brings you to your flights. */
private fun Navigator.show(screen: Screen, flights: FlightsModel) {
    if (top == screen) return
    when (screen) {
        is Screen.FlightDetail -> {
            select(Tab.Flights)
            if (flights.state.value.flights.any { it.id == screen.id }) open(screen)
        }
        else -> {
            select(Tab.Feed)
            open(screen)
        }
    }
}

// Screens

@Composable
private fun Places(place: Place, nav: Navigator, flights: FlightsModel, feed: FeedModel, plan: PlanModel, version: String, bottomInset: Dp) {
    val reduce = LocalReduceMotion.current
    val kept = rememberSaveableStateHolder()
    // Coming back finds a screen as it was left. Once it is closed for good, opening it again starts fresh.
    var open by remember { mutableStateOf(emptySet<String>()) }
    val now = nav.screens.mapIndexed { i, screen -> Place(nav.tab, i + 1, screen).key }.toSet()
    LaunchedEffect(now) {
        (open - now).forEach(kept::removeState)
        open = now
    }
    AnimatedContent(
        targetState = place,
        modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            when {
                reduce -> fadeIn(tween(150)) togetherWith fadeOut(tween(150))
                initialState.depth == targetState.depth && targetState.depth == 0 -> fadeIn(tween(210, delayMillis = 60)) togetherWith fadeOut(tween(90))
                else -> along(if (nav.forward) 1 else -1)
            }
        },
        contentKey = { it.key },
        label = "screen",
    ) { shown ->
        kept.SaveableStateProvider(shown.key) {
            // An opaque ground of its own, so nothing shows through while one screen leaves and the next arrives.
            Box(Modifier.fillMaxSize().background(Contrail.colors.sheet)) { Content(shown, nav, flights, feed, plan, version, bottomInset) }
        }
    }
}

/** A short move to the side with a fade: the next screen lies after this one, and Back goes the other way. */
private fun along(direction: Int): ContentTransform =
    (slideInHorizontally(tween(300)) { direction * it / 12 } + fadeIn(tween(210, delayMillis = 60))) togetherWith
        (slideOutHorizontally(tween(300)) { -direction * it / 12 } + fadeOut(tween(90)))

@Composable
private fun Content(place: Place, nav: Navigator, flights: FlightsModel, feed: FeedModel, plan: PlanModel, version: String, bottomInset: Dp) {
    when (val screen = place.screen) {
        null -> when (place.tab) {
            Tab.Flights -> FlightsHome(flights = flights, plan = plan, nav = nav, bottomInset = bottomInset, feedAvailable = feedAvailable(feed))
            Tab.Feed -> FeedHome(feed = feed, flights = flights, nav = nav, bottomInset = bottomInset)
            Tab.Passport -> PassportHome(flights = flights, plan = plan, nav = nav, bottomInset = bottomInset)
        }
        is Screen.FlightDetail -> FlightDetailScreen(id = screen.id, flights = flights, plan = plan, feedAvailable = feedAvailable(feed), nav = nav)
        Screen.AddFlight -> AddFlightScreen(flights = flights, nav = nav)
        is Screen.Post -> PostScreen(id = screen.id, feed = feed, nav = nav)
        is Screen.NewPost -> NewPostScreen(flightId = screen.flightId, feed = feed, flights = flights, nav = nav)
        is Screen.Profile -> ProfileScreen(id = screen.id, feed = feed, plan = plan, nav = nav)
        is Screen.People -> PeopleScreen(id = screen.id, followers = screen.followers, feed = feed, nav = nav)
        Screen.EditProfile -> EditProfileScreen(feed = feed, flights = flights, nav = nav)
        Screen.Activity -> ActivityScreen(feed = feed, nav = nav)
        Screen.Settings -> SettingsScreen(flights = flights, plan = plan, nav = nav, feedAvailable = feedAvailable(feed))
        Screen.FlightData -> FlightDataScreen(flights = flights, nav = nav)
        Screen.Alerts -> AlertsScreen(flights = flights, plan = plan, nav = nav, feedAvailable = feedAvailable(feed))
        Screen.FeedAccount -> FeedAccountScreen(feed = feed, nav = nav)
        Screen.Devices -> DevicesScreen(feed = feed, nav = nav)
        Screen.Blocked -> BlockedScreen(feed = feed, nav = nav)
        Screen.About -> AboutScreen(version = version, nav = nav)
        Screen.Premium -> PremiumScreen(plan = plan, nav = nav)
        Screen.Stats -> StatsScreen(flights = flights, plan = plan, nav = nav)
    }
}

@Composable
private fun feedAvailable(feed: FeedModel): Boolean {
    val availability by feed.state.pick { it.availability }
    return availability == FeedAvailability.Ready || availability == FeedAvailability.Sample
}

// Tabs

private val Tab.title: String
    get() = when (this) {
        Tab.Flights -> tr("Flights")
        Tab.Feed -> tr("Feed")
        Tab.Passport -> tr("Passport")
    }

private val Tab.icon: ImageVector
    get() = when (this) {
        Tab.Flights -> Icons.Rounded.Flight
        Tab.Feed -> Icons.Rounded.DynamicFeed
        Tab.Passport -> Icons.Rounded.Public
    }

@Composable
private fun Bar(visible: Boolean, nav: Navigator, feed: FeedModel, modifier: Modifier) {
    val c = Contrail.colors
    val reduce = LocalReduceMotion.current
    AnimatedVisibility(
        visible, modifier.fillMaxWidth(),
        enter = if (reduce) fadeIn(tween(150)) else slideInVertically(tween(250)) { it } + fadeIn(tween(150)),
        exit = if (reduce) fadeOut(tween(150)) else slideOutVertically(tween(200)) { it } + fadeOut(tween(150)),
    ) {
        NavigationBar(containerColor = c.card, contentColor = c.ink, tonalElevation = 0.dp) {
            Tab.entries.forEach { tab ->
                NavigationBarItem(
                    selected = nav.tab == tab, onClick = { nav.select(tab) },
                    icon = { TabIcon(tab, feed) }, label = { TabLabel(tab) },
                    colors = NavigationBarItemDefaults.colors(
                        selectedIconColor = c.route, selectedTextColor = c.ink, indicatorColor = c.route.copy(alpha = 0.16f).compositeOver(c.card),
                        unselectedIconColor = c.muted, unselectedTextColor = c.muted,
                    ),
                )
            }
        }
    }
}

@Composable
private fun Rail(nav: Navigator, feed: FeedModel) {
    val c = Contrail.colors
    NavigationRail(containerColor = c.card, contentColor = c.ink) {
        Spacer(Modifier.weight(1f))
        Tab.entries.forEach { tab ->
            NavigationRailItem(
                selected = nav.tab == tab, onClick = { nav.select(tab) }, modifier = Modifier.padding(vertical = Space.xs),
                icon = { TabIcon(tab, feed) }, label = { TabLabel(tab) },
                colors = NavigationRailItemDefaults.colors(
                    selectedIconColor = c.route, selectedTextColor = c.ink, indicatorColor = c.route.copy(alpha = 0.16f).compositeOver(c.card),
                    unselectedIconColor = c.muted, unselectedTextColor = c.muted,
                ),
            )
        }
        Spacer(Modifier.weight(1f))
    }
}

/** The tabs have a fixed height, so their names stop growing before they would cover the icons. */
@Composable
private fun TabLabel(tab: Tab) {
    val scale = LocalDensity.current.fontScale
    val style = LocalTextStyle.current
    Text(tab.title, style = if (scale > LARGEST_LABEL) style.copy(fontSize = style.fontSize * (LARGEST_LABEL / scale), lineHeight = style.lineHeight * (LARGEST_LABEL / scale)) else style, maxLines = 1)
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun TabIcon(tab: Tab, feed: FeedModel) {
    val c = Contrail.colors
    val unread by feed.state.pick { it.unread }
    val shown = if (tab == Tab.Feed) unread else ActivityUnread()
    val text = FeedText.badge(shown)
    if (text == null) {
        Icon(tab.icon, null)
        return
    }
    val spoken = FeedText.spokenBadge(shown).orEmpty()
    BadgedBox(badge = {
        Badge(containerColor = c.routeFill, contentColor = Color.White) {
            Text(text, Modifier.semantics { contentDescription = spoken })
        }
    }) { Icon(tab.icon, null) }
}

// Short messages

/** Says what didn't go through, or what became of a purchase. A newer message takes the place of an older one. */
@Composable
private fun Messages(feed: FeedModel, plan: PlanModel, nav: Navigator, snackbars: SnackbarHostState) {
    LaunchedEffect(feed, snackbars) {
        feed.notices.collectLatest { problem ->
            val needsAccount = problem.kind == FeedProblem.Kind.SignedOut
            val answer = snackbars.showSnackbar(problem.message, if (needsAccount) tr("Set up") else null, duration = SnackbarDuration.Short)
            if (answer == SnackbarResult.ActionPerformed) nav.open(Screen.Profile("me"))
        }
    }
    LaunchedEffect(plan, snackbars) {
        plan.state.map { it.message }.distinctUntilChanged().filterNotNull().collect { message ->
            snackbars.showSnackbar(message, duration = SnackbarDuration.Long)
            // Only now, so a message that came up while the app was closed isn't lost.
            plan.clearMessage()
        }
    }
}

@Composable
private fun Snackbars(state: SnackbarHostState, bottomInset: Dp) {
    val c = Contrail.colors
    Box(Modifier.fillMaxSize().imePadding().padding(bottom = bottomInset), contentAlignment = Alignment.BottomCenter) {
        SnackbarHost(state, Modifier.widthIn(max = Space.reading)) { data ->
            Snackbar(data, shape = Corner.inner, containerColor = c.raised, contentColor = c.ink, actionColor = c.sky, dismissActionContentColor = c.muted)
        }
    }
}
