package app.contrail.ui.feed

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Block
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Flag
import androidx.compose.material.icons.rounded.Gavel
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.Public
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import app.contrail.core.feed.FeedLimits
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedRules
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.Device
import app.contrail.ui.kit.Glyph
import app.contrail.ui.kit.GuardBack
import app.contrail.ui.kit.LocalDevice
import app.contrail.ui.kit.PrimaryButton
import app.contrail.ui.kit.ScreenBar
import app.contrail.ui.kit.SoftButton
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch

/** What someone was about to do when the feed needed a name first. */
enum class JoinFor {
    Post, Comment, Like, Follow, Other;

    val promise: String
        get() = when (this) {
            Post -> tr("Your post goes out right after.")
            Comment -> tr("Your comment goes out right after.")
            Like -> tr("Your like counts right after.")
            Follow -> tr("You follow them right after.")
            Other -> tr("Then you carry on where you were.")
        }
}

/** Lets an action through, or shows the rules and the name step first and then does it. */
@Stable
class JoinGate(private val feed: FeedModel) {
    var reason by mutableStateOf<JoinFor?>(null)
        private set
    private var then: (() -> Unit)? = null

    /** There is a name, and the rules are agreed to. */
    val complete: Boolean get() = feed.state.value.let { it.account != null && it.agreedToRules }

    fun run(why: JoinFor, action: () -> Unit) {
        if (complete) return action()
        then = action
        reason = why
    }

    fun close() {
        reason = null
        then = null
    }

    fun joined() {
        val next = then
        close()
        next?.invoke()
    }
}

@Composable
fun rememberJoinGate(feed: FeedModel): JoinGate = remember(feed) { JoinGate(feed) }

/** The join step over the screen that needed it, so what was typed there is still there after. */
@Composable
fun JoinOverlay(gate: JoinGate, feed: FeedModel, covered: Dp = 0.dp) {
    val reduce = LocalReduceMotion.current
    val why = gate.reason
    GuardBack(why != null) { gate.close() }
    AnimatedVisibility(
        why != null,
        enter = if (reduce) fadeIn() else slideInVertically(Motion.smooth(false)) { it / 3 } + fadeIn(),
        exit = if (reduce) fadeOut() else slideOutVertically(Motion.smooth(false)) { it / 3 } + fadeOut(),
    ) {
        // Keeps its words while it leaves.
        val shown = remember { why ?: JoinFor.Other }
        Column(
            Modifier.fillMaxSize().background(Contrail.colors.ground)
                // Taps stop here instead of reaching the screen below.
                .clickable(remember { MutableInteractionSource() }, indication = null, onClick = {}).statusBarsPadding(),
        ) {
            FeedJoin(feed, shown.promise, onClose = gate::close, onJoined = gate::joined, covered = covered)
        }
    }
}

private enum class JoinStep { Rules, Name, Link }

/**
 * Rules, then a name, then done. An account is only a name: no e-mail, no password. [onClose] null leaves the bar out,
 * for a screen that has its own.
 */
@Composable
fun FeedJoin(feed: FeedModel, promise: String?, onClose: (() -> Unit)?, onJoined: () -> Unit, modifier: Modifier = Modifier, covered: Dp = 0.dp) {
    val state by feed.state.collectAsState()
    val reduce = LocalReduceMotion.current
    val device = LocalDevice.current
    var linking by rememberSaveable { mutableStateOf(false) }
    val done = state.agreedToRules && state.account != null
    LaunchedEffect(done) {
        if (done) {
            device.tap(Device.Tap.Success)
            onJoined()
        }
    }
    val step = when {
        !state.agreedToRules -> JoinStep.Rules
        linking -> JoinStep.Link
        else -> JoinStep.Name
    }
    GuardBack(step == JoinStep.Link) { linking = false }
    Column(modifier.fillMaxSize().imePadding().then(if (covered > 0.dp) Modifier.padding(bottom = covered) else Modifier.navigationBarsPadding())) {
        if (onClose != null) {
            if (step == JoinStep.Link) ScreenBar("", { linking = false })
            else ScreenBar("", onClose, backIcon = Icons.Rounded.Close, backLabel = tr("Close"))
        }
        AnimatedContent(
            step, Modifier.weight(1f),
            transitionSpec = { if (reduce) fadeIn() togetherWith fadeOut() else (slideInVertically { it / 12 } + fadeIn()) togetherWith fadeOut() },
            label = "join",
        ) { shown ->
            when (shown) {
                JoinStep.Rules -> RulesStep(feed::agreeToRules, onClose)
                JoinStep.Name -> NameStep(feed, promise, onLink = { linking = true })
                JoinStep.Link -> LinkStep(feed)
            }
        }
    }
}

