package app.contrail.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Key
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.WorkspacePremium
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import app.contrail.core.flight.FlightsModel
import app.contrail.core.i18n.tr
import app.contrail.core.plan.PlanModel
import app.contrail.ui.kit.ChoiceChip
import app.contrail.ui.kit.LinkRow
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.RowGroup
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.SwitchRow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space

/** A pushed screen of settings: a bar, then groups that scroll, never wider than reads well. */
@Composable
internal fun SettingsPage(title: String, nav: Navigator, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().background(Contrail.colors.sheet).statusBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        ScreenBar(title, { nav.back() }, Modifier.widthIn(max = Space.reading))
        Column(
            Modifier.widthIn(max = Space.reading).fillMaxSize().imePadding().verticalScroll(rememberScrollState()).padding(start = Space.edge, end = Space.edge, top = Space.s, bottom = Space.xl).navigationBarsPadding(),
            verticalArrangement = Arrangement.spacedBy(Space.l), content = content,
        )
    }
}

@Composable
internal fun Group(title: String?, note: String? = null, content: @Composable ColumnScope.() -> Unit) {
    Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
        if (title != null) SectionTitle(title, Modifier.padding(start = Space.xs))
        RowGroup(content = content)
        if (note != null) Text(note, Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted)
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
fun SettingsScreen(flights: FlightsModel, plan: PlanModel, nav: Navigator, feedAvailable: Boolean = true) {
    val state by flights.state.collectAsState()
    val premium by plan.state.collectAsState()
    val device = LocalDevice.current
    val settings = state.settings
    SettingsPage(tr("Settings"), nav) {
        if (premium.enabled) Group(null) {
            LinkRow(
                tr("Contrail Premium"), { nav.open(Screen.Premium) }, icon = Icons.Rounded.WorkspacePremium,
                detail = if (premium.premium) null else tr("Early delay warnings, full statistics and more"), value = if (premium.premium) tr("On") else null,
            )
        }
        Group(tr("Flights")) {
            LinkRow(tr("Flight data"), { nav.open(Screen.FlightData) }, icon = Icons.Rounded.Key, detail = if (state.source.hasKey) state.source.name else tr("Not set up. Live times and gates need a key."))
            LinkRow(tr("Alerts"), { nav.open(Screen.Alerts) }, icon = Icons.Rounded.Notifications, value = if (settings.alertsOn && device.alertsAllowed.value) tr("On") else tr("Off"))
        }
        Group(null) {
            SwitchRow(tr("Sample trips"), settings.sampleTrips, { on -> flights.updateSettings { it.copy(sampleTrips = on) } }, detail = tr("Made-up flights to try things with. Always marked."))
        }
        if (feedAvailable) Group(tr("Feed")) { LinkRow(tr("Your feed account"), { nav.open(Screen.FeedAccount) }, icon = Icons.Rounded.Person) }
        Group(tr("Display")) {
            Column(Modifier.fillMaxWidth().padding(start = Space.l, end = Space.l, top = Space.m)) {
                Text(tr("Appearance"), style = MaterialTheme.typography.bodyLarge, color = Contrail.colors.ink)
                FlowRow(Modifier.selectableGroup(), horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                    for ((key, name) in listOf("system" to tr("Same as phone"), "light" to tr("Light"), "dark" to tr("Dark"))) {
                        ChoiceChip(name, settings.appearance == key, { flights.updateSettings { it.copy(appearance = key) } })
                    }
                }
            }
            SwitchRow(tr("Miles instead of kilometres"), settings.useMiles, { on -> flights.updateSettings { it.copy(useMiles = on) } })
        }
        Group(null) { LinkRow(tr("About Contrail"), { nav.open(Screen.About) }, icon = Icons.Rounded.Info, detail = tr("Privacy, data sources and version")) }
    }
}
