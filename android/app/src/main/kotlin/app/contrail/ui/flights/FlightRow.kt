package app.contrail.ui.flights

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.NotificationsNone
import androidx.compose.material.icons.rounded.Share
import androidx.compose.material.icons.rounded.TransferWithinAStation
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithContent
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.i18n.tr
import app.contrail.core.model.AlertLevel
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.ui.kit.AirlineTile
import app.contrail.ui.kit.FlightPill
import app.contrail.ui.kit.LATE_MINUTES
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.arrivalOffset
import app.contrail.ui.kit.clock
import app.contrail.ui.kit.nextLine
import app.contrail.ui.kit.routeName
import app.contrail.ui.kit.spokenFlight
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space
import java.time.Instant

/** What can be done to a flight without opening it. */
class FlightActions(
    val open: (Flight) -> Unit,
    val share: (Flight) -> Unit,
    /** Null when there is no feed to post to. */
    val post: ((Flight) -> Unit)?,
    val setAlerts: (Flight, AlertLevel) -> Unit,
    val delete: (Flight) -> Unit,
)

@OptIn(ExperimentalFoundationApi::class)
@Composable
fun FlightRow(f: Flight, now: Instant, actions: FlightActions, modifier: Modifier = Modifier, shape: Shape = RoundedCornerShape(0.dp), divided: Boolean = false, selected: Boolean = false) {
    val c = Contrail.colors
    val big = LocalDensity.current.fontScale >= 1.4f
    var menu by remember { mutableStateOf(false) }
    Box(modifier.fillMaxWidth()) {
        Row(
            Modifier.fillMaxWidth().clip(shape).background(c.card)
                .then(if (selected) Modifier.background(c.route.copy(alpha = 0.12f)) else Modifier)
                .hairline(divided, c.line, start = 68.dp)
                .combinedClickable(
                    onClickLabel = tr("Open flight"), onLongClickLabel = tr("Flight actions"), onLongClick = { menu = true }, onClick = { actions.open(f) },
                )
                .semantics(mergeDescendants = true) {
                    contentDescription = spokenFlight(f, now)
                    this.selected = selected
                }
                .padding(horizontal = Space.l, vertical = 14.dp),
            horizontalArrangement = Arrangement.spacedBy(Space.m),
        ) {
            AirlineTile(f.airlineIata)
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                Row(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                    Text(routeName(f), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.ink, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    if (!big) FlightPill(f, now)
                }
                if (big) FlightPill(f, now)
                TimesLine(f, now)
                Row(horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
                    Text("${f.number} · ${nextLine(f, now)}", Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodySmall, color = c.muted)
                    if (f.isSample) SampleBadge()
                }
            }
        }
        FlightMenu(menu, { menu = false }, f, actions)
    }
}

/** "SFO 01:20 → ORD 06:46 +1": both on their own airport's clock. */
@Composable
private fun TimesLine(f: Flight, now: Instant) {
    val c = Contrail.colors
    val off = FlightClock.phase(f, now) == FlightPhase.Cancelled
    val text = buildAnnotatedString {
        fun time(value: String, late: Boolean) = withStyle(SpanStyle(color = if (off) c.muted else if (late) c.warn else c.ink, fontWeight = FontWeight.SemiBold)) { append(value) }
        append("${f.departure.airport.code} ")
        time(clock(f.departure), f.departure.delayMinutes >= LATE_MINUTES)
        append("  →  ${f.arrival.airport.code} ")
        time(clock(f.arrival), f.arrival.delayMinutes >= LATE_MINUTES)
        arrivalOffset(f)?.let { append(" $it") }
    }
    Text(text, style = MaterialTheme.typography.bodyMedium, color = c.muted)
}

@Composable
fun ConnectionLine(connection: Connection, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val tint = if (connection.tight) c.warn else c.muted
    Row(modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
        Icon(Icons.Rounded.TransferWithinAStation, null, Modifier.size(18.dp), tint = tint)
        Text(connection.text, style = MaterialTheme.typography.bodySmall, color = if (connection.tight) c.warn else c.muted)
    }
}

@Composable
private fun FlightMenu(open: Boolean, onClose: () -> Unit, f: Flight, actions: FlightActions) {
    val c = Contrail.colors
    var alerts by remember(open) { mutableStateOf(false) }
    @Composable
    fun item(text: String, icon: ImageVector?, tint: Color = c.ink, stay: Boolean = false, action: () -> Unit) = DropdownMenuItem(
        text = { Text(text, color = tint) }, onClick = { if (!stay) onClose(); action() }, modifier = Modifier.heightIn(min = Space.touch),
        leadingIcon = { if (icon != null) Icon(icon, null, tint = if (tint == c.ink) c.muted else tint) else Box(Modifier.size(24.dp)) },
    )
    DropdownMenu(open, onClose, Modifier.background(c.raised)) {
        if (alerts) {
            for (level in AlertLevel.entries) item(level.words, if (f.alerts == level) Icons.Rounded.Check else null) { actions.setAlerts(f, level) }
        } else {
            item(tr("Share flight"), Icons.Rounded.Share) { actions.share(f) }
            actions.post?.let { post -> item(tr("Post to feed"), Icons.Rounded.Edit) { post(f) } }
            item(tr("Alerts for this flight"), Icons.Rounded.NotificationsNone, stay = true) { alerts = true }
            item(tr("Delete flight"), Icons.Rounded.DeleteOutline, c.bad) { actions.delete(f) }
        }
    }
}

val AlertLevel.words: String
    get() = when (this) {
        AlertLevel.All -> tr("All alerts")
        AlertLevel.Important -> tr("Only urgent changes")
        AlertLevel.Off -> tr("No alerts")
    }

/** Corners for one row of a group that is drawn row by row in a lazy list. */
fun groupShape(index: Int, count: Int): RoundedCornerShape {
    val top = if (index == 0) 20.dp else 0.dp
    val bottom = if (index == count - 1) 20.dp else 0.dp
    return RoundedCornerShape(top, top, bottom, bottom)
}

fun Modifier.hairline(on: Boolean, color: Color, start: androidx.compose.ui.unit.Dp = 0.dp): Modifier = if (!on) this else drawWithContent {
    drawContent()
    val y = size.height - 0.5.dp.toPx()
    drawLine(color.copy(alpha = 0.7f), Offset(start.toPx(), y), Offset(size.width, y), 1.dp.toPx())
}

/** Rounds the outer corners of a group drawn row by row. */
fun Modifier.clip20(index: Int, count: Int): Modifier = clip(groupShape(index, count))
