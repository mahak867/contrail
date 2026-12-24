package app.contrail.ui.kit

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AltRoute
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material.icons.rounded.FlightLand
import androidx.compose.material.icons.rounded.FlightTakeoff
import androidx.compose.material.icons.rounded.Schedule
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.Fmt
import app.contrail.core.geo.GeoMath
import app.contrail.core.i18n.tr
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.ui.globe.GlobeMark
import app.contrail.ui.globe.GlobePlane
import app.contrail.ui.globe.GlobeRoute
import app.contrail.ui.globe.GlobeScene
import app.contrail.ui.globe.planeShape
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.ContrailColors
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import java.time.Duration
import java.time.Instant

// What every screen says about a flight in the same words, colours and shapes.

/** Late enough to say so. */
const val LATE_MINUTES = 5

class StatusLook(val text: String, val spoken: String, val icon: ImageVector, val tint: (ContrailColors) -> Color)

/** The one status that matters most now: what went wrong, else how late, else the phase. */
fun statusLook(f: Flight, now: Instant): StatusLook {
    val phase = FlightClock.phase(f, now)
    fun look(icon: ImageVector, text: String = phase.label, spoken: String = text, tint: (ContrailColors) -> Color) = StatusLook(text, spoken, icon, tint)
    return when (phase) {
        FlightPhase.Cancelled -> look(Icons.Rounded.Cancel) { it.bad }
        FlightPhase.Diverted -> look(Icons.Rounded.AltRoute) { it.warn }
        FlightPhase.TaxiOut -> look(Icons.Rounded.FlightTakeoff) { it.sky }
        FlightPhase.EnRoute -> look(Icons.Rounded.Flight) { it.sky }
        FlightPhase.Landed, FlightPhase.Arrived -> look(Icons.Rounded.FlightLand) { it.ok }
        FlightPhase.Boarding -> look(Icons.Rounded.FlightTakeoff) { it.sky }
        FlightPhase.GateClosed -> look(Icons.Rounded.FlightTakeoff) { it.warn }
        else -> {
            val late = f.departure.delayMinutes
            when {
                late >= LATE_MINUTES -> look(Icons.Rounded.Schedule, Fmt.delay(late), tr("%@ late", spokenDuration(late))) { it.warn }
                // A flight typed by hand has nobody saying it is on time.
                f.source == FlightSource.Manual -> look(Icons.Rounded.Schedule) { it.muted }
                else -> look(Icons.Rounded.CheckCircle, tr("On time")) { it.ok }
            }
        }
    }
}

@Composable
fun FlightPill(f: Flight, now: Instant, modifier: Modifier = Modifier) {
    val look = statusLook(f, now)
    StatusPill(look.text, look.tint(Contrail.colors), look.icon, modifier, look.spoken)
}

fun spokenDuration(minutes: Int): String {
    val h = minutes / 60
    val m = minutes % 60
    val hours = if (h == 1) tr("1 hour") else tr("%@ hours", h)
    val rest = if (m == 1) tr("1 minute") else tr("%@ minutes", m)
    return if (h == 0) rest else if (m == 0) hours else "$hours $rest"
}

fun routeName(f: Flight): String = tr("%@ to %@", f.departure.airport.place, f.arrival.airport.place)

fun clock(end: Endpoint, at: Instant = end.best): String = Fmt.time(at, end.airport.zone)

/** "+1" when it lands on another date than it left. */
fun arrivalOffset(f: Flight): String? = Fmt.dayOffset(f.departure.best, f.departure.airport.zone, f.arrival.best, f.arrival.airport.zone)

