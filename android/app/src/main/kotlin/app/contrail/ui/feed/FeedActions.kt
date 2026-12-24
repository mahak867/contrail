package app.contrail.ui.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.MoreVert
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedAuthor
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedPost
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.Outcome
import app.contrail.core.feed.ReportReason
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.Space
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch

/** What a feed screen can do to a post, a comment or a person, with the join step in front and a word after. */
@Stable
class FeedActions(val feed: FeedModel, val nav: Navigator, val join: JoinGate, private val scope: CoroutineScope, private val host: SnackbarHostState, private val device: Device) {
    /** The question on screen, if any. */
    internal var asking by mutableStateOf<Question?>(null)

    fun openProfile(id: String) = nav.open(Screen.Profile(id))
    fun openPost(id: String) = nav.open(Screen.Post(id))

    fun toggleLike(post: FeedPost) = join.run(JoinFor.Like) { feed.toggleLike(post.id) }

    /** A double tap only ever likes. */
    fun like(post: FeedPost) { if (!post.likedByMe) toggleLike(post) }

    fun follow(id: String, on: Boolean) = join.run(JoinFor.Follow) {
        device.tap()
        run { feed.setFollowing(id, on) }
    }

    fun askReport(kind: String, id: String) = join.run(JoinFor.Other) { asking = Question.Report(kind, id) }
    fun askBlock(person: FeedAuthor, then: () -> Unit = {}) = join.run(JoinFor.Other) { asking = Question.Block(person, then) }
    fun unblock(id: String) = run { feed.setBlocked(id, false) }
    fun askDeletePost(post: FeedPost, then: () -> Unit = {}) { asking = Question.DeletePost(post.id, then) }
    fun askDeleteComment(postId: String, commentId: String) { asking = Question.DeleteComment(postId, commentId) }

    /** Does it, and says so only when it didn't work or [done] has something to say. */
    fun run(done: String? = null, then: () -> Unit = {}, work: suspend () -> Outcome) {
        scope.launch {
            val problem = work()
            if (problem == null) then()
            // Only when something is really missing: asking the server again for the same answer would go round for ever.
            if (problem?.kind == FeedProblem.Kind.SignedOut && !join.complete) join.run(JoinFor.Other) { run(done, then, work) }
            else say(problem?.message ?: done ?: return@launch)
        }
    }

    fun say(text: String) {
        scope.launch {
            host.currentSnackbarData?.dismiss()
            host.showSnackbar(text)
        }
    }
}

internal sealed interface Question {
    data class Report(val kind: String, val id: String) : Question
    data class Block(val person: FeedAuthor, val then: () -> Unit) : Question
    data class DeletePost(val id: String, val then: () -> Unit) : Question
    data class DeleteComment(val postId: String, val id: String) : Question
}

/**
 * The frame every feed screen sits in: the ground, the questions it can ask, short messages, and the join step on top.
 * [bottom] keeps messages clear of a tab bar or a button, and [covered] is how much of the screen a tab bar lies over.
 */
@Composable
fun FeedFrame(feed: FeedModel, nav: Navigator, modifier: Modifier = Modifier, bottom: Dp = 0.dp, covered: Dp = 0.dp, content: @Composable BoxScope.(FeedActions) -> Unit) {
    val join = rememberJoinGate(feed)
    val scope = rememberCoroutineScope()
    val host = remember { SnackbarHostState() }
    val device = LocalDevice.current
    val actions = remember(feed, nav, join, scope, device) { FeedActions(feed, nav, join, scope, host, device) }
    LaunchedEffect(feed) {
        feed.notices.collect { if (it.kind == FeedProblem.Kind.SignedOut) join.run(JoinFor.Other) {} else actions.say(it.message) }
    }
    Box(modifier.fillMaxSize().background(Contrail.colors.ground)) {
        Box(Modifier.fillMaxSize().statusBarsPadding()) { content(actions) }
        Messages(host, Modifier.align(Alignment.BottomCenter).padding(bottom = bottom))
        JoinOverlay(join, feed, covered)
        actions.asking?.let { Ask(it, actions) }
    }
}

@Composable
private fun Messages(host: SnackbarHostState, modifier: Modifier) {
    val c = Contrail.colors
    SnackbarHost(host, modifier) { data ->
        Text(
            data.visuals.message,
            Modifier.padding(Space.m).widthIn(max = 560.dp).fillMaxWidth().clip(Corner.inner).background(c.ink).padding(horizontal = Space.l, vertical = 14.dp)
                .semantics { liveRegion = LiveRegionMode.Polite },
            style = MaterialTheme.typography.bodyMedium, color = c.ground,
        )
    }
}

