package app.contrail.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.OpenInNew
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightProblem
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.Fmt
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.Field
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch

internal const val AERODATABOX_KEY_PAGE = "https://rapidapi.com/aedbx-aedbx/api/aerodatabox"

/** Your own key to live flight data. It is checked with one small request before it is kept. */
@Composable
fun FlightDataScreen(flights: FlightsModel, nav: Navigator) {
    val c = Contrail.colors
    val device = LocalDevice.current
    val focus = LocalFocusManager.current
    val scope = rememberCoroutineScope()
    val state by flights.state.collectAsState()
    val now by rememberNow(15_000)
    // Never saved with the screen: a key belongs in the encrypted store or nowhere.
    var key by remember { mutableStateOf("") }
    var shown by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var problem by remember { mutableStateOf<FlightProblem?>(null) }
    var removing by remember { mutableStateOf(false) }

    fun save() {
        if (key.isBlank() || busy) return
        focus.clearFocus()
        busy = true
        problem = null
        scope.launch {
            try {
                problem = flights.setDataKey(key)
                if (problem == null) { key = ""; shown = false; device.tap(Device.Tap.Success) } else device.tap(Device.Tap.Warning)
            } finally { busy = false }
        }
    }

    SettingsPage(tr("Flight data"), nav) {
        if (state.source.hasKey) {
            ContrailCard {
                Row(Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite }, horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
                    val trouble = state.problem?.kind == FlightProblem.Kind.BadKey
                    Icon(Icons.Rounded.CheckCircle, null, Modifier.size(26.dp), tint = if (trouble) c.warn else c.ok)
                    Column {
                        Text(if (trouble) tr("Your key isn't accepted any more") else tr("Your key works"), style = MaterialTheme.typography.titleMedium, color = c.ink)
                        val checked = state.lastRefresh
                        Text(if (checked == null) state.source.name else tr("%@ · Checked %@", state.source.name, Fmt.ago(checked, now)), style = MaterialTheme.typography.bodyMedium, color = c.muted)
                    }
                }
                if (removing) {
                    Text(tr("Your flights stay, but their times and gates stop updating."), style = MaterialTheme.typography.bodyMedium, color = c.ink)
                    Row(horizontalArrangement = Arrangement.spacedBy(Space.s)) {
                        SoftButton(tr("Keep it"), { removing = false }, Modifier.weight(1f))
                        SoftButton(tr("Remove"), { removing = false; scope.launch { flights.setDataKey(null) } }, Modifier.weight(1f), tint = c.bad)
                    }
                } else SoftButton(tr("Remove key"), { removing = true }, Modifier.fillMaxWidth())
            }
        } else ContrailCard {
            Text(tr("Live times need a key"), style = MaterialTheme.typography.titleMedium, color = c.ink)
            Text(tr("Contrail gets schedules, gates and delays from AeroDataBox. It gives each person their own key, and has a free plan for light use."), style = MaterialTheme.typography.bodyMedium, color = c.muted)
            Step(1, tr("Open AeroDataBox on RapidAPI, sign up there and pick a plan."))
            Step(2, tr("Copy the value called X-RapidAPI-Key."))
            Step(3, tr("Paste it below."))
            SoftButton(tr("Open AeroDataBox"), { device.openUrl(AERODATABOX_KEY_PAGE) }, Modifier.fillMaxWidth(), Icons.Rounded.OpenInNew)
        }
        Column(verticalArrangement = Arrangement.spacedBy(Space.m)) {
            if (state.source.hasKey) SectionTitle(tr("Use another key"), Modifier.padding(start = Space.xs))
            Field(
                tr("AeroDataBox API key"), key, { typed -> key = typed.filterNot(Char::isWhitespace).take(120); problem = null }, showLabel = !state.source.hasKey,
                problem = problem?.takeIf { it.kind == FlightProblem.Kind.BadKey }?.let { tr("AeroDataBox didn't accept this key. Copy it again, and check that your plan is active.") },
                options = KeyboardOptions(autoCorrect = false, keyboardType = KeyboardType.Password, imeAction = ImeAction.Done), actions = KeyboardActions(onDone = { save() }),
                visual = if (shown) VisualTransformation.None else PasswordVisualTransformation(),
                trailing = { IconTap(if (shown) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility, if (shown) tr("Hide key") else tr("Show key"), { shown = !shown }, tint = c.muted) },
            )
            problem?.takeIf { it.kind != FlightProblem.Kind.BadKey }?.let { Notice(it.message, offline = it.kind == FlightProblem.Kind.Offline, action = tr("Try again"), onAction = ::save) }
            PrimaryButton(tr("Check and save"), ::save, Modifier.fillMaxWidth(), enabled = key.isNotBlank(), busy = busy)
            Text(tr("Kept encrypted on this phone and sent only to AeroDataBox."), Modifier.padding(horizontal = Space.xs), style = MaterialTheme.typography.bodySmall, color = c.muted)
        }
    }
}

@Composable
private fun Step(number: Int, text: String) = Row(Modifier.semantics(mergeDescendants = true) {}, horizontalArrangement = Arrangement.spacedBy(Space.m)) {
    Text(number.toString(), Modifier.widthIn(min = 14.dp), style = Contrail.type.small, color = Contrail.colors.sky)
    Text(text, style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.ink)
}
