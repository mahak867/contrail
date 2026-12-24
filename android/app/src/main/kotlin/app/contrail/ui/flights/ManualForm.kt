package app.contrail.ui.flights

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightNumber
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.ManualFlight
import app.contrail.core.geo.GeoMath
import app.contrail.core.i18n.tr
import app.contrail.core.model.Airport
import app.contrail.ui.kit.Airlines
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.Field
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.TimeField
import app.contrail.ui.kit.TypedTime
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.time.Duration
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import kotlin.math.abs

/**
 * The date it lands, worked out from both clocks: the one that makes the flight closest to how long that distance
 * takes. Whole days apart, so there is never a tie.
 */
internal fun arrival(from: Airport, to: Airport, departs: LocalDateTime, at: LocalTime): LocalDateTime {
    val usual = GeoMath.typicalBlockMinutes(GeoMath.distanceKm(from.coord, to.coord)).toLong()
    val left = departs.atZone(from.zone)
    return (-1L..2L).map { departs.toLocalDate().plusDays(it).atTime(at) }.filter { it.atZone(to.zone) > left }
        .minBy { abs(Duration.between(left, it.atZone(to.zone)).toMinutes() - usual) }
}

/** A flight typed from the ticket. Both times are the airport's own, as printed. */
@Composable
fun ManualForm(number: String, day: LocalDate, flights: FlightsModel, onAdded: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    var fromCode by rememberSaveable { mutableStateOf<String?>(null) }
    var toCode by rememberSaveable { mutableStateOf<String?>(null) }
    var out by remember { mutableStateOf(TypedTime()) }
    var into by remember { mutableStateOf(TypedTime()) }
    var airline by rememberSaveable { mutableStateOf("") }
    var problem by rememberSaveable { mutableStateOf<String?>(null) }
    val from = remember(fromCode) { fromCode?.let(flights::airport) }
    val to = remember(toCode) { toCode?.let(flights::airport) }
    val use24 = Fmt.clock24 ?: Fmt.uses24Hour()
    val known = remember(number) { Airlines.name(number, flights.state.value.flights) }
    val leaves = out.time(use24)?.let { day.atTime(it) }
    val lands = into.time(use24)?.let { at -> if (from != null && to != null && leaves != null && from.code != to.code) arrival(from, to, leaves, at) else null }
    val big = LocalDensity.current.fontScale >= 1.4f

    ContrailCard(modifier) {
        SectionTitle(tr("From your ticket"))
        AirportField(tr("From"), from, flights) { fromCode = it?.code; problem = null }
        AirportField(tr("To"), to, flights) { toCode = it?.code; problem = null }
        val outField = @Composable { m: Modifier -> TimeField(tr("Leaves"), out, { out = it; problem = null }, m, use24) }
        val inField = @Composable { m: Modifier -> TimeField(tr("Lands"), into, { into = it; problem = null }, m, use24) }
        if (big) { outField(Modifier); inField(Modifier) } else Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) { outField(Modifier.weight(1f)); inField(Modifier.weight(1f)) }
        Text(
            if (from != null && to != null && leaves != null && lands != null) {
                val start = leaves.atZone(from.zone).toInstant()
                val end = lands.atZone(to.zone).toInstant()
                tr("Lands %@. Gate to gate %@.", Fmt.day(end, to.zone), Fmt.duration(Duration.between(start, end)))
            } else tr("Type both times as printed. Each is local to its airport."),
            style = MaterialTheme.typography.bodySmall, color = c.muted,
        )
        if (FlightNumber.parse(number) != null && known == null) Field(
            tr("Airline (optional)"), airline, { airline = it.take(40) }, options = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
        )
        problem?.let { Notice(it) }
        PrimaryButton(tr("Add flight"), {
            if (from == null || to == null || leaves == null || lands == null) return@PrimaryButton
            problem = flights.addManual(ManualFlight(number, known ?: airline, from, to, leaves, lands))?.message
            if (problem == null) onAdded()
        }, Modifier.fillMaxWidth(), enabled = FlightNumber.parse(number) != null && from != null && to != null && leaves != null && (lands != null || from.code == to.code))
    }
}

/** Finds an airport by its code, city or name. Once picked it shows as one line that can be cleared. */
@Composable
private fun AirportField(label: String, picked: Airport?, flights: FlightsModel, onPick: (Airport?) -> Unit) {
    val c = Contrail.colors
    var query by rememberSaveable { mutableStateOf("") }
    val found by produceState(emptyList<Airport>(), query) {
        value = if (query.isBlank()) emptyList() else withContext(Dispatchers.Default) { flights.searchAirports(query, 5) }
    }
    Column {
        Field(
            label, picked?.let { "${it.code} · ${it.place}" } ?: query, { typed ->
                // Editing a picked airport starts a new search.
                query = if (picked != null) "" else typed.take(40)
                if (picked != null) onPick(null)
            },
            hint = tr("City, airport or code"), options = KeyboardOptions(capitalization = KeyboardCapitalization.Words, autoCorrect = false),
            trailing = if (picked == null && query.isEmpty()) null else { { IconTap(Icons.Rounded.Close, tr("Clear %@", label), { query = ""; onPick(null) }, tint = c.muted) } },
        )
        if (picked == null) for (a in found) Row(
            Modifier.fillMaxWidth().clickable(role = Role.Button) { onPick(a); query = "" }.heightIn(min = 52.dp).padding(horizontal = Space.s, vertical = Space.xs).semantics(mergeDescendants = true) {},
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(a.code, Modifier.widthIn(min = 44.dp), style = Contrail.type.small, color = c.ink, maxLines = 1)
            Column(Modifier.weight(1f)) {
                Text(a.place, style = MaterialTheme.typography.bodyMedium, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(a.name, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}
