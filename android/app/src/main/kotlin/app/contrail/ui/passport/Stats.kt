package app.contrail.ui.passport

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material.icons.rounded.CalendarMonth
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material.icons.rounded.Route
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.Logbook
import app.contrail.core.i18n.tr
import app.contrail.core.i18n.trCount
import app.contrail.core.plan.PlanModel
import app.contrail.core.plan.PremiumFeature
import app.contrail.ui.detail.Facts
import app.contrail.ui.flights.SampleNotice
import app.contrail.ui.kit.Bar
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.MonthBars
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.TopList
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space
import java.time.Duration

/** The longer look at your flights. Part of Premium where plans are on. */
@Composable
fun StatsScreen(flights: FlightsModel, plan: PlanModel, nav: Navigator) {
    val state by flights.state.collectAsState()
    val premium by plan.state.collectAsState()
    val now by rememberNow(60_000)
    var year by rememberSaveable { mutableStateOf<Int?>(null) }
    val years = remember(state.flights, now) { Logbook.years(state.flights, now) }
    val book = remember(state.flights, now, year) { Logbook.of(state.flights, now, year?.takeIf { it in years }) }

    Column(Modifier.fillMaxSize().background(Contrail.colors.sheet).statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        ScreenBar(tr("Statistics"), { nav.back() }, Modifier.widthIn(max = Space.reading))
        if (!premium.unlocked(PremiumFeature.DetailedStats)) { Locked { nav.open(Screen.Premium) }; return@Column }
        LazyColumn(Modifier.widthIn(max = Space.reading).fillMaxSize(), contentPadding = PaddingValues(top = Space.xs, bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.m)) {
            val side = Modifier.padding(horizontal = Space.edge)
            if (book.count == 0 && year == null) {
                item { EmptyState(Icons.Rounded.BarChart, tr("Nothing to count yet"), tr("Your delays, aircraft and busiest months show here after your first finished flight."), action = tr("Add a flight"), onAction = { nav.open(Screen.AddFlight) }) }
                return@LazyColumn
            }
            if (book.isSample) item(key = "sample") { SampleNotice(flights, side) }
            if (years.size > 1) item(key = "years") { YearChips(years, year) { year = it } }
            item(key = "delays") { Punctuality(book, side) }
            item(key = "months") {
                ContrailCard(side) {
                    SectionTitle(if (year == null) tr("Flights by month, all years") else tr("Flights by month"))
                    MonthBars(book.months)
                }
            }
            if (book.aircraft.isNotEmpty()) item(key = "aircraft") { ContrailCard(side) { SectionTitle(tr("Aircraft")); TopList(book.aircraft, shown = 8) } }
            item(key = "routes") { ContrailCard(side) { SectionTitle(tr("Top routes")); TopList(book.routes, detail = { it.detail }) } }
            item { Spacer(Modifier.navigationBarsPadding()) }
        }
    }
}

@Composable
private fun Punctuality(book: Logbook, modifier: Modifier) {
    val c = Contrail.colors
    ContrailCard(modifier) {
        SectionTitle(tr("On time"))
        val share = book.onTimeShare
        val average = book.averageDelayMinutes
        if (share == null || average == null) {
            Text(tr("This fills in once Contrail has followed one of your flights live. Flights typed by hand have no real times to compare."), style = MaterialTheme.typography.bodyMedium, color = c.muted)
            return@ContrailCard
        }
        Column(Modifier.semantics(mergeDescendants = true) {}, verticalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text("${Math.round(share * 100)}%", style = Contrail.type.hero, color = c.ink)
            Text(trCount(book.timedFlights, "of %@ flight landed less than 15 minutes late", "of %@ flights landed less than 15 minutes late"), style = MaterialTheme.typography.bodyMedium, color = c.muted)
        }
        Bar(share.toFloat(), tint = c.ok)
        Facts(
            listOf(
                tr("Average delay") to Fmt.minutes(Math.round(average).toInt()),
                tr("Time lost to delays") to Fmt.duration(Duration.ofMinutes(book.totalDelayMinutes.toLong())),
            ),
            Modifier.padding(top = Space.xs),
        )
    }
}

/** What the page holds, in words: no made-up figures behind glass. */
@Composable
private fun Locked(onOpen: () -> Unit) {
    val c = Contrail.colors
    LazyColumn(Modifier.widthIn(max = Space.reading).fillMaxSize(), contentPadding = PaddingValues(Space.edge), verticalArrangement = Arrangement.spacedBy(Space.l)) {
        item { Text(tr("Your totals in Passport stay free. Premium adds the longer look:"), style = MaterialTheme.typography.bodyLarge, color = c.ink) }
        item {
            ContrailCard {
                Holds(Icons.Rounded.Schedule, tr("Delays"), tr("How often you landed on time, your average delay and the time you lost."))
                Holds(Icons.Rounded.CalendarMonth, tr("Months"), tr("When in the year you fly most."))
                Holds(Icons.Rounded.Flight, tr("Aircraft"), tr("Every type you have flown on, most flown first."))
                Holds(Icons.Rounded.Route, tr("Routes"), tr("The ones you keep going back to."))
            }
        }
        item { PrimaryButton(tr("See Premium"), onOpen, Modifier.fillMaxWidth()) }
    }
}

@Composable
private fun Holds(icon: ImageVector, title: String, text: String) = Row(Modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
    val c = Contrail.colors
    Icon(icon, null, Modifier.padding(top = 2.dp).size(22.dp), tint = c.sky)
    Column {
        Text(title, style = MaterialTheme.typography.bodyLarge, color = c.ink)
        Text(text, style = MaterialTheme.typography.bodyMedium, color = c.muted)
    }
}