/** Text that scrolls over a button that doesn't. */
@Composable
private fun StepPage(title: String, text: String, buttons: @Composable ColumnScope.() -> Unit, content: @Composable ColumnScope.() -> Unit) {
    val c = Contrail.colors
    Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally) {
        Column(
            Modifier.weight(1f).widthIn(max = Space.reading).fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = Space.xl),
        ) {
            Text(title, Modifier.semantics { heading() }, style = Contrail.type.title, color = c.ink)
            Spacer(Modifier.height(Space.s))
            Text(text, style = MaterialTheme.typography.bodyLarge, color = c.muted)
            Spacer(Modifier.height(Space.xl))
            content()
            Spacer(Modifier.height(Space.l))
        }
        Column(
            Modifier.widthIn(max = Space.reading).fillMaxWidth().padding(horizontal = Space.xl, vertical = Space.m),
            verticalArrangement = Arrangement.spacedBy(Space.s), horizontalAlignment = Alignment.CenterHorizontally, content = buttons,
        )
    }
}

@Composable
private fun RulesStep(onAgree: () -> Unit, onClose: (() -> Unit)?) = StepPage(
    tr("Before you join in"), tr("The feed is people's own flights. A few rules keep it that way."),
    buttons = {
        PrimaryButton(tr("I agree"), onAgree, Modifier.fillMaxWidth())
        if (onClose != null) TextLink(tr("Not now"), onClose)
    },
) { FeedRulesList() }

/** The rules in plain words: at the join step, and later in the feed account's settings. */
@Composable
fun FeedRulesList(modifier: Modifier = Modifier) = Column(modifier, verticalArrangement = Arrangement.spacedBy(20.dp)) {
    Rule(Icons.Rounded.PhotoCamera, tr("Your own photos"), tr("Post your own photos from your own flights."))
    Rule(Icons.Rounded.Block, tr("Be kind, and careful"), tr("No hate, harassment, threats, nudity, violence or spam, and no other people's personal details, boarding passes or booking codes."))
    Rule(Icons.Rounded.Public, tr("It's public"), tr("Everyone on this Contrail server's feed can see what you post."))
    Rule(Icons.Rounded.Flag, tr("Speak up"), tr("Report a post or a comment from its menu. Block anyone you don't want to see: you won't see their posts or comments, and they won't see yours."))
    Rule(Icons.Rounded.Gavel, tr("Zero tolerance"), tr("Posts and comments that break these rules are removed, and the accounts that post them are banned, usually within 24 hours of a report."))
}

@Composable
private fun Rule(icon: ImageVector, title: String, text: String) {
    val c = Contrail.colors
    Row(Modifier.semantics(mergeDescendants = true) { }, horizontalArrangement = Arrangement.spacedBy(Space.l)) {
        Box(Modifier.size(40.dp).background(c.raised, CircleShape), contentAlignment = Alignment.Center) { Icon(icon, null, Modifier.size(20.dp), tint = c.sky) }
        Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(title, style = MaterialTheme.typography.titleMedium, color = c.ink)
            Text(text, style = MaterialTheme.typography.bodyMedium, color = c.muted)
        }
    }
}

