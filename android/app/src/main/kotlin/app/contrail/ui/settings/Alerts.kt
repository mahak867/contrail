package app.contrail.ui.settings

import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.NotificationsOff
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.size
import androidx.compose.ui.unit.dp
import app.contrail.core.flight.FlightsModel
import app.contrail.core.flight.Settings
import app.contrail.core.i18n.tr
import app.contrail.core.plan.PlanModel
import app.contrail.core.plan.PremiumFeature
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.SwitchRow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.premium.PremiumLock
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space

@Composable
fun AlertsScreen(flights: FlightsModel, plan: PlanModel, nav: Navigator, feedAvailable: Boolean = true) {
    val c = Contrail.colors
    val state by flights.state.collectAsState()
    val premium by plan.state.collectAsState()
    val device = LocalDevice.current
    val allowed by device.alertsAllowed
    val s = state.settings
    val on = s.alertsOn && allowed
    fun change(how: (Settings) -> Settings) = flights.updateSettings(how)

    SettingsPage(tr("Alerts"), nav) {
        if (!allowed) ContrailCard {
            Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
                Icon(Icons.Rounded.NotificationsOff, null, Modifier.padding(top = 2.dp).size(22.dp), tint = c.warn)
                Column(verticalArrangement = Arrangement.spacedBy(Space.xs)) {
                    Text(tr("Your phone is blocking alerts"), style = MaterialTheme.typography.titleMedium, color = c.ink)
                    Text(tr("Contrail can't warn you about delays, gate changes or boarding until you allow notifications."), style = MaterialTheme.typography.bodyMedium, color = c.muted)
                }
            }
            // Android stops asking after two refusals, and then only its own settings help.
            PrimaryButton(tr("Allow alerts"), { device.requestAlerts { ok -> if (!ok) device.openAlertSettings() } }, Modifier.fillMaxWidth())
        }
        Group(null, tr("Gate changes, delays, cancellations and landings, for every flight in your list. You can turn down a single flight on its own page.")) {
            SwitchRow(tr("Flight alerts"), on, { v -> change { it.copy(alertsOn = v) } }, enabled = allowed)
        }
        Group(tr("Reminders")) {
            SwitchRow(tr("Check-in opens"), s.checkInReminder, { v -> change { it.copy(checkInReminder = v) } }, detail = tr("A day before you leave"), enabled = on)
            SwitchRow(tr("Boarding soon"), s.boardingReminder, { v -> change { it.copy(boardingReminder = v) } }, detail = tr("With the gate, when boarding usually starts"), enabled = on)
        }
        if (premium.unlocked(PremiumFeature.EarlyWarnings)) Group(tr("Before the airline says so")) {
            SwitchRow(
                tr("Early delay warnings"), s.earlyWarnings, { v -> change { it.copy(earlyWarnings = v) } },
                detail = tr("When the plane coming for you is running late. Contrail's own estimate."), enabled = on,
            )
        } else PremiumLock(PremiumFeature.EarlyWarnings, premium, { nav.open(Screen.Premium) })
        if (feedAvailable) Group(tr("Feed")) {
            SwitchRow(tr("Likes, comments and followers"), s.feedAlerts, { v -> change { it.copy(feedAlerts = v) } }, enabled = allowed)
        }
    }
}
