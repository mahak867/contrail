package app.contrail.ui.detail

import androidx.compose.animation.animateContentSize
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AltRoute
import androidx.compose.material.icons.rounded.Cancel
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.RadioButton
import androidx.compose.material3.RadioButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightClock
import app.contrail.core.flight.Fmt
import app.contrail.core.flight.PlaneHistory
import app.contrail.core.flight.detail
import app.contrail.core.geo.GeoMath
import app.contrail.core.i18n.tr
import app.contrail.core.model.AlertLevel
import app.contrail.core.model.Confidence
import app.contrail.core.model.DelayForecast
import app.contrail.core.model.EventKind
import app.contrail.core.model.Flight
import app.contrail.core.model.FlightPhase
import app.contrail.core.model.PlaneLeg
import app.contrail.core.plan.PlanState
import app.contrail.core.plan.PremiumFeature
import app.contrail.ui.flights.words
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.Field
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.KeyValue
import app.contrail.ui.kit.LATE_MINUTES
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PillButton
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.premium.PremiumLock
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.Duration
import java.time.Instant

private val bigText: Boolean @Composable get() = LocalDensity.current.fontScale >= 1.4f

/** Two or three facts side by side, or under each other when the letters are large. */
@Composable
internal fun Facts(facts: List<Pair<String, String>>, modifier: Modifier = Modifier) {
    if (bigText) Column(modifier, verticalArrangement = Arrangement.spacedBy(Space.m)) { for ((k, v) in facts) KeyValue(k, v) }
    else Column(modifier, verticalArrangement = Arrangement.spacedBy(Space.m)) {
        val across = if (facts.size == 3) 3 else 2
        for (line in facts.chunked(across)) Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            for ((k, v) in line) KeyValue(k, v, Modifier.weight(1f))
            repeat(across - line.size) { Box(Modifier.weight(1f)) }
        }
    }
}

/** Cancelled or diverted: what that means for you comes before anything else. */
@Composable
fun TroubleCard(f: Flight, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val cancelled = f.phase == FlightPhase.Cancelled
    val tint = if (cancelled) c.bad else c.warn
    Column(modifier.fillMaxWidth().clip(Corner.card).background(tint.copy(alpha = 0.12f)).padding(Space.l), verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Icon(if (cancelled) Icons.Rounded.Cancel else Icons.Rounded.AltRoute, null, Modifier.size(22.dp), tint = tint)
            Text(
                if (cancelled) tr("This flight won't fly") else f.divertedTo?.let { tr("Heading to %@ instead", it.place) } ?: tr("This flight is going to another airport"),
                style = MaterialTheme.typography.titleMedium, color = c.ink,
            )
        }
        val points = if (cancelled) listOf(
            tr("The airline has to offer you another flight or your money back. Its app is usually the fastest way to choose."),
            tr("Keep your booking code ready, and keep receipts for food and a hotel."),
        ) else listOf(
            tr("Stay with the crew's instructions. The airline arranges how you get to %@.", f.arrival.airport.place),
            tr("Times shown here may be out of date until the airline publishes new ones."),
        )
        for (p in points) Text(p, style = MaterialTheme.typography.bodyMedium, color = c.ink)
    }
}

/** What the plane is doing this minute. */
@Composable
fun RightNowCard(f: Flight, now: Instant, miles: Boolean, modifier: Modifier = Modifier) {
    val spot = FlightClock.position(f, now)
    val t = FlightClock.telemetry(f, now)
    val left = GeoMath.distanceKm(spot.coord, (f.divertedTo ?: f.arrival.airport).coord)
    ContrailCard(modifier) {
        SectionTitle(tr("In the air now"))
        val speed = t.speedKt * 1.852
        Facts(
            listOf(
                tr("Altitude") to tr("%@ ft", Fmt.number(Math.round(t.altitudeFt / 100) * 100.0)),
                tr("Ground speed") to if (miles) tr("%@ mph", Fmt.number(speed / 1.609344)) else tr("%@ km/h", Fmt.number(speed)),
                tr("Distance left") to Fmt.distance(left, miles),
            ),
        )
        Text(
            if (t.isEstimated) tr("Estimated along the planned route, because the plane has no recent signal.")
            else tr("Reported by %@", f.position?.source.orEmpty()),
            style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted,
        )
    }
}

