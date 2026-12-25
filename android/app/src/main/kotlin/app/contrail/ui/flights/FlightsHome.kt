package app.contrail.ui.flights

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.core.MutableTransitionState
import androidx.compose.animation.expandVertically
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleIn
import androidx.compose.animation.scaleOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.CenterFocusStrong
import androidx.compose.material.icons.rounded.FlightTakeoff
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Snackbar
import androidx.compose.material3.SnackbarDuration
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.SnackbarResult
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.FlightsState
import app.contrail.core.flight.Fmt
import app.contrail.core.geo.GlobeCamera
import app.contrail.core.i18n.tr
import app.contrail.core.i18n.trCount
import app.contrail.core.model.Flight
import app.contrail.core.plan.PlanModel
import app.contrail.ui.detail.FlightPane
import app.contrail.ui.globe.Globe
import app.contrail.ui.globe.GlobeState
import app.contrail.ui.globe.rememberGlobeState
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.JustRemoved
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.MapSheet
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PillButton
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.TabTitle
import app.contrail.ui.kit.flightScene
import app.contrail.ui.kit.rememberMapSheetState
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.kit.shareText
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.ContrailColors
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.Instant

private const val PAST_SHOWN = 5
/** How much of the screen the resting sheet takes. */
private const val HOME_SHARE = 0.56f
private val TWO_PANES = 840.dp

@Composable
fun FlightsHome(flights: FlightsModel, plan: PlanModel, nav: Navigator, bottomInset: Dp, modifier: Modifier = Modifier, feedAvailable: Boolean = true) {
    val state by flights.state.collectAsState()
    val now by rememberNow(60_000)
    val home = remember(state.flights, now) { HomeList.of(state.flights, now) }
    val device = LocalDevice.current
    var picked by rememberSaveable { mutableStateOf<String?>(null) }

    BoxWithConstraints(modifier.fillMaxSize().background(Contrail.colors.sheet)) {
        val wide = maxWidth >= TWO_PANES
        val actions = remember(flights, nav, device, wide, feedAvailable) {
            FlightActions(
                open = { if (wide) picked = it.id else nav.open(Screen.FlightDetail(it.id)) },
                share = { device.shareText(shareText(it, now)) },
                post = if (feedAvailable) { f -> nav.open(Screen.NewPost(f.id)) } else null,
                setAlerts = { f, level -> flights.setAlerts(f.id, level) },
                delete = { f -> flights.remove(f.id); JustRemoved.flight = f; device.tap(Device.Tap.Warning) },
            )
        }
        if (wide) {
            val open = state.flights.firstOrNull { it.id == picked } ?: home.featured ?: home.days.firstOrNull()?.flights?.firstOrNull() ?: home.past.firstOrNull()
            Row(Modifier.fillMaxSize()) {
                Box(Modifier.width(400.dp).fillMaxHeight().statusBarsPadding()) {
                    val list = rememberLazyListState()
                    Column {
                        HomeHeader(state, now, flights, nav, Modifier.padding(top = Space.s))
                        FlightList(state, home, now, flights, nav, actions, list, bottomInset, selected = open?.id)
                    }
                    Floating(list, flights, nav, bottomInset, show = state.loaded && state.flights.isNotEmpty())
                }
                Box(Modifier.width(1.dp).fillMaxHeight().background(Contrail.colors.line))
                if (open != null) FlightPane(open, state, flights, plan, nav, feedAvailable, bottomInset, onBack = null, modifier = Modifier.weight(1f))
                else HomeGlobe(emptyList(), null, now, state.loaded, PaddingValues(0.dp), Modifier.weight(1f).fillMaxHeight())
            }
        } else {
            val sheet = rememberMapSheetState()
            val list = rememberLazyListState()
            MapSheet(
                sheet, share = HOME_SHARE,
                map = { covered -> HomeGlobe(home.upcoming, home.featured, now, state.loaded, covered) },
                header = { HomeHeader(state, now, flights, nav) },
            ) { FlightList(state, home, now, flights, nav, actions, list, bottomInset, selected = null) }
            // Over the map while it shows, so it never hides the gate of your next flight.
            val show = state.loaded && state.flights.isNotEmpty()
            AddButton(show && !sheet.isFull, true, { nav.open(Screen.AddFlight) }, Modifier.align(Alignment.BottomEnd).padding(end = Space.l, bottom = this@BoxWithConstraints.maxHeight * HOME_SHARE + Space.l))
            Floating(list, flights, nav, bottomInset, show && sheet.isFull)
        }
    }
}

