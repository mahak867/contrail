package app.contrail.ui.feed

import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyItemScope
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.AccountCircle
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.CloudOff
import androidx.compose.material.icons.rounded.Dns
import androidx.compose.material.icons.rounded.ErrorOutline
import androidx.compose.material.icons.rounded.Flight
import androidx.compose.material.icons.rounded.HourglassEmpty
import androidx.compose.material.icons.rounded.Notifications
import androidx.compose.material.icons.rounded.Person
import androidx.compose.material.icons.rounded.PhotoCamera
import androidx.compose.material.icons.rounded.Place
import androidx.compose.material.icons.rounded.Route
import androidx.compose.material.icons.rounded.Tune
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.feed.FeedAvailability
import app.contrail.core.feed.FeedModel
import app.contrail.core.feed.FeedPerson
import app.contrail.core.feed.FeedProblem
import app.contrail.core.feed.FeedRules
import app.contrail.core.feed.FeedScope
import app.contrail.core.feed.FeedState
import app.contrail.core.feed.FeedText
import app.contrail.core.feed.FeedTopic
import app.contrail.core.flight.FlightsModel
import app.contrail.core.i18n.tr
import app.contrail.ui.kit.ChoiceChip
import app.contrail.ui.kit.EmptyState
import app.contrail.ui.kit.IconTap
import app.contrail.ui.kit.Notice
import app.contrail.ui.kit.PillButton
import app.contrail.ui.kit.SampleBadge
import app.contrail.ui.kit.TabTitle
import app.contrail.ui.kit.rememberNow
import app.contrail.ui.nav.Navigator
import app.contrail.ui.nav.Screen
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlin.math.roundToInt

/** A photo takes at most this much of the screen's height, so its caption and like row are there too. */
private const val PHOTO_SHARE = 0.58f

fun photoCap(screen: Dp): Dp = (screen * PHOTO_SHARE).coerceAtLeast(240.dp)

@Composable
fun FeedHome(feed: FeedModel, flights: FlightsModel, nav: Navigator, bottomInset: Dp, modifier: Modifier = Modifier) {
    val state by feed.state.collectAsState()
    val mine by flights.state.collectAsState()
    val sample = state.availability == FeedAvailability.Sample
    LaunchedEffect(mine.flights, sample) { feed.setMyRoutes(FeedRules.routes(mine.flights, sampleFeed = sample)) }

    FeedFrame(feed, nav, modifier, bottom = bottomInset + 76.dp, covered = bottomInset) { actions ->
        when (state.availability) {
            FeedAvailability.NotConfigured -> Unavailable(
                Icons.Rounded.Dns, tr("No feed yet"), tr("The feed needs a Contrail server. Add its address in Settings."),
                tr("Open settings"), { nav.open(Screen.Settings) }, bottomInset,
            )
            FeedAvailability.TurnedOff -> Unavailable(
                Icons.Rounded.PhotoCamera, tr("The feed is turned off"), tr("Your Contrail server is there, but its feed isn't turned on. Your flights work as usual."),
                tr("Try again"), feed::refresh, bottomInset,
            )
            else -> Posts(state, actions, bottomInset)
        }
    }
}

@Composable
private fun Unavailable(icon: ImageVector, title: String, text: String, action: String, onAction: () -> Unit, bottomInset: Dp) = Column(Modifier.fillMaxSize()) {
    TabTitle(tr("Feed"), Modifier.padding(top = Space.s))
    Box(Modifier.weight(1f).fillMaxWidth().padding(bottom = bottomInset), contentAlignment = Alignment.Center) { EmptyState(icon, title, text, action = action, onAction = onAction) }
}

/** The title slides away with the first swipe and comes back with a swipe down; the tabs stay. */
private class CollapsingTitle : NestedScrollConnection {
    var height by mutableStateOf(0)
    var shift by mutableStateOf(0f)

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset {
        shift = (shift + available.y).coerceIn(-height.toFloat(), 0f)
        return Offset.Zero
    }
}