/** Everything that moved since the flight was added, newest first. */
@Composable
fun ChangesCard(f: Flight, now: Instant, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    var all by rememberSaveable(f.id) { mutableStateOf(false) }
    val events = f.events.filter { it.kind != EventKind.Added }.sortedByDescending { it.at }
    ContrailCard(modifier.animateContentSize(Motion.smooth(LocalReduceMotion.current))) {
        SectionTitle(tr("What changed"))
        for (e in if (all) events else events.take(3)) Column(Modifier.semantics(mergeDescendants = true) {}) {
            Text(e.message, style = MaterialTheme.typography.bodyLarge, color = c.ink)
            Text(Fmt.ago(e.at, now), style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
        if (events.size > 3) PillButton(if (all) tr("Show less") else tr("Show all %@", events.size), { all = !all }, quiet = true)
    }
}

/** The plane itself, where it is coming from, and with Premium its day so far. */
@Composable
fun PlaneCard(f: Flight, now: Instant, plan: PlanState, onPremium: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val plane = f.aircraft
    val waiting = !FlightClock.phase(f, now).hasDeparted
    val inbound = f.inbound?.takeIf { waiting }
    ContrailCard(modifier) {
        SectionTitle(tr("Your plane"))
        if (plane?.model != null || plane?.registration != null) Facts(
            listOfNotNull(
                plane.model?.let { tr("Aircraft") to it },
                plane.registration?.let { tr("Registration") to it },
                plane.ageYears?.let { tr("Age") to if (it < 1.5) tr("%@ year", 1) else tr("%@ years", it.toInt()) },
                plane.seats?.let { tr("Seats") to it.toString() },
            ),
        ) else Text(tr("Aircraft not assigned yet. The incoming plane usually appears once the airline assigns a tail number."), style = MaterialTheme.typography.bodyMedium, color = c.muted)

        if (inbound != null) {
            Line()
            val leg = inbound.leg
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    if (leg.phase == FlightPhase.Arrived) tr("It's here, in from %@", leg.from.place) else tr("Coming from %@", leg.from.place),
                    style = MaterialTheme.typography.bodyLarge.copy(fontWeight = FontWeight.SemiBold), color = c.ink,
                )
                val time = Fmt.time(leg.arrival, leg.to.zone)
                val verb = when (leg.phase) {
                    FlightPhase.Arrived -> tr("Landed %@", time)
                    FlightPhase.EnRoute -> tr("In the air, lands %@", time)
                    else -> tr("Lands %@", time)
                }
                Text("${leg.number} · $verb", style = MaterialTheme.typography.bodyMedium, color = c.muted)
                LateText(leg.arrivalDelayMinutes)
            }
            if (plan.unlocked(PremiumFeature.PlaneHistory)) {
                if (inbound.earlier.isNotEmpty()) {
                    Line()
                    Text(tr("Before that"), style = MaterialTheme.typography.bodySmall, color = c.muted)
                    for (e in inbound.earlier.asReversed()) EarlierLeg(e)
                }
                PlaneHistory.sentence(inbound)?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = c.ink) }
            }
        }
        if (waiting && plane?.registration != null) PremiumLock(PremiumFeature.PlaneHistory, plan, onPremium)
    }
}

