package app.contrail.ui.feed

import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AddAPhoto
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedLimits
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedPhoto
import app.contrail.core.feed.FeedRules
import app.contrail.core.feed.FeedText
import app.contrail.core.feed.NewPost
import app.contrail.core.feed.PreparedPhoto
import app.contrail.core.flight.FlightsModel
import app.contrail.core.i18n.tr
import app.contrail.core.model.Flight
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.GuardBack
import app.contrail.ui.kit.LocalClock
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.LocalPickedPhotos
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Tab
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space

/** A photo, a few words and the flight they belong to. Nothing leaves the phone before Post. */
@Composable
fun NewPostScreen(flightId: String?, feed: FeedModel, flights: FlightsModel, nav: Navigator, modifier: Modifier = Modifier) {
    val state by feed.state.collectAsState()
    val mine by flights.state.collectAsState()
    val device = LocalDevice.current
    val now = LocalClock.current
    val sample = state.availability == FeedAvailability.Sample
    val choices = remember(mine.flights, sample) { FeedRules.postable(mine.flights, now(), sample) }

    var caption by rememberSaveable { mutableStateOf("") }
    var picked by rememberSaveable { mutableStateOf(flightId) }
    var photo by remember { mutableStateOf<PreparedPhoto?>(null) }
    var picking by remember { mutableStateOf(false) }
    var leaving by remember { mutableStateOf(false) }
    val flight = choices.firstOrNull { it.id == picked }
    val started = photo != null || caption.isNotBlank()
    fun pick() {
        picking = true
        device.pickPhoto(square = false) { picking = false; if (it != null) photo = it }
    }

    GuardBack(started) { leaving = true }
    FeedFrame(feed, nav, modifier, bottom = 88.dp) { actions ->
        BoxWithConstraints(Modifier.fillMaxSize()) {
            val cap = maxHeight * 0.44f
            Column(Modifier.fillMaxSize().imePadding().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
                ScreenBar(tr("New post"), { if (started) leaving = true else nav.back() }, Modifier.widthIn(max = Space.reading), Icons.Rounded.Close, tr("Close"))
                Column(
                    Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Space.edge),
                    verticalArrangement = Arrangement.spacedBy(Space.l),
                ) {
                    PhotoPicker(photo, picking, cap, ::pick, onRemove = { photo = null })
                    TextBox(
                        caption, { caption = it }, tr("Say something about the flight"), limit = FeedLimits.MAX_CAPTION, lines = 3..8,
                        keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Sentences),
                    )
                    FlightPicker(choices, flight, { picked = it?.id })
                    Spacer(Modifier.height(Space.s))
                }
                PostBar(whyNot(caption, photo != null, picking), state.account?.displayName) {
                    actions.join.run(JoinFor.Post) {
                        feed.submit(NewPost(FeedRules.tidy(caption), photo, flight?.let(FeedRules::tagFor)))
                        device.tap(Device.Tap.Success)
                        // The feed shows it on its way, so that is where Post leads.
                        nav.select(Tab.Feed)
                    }
                }
            }
        }
    }
    if (leaving) ConfirmDialog(tr("Discard this post?"), tr("The photo and words here aren't saved."), tr("Discard"), { leaving = false }, dismiss = tr("Keep writing")) {
        leaving = false
        nav.back()
    }
}

/** Why Post is off, or null when it isn't. */
private fun whyNot(caption: String, hasPhoto: Boolean, picking: Boolean): String? {
    val length = FeedRules.length(FeedRules.tidy(caption))
    return when {
        picking -> tr("Preparing the photo…")
        length > FeedLimits.MAX_CAPTION -> tr("The words are %@ characters too long.", length - FeedLimits.MAX_CAPTION)
        !FeedRules.canPost(caption, hasPhoto) -> tr("Add a photo or a few words to post.")
        else -> null
    }
}

@Composable
private fun PostBar(why: String?, name: String?, onPost: () -> Unit) {
    val c = Contrail.colors
    Column(Modifier.fillMaxWidth().background(c.sheet), horizontalAlignment = Alignment.CenterHorizontally) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(c.line.copy(alpha = 0.7f)))
        Column(
            Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(horizontal = Space.edge, vertical = 10.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.s),
        ) {
            Text(
                why ?: if (name != null) tr("Posting as %@. Everyone on the feed can see it.", name) else tr("Everyone on this Contrail server's feed can see your post."),
                style = MaterialTheme.typography.bodySmall, color = c.muted, textAlign = TextAlign.Center,
            )
            PrimaryButton(tr("Post"), onPost, Modifier.fillMaxWidth(), enabled = why == null)
        }
    }
}