@Composable
private fun HomeGlobe(upcoming: List<Flight>, featured: Flight?, now: Instant, loaded: Boolean, covered: PaddingValues, modifier: Modifier = Modifier) {
    val reduce = LocalReduceMotion.current
    fun view(f: Flight?) = GlobeCamera.fitting(f?.let { listOf(it.departure.airport.coord, it.arrival.airport.coord) }.orEmpty(), margin = 0.62)
    val globe = rememberGlobeState(view(featured))
    // Back to your flight when it changes, and when you ask for it.
    LaunchedEffect(featured?.routeKey) { if (loaded) globe.goTo(view(featured), animate = !reduce) }
    val scene = remember(upcoming, featured, now) { flightScene(upcoming, featured, now) }
    Box(modifier.fillMaxSize()) {
        Globe(
            globe, scene, if (upcoming.isEmpty()) tr("Globe") else trCount(upcoming.size, "Globe with %@ flight", "Globe with %@ flights"), now,
            Modifier.fillMaxSize(), covered, idle = loaded && upcoming.isEmpty(),
        )
        if (featured != null) Recenter(globe, view(featured), Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(Space.s))
    }
}

/** Shown once the globe has been moved by hand. */
@Composable
fun Recenter(globe: GlobeState, home: GlobeCamera, modifier: Modifier = Modifier) {
    var asked by remember { mutableStateOf(0) }
    val reduce = LocalReduceMotion.current
    LaunchedEffect(asked) { if (asked > 0) globe.goTo(home, animate = !reduce) }
    AnimatedVisibility(globe.touched, modifier) { IconTap(Icons.Rounded.CenterFocusStrong, tr("Show the whole route"), { asked++ }, onMap = true) }
}

@Composable
private fun HomeHeader(state: FlightsState, now: Instant, flights: FlightsModel, nav: Navigator, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Column(modifier) {
        TabTitle(tr("My flights")) {
            if (state.refreshing) Box(Modifier.size(Space.touch).semantics { contentDescription = tr("Refreshing flights") }, Alignment.Center) {
                CircularProgressIndicator(Modifier.size(20.dp), color = c.sky, strokeWidth = 2.dp)
            } else if (state.flights.isNotEmpty()) IconTap(Icons.Rounded.Refresh, tr("Refresh flights"), flights::refresh)
            IconTap(Icons.Rounded.Settings, tr("Settings"), { nav.open(Screen.Settings) })
        }
        val checked = state.lastRefresh
        if (state.source.hasKey && checked != null && state.flights.any { !it.isSample }) Text(
            "${state.source.name} · ${tr("Checked %@", Fmt.ago(checked, now))}",
            Modifier.padding(start = Space.edge, bottom = Space.s), style = MaterialTheme.typography.bodySmall, color = c.muted,
        )
    }
}

@Composable
private fun FlightList(
    state: FlightsState, home: HomeList, now: Instant, flights: FlightsModel, nav: Navigator, actions: FlightActions, list: LazyListState, bottomInset: Dp, selected: String?,
) {
    var allPast by rememberSaveable { mutableStateOf(false) }
    // Only a flight added while the list is on screen makes an entrance.
    val known = remember(state.loaded) { state.flights.mapTo(mutableSetOf()) { it.id } }
    LazyColumn(Modifier.fillMaxSize(), list, contentPadding = PaddingValues(start = Space.edge, end = Space.edge, top = Space.xs, bottom = bottomInset + 96.dp)) {
        if (!state.loaded) { item { LoadingList() }; return@LazyColumn }
        state.problem?.let { problem -> item(key = "problem") { ProblemNotice(problem, flights, nav, Modifier.padding(bottom = Space.m)) } }
        if (state.settings.sampleTrips && state.flights.any { it.isSample }) item(key = "sample") { SampleNotice(flights, Modifier.padding(bottom = Space.s)) }

        if (state.flights.isEmpty()) {
            item(key = "empty") {
                EmptyState(
                    Icons.Rounded.FlightTakeoff, tr("No flights yet"), tr("Add a flight and Contrail follows it for you: the gate, delays, where the plane is and when it lands."),
                    action = tr("Add a flight"), onAction = { nav.open(Screen.AddFlight) },
                    second = tr("Try a sample trip"), onSecond = { flights.updateSettings { it.copy(sampleTrips = true) } },
                )
            }
            return@LazyColumn
        }
        val lead = home.featured
        if (lead != null) item(key = "next") { NextUpCard(lead, now, { actions.open(lead) }, connection = home.connections[lead.id]) }
        else if (home.days.isEmpty()) item(key = "nothing") { NothingAhead(nav) }

        for (day in home.days) flightGroup(day.key, day.title, day.flights, now, actions, known, selected, home.connections)
        if (home.past.isNotEmpty()) {
            val shown = if (allPast) home.past else home.past.take(PAST_SHOWN)
            flightGroup("past", tr("Past flights"), shown, now, actions, known, selected)
            if (home.past.size > PAST_SHOWN) item(key = "more") {
                SoftButton(tr(if (allPast) "Show less" else "Show all %@", home.past.size), { allPast = !allPast }, Modifier.fillMaxWidth().padding(top = Space.m))
            }
        }
    }
}

