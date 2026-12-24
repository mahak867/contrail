package app.contrail.ui.flights

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightNumber
import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.LookupResult
import app.contrail.core.i18n.tr
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.ui.kit.AirlineTile
import app.contrail.ui.kit.Airlines
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.DayStrip
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.Field
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LocalClock
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.arrivalOffset
import app.contrail.ui.kit.clock
import app.contrail.ui.kit.routeName
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.ZoneId

/** A flight by its number and day. With no way to look it up, or no answer, the same screen takes it from the ticket. */
@Composable
fun AddFlightScreen(flights: FlightsModel, nav: Navigator, startNumber: String = "", startByHand: Boolean = false) {
    val c = Contrail.colors
    val state by flights.state.collectAsState()
    val clock = LocalClock.current
    val device = LocalDevice.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val reduce = LocalReduceMotion.current
    val today = remember { clock().atZone(ZoneId.systemDefault()).toLocalDate() }
    var number by rememberSaveable { mutableStateOf(startNumber) }
    var dayKey by rememberSaveable { mutableStateOf(today.toString()) }
    val day = LocalDate.parse(dayKey)
    var byHand by rememberSaveable { mutableStateOf(startByHand) }
    var result by remember { mutableStateOf<LookupResult?>(null) }
    var looking by remember { mutableStateOf<Job?>(null) }
    val parsed = remember(number) { FlightNumber.parse(number) }
    val canLookUp = state.source.canLookUp

    fun find() {
        if (parsed == null || !canLookUp) return
        focus.clearFocus()
        looking?.cancel()
        result = null
        looking = scope.launch { try { result = flights.lookUp(number, day) } finally { looking = null } }
    }
    // An answer for another number or day must not stay under the new one.
    fun changed() { looking?.cancel(); looking = null; result = null }

    val start = remember { FocusRequester() }
    LaunchedEffect(Unit) { if (number.isEmpty()) runCatching { start.requestFocus() } }

    Column(Modifier.fillMaxSize().background(c.sheet).statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        ScreenBar(tr("Add a flight"), { nav.back() }, Modifier.widthIn(max = Space.reading))
        Column(
            Modifier.widthIn(max = Space.reading).fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(bottom = Space.xl).navigationBarsPadding().animateContentSize(Motion.smooth(reduce)),
            verticalArrangement = Arrangement.spacedBy(Space.l),
        ) {
            val side = Modifier.padding(horizontal = Space.edge)
            Column(side.padding(top = Space.xs), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Field(
                    tr("Flight number"), number, { number = it.uppercase().take(9); changed() }, Modifier.focusRequester(start), hint = "BA 117", style = Contrail.type.time,
                    options = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrect = false, imeAction = if (canLookUp) ImeAction.Search else ImeAction.Done),
                    actions = KeyboardActions(onSearch = { find() }, onDone = { focus.clearFocus() }),
                    trailing = if (number.isEmpty()) null else { { IconTap(Icons.Rounded.Close, tr("Clear"), { number = ""; changed() }, tint = c.muted) } },
                )
                val airline = remember(number, state.flights) { Airlines.name(number, state.flights) }
                val wrong = number.count { it.isLetterOrDigit() } >= 5 && parsed == null
                Text(
                    when {
                        airline != null && parsed != null -> "$airline ${parsed.number}"
                        wrong -> tr("That doesn't look like a flight number. It's an airline code and a number, like BA 117.")
                        else -> tr("Airline code and number, like BA 117")
                    },
                    Modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = MaterialTheme.typography.bodyMedium, color = if (wrong) c.bad else if (airline != null) c.ink else c.muted,
                )
            }
            DayStrip(tr("Day it leaves"), day, today, { dayKey = it.toString(); changed() })

            val sample = state.flights.firstOrNull { it.isSample && parsed != null && FlightNumber.compact(it.number) == FlightNumber.compact(number) }
            if (sample != null) Notice(tr("%@ is one of your sample trips. It's made up, and it's in your list already.", sample.number), side, tint = c.sky)

            if (byHand) {
                ManualForm(number, day, flights, { device.tap(Device.Tap.Success); nav.back() }, side)
                if (canLookUp) SoftButton(tr("Look it up instead"), { byHand = false }, side.fillMaxWidth(), Icons.Rounded.Search)
            } else if (!canLookUp) {
                NoKey({ byHand = true }, { nav.open(Screen.FlightData) }, side)
            } else {
                // Once there is an answer, adding it is the main thing to do.
                if (result is LookupResult.Found) SoftButton(tr("Search again"), ::find, side.fillMaxWidth(), Icons.Rounded.Search)
                else PrimaryButton(tr("Find flight"), ::find, side.fillMaxWidth(), Icons.Rounded.Search, enabled = parsed != null, busy = looking != null)
                if (looking != null) Skeleton(side.fillMaxWidth().height(168.dp).semantics { contentDescription = tr("Searching") }, Corner.card)
                when (val r = result) {
                    is LookupResult.Found -> Column(side, verticalArrangement = Arrangement.spacedBy(Space.m)) {
                        if (r.flights.size > 1) Text(tr("%@ makes %@ flights that day. Which one is yours?", FlightNumber.display(number), r.flights.size), style = MaterialTheme.typography.bodyMedium, color = c.ink)
                        for (f in r.flights) FoundCard(f, mine = state.flights.firstOrNull { same(it, f) }, onOpen = { nav.replace(Screen.FlightDetail(it.id)) }) {
                            flights.add(f)
                            device.tap(Device.Tap.Success)
                            nav.replace(Screen.FlightDetail(f.id))
                        }
                    }
                    is LookupResult.Failed -> Trouble(r.problem, day, today, ::find, { nav.open(Screen.FlightData) }, side)
                    null -> Unit
                }
                if (result != null || looking == null) SoftButton(tr("Add it by hand"), { byHand = true }, side.fillMaxWidth(), Icons.Rounded.Edit)
            }
        }
    }
}