/** What is next, short enough for a row: "Lands in 3h 55m". */
fun nextLine(f: Flight, now: Instant): String {
    val next = FlightClock.nextMilestone(f, now)
    return when {
        FlightClock.phase(f, now) == FlightPhase.Cancelled -> tr("Contact the airline")
        FlightClock.phase(f, now) == FlightPhase.Diverted -> f.divertedTo?.let { tr("Diverted to %@", it.place) } ?: tr("Diverted")
        next == null && Duration.between(f.arrival.best, now) >= Duration.ofHours(24) -> {
            val zone = f.arrival.airport.zone
            val thisYear = f.arrival.best.atZone(zone).year == now.atZone(zone).year
            if (thisYear) Fmt.day(f.arrival.best, zone) else Fmt.dayYear(f.arrival.best, zone)
        }
        next == null -> tr("Arrived %@", Fmt.relative(f.arrival.best, now))
        Duration.between(now, next.at) >= Duration.ofHours(24) -> tr("Departs %@", Fmt.day(f.departure.best, f.departure.airport.zone))
        else -> "${next.label} ${Fmt.duration(Duration.between(now, next.at))}"
    }
}

/** A flight as one sentence for TalkBack. */
fun spokenFlight(f: Flight, now: Instant): String = listOfNotNull(
    if (f.isSample) tr("Sample data") else null,
    tr("Flight %@, %@ to %@, %@", f.number, f.departure.airport.place, f.arrival.airport.place, statusLook(f, now).spoken),
    tr("Departs %@", clock(f.departure)), tr("Arrives %@", clock(f.arrival)),
    nextLine(f, now),
).joinToString(". ")

/** Text a friend can read. The seat and booking code are left out on purpose. */
fun shareText(f: Flight, now: Instant): String = buildString {
    val out = f.departure
    val into = f.arrival
    append("${f.number} ${out.airport.code} → ${into.airport.code}\n")
    append(statusLook(f, now).text).append(" · ").append(nextLine(f, now)).append('\n')
    append(tr("Departs %@ %@ %@", clock(out), Fmt.zoneLabel(out.best, out.airport.zone, out.airport.place), Fmt.day(out.best, out.airport.zone)))
    out.gate?.let { append(" · ").append(tr("Gate %@", it)) }
    append('\n').append(tr("Arrives %@ %@", clock(into), Fmt.zoneLabel(into.best, into.airport.zone, into.airport.place)))
    into.terminal?.let { append(" · ").append(tr("Terminal %@", it)) }
    into.baggageBelt?.let { append(" · ").append(tr("Bags belt %@", it)) }
    if (f.isSample) append('\n').append(tr("Sample data"))
}

/** "3:53:54" under a day, "1d 2h" from there. */
fun countdown(left: Duration): String {
    val s = maxOf(0, left.seconds)
    if (s >= 86_400) return tr("%@d %@h", s / 86_400, s % 86_400 / 3600)
    fun two(n: Long) = n.toString().padStart(2, '0')
    return if (s >= 3600) "${s / 3600}:${two(s % 3600 / 60)}:${two(s % 60)}" else "${s / 60}:${two(s % 60)}"
}

/** Counts down by itself, so nothing around it is drawn again each second. */
@Composable
fun Countdown(to: Instant, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    val now by rememberNow()
    val left = Duration.between(now, to)
    Text(countdown(left), modifier.clearAndSetSemantics { contentDescription = Fmt.duration(left) }, style = style, color = color, maxLines = 1, softWrap = false)
}

/** A value that rolls to its next one: a new gate, a new time. */
@Composable
fun RollingText(text: String, style: TextStyle, color: Color, modifier: Modifier = Modifier) {
    if (LocalReduceMotion.current) Text(text, modifier, style = style, color = color, maxLines = 1, softWrap = false)
    else AnimatedContent(text, modifier.animateContentSize()) { Text(it, style = style, color = color, maxLines = 1, softWrap = false) }
}