@Composable
private fun Posts(state: FeedState, actions: FeedActions, bottomInset: Dp) = BoxWithConstraints(Modifier.fillMaxSize().clipToBounds()) {
    val cap = photoCap(maxHeight)
    val title = remember { CollapsingTitle() }
    // Each list keeps its own place.
    val lists = FeedScope.entries.associateWith { rememberLazyListState() }
    val list = lists.getValue(state.scope)
    val density = LocalDensity.current
    var headerHeight by remember { mutableStateOf(0) }

    LaunchedEffect(state.scope) { title.shift = 0f }
    LaunchedEffect(state.topic) { if (state.scope == FeedScope.ForYou) list.scrollToItem(0) }
    LoadMoreAtEnd(list, state.posts.items.size, state.posts.hasMore && state.posts.problem == null, actions.feed::loadMore)
    // Your own new post belongs in view.
    LaunchedEffect(state.pending.size) { if (state.pending.isNotEmpty()) list.animateScrollToItem(0) }

    Box(Modifier.fillMaxSize().nestedScroll(title)) {
        PostList(
            state, actions, cap, list,
            PaddingValues(top = with(density) { headerHeight.toDp() } + Space.xs, bottom = bottomInset + 96.dp),
        )
    }
    Column(
        Modifier.fillMaxWidth().onSizeChanged { headerHeight = it.height }.offsetY { title.shift }.background(Contrail.colors.ground),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(Modifier.widthIn(max = Space.reading).fillMaxWidth()) {
            Row(Modifier.onSizeChanged { title.height = it.height }.graphicsLayer { alpha = 1f + title.shift / title.height.coerceAtLeast(1) }) {
                FeedTitle(state, actions.nav)
            }
            ScopeTabs(state.scope, actions.feed::setScope)
        }
    }
    NewPostButton({ actions.nav.open(Screen.NewPost()) }, Modifier.align(Alignment.BottomCenter).widthIn(max = Space.reading).fillMaxWidth().padding(end = Space.edge, bottom = bottomInset + Space.l))
}

private fun Modifier.offsetY(y: () -> Float) = offset { IntOffset(0, y().roundToInt()) }

@Composable
private fun FeedTitle(state: FeedState, nav: Navigator) = TabTitle(tr("Feed"), Modifier.padding(top = Space.xs)) {
    if (state.availability == FeedAvailability.Sample) SampleBadge(Modifier.padding(end = Space.xs))
    Box {
        val badge = FeedText.badge(state.unread)
        IconTap(Icons.Rounded.Notifications, listOfNotNull(tr("Activity"), FeedText.spokenBadge(state.unread)).joinToString(", "), { nav.open(Screen.Activity) })
        if (badge != null) Text(
            badge,
            Modifier.align(Alignment.TopEnd).offset(x = (-3).dp, y = 5.dp).border(2.dp, Contrail.colors.ground, Corner.pill).padding(2.dp).background(Contrail.colors.routeFill, Corner.pill)
                .widthIn(min = 17.dp).padding(horizontal = 5.dp).clearAndSetSemantics { },
            // As large as the bell it sits on, whatever the text size: the number is also spoken, and first on the next screen.
            style = Contrail.type.tiny.copy(fontSize = 11.sp / LocalDensity.current.fontScale, lineHeight = 15.sp / LocalDensity.current.fontScale, textAlign = TextAlign.Center), color = Color.White, maxLines = 1,
        )
    }
    val me = state.account
    if (me == null) IconTap(Icons.Rounded.AccountCircle, tr("Your profile"), { nav.open(Screen.Profile("me")) })
    else Box(
        Modifier.size(Space.touch).clip(CircleShape).clickable(role = Role.Button) { nav.open(Screen.Profile("me")) }.semantics { contentDescription = tr("Your profile") },
        contentAlignment = Alignment.Center,
    ) {
        Avatar(me.id, me.displayName, state.posts.items.firstOrNull { it.mine }?.author?.avatar, 30.dp)
    }
}