private fun LazyListScope.flightGroup(
    key: String, title: String, flights: List<Flight>, now: Instant, actions: FlightActions, known: MutableSet<String>, selected: String?, connections: Map<String, Connection> = emptyMap(),
) {
    item(key = "title/$key") { SectionTitle(title, Modifier.padding(start = Space.xs, top = Space.xl, bottom = Space.s)) }
    items(flights.size, key = { flights[it].id }, contentType = { "flight" }) { i ->
        val f = flights[i]
        val connection = connections[f.id]
        Entrance(f.id, known) {
            Column(Modifier.clip20(i, flights.size)) {
                FlightRow(f, now, actions, divided = i < flights.lastIndex && connection == null, selected = f.id == selected)
                if (connection != null) ConnectionLine(
                    connection,
                    Modifier.background(Contrail.colors.card).hairline(i < flights.lastIndex, Contrail.colors.line, start = 68.dp).padding(start = 68.dp, end = Space.l, bottom = 14.dp),
                )
            }
        }
    }
}

@Composable
private fun Entrance(id: String, known: MutableSet<String>, content: @Composable () -> Unit) {
    val reduce = LocalReduceMotion.current
    val shown = remember(id) { MutableTransitionState(id in known).apply { targetState = true } }
    known += id
    AnimatedVisibility(shown, enter = fadeIn(Motion.smooth(reduce)) + expandVertically(Motion.smooth(reduce))) { content() }
}

@Composable
private fun ProblemNotice(problem: FlightProblem, flights: FlightsModel, nav: Navigator, modifier: Modifier) {
    val key = problem.kind == FlightProblem.Kind.NoKey || problem.kind == FlightProblem.Kind.BadKey
    Notice(
        problem.message, modifier, offline = problem.kind == FlightProblem.Kind.Offline,
        action = if (key) tr("Open") else tr("Try again"), onAction = { if (key) nav.open(Screen.FlightData) else flights.refresh() },
    )
}

@Composable
fun SampleNotice(flights: FlightsModel, modifier: Modifier = Modifier) {
    Row(modifier.fillMaxWidth().heightIn(min = Space.touch), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        SampleBadge()
        Text(tr("Made-up trips to try out."), Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted)
        PillButton(tr("Turn off"), { flights.updateSettings { it.copy(sampleTrips = false) } }, quiet = true, description = tr("Turn off sample trips"))
    }
}

@Composable
private fun NothingAhead(nav: Navigator) {
    Column(Modifier.fillMaxWidth().padding(vertical = Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Text(tr("No upcoming flights"), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium, color = Contrail.colors.ink)
        Text(tr("Add the next one and it shows here with its gate and a countdown."), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted)
        SoftButton(tr("Add a flight"), { nav.open(Screen.AddFlight) }, icon = Icons.Rounded.Add)
    }
}

@Composable
private fun LoadingList() {
    Column(Modifier.semantics { contentDescription = tr("Loading") }, verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Skeleton(Modifier.fillMaxWidth().height(236.dp), Corner.card)
        Spacer(Modifier.height(Space.s))
        repeat(3) { Skeleton(Modifier.fillMaxWidth().height(84.dp)) }
    }
}

@Composable
private fun AddButton(show: Boolean, wide: Boolean, onClick: () -> Unit, modifier: Modifier) {
    val reduce = LocalReduceMotion.current
    AnimatedVisibility(show, modifier, enter = fadeIn(Motion.snappy(reduce)) + scaleIn(Motion.snappy(reduce), 0.8f), exit = fadeOut(Motion.snappy(reduce)) + scaleOut(Motion.snappy(reduce), 0.8f)) {
        ExtendedFloatingActionButton(
            text = { Text(tr("Add flight")) }, icon = { Icon(Icons.Rounded.Add, if (wide) null else tr("Add flight")) }, onClick = onClick,
            expanded = wide, containerColor = Contrail.colors.routeFill, contentColor = Color.White,
        )
    }
}

/** The add button, and the offer to undo a delete just above it. */
@Composable
private fun Floating(list: LazyListState, flights: FlightsModel, nav: Navigator, bottomInset: Dp, show: Boolean) {
    val c = Contrail.colors
    val messages = remember { SnackbarHostState() }
    val removed = JustRemoved.flight
    LaunchedEffect(removed) {
        if (removed == null) return@LaunchedEffect
        val answer = messages.showSnackbar(tr("%@ removed", removed.number), tr("Undo"), duration = SnackbarDuration.Long)
        if (answer == SnackbarResult.ActionPerformed) flights.restore(removed)
        if (JustRemoved.flight == removed) JustRemoved.flight = null
    }
    val atTop by remember(list) { derivedStateOf { list.firstVisibleItemIndex == 0 && list.firstVisibleItemScrollOffset < 40 } }
    Column(Modifier.fillMaxSize().padding(bottom = bottomInset), Arrangement.Bottom, Alignment.End) {
        AddButton(show, atTop, { nav.open(Screen.AddFlight) }, Modifier.padding(Space.l))
        SnackbarHost(messages) { Snackbar(it, containerColor = c.ink, contentColor = c.ground, actionColor = if (c.isDark) c.routeFill else ContrailColors.Dark.sky, shape = Corner.inner) }
    }
}
