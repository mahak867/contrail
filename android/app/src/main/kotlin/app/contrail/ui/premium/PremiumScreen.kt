package app.contrail.ui.premium

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.HourglassTop
import androidx.compose.material.icons.rounded.RadioButtonUnchecked
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.core.plan.PlanAnswer
import app.contrail.core.plan.PlanModel
import app.contrail.core.plan.PlanState
import app.contrail.core.plan.PlayOffer
import app.contrail.core.plan.PremiumFeature
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PillButton
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.Skeleton
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.SwitchRow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import java.time.Instant
import java.time.ZoneId

/** What Premium adds, what stays free, and the plan you have or can buy. Prices are Google Play's own words. */
@Composable
fun PremiumScreen(plan: PlanModel, nav: Navigator) {
    val c = Contrail.colors
    val state by plan.state.collectAsState()
    LaunchedEffect(Unit) { plan.refresh() }
    // At large text the offers scroll with the rest, or they would fill the screen.
    val pinned = LocalDensity.current.fontScale < 1.4f

    Column(Modifier.fillMaxSize().background(c.sheet).statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        ScreenBar(tr("Contrail Premium"), { nav.back() }, Modifier.widthIn(max = Space.reading))
        if (!state.enabled) return@Column
        // A payment that may still be collected has to be settled first, or a new plan would charge twice.
        val held = state.answer?.takeIf { !state.premium && it.state == "on_hold" }
        val sells = !state.premium && !state.pending && held == null
        LazyColumn(Modifier.widthIn(max = Space.reading).weight(1f).fillMaxWidth(), contentPadding = PaddingValues(start = Space.edge, end = Space.edge, top = Space.xs, bottom = Space.xl), verticalArrangement = Arrangement.spacedBy(Space.l)) {
            if (state.answer?.test == true) item(key = "test") { Notice(tr("Test mode. Nothing here costs real money."), tint = c.sky) }
            state.message?.let { m -> item(key = "message") { Notice(m, Modifier.semantics { liveRegion = LiveRegionMode.Polite }, tint = c.sky, action = tr("OK"), onAction = plan::clearMessage) } }
            if (state.pending) item(key = "pending") {
                Standing(Icons.Rounded.HourglassTop, c.warn, tr("Waiting for your payment"), tr("Google Play hasn't received it yet. Premium turns on by itself as soon as it does, and you can close this page."))
            }
            held?.let { a ->
                item(key = "held") {
                    Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
                        Standing(
                            Icons.Rounded.Warning, c.warn, tr("Premium is paused"),
                            if (a.source == "google") tr("Google Play couldn't take your last payment and may still try again. Update how you pay in Google Play, or cancel the plan there.")
                            else tr("Your last payment didn't go through and may still be collected. Update how you pay, or cancel, where you started this plan."),
                        )
                        if (a.source == "google") SoftButton(tr("Open Google Play"), plan::manage, Modifier.fillMaxWidth())
                    }
                }
            }
            state.answer?.takeIf { state.premium }?.let { a -> item(key = "yours") { YourPlan(a, plan) } }
            if (sells) item(key = "lead") {
                Text(tr("See a delay coming"), Modifier.semantics { heading() }, style = Contrail.type.title, color = c.ink)
            }
            item(key = "adds") { Adds() }
            item(key = "free") {
                Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                    Text(tr("Always free"), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleMedium, color = c.ink)
                    Text(
                        tr("Following your flights on the map, with gates, belts and connections. Alerts for every delay, gate change and cancellation the airline announces. Your Passport, and reading and posting in the feed."),
                        style = MaterialTheme.typography.bodyMedium, color = c.muted,
                    )
                }
            }
            if (sells && !pinned) item(key = "buy") { Buy(state, plan) }
        }
        if (sells && pinned) {
            Column(Modifier.fillMaxWidth().background(c.card), horizontalAlignment = Alignment.CenterHorizontally) {
                Column(Modifier.fillMaxWidth().height(1.dp).background(c.line)) {}
                Column(Modifier.widthIn(max = Space.reading).padding(start = Space.edge, end = Space.edge, top = Space.l, bottom = Space.xs).navigationBarsPadding()) { Buy(state, plan) }
            }
        }
    }
}

@Composable
private fun Adds() {
    val c = Contrail.colors
    ContrailCard {
        for (f in PremiumFeature.entries) Row(Modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Icon(f.icon, null, Modifier.padding(top = 2.dp).size(22.dp), tint = c.sky)
            Column {
                Text(f.title, style = MaterialTheme.typography.bodyLarge, color = c.ink)
                Text(f.adds, style = MaterialTheme.typography.bodyMedium, color = c.muted)
            }
        }
    }
}