@Composable
private fun ScopeTabs(scope: FeedScope, onPick: (FeedScope) -> Unit) = Row(Modifier.fillMaxWidth().padding(end = Space.xs), verticalAlignment = Alignment.CenterVertically) {
    Row(Modifier.weight(1f).horizontalScroll(rememberScrollState()).padding(start = 6.dp).selectableGroup()) {
        listOf(FeedScope.ForYou, FeedScope.Following, FeedScope.Everyone).forEach { ScopeTab(it.title, it == scope) { onPick(it) } }
    }
    var open by remember { mutableStateOf(false) }
    val more = listOf(FeedScope.MyRoutes to Icons.Rounded.Route, FeedScope.Mine to Icons.Rounded.Person)
    Box {
        IconTap(Icons.Rounded.Tune, tr("More feeds"), { open = true }, tint = if (more.any { it.first == scope }) Contrail.colors.ink else Contrail.colors.muted)
        PopupMenu(open, { open = false }, more.map { (s, icon) -> MenuItem(s.title, if (s == scope) Icons.Rounded.Check else icon) { onPick(s) } })
    }
}

@Composable
private fun ScopeTab(text: String, selected: Boolean, onClick: () -> Unit) {
    val c = Contrail.colors
    val bar by animateDpAsState(if (selected) 22.dp else 0.dp, Motion.snappy(LocalReduceMotion.current))
    Column(
        Modifier.clip(Corner.tile).selectable(selected, role = Role.Tab, onClick = onClick).heightIn(min = Space.touch).padding(horizontal = 10.dp),
        verticalArrangement = Arrangement.Center, horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Spacer(Modifier.height(7.dp))
        Text(text, style = MaterialTheme.typography.titleSmall.copy(fontWeight = FontWeight.SemiBold), color = if (selected) c.ink else c.muted, maxLines = 1)
        Box(Modifier.padding(top = Space.xs).width(bar).height(3.dp).background(c.ink, Corner.pill))
    }
}

@Composable
private fun NewPostButton(onClick: () -> Unit, modifier: Modifier) = Box(modifier, contentAlignment = Alignment.BottomEnd) {
    val shape = RoundedCornerShape(18.dp)
    Box(
        Modifier.shadow(10.dp, shape).size(58.dp).clip(shape).background(Contrail.colors.routeFill).clickable(role = Role.Button, onClick = onClick).semantics { contentDescription = tr("New post") },
        contentAlignment = Alignment.Center,
    ) { Icon(Icons.Rounded.Add, null, Modifier.size(28.dp), tint = Color.White) }
}

@Composable
private fun PostList(state: FeedState, actions: FeedActions, cap: Dp, list: LazyListState, padding: PaddingValues) {
    val feed = actions.feed
    val now by rememberNow(60_000)
    val posts = state.posts
    val problem = posts.problem
    val context = remember(now, state.availability, cap, state.followingIds, state.account) {
        PostContext(now, state.availability == FeedAvailability.Sample, cap, state.followingIds, state.account?.id)
    }
    LazyColumn(Modifier.fillMaxSize(), list, contentPadding = padding, horizontalAlignment = Alignment.CenterHorizontally) {
        if (state.scope == FeedScope.ForYou && (state.topic != null || state.trending.airports.isNotEmpty() || state.trending.aircraft.isNotEmpty())) {
            item("trending", "trending") { Trending(state, feed::setTopic, Modifier.column()) }
        }
        if (state.scope == FeedScope.MyRoutes || state.scope == FeedScope.Mine) item("scope", "scope") {
            Box(Modifier.column().padding(horizontal = Space.edge)) { ChoiceChip(state.scope.title, true, { feed.setScope(FeedScope.ForYou) }, icon = Icons.Rounded.Close) }
        }
        if (posts.items.isNotEmpty()) staleNotice(state)?.let { text ->
            item("stale", "stale") { Notice(text, Modifier.row(), offline = !state.online, action = if (state.online) tr("Try again") else null, onAction = feed::refresh) }
        }
        items(state.pending, { "pending-${it.id}" }, { "pending" }) { PendingRow(it, state.online, feed, Modifier.row()) }
        items(posts.items, { it.id }, { if (it.photo != null) "photo" else "words" }) { PostCard(it, context, actions, Modifier.row()) }
        if (posts.items.isEmpty()) when {
            problem != null -> item("problem") { Centred { FeedTrouble(problem, state.online, feed::refresh) } }
            posts.loaded -> item("empty") { if (state.scope == FeedScope.Following && state.suggestions.isNotEmpty()) EmptyScope(state, actions) else Centred { EmptyScope(state, actions) } }
            else -> items(2, { "skeleton-$it" }) { PostSkeleton(cap, Modifier.row().semantics { if (it == 0) contentDescription = tr("Loading posts") }) }
        } else item("end", "end") { ListEnd(posts.loadingMore, problem?.takeIf { !posts.stale }, posts.hasMore, tr("Couldn't load more posts."), feed::loadMore) }
    }
}