@Composable
private fun EarlierLeg(leg: PlaneLeg) {
    val c = Contrail.colors
    Row(Modifier.fillMaxWidth().semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            Text(tr("%@ to %@", leg.from.place, leg.to.place), style = MaterialTheme.typography.bodyMedium, color = c.ink)
            Text("${leg.number} · ${Fmt.time(leg.departure, leg.from.zone)} → ${Fmt.time(leg.arrival, leg.to.zone)}", style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
        LateText(leg.arrivalDelayMinutes)
    }
}

@Composable
private fun LateText(minutes: Int) {
    val c = Contrail.colors
    val late = minutes >= LATE_MINUTES
    Text(Fmt.delay(minutes), style = MaterialTheme.typography.bodyMedium.copy(fontWeight = FontWeight.SemiBold), color = if (late) c.warn else c.ok)
}

@Composable
internal fun Line() = Box(Modifier.fillMaxWidth().height(1.dp).background(Contrail.colors.line.copy(alpha = 0.7f)))

/** Our own guess at the delay, always called that, with what it is based on. */
@Composable
fun ForecastCard(forecast: DelayForecast?, plan: PlanState, onPremium: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    if (!plan.unlocked(PremiumFeature.EarlyWarnings)) { PremiumLock(PremiumFeature.EarlyWarnings, plan, onPremium, modifier); return }
    if (forecast == null) return
    ContrailCard(modifier) {
        SectionTitle(tr("Delay forecast"))
        val late = forecast.expectedMinutes >= 15
        Text(
            if (late) tr("About %@ late", Fmt.duration(Duration.ofMinutes(forecast.expectedMinutes.toLong()))) else tr("Likely on time"),
            style = Contrail.type.figure, color = if (late) c.warn else c.ok,
        )
        val names = listOf(tr("On time"), tr("15–29 min"), tr("30–59 min"), tr("60+ min"), tr("Cancelled"))
        val tints = listOf(c.ok, c.warn, c.warn, c.warn, c.bad)
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            forecast.buckets.take(5).forEachIndexed { i, share -> ShareBar(names[i], share.toFloat(), tints[i]) }
        }
        for (r in forecast.reasons) Text(r, style = MaterialTheme.typography.bodyMedium, color = c.ink)
        val sure = when (forecast.confidence) {
            Confidence.Low -> tr("Low confidence")
            Confidence.Medium -> tr("Medium confidence")
            Confidence.High -> tr("High confidence")
        }
        Text("${tr("Contrail's own estimate, not the airline's.")} $sure.", style = MaterialTheme.typography.bodySmall, color = c.muted)
    }
}

/** A name, a bar and its share. The bar is only a picture of the number beside it. */
@Composable
private fun ShareBar(name: String, share: Float, tint: Color) {
    val c = Contrail.colors
    val percent = Math.round(share * 100)
    val shown = if (percent == 0 && share > 0f) tr("under 1%") else "$percent%"
    val scale = LocalDensity.current.fontScale.coerceAtMost(2f)
    Row(Modifier.fillMaxWidth().clearAndSetSemantics { contentDescription = "$name, $shown" }, horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(name, Modifier.width(84.dp * scale), style = MaterialTheme.typography.bodySmall, color = c.muted)
        Box(Modifier.weight(1f).height(8.dp).clip(Corner.pill).background(c.raised)) {
            if (percent > 0) Box(Modifier.fillMaxWidth(share.coerceIn(0.02f, 1f)).height(8.dp).clip(Corner.pill).background(tint))
        }
        Text(shown, Modifier.width(44.dp * scale), style = Contrail.type.tiny, color = c.ink, textAlign = TextAlign.End, maxLines = 1)
    }
}

