package app.contrail.ui.detail

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AddAPhoto
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.TravelExplore
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.FlightsState
import app.contrail.core.geo.GlobeCamera
import app.contrail.core.i18n.tr
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.core.plan.PlanModel
import app.contrail.ui.flights.Recenter
import app.contrail.ui.globe.Globe
import app.contrail.ui.globe.rememberGlobeState
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.JustRemoved
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.MapSheet
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.flightScene
import app.contrail.ui.kit.rememberMapSheetState
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.kit.routeName
import app.contrail.ui.kit.shareText
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.kit.Glyph
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch
import java.time.Instant

@Composable
fun FlightDetailScreen(id: String, flights: FlightsModel, plan: PlanModel, feedAvailable: Boolean, nav: Navigator) {
    val state by flights.state.collectAsState()
    // A flight just deleted stays drawn while its screen slides away.
    var last by remember(id) { mutableStateOf<Flight?>(null) }
    val f = state.flights.firstOrNull { it.id == id } ?: last
    LaunchedEffect(f) { last = f }
    if (f != null) FlightPane(f, state, flights, plan, nav, feedAvailable, bottomInset = 0.dp, onBack = { nav.back() })
    else Column(Modifier.fillMaxSize().statusBarsPadding()) {
        ScreenBar(tr("Flight"), { nav.back() })
        if (state.loaded) EmptyState(
            Icons.Rounded.TravelExplore, tr("This flight isn't in your list"), tr("It may have been deleted. Your other flights are where you left them."),
            Modifier.padding(top = Space.xl), action = tr("My flights"), onAction = { nav.back() },
        )
    }
}

private enum class Card { Trouble, RightNow, Changes, Forecast, Plane, Timeline, Yours, Alerts }

/** The cards a flight has now, the ones you need first on top. */
private fun cards(f: Flight, now: Instant): List<Card> {
    val phase = FlightClock.phase(f, now)
    val changes = Card.Changes.takeIf { f.events.any { it.kind != EventKind.Added } }
    // Nobody knows anything about the plane of a flight typed by hand.
    val plane = Card.Plane.takeIf { f.source != FlightSource.Manual }
    val forecast = Card.Forecast.takeIf { f.source != FlightSource.Manual && !phase.hasDeparted }
    return when (phase) {
        FlightPhase.Cancelled, FlightPhase.Diverted -> listOf(Card.Trouble, changes, Card.Yours, plane)
        FlightPhase.EnRoute -> listOf(Card.RightNow, Card.Timeline, changes, Card.Yours, plane)
        FlightPhase.Landed, FlightPhase.Arrived -> listOf(Card.Timeline, Card.Yours, plane, changes)
        FlightPhase.Boarding, FlightPhase.GateClosed, FlightPhase.TaxiOut -> listOf(Card.Yours, changes, Card.Timeline, forecast, plane)
        else -> listOf(changes, forecast, plane, Card.Yours, Card.Timeline)
    }.filterNotNull() + listOfNotNull(Card.Alerts.takeIf { phase != FlightPhase.Arrived })
}

/** One flight over its route on the globe: a screen of its own on a phone, the right half on a tablet. */
@Composable
fun FlightPane(
    f: Flight, state: FlightsState, flights: FlightsModel, plan: PlanModel, nav: Navigator, feedAvailable: Boolean, bottomInset: Dp, onBack: (() -> Unit)?, modifier: Modifier = Modifier,
) {
    val now by rememberNow(15_000)
    val planState by plan.state.collectAsState()
    val device = LocalDevice.current
    val scope = rememberCoroutineScope()
    val reduce = LocalReduceMotion.current
    val sheet = rememberMapSheetState()
    val view = GlobeCamera.fitting(listOfNotNull(f.departure.airport, f.arrival.airport, f.divertedTo).map { it.coord }, margin = 0.68)
    val globe = rememberGlobeState(view)
    LaunchedEffect(f.id, f.divertedTo?.code) { globe.goTo(view, animate = !reduce) }
    var checking by remember(f.id) { mutableStateOf(false) }
    val premium = { nav.open(Screen.Premium) }

    MapSheet(
        sheet, modifier = modifier, share = 0.62f,
        map = { covered ->
            val scene = remember(f, now) { flightScene(listOf(f), f, now) }
            Globe(globe, scene, tr("Map of %@", routeName(f)), now, Modifier.fillMaxSize(), covered)
        },
        bar = {
            Row(Modifier.fillMaxWidth().padding(Space.xs), horizontalArrangement = Arrangement.spacedBy(Space.xs), verticalAlignment = Alignment.CenterVertically) {
                if (onBack != null) IconTap(Glyph.Back, tr("Back"), onBack, onMap = true)
                Box(Modifier.weight(1f).padding(start = if (onBack == null) Space.m else 0.dp)) { PositionBadge(f, now) }
                Recenter(globe, view)
                if (feedAvailable) IconTap(Icons.Rounded.AddAPhoto, tr("Post to feed"), { nav.open(Screen.NewPost(f.id)) }, onMap = true)
                IconTap(Icons.Rounded.Share, tr("Share flight"), { device.shareText(shareText(f, now)) }, onMap = true)
            }
        },
        header = { FlightName(f, now) },
    ) {
        val list = remember(f.id) { LazyListState() }
        LazyColumn(
            Modifier.fillMaxSize().imePadding(), list,
            contentPadding = PaddingValues(start = Space.edge, end = Space.edge, bottom = bottomInset + Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m),
        ) {
            item(key = "lead") { FlightLead(f, now, Modifier.padding(bottom = Space.xs)) }
            // Only what went wrong with this flight; the list of flights shows the rest.
            state.problem?.takeIf { !f.isSample && f.source == FlightSource.Live }?.let { p ->
                item(key = "problem") { Notice(p.message, offline = p.kind == FlightProblem.Kind.Offline) }
            }
            for (card in cards(f, now)) item(key = card) {
                when (card) {
                    Card.Trouble -> TroubleCard(f)
                    Card.RightNow -> RightNowCard(f, now, state.settings.useMiles)
                    Card.Changes -> ChangesCard(f, now)
                    Card.Forecast -> ForecastCard(f.forecast, planState, premium)
                    Card.Plane -> PlaneCard(f, now, planState, premium)
                    Card.Timeline -> TimelineCard(f, now)
                    Card.Yours -> YourDetailsCard(f, { seat, code, notes -> flights.setDetails(f.id, seat, code, notes); device.tap(Device.Tap.Success) })
                    Card.Alerts -> AlertsCard(
                        f.alerts, on = state.settings.alertsOn && device.alertsAllowed.value,
                        onChange = { flights.setAlerts(f.id, it); device.tap() }, onFix = { nav.open(Screen.Alerts) },
                    )
                }
            }
            item(key = "source") {
                val check: (() -> Unit)? = if (f.source == FlightSource.Manual && !state.source.canLookUp) null else {
                    { checking = true; scope.launch { try { flights.refreshOne(f.id) } finally { checking = false } } }
                }
                SourceLine(f, now, checking, check.takeIf { !f.isSample })
            }
            item(key = "delete") {
                SoftButton(tr("Delete flight"), {
                    JustRemoved.flight = f
                    device.tap(Device.Tap.Warning)
                    flights.remove(f.id)
                    onBack?.invoke()
                }, Modifier.fillMaxWidth(), Icons.Rounded.DeleteOutline, tint = Contrail.colors.bad)
                Spacer(Modifier.navigationBarsPadding())
            }
        }
    }
}