/** A little above the middle of what is left, where the eye lands. */
@Composable
private fun LazyItemScope.Centred(content: @Composable () -> Unit) = Box(Modifier.fillParentMaxHeight(0.66f), contentAlignment = Alignment.Center) { content() }

private fun Modifier.column() = widthIn(max = Space.reading).fillMaxWidth()
/** Twelve points either side, not sixteen: the photo is what the screen is for. */
private fun Modifier.row() = column().padding(horizontal = Space.m).padding(bottom = 14.dp)

private fun staleNotice(state: FeedState): String? = when {
    !state.online -> tr("You're offline. These are saved posts.")
    state.posts.stale && state.posts.problem != null -> tr("Couldn't refresh. %@", state.posts.problem?.message)
    else -> null
}

@Composable
private fun Trending(state: FeedState, onPick: (FeedTopic?) -> Unit, modifier: Modifier) {
    val topics = remember(state.trending, state.topic) {
        val airports = state.trending.airports.map { FeedTopic(FeedTopic.Kind.Airport, it.key) to it.posts }
        val aircraft = state.trending.aircraft.map { FeedTopic(FeedTopic.Kind.Aircraft, it.key) to it.posts }
        // One of each in turn, so the first few on screen aren't all airports.
        val mixed = (0 until maxOf(airports.size, aircraft.size)).flatMap { listOfNotNull(airports.getOrNull(it), aircraft.getOrNull(it)) }
        val picked = state.topic
        if (picked == null || mixed.any { it.first == picked }) mixed else listOf(picked to 0) + mixed
    }
    LazyRow(modifier, contentPadding = PaddingValues(horizontal = Space.edge), horizontalArrangement = Arrangement.spacedBy(Space.s), verticalAlignment = Alignment.CenterVertically) {
        item { Text(tr("Trending"), Modifier.padding(end = 2.dp).semantics { heading() }, style = MaterialTheme.typography.labelLarge, color = Contrail.colors.muted) }
        items(topics, { "${it.first.kind}-${it.first.key}" }) { (topic, count) ->
            val on = topic == state.topic
            ChoiceChip(
                topic.key, on, { onPick(if (on) null else topic) }, Modifier.semantics { contentDescription = FeedText.spokenTopic(topic, count) },
                icon = if (on) Icons.Rounded.Close else if (topic.kind == FeedTopic.Kind.Airport) Icons.Rounded.Place else Icons.Rounded.Flight,
                count = count.takeIf { it > 0 }?.toString(),
            )
        }
    }
}

/** Nothing to show and a reason why. */
@Composable
fun FeedTrouble(problem: FeedProblem, online: Boolean, onRetry: () -> Unit, modifier: Modifier = Modifier) {
    val offline = !online || problem.kind == FeedProblem.Kind.Offline
    when {
        offline -> EmptyState(
            Icons.Rounded.CloudOff, tr("You're offline"), tr("Posts you've seen before show here once they've loaded. Connect to see what's new."), modifier, tr("Try again"), onRetry,
        )
        problem.kind == FeedProblem.Kind.RateLimited -> EmptyState(Icons.Rounded.HourglassEmpty, tr("Taking a short break"), tr("The server asked for a pause after a lot of activity.") + " " + problem.message, modifier)
        else -> EmptyState(if (problem.kind == FeedProblem.Kind.Server) Icons.Rounded.Dns else Icons.Rounded.ErrorOutline, tr("Couldn't load this"), problem.message, modifier, tr("Try again"), onRetry)
    }
}