@Composable
private fun PhotoPicker(photo: PreparedPhoto?, busy: Boolean, cap: Dp, onPick: () -> Unit, onRemove: () -> Unit) {
    val c = Contrail.colors
    Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
        if (photo == null) Column(
            Modifier.fillMaxWidth().heightIn(min = 176.dp).clip(Corner.card).background(c.card).border(1.dp, c.line, Corner.card).clickable(enabled = !busy, role = Role.Button, onClick = onPick).padding(Space.xl),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Space.m, Alignment.CenterVertically),
        ) {
            Box(Modifier.size(60.dp).background(c.sky.copy(alpha = 0.14f), CircleShape), contentAlignment = Alignment.Center) {
                if (busy) CircularProgressIndicator(Modifier.size(24.dp), color = c.sky, strokeWidth = 2.5.dp) else Icon(Icons.Rounded.AddAPhoto, null, Modifier.size(28.dp), tint = c.sky)
            }
            Text(if (busy) tr("Preparing the photo…") else tr("Choose a photo"), style = MaterialTheme.typography.titleMedium, color = c.ink)
        } else {
            val shape = FeedPhoto("", null, photo.width, photo.height, photo.tint)
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val height = minOf(maxWidth / shape.displayAspect, cap)
                Box(Modifier.fillMaxWidth().height(height).clip(Corner.card).background(photoTint(shape) ?: c.raised)) {
                    LocalPickedPhotos.current.Photo(photo, tr("Chosen photo"), ContentScale.Crop, Modifier.fillMaxSize())
                    Row(Modifier.align(Alignment.TopEnd).padding(Space.xs)) {
                        GlassButton(Icons.Rounded.PhotoLibrary, tr("Choose another photo"), onPick)
                        GlassButton(Icons.Rounded.Close, tr("Remove photo"), onRemove)
                    }
                }
            }
        }
        Text(tr("Contrail sends a smaller copy without the photo's location or camera details."), style = MaterialTheme.typography.bodySmall, color = c.muted)
    }
}

/** A control on a photo, readable over any picture. */
@Composable
fun GlassButton(icon: ImageVector, description: String, onClick: () -> Unit, modifier: Modifier = Modifier) = Box(
    modifier.size(Space.touch).clip(CircleShape).clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = description }, contentAlignment = Alignment.Center,
) {
    Box(Modifier.size(38.dp).background(Color(0xD10B1320), CircleShape).border(1.dp, Color(0x2EFFFFFF), CircleShape), contentAlignment = Alignment.Center) {
        Icon(icon, null, Modifier.size(20.dp), tint = Color.White)
    }
}

/** Your recent flights, newest first: the usual answer is the first one, so it is a list and not a menu. */
@Composable
private fun FlightPicker(choices: List<Flight>, picked: Flight?, onPick: (Flight?) -> Unit) {
    val c = Contrail.colors
    var all by rememberSaveable { mutableStateOf(false) }
    Column(verticalArrangement = Arrangement.spacedBy(Space.s)) {
        Text(tr("From your flights"), Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = c.muted)
        if (choices.isEmpty()) {
            Text(tr("Flights you add to Contrail show here, so a post can say which one it was."), style = MaterialTheme.typography.bodyMedium, color = c.muted)
            return@Column
        }
        val near = choices.take(SHOWN)
        // The one that is picked never hides behind "Show all".
        val first = if (picked == null || picked in near) near else listOf(picked) + near.dropLast(1)
        Column(Modifier.fillMaxWidth().clip(Corner.card).background(c.card).border(1.dp, c.line.copy(alpha = if (c.isDark) 0.7f else 1f), Corner.card).selectableGroup()) {
            FlightChoice(null, picked == null) { onPick(null) }
            (if (all) choices else first).forEach { f -> FlightChoice(f, f.id == picked?.id) { onPick(f) } }
            AnimatedVisibility(!all && choices.size > SHOWN) {
                Text(
                    tr("Show all %@", choices.size), Modifier.fillMaxWidth().clickable(role = Role.Button) { all = true }.heightIn(min = Space.touch).padding(horizontal = Space.l, vertical = 14.dp),
                    style = MaterialTheme.typography.labelLarge, color = c.sky,
                )
            }
        }
        Text(tr("The flight number, route, aircraft and day go with the post. Your seat, booking code and notes never do."), style = MaterialTheme.typography.bodySmall, color = c.muted)
    }
}

private const val SHOWN = 3

@Composable
private fun FlightChoice(flight: Flight?, on: Boolean, onPick: () -> Unit) {
    val c = Contrail.colors
    val tag = remember(flight) { flight?.let(FeedRules::tagFor) }
    Row(
        Modifier.fillMaxWidth().selectable(on, role = Role.RadioButton, onClick = onPick).heightIn(min = 60.dp).padding(horizontal = Space.l, vertical = Space.s),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        RadioDot(on)
        if (tag == null) Text(tr("No flight"), style = MaterialTheme.typography.bodyLarge, color = c.ink)
        else Column(Modifier.weight(1f).semantics(mergeDescendants = true) { contentDescription = FeedText.spokenFlight(tag) }, verticalArrangement = Arrangement.spacedBy(2.dp)) {
            FlightTitle(tag)
            flightMeta(tag)?.let { Text(it, style = MaterialTheme.typography.bodySmall, color = c.muted, maxLines = if (largeText) 2 else 1, overflow = TextOverflow.Ellipsis) }
        }
    }
}
