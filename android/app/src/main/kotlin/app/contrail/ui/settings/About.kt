package app.contrail.ui.settings

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.ContrailCard
import app.contrail.ui.kit.LinkRow
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.SectionTitle
import app.contrail.ui.nav.Navigator
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Space

@Composable
fun AboutScreen(version: String, nav: Navigator) {
    val c = Contrail.colors
    val device = LocalDevice.current
    SettingsPage(tr("About"), nav) {
        Column(Modifier.padding(horizontal = Space.xs)) {
            Text(tr("Contrail"), style = Contrail.type.title, color = c.ink)
            Text(tr("Version %@", version), style = MaterialTheme.typography.bodyMedium, color = c.muted)
        }
        ContrailCard {
            SectionTitle(tr("Privacy"))
            for (line in listOf(
                tr("Your flights, seats, booking codes and notes stay on this phone. There are no ads and no analytics."),
                tr("To check a flight, Contrail sends its number and date to AeroDataBox with your own key."),
                tr("The feed is separate. Only what you post there leaves your phone, never your seat, booking code or notes."),
            )) Text(line, style = MaterialTheme.typography.bodyMedium, color = c.ink)
        }
        Group(tr("Where the data comes from"), tr("Contrail isn't affiliated with any airline or data provider. For anything that matters, follow your airline.")) {
            LinkRow("AeroDataBox", { device.openUrl("https://aerodatabox.com") }, detail = tr("Schedules, gates and aircraft"))
            LinkRow("Natural Earth", { device.openUrl("https://www.naturalearthdata.com") }, detail = tr("Coastlines on the globe, public domain"))
            LinkRow("OurAirports", { device.openUrl("https://ourairports.com/data/") }, detail = tr("Airports, public domain"))
            LinkRow("OpenFlights", { device.openUrl("https://openflights.org/data") }, detail = tr("Airport cities and time zones, Open Database License"))
            LinkRow("Nunito", { device.openUrl("https://fonts.google.com/specimen/Nunito") }, detail = tr("The typeface for codes and times, SIL Open Font License"))
        }
    }
}
