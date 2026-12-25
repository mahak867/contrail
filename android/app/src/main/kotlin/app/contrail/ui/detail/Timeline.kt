package app.contrail.ui.detail

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.core.model.Airport
import app.contrail.core.model.Endpoint
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.FlightSource
import app.contrail.ui.globe.planeShape
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.LATE_MINUTES
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space
import java.time.Duration
import java.time.Instant

/** One moment of the flight, and how sure its time is, in a word. */
data class Moment(
    val label: String,
    /** Null for something with no time of its own, like the bags. */
    val at: Instant?,
    val airport: Airport,
    val sure: String?,
    val detail: String? = null,
    val late: Boolean = false,
    val done: Boolean = false,
    /** The plane is drawn between this one and the next. */
    val inTheAir: Boolean = false,
)

/** The flight from check-in to the bags. What isn't known is left out rather than shown empty. */
fun moments(f: Flight, now: Instant): List<Moment> {
    val out = f.departure
    val into = f.arrival
    val phase = FlightClock.phase(f, now)
    val scheduled = tr("Scheduled")
    val estimated = tr("Estimated")
    val actual = tr("Actual")
    fun sure(e: Endpoint) = if (e.actual != null) actual else if (e.revised != null && e.revised != e.scheduled) estimated else scheduled
    fun was(e: Endpoint) = if (e.delayMinutes in -4 until LATE_MINUTES) null else tr("was %@", Fmt.time(e.scheduled, e.airport.zone))
    fun place(e: Endpoint) = listOfNotNull(e.terminal?.let { tr("Terminal %@", it) }, e.gate?.let { tr("Gate %@", it) })
    fun otherDay(at: Instant, e: Endpoint) = if (Fmt.dayOffset(out.best, out.airport.zone, at, e.airport.zone) == null) null else Fmt.day(at, e.airport.zone)
    fun join(parts: List<String?>) = parts.filterNotNull().joinToString(" · ").ifEmpty { null }

    val boarding = FlightClock.boardingStart(f)
    val takeoff = FlightClock.takeoff(f)
    val landing = FlightClock.landing(f)
    val left = phase.hasDeparted
    val up = phase >= FlightPhase.EnRoute && left
    val down = phase == FlightPhase.Landed || phase == FlightPhase.Arrived
    return listOfNotNull(
        // Airlines open it a day ahead as a rule; nobody reports the moment itself.
        Moment(tr("Check-in opens"), FlightClock.checkInOpens(f), out.airport, tr("Usual time"), join(listOf(otherDay(FlightClock.checkInOpens(f), out), out.checkInDesk?.let { tr("Desk %@", it) })), done = now >= FlightClock.checkInOpens(f)),
        Moment(tr("Boarding"), boarding, out.airport, estimated, done = left || now >= boarding),
        Moment(tr("Leaves the gate"), out.best, out.airport, sure(out), join(listOf(was(out)) + place(out)), out.delayMinutes >= LATE_MINUTES, done = left),
        Moment(tr("Takeoff"), takeoff, out.airport, if (out.runway != null && up) actual else estimated, done = up, inTheAir = up && !down),
        Moment(tr("Landing"), landing, into.airport, if (into.runway != null && down) actual else estimated, otherDay(landing, into), done = down),
        Moment(tr("At the gate"), into.best, into.airport, sure(into), join(listOf(was(into)) + place(into)), into.delayMinutes >= LATE_MINUTES, done = phase == FlightPhase.Arrived),
        into.baggageBelt?.let { Moment(tr("Bags"), null, into.airport, null, tr("Belt %@", it), done = phase == FlightPhase.Arrived) },
    )
}

@Composable
fun TimelineCard(f: Flight, now: Instant, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val list = moments(f, now)
    val current = list.indexOfLast { it.done }
    ContrailCard(modifier) {
        SectionTitle(tr("Your flight, step by step"))
        Column {
            list.forEachIndexed { i, m ->
                if (i == 0 || list[i - 1].airport.code != m.airport.code) ClockName(m, first = i == 0, passed = i <= current)
                Step(m, first = i == 0, last = i == list.lastIndex, here = i == current, part = part(list, i, now), now = now)
            }
        }
        if (f.source == FlightSource.Manual) Text(tr("Worked out from the times you typed."), style = MaterialTheme.typography.bodySmall, color = c.muted)
    }
}

