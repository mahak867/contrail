package app.contrail.ui.settings

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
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
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.Devices
import androidx.compose.material.icons.rounded.Gavel
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedAccount
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedImage
import app.contrail.core.feed.FeedModel
import app.contrail.core.i18n.tr
import app.contrail.ui.feed.Avatar
import app.contrail.ui.feed.FeedFrame
import app.contrail.ui.feed.FeedRulesList
import app.contrail.ui.feed.JoinFor
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.Glyph
import app.contrail.ui.kit.GuardBack
import app.contrail.ui.kit.LinkRow
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.RowGroup
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch

private enum class Page { Account, Rules, Delete }

/** Everything about the account behind your posts: who you are there, the rules, who you blocked, your devices, and the way out. */
@Composable
fun FeedAccountScreen(feed: FeedModel, nav: Navigator, modifier: Modifier = Modifier) {
    val state by feed.state.collectAsState()
    val me by remember(feed, state.account?.id) { feed.profile("me") }.collectAsState()
    var page by rememberSaveable { mutableStateOf(Page.Account) }
    val account = state.account
    GuardBack(page != Page.Account) { page = Page.Account }
    FeedFrame(feed, nav, modifier) { actions ->
        val sample = state.availability == FeedAvailability.Sample
        when (page) {
            Page.Rules -> SettingsPage(tr("Feed rules"), { page = Page.Account }) { FeedRulesList(Modifier.padding(vertical = Space.s)) }
            Page.Delete -> if (account != null) DeletePage(account, feed, onBack = { page = Page.Account }, onDeleted = { page = Page.Account; actions.say(tr("Your feed account is deleted.")) })
            Page.Account -> SettingsPage(tr("Feed account"), { nav.back() }, sample) {
                if (account == null) {
                    val open = state.availability != FeedAvailability.NotConfigured && state.availability != FeedAvailability.TurnedOff
                    EmptyState(
                        Icons.Rounded.AccountCircle, tr("No feed account yet"), tr("You can look around without one. A display name is all it takes to post, comment and follow people."),
                        action = if (open) tr("Pick a display name") else null, onAction = { actions.join.run(JoinFor.Other) { feed.refreshProfile("me") } },
                    )
                } else {
                    Identity(account, me.profile?.avatar, me.profile?.bio.orEmpty()) { nav.open(Screen.EditProfile) }
                    RowGroup {
                        LinkRow(tr("Devices"), { nav.open(Screen.Devices) }, icon = Icons.Rounded.Devices, detail = tr("Use this account on another phone or tablet"))
                        LinkRow(tr("Blocked people"), { nav.open(Screen.Blocked) }, icon = Icons.Rounded.Block)
                    }
                }
                RowGroup { LinkRow(tr("Feed rules"), { page = Page.Rules }, icon = Icons.Rounded.Gavel, detail = if (state.agreedToRules) tr("You have agreed to these rules.") else null) }
                if (account != null) RowGroup { LinkRow(tr("Delete my feed account"), { page = Page.Delete }, icon = Icons.Rounded.Delete, tint = Contrail.colors.bad) }
            }
        }
    }
}

/** The frame of a settings page: a bar and one scrolling column. */
@Composable
internal fun SettingsPage(title: String, onBack: () -> Unit, sample: Boolean = false, content: @Composable ColumnScope.() -> Unit) =
    Column(Modifier.fillMaxSize().imePadding().navigationBarsPadding(), horizontalAlignment = Alignment.CenterHorizontally) {
        ScreenBar(title, onBack, Modifier.widthIn(max = Space.reading)) { if (sample) SampleBadge(Modifier.padding(end = Space.l)) }
        Column(
            Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Space.edge),
            verticalArrangement = Arrangement.spacedBy(Space.l),
        ) {
            content()
            Spacer(Modifier.height(Space.l))
        }
    }