private fun same(a: Flight, b: Flight): Boolean = FlightNumber.compact(a.number) == FlightNumber.compact(b.number) &&
    a.departure.airport.code == b.departure.airport.code && a.departure.scheduled == b.departure.scheduled

/** Nothing to look flights up with yet: said plainly, with both ways on. */
@Composable
private fun NoKey(onByHand: () -> Unit, onKey: () -> Unit, modifier: Modifier) {
    val c = Contrail.colors
    ContrailCard(modifier) {
        Text(tr("Contrail can't look flights up yet"), style = MaterialTheme.typography.titleMedium, color = c.ink)
        Text(
            tr("Live times and gates come from AeroDataBox, and need your own key. Without one, type the flight from your ticket and Contrail counts down and reminds you."),
            style = MaterialTheme.typography.bodyMedium, color = c.muted,
        )
        PrimaryButton(tr("Add it by hand"), onByHand, Modifier.fillMaxWidth(), Icons.Rounded.Edit)
        SoftButton(tr("Add a flight-data key"), onKey, Modifier.fillMaxWidth(), Icons.Rounded.Key)
    }
}

@Composable
private fun Trouble(problem: FlightProblem, day: LocalDate, today: LocalDate, onRetry: () -> Unit, onKey: () -> Unit, modifier: Modifier) {
    val key = problem.kind == FlightProblem.Kind.NoKey || problem.kind == FlightProblem.Kind.BadKey
    Column(modifier.semantics { liveRegion = LiveRegionMode.Polite }, verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Notice(
            problem.message, offline = problem.kind == FlightProblem.Kind.Offline,
            action = when { problem.kind == FlightProblem.Kind.NotFound -> null; key -> tr("Open"); else -> tr("Try again") }, onAction = if (key) onKey else onRetry,
        )
        if (problem.kind == FlightProblem.Kind.NotFound) Text(
            if (day > today.plusDays(9)) tr("Airlines often publish a flight's details only a few days ahead. Try again closer to the day, or add it by hand.")
            else tr("Check the number and the date on your ticket. The date is the one at the airport it leaves from."),
            style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted,
        )
    }
}

@Composable
private fun FoundCard(f: Flight, mine: Flight?, onOpen: (Flight) -> Unit, onAdd: () -> Unit) {
    val c = Contrail.colors
    val big = LocalDensity.current.fontScale >= 1.4f
    ContrailCard {
        Row(horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
            AirlineTile(f.airlineIata)
            Column(Modifier.weight(1f)) {
                Text(routeName(f), style = MaterialTheme.typography.titleMedium, color = c.ink)
                Text("${f.number} · ${f.airlineName}", style = MaterialTheme.typography.bodyMedium, color = c.muted)
            }
        }
        if (big) { FoundEnd(f.departure, null, Alignment.Start); FoundEnd(f.arrival, arrivalOffset(f), Alignment.Start) }
        else Row {
            FoundEnd(f.departure, null, Alignment.Start)
            Box(Modifier.weight(1f))
            FoundEnd(f.arrival, arrivalOffset(f), Alignment.End)
        }
        f.operatingNumber?.let { Text(tr("Operated as %@", it), style = MaterialTheme.typography.bodySmall, color = c.muted) }
        if (mine != null) SoftButton(tr("Already in your flights"), { onOpen(mine) }, Modifier.fillMaxWidth())
        else PrimaryButton(tr("Add to my flights"), onAdd, Modifier.fillMaxWidth())
    }
}

@Composable
private fun FoundEnd(end: Endpoint, offset: String?, side: Alignment.Horizontal) {
    val c = Contrail.colors
    Column(Modifier.semantics(mergeDescendants = true) {}, horizontalAlignment = side) {
        Row(horizontalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text(clock(end), style = Contrail.type.time, color = c.ink, maxLines = 1)
            if (offset != null) Text(offset, style = Contrail.type.small, color = c.muted)
        }
        Text("${end.airport.code} · ${Fmt.day(end.best, end.airport.zone)}", style = MaterialTheme.typography.bodySmall, color = c.muted)
        end.terminal?.let { Text(tr("Terminal %@", it), style = MaterialTheme.typography.bodySmall, color = c.muted) }
    }
}