private val PlayOffer.per: String get() = if (period == PlayOffer.Period.Monthly) tr("%@ a month", price) else tr("%@ a year", price)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Buy(state: PlanState, plan: PlanModel) {
    val c = Contrail.colors
    var period by rememberSaveable { mutableStateOf(PlayOffer.Period.Yearly) }
    val offers = state.offers
    val problem = state.offersProblem
    Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
        if (offers.isEmpty() && problem != null) Notice(problem, action = tr("Try again"), onAction = { plan.refresh(force = true) })
        else if (offers.isEmpty()) {
            Skeleton(Modifier.fillMaxWidth().height(64.dp))
            Skeleton(Modifier.fillMaxWidth().height(52.dp), Corner.pill)
        } else {
            val chosen = offers.firstOrNull { it.period == period } ?: offers.first()
            val month = offers.firstOrNull { it.period == PlayOffer.Period.Monthly }
            val cards = @Composable { m: Modifier -> for (o in offers) OfferCard(o, o == chosen, month, { period = o.period }, m) }
            if (LocalDensity.current.fontScale >= 1.4f) Column(Modifier.selectableGroup(), verticalArrangement = Arrangement.spacedBy(Space.s)) { cards(Modifier.fillMaxWidth()) }
            else Row(Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(Space.s)) { cards(Modifier.weight(1f)) }
            PrimaryButton(tr("Subscribe"), { plan.buy(chosen) }, Modifier.fillMaxWidth(), busy = state.busy)
            Text(
                if (chosen.period == PlayOffer.Period.Monthly) tr("%@, paid through Google Play. It renews every month until you cancel, which you can do in Google Play at any time.", chosen.per)
                else tr("%@, paid through Google Play. It renews every year until you cancel, which you can do in Google Play at any time.", chosen.per),
                style = MaterialTheme.typography.bodySmall, color = c.muted,
            )
        }
        FlowRow(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.Center) { PillButton(tr("Restore a purchase"), { if (!state.busy) plan.restore() }, quiet = true) }
    }
}

@Composable
private fun OfferCard(offer: PlayOffer, chosen: Boolean, month: PlayOffer?, onPick: () -> Unit, modifier: Modifier) {
    val c = Contrail.colors
    val yearly = offer.period == PlayOffer.Period.Yearly
    val edge by animateColorAsState(if (chosen) c.route else c.line, Motion.snappy(LocalReduceMotion.current))
    val saves = if (yearly && month != null && month.currency == offer.currency && month.priceMicros > 0) 100 - (offer.priceMicros * 100 / (month.priceMicros * 12)).toInt() else 0
    Row(
        modifier.clip(Corner.inner).background(c.raised.copy(alpha = if (chosen) 1f else 0.5f)).border(if (chosen) 2.dp else 1.dp, edge, Corner.inner)
            .selectable(chosen, role = Role.RadioButton, onClick = onPick).padding(14.dp),
        horizontalArrangement = Arrangement.spacedBy(Space.s),
    ) {
        Column(Modifier.weight(1f)) {
            Text(if (yearly) tr("Yearly") else tr("Monthly"), style = MaterialTheme.typography.bodyMedium, color = c.muted)
            Text(offer.price, style = Contrail.type.figure, color = c.ink, maxLines = 1)
            Text(if (saves > 0) tr("%@% less than monthly", saves) else if (yearly) tr("a year") else tr("a month"), style = MaterialTheme.typography.bodySmall, color = if (saves > 0) c.ok else c.muted)
        }
        Icon(if (chosen) Icons.Rounded.CheckCircle else Icons.Rounded.RadioButtonUnchecked, null, Modifier.size(20.dp), tint = if (chosen) c.route else c.muted)
    }
}

/** The plan you have: how it stands and where to change it. */
@Composable
private fun YourPlan(a: PlanAnswer, plan: PlanModel) {
    val c = Contrail.colors
    val until = a.expiresAt?.let { Fmt.dayYear(Instant.ofEpochMilli(it.toLong()), ZoneId.systemDefault()) }
    val fromPlay = a.source == null || a.source == "google"
    Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
        when {
            a.state == "grace" -> Standing(
                Icons.Rounded.Warning, c.warn, tr("Your last payment didn't go through"),
                if (fromPlay) tr("Premium is still on for now. Update how you pay in Google Play to keep it.") else tr("Premium is still on for now. Check your payment where you started this plan."),
            )
            !a.renews -> Standing(Icons.Rounded.CheckCircle, c.ok, if (until != null) tr("Premium until %@", until) else tr("Premium is on"), tr("It won't renew. Everything stays unlocked until then."))
            else -> Standing(
                Icons.Rounded.CheckCircle, c.ok, tr("Premium is on"),
                listOfNotNull(
                    when (a.period) { "monthly" -> tr("Monthly plan."); "yearly" -> tr("Yearly plan."); else -> null },
                    until?.let { tr("Renews on %@.", it) }, tr("Thank you for keeping Contrail going."),
                ).joinToString(" "),
            )
        }
        if (fromPlay) SoftButton(tr("Manage in Google Play"), plan::manage, Modifier.fillMaxWidth())
        else Text(tr("This plan came with your Contrail account from another device. Manage it where you started it."), style = MaterialTheme.typography.bodyMedium, color = c.muted)
        ContrailCard(padding = PaddingValues(vertical = Space.xs)) {
            SwitchRow(tr("Premium mark in the feed"), a.badge, plan::setBadge, detail = tr("A small mark beside your name"))
        }
    }
}

@Composable
private fun Standing(icon: ImageVector, tint: Color, title: String, text: String) {
    val c = Contrail.colors
    Row(Modifier.fillMaxWidth().clip(Corner.card).background(tint.copy(alpha = 0.12f)).padding(Space.l).semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
        Icon(icon, null, Modifier.size(24.dp), tint = tint)
        Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = c.ink)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = c.ink)
        }
    }
}