@Composable
private fun Identity(account: FeedAccount, avatar: FeedImage?, bio: String, onEdit: () -> Unit) {
    val c = Contrail.colors
    Row(
        Modifier.fillMaxWidth().clip(Corner.card).background(c.card).border(1.dp, c.line.copy(alpha = if (c.isDark) 0.7f else 1f), Corner.card).clickable(onClickLabel = tr("Edit profile"), role = Role.Button, onClick = onEdit)
            .padding(Space.l),
        horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically,
    ) {
        Avatar(account.id, account.displayName, avatar, 56.dp)
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(account.displayName, style = Contrail.type.figure, color = c.ink, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(bio.ifEmpty { tr("Edit profile") }, style = MaterialTheme.typography.bodyMedium, color = c.muted, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Icon(Glyph.Forward, null, Modifier.size(20.dp), tint = c.muted)
    }
}

/** Says exactly what goes and what doesn't, and asks for a tick before the button works. */
@Composable
private fun DeletePage(account: FeedAccount, feed: FeedModel, onBack: () -> Unit, onDeleted: () -> Unit) {
    val c = Contrail.colors
    val device = LocalDevice.current
    val scope = rememberCoroutineScope()
    var sure by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var refused by remember { mutableStateOf<String?>(null) }
    fun delete() {
        busy = true
        refused = null
        scope.launch {
            val problem = feed.deleteAccount()
            busy = false
            if (problem == null) {
                device.tap(Device.Tap.Warning)
                onDeleted()
            } else refused = problem.message
        }
    }
    SettingsPage(tr("Delete feed account"), onBack) {
        Text(tr("Delete %@?", account.displayName), Modifier.semantics { heading() }, style = Contrail.type.time, color = c.ink)
        Text(tr("This can't be undone, and nobody can bring it back for you."), style = MaterialTheme.typography.bodyLarge, color = c.muted)
        Fate(
            tr("Deleted from the server"), Icons.Rounded.Close, c.bad,
            listOf(
                tr("Your name, photo, bio and home airport"), tr("Your posts with their photos, likes and comments"), tr("Your likes and comments on other people's posts"),
                tr("Who you follow, who follows you and who you blocked"), tr("The link to every other device on this account"),
            ),
        )
        Fate(tr("Stays as it is"), Icons.Rounded.Check, c.ok, listOf(tr("Your flights, passport and settings on this phone"), tr("Photos in your phone's gallery")))
        Row(
            Modifier.fillMaxWidth().clip(Corner.inner).background(c.warn.copy(alpha = 0.12f)).padding(14.dp).semantics(mergeDescendants = true) { }, horizontalArrangement = Arrangement.spacedBy(Space.m),
        ) {
            Icon(Icons.Rounded.Info, null, Modifier.size(20.dp), tint = c.warn)
            Text(
                tr("A Contrail Premium subscription from Google Play isn't part of this. It keeps renewing until you cancel it in Google Play, under Payments & subscriptions."),
                style = MaterialTheme.typography.bodyMedium, color = c.ink,
            )
        }
        Row(
            Modifier.fillMaxWidth().clip(Corner.tile).toggleable(sure, enabled = !busy, role = Role.Checkbox) { sure = it }.heightIn(min = Space.touch).padding(vertical = Space.xs),
            horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
        ) {
            Box(Modifier.size(24.dp).clip(RoundedCornerShape(7.dp)).background(if (sure) c.bad else Color.Transparent).border(2.dp, if (sure) c.bad else c.muted, RoundedCornerShape(7.dp)), contentAlignment = Alignment.Center) {
                if (sure) Icon(Icons.Rounded.Check, null, Modifier.size(18.dp), tint = if (c.isDark) c.ground else Color.White)
            }
            Text(tr("I understand that all of this is deleted"), style = MaterialTheme.typography.bodyLarge, color = c.ink)
        }
        refused?.let { Text(it, style = MaterialTheme.typography.bodyMedium, color = c.bad) }
        val on = sure && !busy
        Box(
            Modifier.fillMaxWidth().heightIn(min = 52.dp).clip(Corner.pill).background(if (sure) c.bad else c.raised).clickable(enabled = on, role = Role.Button, onClick = ::delete).padding(Space.m),
            contentAlignment = Alignment.Center,
        ) {
            val ink = if (!sure) c.muted else if (c.isDark) c.ground else Color.White
            if (busy) CircularProgressIndicator(Modifier.size(20.dp), color = ink, strokeWidth = 2.dp)
            else Text(tr("Delete my feed account"), style = MaterialTheme.typography.labelLarge, color = ink, textAlign = TextAlign.Center)
        }
    }
}

@Composable
private fun Fate(title: String, icon: ImageVector, tint: Color, lines: List<String>) = Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
    Text(title, Modifier.semantics { heading() }, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = Contrail.colors.muted)
    lines.forEach { line ->
        Row(horizontalArrangement = Arrangement.spacedBy(Space.m)) {
            Icon(icon, null, Modifier.padding(top = 2.dp).size(18.dp), tint = tint)
            Text(line, style = MaterialTheme.typography.bodyLarge, color = Contrail.colors.ink)
        }
    }
}