@Composable
private fun NameStep(feed: FeedModel, promise: String?, onLink: () -> Unit) {
    var name by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var refused by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    val clean = FeedRules.cleanName(name)
    fun join() {
        if (clean == null || busy) return
        busy = true
        scope.launch {
            refused = feed.setDisplayName(clean)?.message
            busy = false
        }
    }
    StepPage(
        tr("Pick a display name"), tr("No e-mail and no password: this phone gets its own feed account, and others see only this name."),
        buttons = {
            if (promise != null) Text(promise, style = MaterialTheme.typography.bodySmall, color = Contrail.colors.muted, textAlign = TextAlign.Center)
            PrimaryButton(tr("Join the feed"), ::join, Modifier.fillMaxWidth(), enabled = clean != null, busy = busy)
            TextLink(tr("Use the account from another device"), onLink)
        },
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(Space.l), verticalAlignment = Alignment.CenterVertically) {
            if (!largeText) Avatar("new", name.ifBlank { "?" }, null, 56.dp)
            TextBox(
                name, { name = it; refused = null }, tr("Display name"), Modifier.weight(1f), hint = tr("Your name on the feed"),
                problem = refused ?: nameProblem(name), limit = FeedLimits.MAX_NAME,
                keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Words, imeAction = ImeAction.Done), actions = KeyboardActions(onDone = { join() }),
            )
        }
    }
}

/** What is wrong with a name while it is typed. Too short says nothing yet: more letters may be on their way. */
fun nameProblem(raw: String): String? = when {
    FeedRules.length(FeedRules.tidy(raw)) > FeedLimits.MAX_NAME -> tr("Names can be up to %@ characters.", FeedLimits.MAX_NAME)
    '\n' in FeedRules.tidy(raw) -> tr("That name can't be used. Try another.")
    else -> null
}

@Composable
private fun LinkStep(feed: FeedModel) = StepPage(
    tr("Use your other device's account"),
    tr("On the device that already has your feed account, open Settings, then Feed account, then Devices, and make a code. Type it here."),
    buttons = {},
) { LinkCodeEntry(feed) }

@Composable
fun TextLink(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) = TextButton(onClick, modifier) {
    Text(text, Modifier.padding(vertical = Space.xs), style = MaterialTheme.typography.labelLarge, color = Contrail.colors.ink, textAlign = TextAlign.Center)
}

/** The box for a code from another device. Used at the join step and on the Devices screen. */
@Composable
fun LinkCodeEntry(feed: FeedModel, modifier: Modifier = Modifier, onLinked: () -> Unit = {}) {
    val device = LocalDevice.current
    val scope = rememberCoroutineScope()
    var code by rememberSaveable { mutableStateOf("") }
    var busy by remember { mutableStateOf(false) }
    var refused by remember { mutableStateOf<String?>(null) }
    val ready = FeedRules.cleanLinkCode(code).length >= SHORTEST_CODE
    fun link() {
        if (!ready || busy) return
        busy = true
        scope.launch {
            refused = feed.claimLinkCode(code, device.deviceName)?.message
            busy = false
            if (refused == null) {
                code = ""
                device.tap(Device.Tap.Success)
                onLinked()
            }
        }
    }
    Column(modifier, verticalArrangement = Arrangement.spacedBy(Space.m)) {
        TextBox(
            code, { code = it.uppercase(); refused = null }, tr("Code from the other device"), hint = "XXXX XXXX", problem = refused, style = Contrail.type.figure,
            keyboard = KeyboardOptions(capitalization = KeyboardCapitalization.Characters, imeAction = ImeAction.Done),
            actions = KeyboardActions(onDone = { link() }),
        )
        SoftButton(tr("Link this phone"), ::link, Modifier.fillMaxWidth(), enabled = ready, busy = busy)
    }
}

private const val SHORTEST_CODE = 6
