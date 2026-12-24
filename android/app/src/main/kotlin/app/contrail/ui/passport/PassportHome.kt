package app.contrail.ui.passport

import androidx.compose.foundation.clickable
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
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.background
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.FlightsState
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.Logbook
import app.contrail.core.geo.GlobeCamera
import app.contrail.core.geo.distanceKm
import app.contrail.core.i18n.tr
import app.contrail.core.i18n.trCount
import app.contrail.core.model.Flight
import app.contrail.core.plan.PlanModel
import app.contrail.core.plan.PremiumFeature
import app.contrail.ui.flights.Recenter
import app.contrail.ui.flights.SampleNotice
import app.contrail.ui.globe.Globe
import app.contrail.ui.globe.GlobeMark
import app.contrail.ui.globe.GlobeRoute
import app.contrail.ui.globe.GlobeScene
import app.contrail.ui.globe.rememberGlobeState
import app.contrail.ui.kit.Bar
import app.contrail.ui.kit.ChoiceChip
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LinkRow
import app.contrail.ui.kit.MapSheet
import app.contrail.ui.kit.RowGroup
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.TabTitle
import app.contrail.ui.kit.TopList
import app.contrail.ui.kit.rememberMapSheetState
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.kit.routeName
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Space
import java.time.Instant

private val TWO_PANES = 840.dp

/** Everywhere you have flown: every route on the globe, and what it adds up to. */
@Composable
fun PassportHome(flights: FlightsModel, plan: PlanModel, nav: Navigator, bottomInset: Dp) {
    val state by flights.state.collectAsState()
    val now by rememberNow(60_000)
    var year by rememberSaveable { mutableStateOf<Int?>(null) }
    val years = remember(state.flights, now) { Logbook.years(state.flights, now) }
    val book = remember(state.flights, now, year) { Logbook.of(state.flights, now, year?.takeIf { it in years }) }
    val content = @Composable { PassportList(book, years, year, { year = it }, state, flights, plan, nav, bottomInset) }
    val header = @Composable { TabTitle(tr("Passport")) { IconTap(Icons.Rounded.Settings, tr("Settings"), { nav.open(Screen.Settings) }) } }

    BoxWithConstraints(Modifier.fillMaxSize().background(Contrail.colors.sheet)) {
        if (maxWidth >= TWO_PANES) Row(Modifier.fillMaxSize()) {
            Column(Modifier.width(420.dp).fillMaxHeight().statusBarsPadding().padding(top = Space.s)) { header(); content() }
            FlownGlobe(book, now, state.loaded, PaddingValues(0.dp), Modifier.weight(1f).fillMaxHeight())
        } else MapSheet(rememberMapSheetState(), map = { covered -> FlownGlobe(book, now, state.loaded, covered) }, header = { header() }) { content() }
    }
}

@Composable
private fun FlownGlobe(book: Logbook, now: Instant, loaded: Boolean, covered: PaddingValues, modifier: Modifier = Modifier) {
    val reduce = LocalReduceMotion.current
    val ends = book.flights.flatMap { listOf(it.departure.airport, it.arrival.airport) }.filter { it.lat != 0.0 || it.lon != 0.0 }.distinctBy { it.code }
    val view = GlobeCamera.fitting(ends.map { it.coord }, margin = 0.8)
    val globe = rememberGlobeState(view)
    LaunchedEffect(view) { if (loaded) globe.goTo(view, animate = !reduce) }
    val scene = remember(book) {
        val routes = book.flights.distinctBy { setOf(it.departure.airport.code, it.arrival.airport.code) }
        GlobeScene(routes.map { GlobeRoute(it.departure.airport.coord, it.arrival.airport.coord, quiet = routes.size > 14) }, ends.map { GlobeMark(it.coord, it.code) })
    }
    Box(modifier.fillMaxSize()) {
        // Routes on both sides of the Earth only show if it turns.
        Globe(globe, scene, trCount(scene.routes.size, "Globe with the %@ route you have flown", "Globe with the %@ routes you have flown"), now, Modifier.fillMaxSize(), covered, idle = loaded && (ends.isEmpty() || view.zoom < 1))
        if (ends.isNotEmpty()) Recenter(globe, view, Modifier.align(Alignment.TopEnd).statusBarsPadding().padding(Space.s))
    }
}