/** The way from one airport to the other as a low arc, flown up to [progress]. No [plane] for a flight that won't go. */
@Composable
fun RouteArc(progress: Float, color: Color, plane: Color?, modifier: Modifier = Modifier, hollow: Boolean = false) {
    val shown by animateFloatAsState(progress.coerceIn(0f, 1f), Motion.smooth(LocalReduceMotion.current))
    Canvas(modifier.fillMaxWidth().height(30.dp)) {
        val dot = 3.dp.toPx()
        val left = dot
        val width = size.width - 2 * dot
        val base = size.height - 6.dp.toPx()
        val lift = size.height - 16.dp.toPx()
        fun at(t: Float) = Offset(left + width * t, base - 4 * lift * t * (1 - t))
        fun trace(from: Float, to: Float) = androidx.compose.ui.graphics.Path().apply {
            for (i in 0..32) at(from + (to - from) * i / 32).let { if (i == 0) moveTo(it.x, it.y) else lineTo(it.x, it.y) }
        }
        val line = 2.dp.toPx()
        drawPath(trace(shown, 1f), color.copy(alpha = 0.45f), style = Stroke(line, cap = StrokeCap.Round, pathEffect = PathEffect.dashPathEffect(floatArrayOf(1f, line * 3))))
        if (shown > 0f) drawPath(trace(0f, shown), color, style = Stroke(line, cap = StrokeCap.Round))
        // The plane takes the place of the dot it stands on.
        if (shown > 0.06f || plane == null) drawCircle(color, dot, at(0f))
        if (shown < 0.94f || plane == null) drawCircle(color.copy(alpha = 0.6f), dot, at(1f))
        if (plane == null) return@Canvas
        val spot = at(shown.coerceIn(0.06f, 0.94f))
        val slope = 4 * lift * (1 - 2 * shown) / width
        translate(spot.x, spot.y) {
            rotate(90f - Math.toDegrees(kotlin.math.atan(slope).toDouble()).toFloat(), Offset.Zero) {
                drawPath(planeShape(0.95.dp.toPx()), plane, style = if (hollow) Stroke(1.5.dp.toPx()) else androidx.compose.ui.graphics.drawscope.Fill)
            }
        }
    }
}

/** What the globe draws for these flights, with [lead] in front. */
fun flightScene(flights: List<Flight>, lead: Flight?, now: Instant): GlobeScene {
    val shown = if (lead == null || flights.any { it.id == lead.id }) flights else flights + lead
    val planes = shown.mapNotNull { f ->
        val phase = FlightClock.phase(f, now)
        if (!phase.hasDeparted || phase.isFinished && f.id != lead?.id || phase == FlightPhase.Arrived) return@mapNotNull null
        val spot = FlightClock.position(f, now)
        val end = (f.divertedTo ?: f.arrival.airport).coord
        val at = if (spot.isLive || f.divertedTo == null) spot.coord else GeoMath.interpolate(f.departure.airport.coord, end, FlightClock.airProgress(f, now))
        val bearing = f.position?.trackDeg?.takeIf { spot.isLive } ?: GeoMath.bearing(at, end)
        GlobePlane(at, bearing, spot.isLive, if (spot.isLive) null else tr("Estimated"))
    }
    val ends = shown.filter { it.id != lead?.id }.flatMap { listOf(it.departure.airport, it.arrival.airport) }
    val strong = lead?.let { listOfNotNull(it.departure.airport, it.arrival.airport, it.divertedTo) }.orEmpty()
    return GlobeScene(
        routes = shown.sortedBy { it.id == lead?.id }.flatMap { f ->
            val quiet = f.id != lead?.id
            val from = f.departure.airport.coord
            val planned = GlobeRoute(from, f.arrival.airport.coord, FlightClock.airProgress(f, now), quiet)
            // A diverted flight is drawn to where it is going, with the way it should have gone behind it.
            f.divertedTo?.let { listOf(planned.copy(flown = 0.0, quiet = true), planned.copy(to = it.coord)) } ?: listOf(planned)
        },
        marks = (strong + ends).filter { it.lat != 0.0 || it.lon != 0.0 }.distinctBy { it.code }.map { GlobeMark(it.coord, it.code, strong = it in strong) },
        planes = planes,
    )
}

/** The flight just deleted, so whichever flight list shows next can offer to bring it back. */
object JustRemoved {
    var flight by mutableStateOf<Flight?>(null)
}
