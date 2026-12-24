package app.contrail.ui.flights

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.ui.kit.AirlineTile
import app.contrail.ui.kit.Countdown
import app.contrail.ui.kit.FlightPill
import app.contrail.ui.kit.GateTile
import app.contrail.ui.kit.LATE_MINUTES
import app.contrail.ui.kit.RollingText
import app.contrail.ui.kit.RouteArc
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.arrivalOffset
import app.contrail.ui.kit.clock
import app.contrail.ui.kit.spokenFlight
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.ContrailColors
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalColors
import app.contrail.ui.theme.Space
import java.time.Instant

private val night = Brush.linearGradient(listOf(Color(0xFF12243A), Color(0xFF0F3A4F)), Offset.Zero, Offset.Infinite)

/** The flight that matters now, readable from across the gate: where, how long, which gate. Night-coloured in both themes. */
@Composable
fun NextUpCard(f: Flight, now: Instant, onOpen: () -> Unit, modifier: Modifier = Modifier, connection: Connection? = null) {
    CompositionLocalProvider(LocalColors provides ContrailColors.Dark) {
        val c = Contrail.colors
        val big = LocalDensity.current.fontScale >= 1.4f
        Column(
            modifier.fillMaxWidth().clip(Corner.card).background(night).border(1.dp, Color.White.copy(alpha = 0.10f), Corner.card)
                .clickable(role = Role.Button, onClickLabel = tr("Open flight"), onClick = onOpen)
                .semantics(mergeDescendants = true) { contentDescription = spokenFlight(f, now) }
                .padding(Space.l),
            verticalArrangement = Arrangement.spacedBy(Space.m),
        ) {
            if (big) {
                Heading(f)
                FlightPill(f, now)
            } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                Heading(f, Modifier.weight(1f))
                FlightPill(f, now)
            }
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                    Text(f.departure.airport.code, style = Contrail.type.code, color = c.ink, maxLines = 1)
                    val spot = FlightClock.position(f, now)
                    RouteArc(FlightClock.gateProgress(f, now).toFloat(), c.route, Color.White, Modifier.weight(1f), hollow = FlightClock.phase(f, now) == FlightPhase.EnRoute && !spot.isLive)
                    Text((f.divertedTo ?: f.arrival.airport).code, style = Contrail.type.code, color = c.ink, maxLines = 1)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                    End(f.departure, null, Modifier.weight(1f), Alignment.Start)
                    End(f.arrival, arrivalOffset(f), Modifier.weight(1f), Alignment.End)
                }
            }
            val gate = gateNow(f, now)
            if (big) {
                Next(f, now)
                gate?.let { GateTile(it.gate.orEmpty(), it.terminal) }
            } else Row(verticalAlignment = Alignment.Bottom) {
                Next(f, now, Modifier.weight(1f))
                gate?.let { GateTile(it.gate.orEmpty(), it.terminal) }
            }
            if (connection != null) ConnectionLine(connection)
        }
    }
}

/** The end of the flight whose gate you need next, when that gate is known. */
fun gateNow(f: Flight, now: Instant): Endpoint? {
    val phase = FlightClock.phase(f, now)
    if (phase == FlightPhase.Cancelled || phase == FlightPhase.Diverted) return null
    return (if (phase.hasDeparted) f.arrival else f.departure).takeIf { !it.gate.isNullOrBlank() }
}

@Composable
private fun Heading(f: Flight, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Row(modifier, verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        AirlineTile(f.airlineIata, size = 36.dp)
        Column {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(f.number, style = Contrail.type.small, color = c.ink, maxLines = 1)
                if (f.isSample) SampleBadge()
            }
            if (f.airlineName.isNotBlank()) Text(f.airlineName, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
    }
}

@Composable
private fun End(end: Endpoint, offset: String?, modifier: Modifier, side: Alignment.Horizontal) {
    val c = Contrail.colors
    Column(modifier, horizontalAlignment = side) {
        Row(horizontalArrangement = Arrangement.spacedBy(4.dp)) {
            RollingText(clock(end), Contrail.type.small, if (end.delayMinutes >= LATE_MINUTES) c.warn else c.ink)
            if (offset != null) Text(offset, style = Contrail.type.tiny, color = c.muted)
        }
        Text(end.airport.place, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
    }
}

@Composable
private fun Next(f: Flight, now: Instant, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val next = FlightClock.nextMilestone(f, now)
    Column(modifier) {
        Text(next?.label ?: tr("Arrived"), style = MaterialTheme.typography.bodyMedium, color = c.muted)
        Box {
            if (next != null) Countdown(next.at, Contrail.type.hero, c.ink)
            else Text(Fmt.ago(f.arrival.best, now), style = Contrail.type.time, color = c.ink)
        }
    }
}