@Composable
private fun PassportList(
    book: Logbook, years: List<Int>, year: Int?, onYear: (Int?) -> Unit, state: FlightsState, flights: FlightsModel, plan: PlanModel, nav: Navigator, bottomInset: Dp,
) {
    val premium by plan.state.collectAsState()
    val miles = state.settings.useMiles
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(bottom = bottomInset + Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
        val side = Modifier.padding(horizontal = Space.edge)
        if (!state.loaded) { item { Skeleton(side.fillMaxWidth().height(220.dp), Corner.card) }; return@LazyColumn }
        if (book.count == 0 && year == null) {
            item(key = "empty") {
                EmptyState(
                    Icons.Rounded.Public, tr("Your map starts empty"), tr("Every flight you finish draws its route here and adds to your distance, airports and countries. Past flights count too: add one by hand."),
                    action = tr("Add a flight"), onAction = { nav.open(Screen.AddFlight) },
                )
            }
            return@LazyColumn
        }
        if (book.isSample) item(key = "sample") { SampleNotice(flights, side) }
        if (years.size > 1) item(key = "years") { YearChips(years, year, onYear) }
        item(key = "totals") { Totals(book, miles, side.padding(top = Space.xs)) }
        book.longest?.let { f -> item(key = "longest") { Longest(f, miles, side) { nav.open(Screen.FlightDetail(f.id)) } } }
        if (book.airports.isNotEmpty()) item(key = "airports") {
            ContrailCard(side) { SectionTitle(tr("Top airports")); TopList(book.airports, detail = { it.detail }) }
        }
        if (book.airlines.isNotEmpty()) item(key = "airlines") {
            ContrailCard(side) { SectionTitle(tr("Top airlines")); TopList(book.airlines) }
        }
        item(key = "more") {
            RowGroup(side) {
                val locked = !premium.unlocked(PremiumFeature.DetailedStats)
                LinkRow(tr("More statistics"), { nav.open(Screen.Stats) }, icon = Icons.Rounded.BarChart, detail = tr("Delays, aircraft and months"), value = if (locked) tr("Premium") else null)
            }
        }
    }
}

@Composable
internal fun YearChips(years: List<Int>, year: Int?, onYear: (Int?) -> Unit) = LazyRow(
    Modifier.fillMaxWidth().selectableGroup(), contentPadding = PaddingValues(horizontal = Space.edge), horizontalArrangement = Arrangement.spacedBy(Space.s),
) {
    item { ChoiceChip(tr("All time"), year == null, { onYear(null) }) }
    items(years.size) { i -> ChoiceChip(years[i].toString(), year == years[i], { onYear(years[i]) }) }
}

/** The distance leads, against the way round the Earth; the counts stand under it. */
@Composable
private fun Totals(book: Logbook, miles: Boolean, modifier: Modifier) {
    val c = Contrail.colors
    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(Space.l)) {
        Column(Modifier.semantics(mergeDescendants = true) {}) {
            Text(Fmt.distance(book.distanceKm, miles), style = Contrail.type.hero, color = c.ink)
            val laps = book.earthLaps
            Text(
                if (laps >= 1) tr("That's %@ times around the Earth", Fmt.number(laps, 1)) else tr("That's %@% of the way around the Earth", (laps * 100).toInt()),
                style = MaterialTheme.typography.bodyMedium, color = c.muted,
            )
            Spacer(Modifier.height(Space.s))
            // The part of the lap you are on now.
            Bar((laps % 1).toFloat(), tint = c.route)
        }
        val hours = book.airborne.toMinutes() / 60.0
        val facts = listOf(
            tr("Flights") to book.count.toString(), tr("Hours") to Fmt.number(hours), tr("Airports") to book.airports.size.toString(), tr("Countries") to book.countries.size.toString(),
        )
        val across = if (LocalDensity.current.fontScale >= 1.4f) 2 else 4
        for (line in facts.chunked(across)) Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
            for ((k, v) in line) Column(Modifier.weight(1f).clearAndSetSemantics { contentDescription = "$k, $v" }) {
                Text(v, style = Contrail.type.time, color = c.ink, maxLines = 1)
                Text(k, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1)
            }
        }
    }
}

@Composable
private fun Longest(f: Flight, miles: Boolean, modifier: Modifier, onOpen: () -> Unit) {
    val c = Contrail.colors
    ContrailCard(modifier, onClick = onOpen) {
        SectionTitle(tr("Longest flight"))
        Column(Modifier.semantics(mergeDescendants = true) {}) {
            Text(routeName(f), style = MaterialTheme.typography.titleMedium, color = c.ink)
            Text("${Fmt.distance(f.distanceKm, miles)} · ${f.number} · ${Fmt.dayYear(f.departure.best, f.departure.airport.zone)}", style = MaterialTheme.typography.bodyMedium, color = c.muted)
        }
    }
}