/** Your seat, code and notes. They are written to this phone and nowhere else. */
@Composable
fun YourDetailsCard(f: Flight, onSave: (seat: String, code: String, notes: String) -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val device = LocalDevice.current
    var editing by rememberSaveable(f.id) { mutableStateOf(false) }
    val empty = f.seat == null && f.bookingCode == null && f.notes == null
    ContrailCard(modifier.animateContentSize(Motion.smooth(LocalReduceMotion.current))) {
        SectionTitle(tr("Your details")) { if (!editing && !empty) PillButton(tr("Edit"), { editing = true }, icon = Icons.Rounded.Edit, quiet = true, description = tr("Edit seat, booking code and notes")) }
        if (editing) {
            var seat by rememberSaveable { mutableStateOf(f.seat.orEmpty()) }
            var code by rememberSaveable { mutableStateOf(f.bookingCode.orEmpty()) }
            var notes by rememberSaveable { mutableStateOf(f.notes.orEmpty()) }
            val capitals = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, autoCorrect = false, imeAction = ImeAction.Next)
            val seatField = @Composable { m: Modifier -> Field(tr("Seat"), seat, { seat = it.uppercase().take(5) }, m, hint = "14A", options = capitals) }
            val codeField = @Composable { m: Modifier -> Field(tr("Booking code"), code, { code = it.uppercase().take(12) }, m, hint = "K4TQ9Z", options = capitals) }
            if (bigText) { seatField(Modifier); codeField(Modifier) }
            else Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) { seatField(Modifier.weight(1f)); codeField(Modifier.weight(1.6f)) }
            Field(tr("Notes"), notes, { notes = it.take(500) }, hint = tr("Bag drop, who to call"), singleLine = false, options = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences))
            Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                SoftButton(tr("Cancel"), { editing = false }, Modifier.weight(1f))
                PrimaryButton(tr("Save"), { onSave(seat, code, notes); editing = false }, Modifier.weight(1f))
            }
        } else if (empty) SoftButton(tr("Add seat and booking code"), { editing = true }, Modifier.fillMaxWidth())
        else {
            val seat = f.seat?.let { s -> listOfNotNull(s, f.cabin).joinToString(" · ") }
            Row(horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
                if (seat != null) KeyValue(tr("Seat"), seat, Modifier.weight(1f))
                f.bookingCode?.let {
                    KeyValue(tr("Booking code"), it, Modifier.weight(1f), spoken = it.toList().joinToString(" "))
                    IconTap(Icons.Rounded.ContentCopy, tr("Copy booking code"), { device.copy(it); device.tap() }, tint = c.muted)
                }
            }
            f.notes?.let { KeyValue(tr("Notes"), it) }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.Lock, null, Modifier.size(14.dp), tint = c.muted)
            Text(tr("Stays on this phone. Never shared or posted."), style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
    }
}

@Composable
fun AlertsCard(level: AlertLevel, on: Boolean, onChange: (AlertLevel) -> Unit, onFix: () -> Unit, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    ContrailCard(modifier) {
        SectionTitle(tr("Alerts for this flight"))
        if (!on) Notice(tr("Alerts are off on this phone."), action = tr("Turn on"), onAction = onFix)
        Column(Modifier.selectableGroup()) {
            for (l in AlertLevel.entries) Row(
                Modifier.fillMaxWidth().clip(Corner.tile).selectable(l == level, role = Role.RadioButton) { onChange(l) }.heightIn(min = Space.touch),
                horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
            ) {
                RadioButton(l == level, null, colors = RadioButtonDefaults.colors(selectedColor = c.route, unselectedColor = c.muted))
                Column(Modifier.weight(1f).padding(vertical = 6.dp)) {
                    Text(l.words, style = MaterialTheme.typography.bodyLarge, color = c.ink)
                    Text(l.detail, style = MaterialTheme.typography.bodySmall, color = c.muted)
                }
            }
        }
    }
}

/** Who says so, and how long ago. */
@Composable
fun SourceLine(f: Flight, now: Instant, busy: Boolean, onCheck: (() -> Unit)?, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    val checked = f.lastUpdated
    val stale = checked != null && !FlightClock.phase(f, now).isFinished && Duration.between(checked, now) > Duration.ofHours(3)
    Row(modifier.fillMaxWidth().heightIn(min = Space.touch), horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
        val text = when {
            f.isSample -> tr("Sample data. This trip is made up, so you can look around.")
            onCheck == null -> tr("You typed this flight in, so its times don't update by themselves.")
            checked == null -> tr("%@ · Not checked yet", f.sourceName)
            stale -> "${f.sourceName} · ${tr("Last updated %@ ago, may be out of date", Fmt.duration(Duration.between(checked, now)))}"
            else -> tr("%@ · Checked %@", f.sourceName, Fmt.ago(checked, now))
        }
        Text(text, Modifier.weight(1f), style = MaterialTheme.typography.bodySmall, color = if (stale) c.warn else c.muted)
        if (onCheck != null) PillButton(if (busy) tr("Checking") else tr("Check now"), { if (!busy) onCheck() }, quiet = true)
    }
}