/** How much of the way from this step to the next is behind us. */
private fun part(list: List<Moment>, i: Int, now: Instant): Float {
    val next = list.getOrNull(i + 1) ?: return 0f
    if (!list[i].done) return 0f
    if (next.done) return 1f
    val from = list[i].at ?: return 0f
    val to = next.at ?: return 0f
    val whole = Duration.between(from, to).seconds
    return if (whole <= 0) 0f else (Duration.between(from, now).seconds.toFloat() / whole).coerceIn(0f, 0.92f)
}

private val RAIL = 24.dp

/** Whose clock the next times are on, said once where it changes. */
@Composable
private fun ClockName(m: Moment, first: Boolean, passed: Boolean) {
    val c = Contrail.colors
    val at = m.at ?: return
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min)) {
        Canvas(Modifier.width(RAIL).fillMaxHeight()) {
            if (!first) rail(c.route, if (passed) 1f else 0f, 0f, size.height)
        }
        val zone = Fmt.zoneLabel(at, m.airport.zone, m.airport.place)
        // "New York time" already names the city.
        Text(if (m.airport.place in zone) zone else "${m.airport.place} · $zone", Modifier.padding(bottom = Space.s, top = if (first) 0.dp else Space.xs), style = MaterialTheme.typography.bodySmall, color = c.muted)
    }
}

@Composable
private fun Step(m: Moment, first: Boolean, last: Boolean, here: Boolean, part: Float, now: Instant) {
    val c = Contrail.colors
    val time = m.at?.let { Fmt.time(it, m.airport.zone) }
    val spoken = listOfNotNull(m.label, time, m.sure, m.detail, if (m.done) tr("done") else null).joinToString(", ")
    Row(Modifier.fillMaxWidth().height(IntrinsicSize.Min).clearAndSetSemantics { contentDescription = spoken }) {
        Canvas(Modifier.width(RAIL).fillMaxHeight()) {
            val x = 6.dp.toPx()
            val y = 11.dp.toPx()
            if (!first) rail(c.route, if (m.done) 1f else 0f, 0f, y)
            if (!last) rail(c.route, part, y, size.height)
            val r = 5.dp.toPx()
            drawCircle(c.card, r + 2.dp.toPx(), Offset(x, y))
            if (m.done) drawCircle(c.route, r, Offset(x, y)) else drawCircle(c.muted, r - 1.dp.toPx(), Offset(x, y), style = Stroke(2.dp.toPx()))
            if (m.inTheAir) translate(x, y + (size.height - y) * part.coerceIn(0.48f, 0.9f)) {
                rotate(180f, Offset.Zero) {
                    val plane = planeShape(0.75.dp.toPx())
                    drawPath(plane, c.card, style = Stroke(5.dp.toPx()))
                    drawPath(plane, c.ink)
                }
            }
        }
        Row(Modifier.weight(1f).padding(bottom = if (last) 0.dp else if (m.inTheAir) 30.dp else 18.dp), horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            Column(Modifier.weight(1f)) {
                Text(m.label, style = MaterialTheme.typography.bodyLarge.copy(fontWeight = if (here) FontWeight.SemiBold else FontWeight.Normal), color = if (m.done && !here) c.muted else c.ink)
                if (m.detail != null) Text(m.detail, style = MaterialTheme.typography.bodySmall, color = c.muted)
            }
            Column(horizontalAlignment = Alignment.End) {
                if (time != null) Text(time, style = Contrail.type.small, color = if (m.late) c.warn else if (m.done && !here) c.muted else c.ink, maxLines = 1)
                if (m.sure != null) Text(m.sure, style = MaterialTheme.typography.bodySmall, color = c.muted)
            }
        }
    }
}

/** The line between two steps: solid where the flight has been, dashed ahead. */
private fun DrawScope.rail(color: Color, done: Float, from: Float, to: Float) {
    val x = 6.dp.toPx()
    val w = 2.dp.toPx()
    val split = from + (to - from) * done
    if (done < 1f) drawLine(color.copy(alpha = 0.4f), Offset(x, split), Offset(x, to), w, StrokeCap.Round, PathEffect.dashPathEffect(floatArrayOf(1f, w * 3)))
    if (done > 0f) drawLine(color, Offset(x, from), Offset(x, split), w, StrokeCap.Round)
}