@Composable
private fun Ask(q: Question, actions: FeedActions) {
    val close = { actions.asking = null }
    val feed = actions.feed
    when (q) {
        is Question.Report -> ReportDialog(q.kind, close) { reason ->
            close()
            val thanks = when (q.kind) {
                "post" -> tr("Thanks. Posts reported by several people are hidden until they're checked.")
                "comment" -> tr("Thanks. Comments reported by several people are hidden until they're checked.")
                else -> tr("Thanks. We'll take a look.")
            }
            actions.run(thanks) { feed.report(q.kind, q.id, reason) }
        }
        is Question.Block -> ConfirmDialog(
            tr("Block %@?", q.person.displayName), tr("You won't see their posts or comments, and they won't see yours. You can unblock them in Settings."),
            tr("Block"), close,
        ) {
            close()
            actions.run(tr("%@ is blocked.", q.person.displayName), q.then) { feed.setBlocked(q.person.id, true) }
        }
        is Question.DeletePost -> ConfirmDialog(tr("Delete this post?"), tr("The photo, likes and comments go too."), tr("Delete"), close) {
            close()
            actions.run(tr("Post deleted."), q.then) { feed.deletePost(q.id) }
        }
        is Question.DeleteComment -> ConfirmDialog(tr("Delete this comment?"), tr("It goes for everyone, and can't be brought back."), tr("Delete"), close) {
            close()
            actions.run { feed.deleteComment(q.postId, q.id) }
        }
    }
}

/** Asks before something that can't be taken back. */
@Composable
fun ConfirmDialog(title: String, text: String, confirm: String, onDismiss: () -> Unit, dismiss: String = tr("Cancel"), danger: Boolean = true, onConfirm: () -> Unit) {
    val c = Contrail.colors
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { DialogButton(confirm, if (danger) c.bad else c.route, onConfirm) },
        dismissButton = { DialogButton(dismiss, c.ink, onDismiss) },
        title = { Text(title, style = MaterialTheme.typography.titleLarge) },
        text = { Text(text, style = MaterialTheme.typography.bodyMedium) },
        shape = Corner.card, containerColor = if (c.isDark) c.raised else c.card, titleContentColor = c.ink, textContentColor = c.muted,
    )
}

@Composable
private fun DialogButton(text: String, tint: Color, onClick: () -> Unit, enabled: Boolean = true) =
    TextButton(onClick, Modifier.heightIn(min = Space.touch), enabled = enabled) {
        Text(text, style = MaterialTheme.typography.labelLarge, color = if (enabled) tint else Contrail.colors.muted)
    }

@Composable
private fun ReportDialog(kind: String, onDismiss: () -> Unit, onSend: (ReportReason) -> Unit) {
    val c = Contrail.colors
    var picked by remember { mutableStateOf<ReportReason?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        confirmButton = { DialogButton(tr("Report"), c.bad, { picked?.let(onSend) }, enabled = picked != null) },
        dismissButton = { DialogButton(tr("Cancel"), c.ink, onDismiss) },
        title = {
            Text(
                when (kind) {
                    "post" -> tr("What's wrong with this post?")
                    "comment" -> tr("What's wrong with this comment?")
                    else -> tr("What's wrong with this account?")
                },
                style = MaterialTheme.typography.titleLarge,
            )
        },
        text = {
            Column(Modifier.selectableGroup()) {
                ReportReason.entries.forEach { reason ->
                    Row(
                        Modifier.fillMaxWidth().clip(Corner.tile).selectable(picked == reason, role = Role.RadioButton) { picked = reason }.heightIn(min = Space.touch),
                        horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically,
                    ) {
                        RadioDot(picked == reason)
                        Text(reason.title, style = MaterialTheme.typography.bodyLarge, color = c.ink)
                    }
                }
                Text(tr("Your report is anonymous."), Modifier.padding(top = Space.s), style = MaterialTheme.typography.bodySmall)
            }
        },
        shape = Corner.card, containerColor = if (c.isDark) c.raised else c.card, titleContentColor = c.ink, textContentColor = c.muted,
    )
}

/** The mark of a picked choice in a list. The row around it carries the state. */
@Composable
fun RadioDot(on: Boolean, modifier: Modifier = Modifier) {
    val c = Contrail.colors
    Box(modifier.size(22.dp).border(2.dp, if (on) c.route else c.muted, CircleShape), contentAlignment = Alignment.Center) {
        if (on) Box(Modifier.size(11.dp).background(c.route, CircleShape))
    }
}

class MenuItem(val text: String, val icon: ImageVector, val danger: Boolean = false, val onClick: () -> Unit)

/** The three dots. [description] names what the menu is for, since a list has many of them. */
@Composable
fun OverflowMenu(description: String, items: List<MenuItem>, modifier: Modifier = Modifier, tint: Color = Contrail.colors.muted, open: Boolean = false, onOpen: (Boolean) -> Unit = {}) {
    var shown by remember { mutableStateOf(false) }
    Box(modifier) {
        IconTap(Icons.Rounded.MoreVert, description, { shown = true; onOpen(true) }, tint = tint)
        PopupMenu(shown || open, { shown = false; onOpen(false) }, items)
    }
}

@Composable
fun PopupMenu(shown: Boolean, onClose: () -> Unit, items: List<MenuItem>) {
    val c = Contrail.colors
    // The menu takes its corners from the theme's smallest shape.
    MaterialTheme(shapes = MaterialTheme.shapes.copy(extraSmall = Corner.inner)) {
        DropdownMenu(shown, onClose, Modifier.background(if (c.isDark) c.raised else c.card).widthIn(min = 200.dp)) {
            items.forEach { item ->
                DropdownMenuItem(
                    text = { Text(item.text, style = MaterialTheme.typography.bodyLarge, color = if (item.danger) c.bad else c.ink) },
                    onClick = { onClose(); item.onClick() },
                    leadingIcon = { Icon(item.icon, null, Modifier.size(22.dp), tint = if (item.danger) c.bad else c.muted) },
                )
            }
        }
    }
}