@Composable
private fun EmptyScope(state: FeedState, actions: FeedActions) {
    val nav = actions.nav
    when {
        state.topic != null -> EmptyState(Icons.Rounded.PhotoCamera, tr("No posts yet"), tr("Nobody posted about %@ lately.", state.topic?.key), action = tr("Show every post"), onAction = { actions.feed.setTopic(null) })
        state.scope == FeedScope.ForYou -> EmptyState(Icons.Rounded.PhotoCamera, tr("Nothing for you yet"), tr("The best posts from the last few days show here, with more from people and places you follow and fly."), action = tr("See everyone's posts"), onAction = { actions.feed.setScope(FeedScope.Everyone) })
        state.scope == FeedScope.Following -> Column(Modifier.column()) {
            EmptyState(Icons.Rounded.Person, tr("Nobody followed yet"), tr("Tap Follow on a post or a profile and their posts show here."))
            if (state.suggestions.isNotEmpty()) Suggestions(state.suggestions, actions)
        }
        state.scope == FeedScope.Everyone -> EmptyState(Icons.Rounded.PhotoCamera, tr("No posts yet"), tr("Be the first: post a photo from one of your flights."), action = tr("New post"), onAction = { nav.open(Screen.NewPost()) })
        state.scope == FeedScope.MyRoutes -> EmptyState(Icons.Rounded.Route, tr("Nothing on your routes yet"), tr("Posts from people who flew the routes in your Passport show here."), action = tr("See everyone's posts"), onAction = { actions.feed.setScope(FeedScope.Everyone) })
        else -> EmptyState(Icons.Rounded.PhotoCamera, tr("You haven't posted yet"), tr("Your posts show here. Start with a photo from one of your flights."), action = tr("New post"), onAction = { nav.open(Screen.NewPost()) })
    }
}

@Composable
private fun Suggestions(people: List<FeedPerson>, actions: FeedActions) = Column(Modifier.fillMaxWidth().padding(horizontal = Space.edge)) {
    Text(tr("People to follow"), Modifier.padding(bottom = Space.xs).semantics { heading() }, style = MaterialTheme.typography.titleMedium, color = Contrail.colors.ink)
    people.forEach { PersonRow(it, actions, detail = FeedText.suggestionReason(it)) }
}

/** The last row: more on its way, a retry, or that this was everything. */
@Composable
fun ListEnd(loading: Boolean, problem: FeedProblem?, hasMore: Boolean, failed: String, onRetry: () -> Unit, showEnd: Boolean = true) = CentredLine {
    when {
        loading -> CircularProgressIndicator(Modifier.size(22.dp).semantics { contentDescription = tr("Loading") }, color = Contrail.colors.muted, strokeWidth = 2.dp)
        problem != null -> Row(horizontalArrangement = Arrangement.spacedBy(Space.m), verticalAlignment = Alignment.CenterVertically) {
            Text(failed, Modifier.weight(1f, fill = false), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted)
            PillButton(tr("Try again"), onRetry, tint = Contrail.colors.ink)
        }
        !hasMore && showEnd -> Text(tr("You're all caught up"), style = MaterialTheme.typography.bodyMedium, color = Contrail.colors.muted)
    }
}

/** Asks for the next page a little before the end is reached. */
@Composable
fun LoadMoreAtEnd(list: LazyListState, size: Int, more: Boolean, load: () -> Unit) {
    val near by remember(list) { derivedStateOf { (list.layoutInfo.visibleItemsInfo.lastOrNull()?.index ?: 0) >= list.layoutInfo.totalItemsCount - 4 } }
    LaunchedEffect(near, size, more) { if (near && more && size > 0) load() }
}
