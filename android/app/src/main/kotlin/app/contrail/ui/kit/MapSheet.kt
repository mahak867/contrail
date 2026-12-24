package app.contrail.ui.kit

import androidx.compose.animation.core.animate
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.Orientation
import androidx.compose.foundation.gestures.draggable
import androidx.compose.foundation.gestures.rememberDraggableState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.runtime.Composable
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.Saver
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.Velocity
import androidx.compose.ui.unit.dp
import app.contrail.core.i18n.tr
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.Corner
import app.contrail.ui.theme.LocalReduceMotion
import app.contrail.ui.theme.Motion
import app.contrail.ui.theme.Space
import kotlinx.coroutines.launch
import kotlin.math.abs
import kotlin.math.roundToInt

/** A sheet over a map that rests in two places: low, with the map showing, and full. */
@Stable
class MapSheetState(full: Boolean = false) {
    /** 0 at the low stop, 1 when full. */
    var raised by mutableFloatStateOf(if (full) 1f else 0f)
        private set
    /** Where it rests, or is about to. */
    var isFull by mutableStateOf(full)
        private set
    internal var moving by mutableStateOf(false)
        private set
    internal var travel = 1f
    private var turn = 0

    /** Takes as much of [dy] as there is room for, and says how much that was. */
    internal fun drag(dy: Float): Float {
        turn++
        moving = true
        val before = raised
        raised = (raised - dy / travel).coerceIn(0f, 1f)
        return (before - raised) * travel
    }

    internal suspend fun settle(velocity: Float, reduce: Boolean) = moveTo(
        full = if (abs(velocity) > 700f) velocity < 0 else raised > 0.5f, velocity = -velocity / travel, reduce = reduce,
    )

    suspend fun moveTo(full: Boolean, reduce: Boolean, velocity: Float = 0f) {
        val mine = ++turn
        isFull = full
        moving = true
        try {
            animate(raised, if (full) 1f else 0f, velocity, Motion.snappy(reduce)) { value, _ -> if (turn == mine) raised = value.coerceIn(0f, 1f) }
        } finally {
            if (turn == mine) moving = false
        }
    }

    companion object {
        val Saver = Saver<MapSheetState, Boolean>(save = { it.isFull }, restore = { MapSheetState(it) })
    }
}

@Composable
fun rememberMapSheetState(full: Boolean = false): MapSheetState = rememberSaveable(saver = MapSheetState.Saver) { MapSheetState(full) }

/** Lifts the sheet before the list scrolls, and lowers it once the list is back at its top. */
private class SheetScroll(private val state: MapSheetState, private val reduce: Boolean) : NestedScrollConnection {
    /** A fling that reaches the top of the list stops there; only a finger lowers the sheet. */
    private var flinging = false

    override fun onPreScroll(available: Offset, source: NestedScrollSource): Offset =
        if (available.y < 0 && state.raised < 1f && !flinging) Offset(0f, state.drag(available.y)) else Offset.Zero

    override fun onPostScroll(consumed: Offset, available: Offset, source: NestedScrollSource): Offset =
        if (available.y > 0 && !flinging) Offset(0f, state.drag(available.y)) else Offset.Zero

    override suspend fun onPreFling(available: Velocity): Velocity {
        if (state.raised > 0f && state.raised < 1f) {
            state.settle(available.y, reduce)
            return available
        }
        if (state.moving) state.settle(0f, reduce)
        flinging = true
        return Velocity.Zero
    }

    override suspend fun onPostFling(consumed: Velocity, available: Velocity): Velocity {
        flinging = false
        return Velocity.Zero
    }
}

/**
 * [map] fills the screen and gets the part of it the resting sheet covers; [bar] floats over the map; the sheet holds
 * [header], which stays, and [content], which scrolls. [topGap] is what stays visible above a full sheet.
 */
@Composable
fun MapSheet(
    state: MapSheetState,
    map: @Composable (covered: PaddingValues) -> Unit,
    header: @Composable ColumnScope.() -> Unit,
    modifier: Modifier = Modifier,
    share: Float = 0.56f,
    topGap: Dp = Space.s,
    bar: @Composable BoxScope.() -> Unit = {},
    content: @Composable ColumnScope.() -> Unit,
) {
    val scope = rememberCoroutineScope()
    val reduce = LocalReduceMotion.current
    val density = LocalDensity.current
    val scroll = remember(state, reduce) { SheetScroll(state, reduce) }
    BoxWithConstraints(modifier.fillMaxSize()) {
        val whole = maxHeight
        val low = whole * share
        map(PaddingValues(bottom = low))
        Box(Modifier.fillMaxSize().statusBarsPadding(), content = bar)
        BoxWithConstraints(Modifier.fillMaxSize().statusBarsPadding().padding(top = topGap), contentAlignment = Alignment.TopCenter) {
            val gap = (maxHeight - low).coerceAtLeast(0.dp)
            val travel = with(density) { gap.toPx() }.coerceAtLeast(1f)
            state.travel = travel
            // At rest the sheet ends where the screen does, so the end of a list can be reached without lifting it.
            val short = !state.isFull && !state.moving
            Column(
                Modifier.offset { IntOffset(0, ((1 - state.raised) * travel).roundToInt()) }
                    .widthIn(max = Space.reading).fillMaxWidth()
                    .then(if (short) Modifier.padding(bottom = gap) else Modifier).fillMaxHeight()
                    .clip(Corner.sheet).background(Contrail.colors.sheet).nestedScroll(scroll),
            ) {
                val toggle = tr(if (state.isFull) "Show map" else "Expand")
                Column(
                    Modifier.fillMaxWidth().draggable(
                        rememberDraggableState { state.drag(it) }, Orientation.Vertical,
                        onDragStopped = { velocity -> scope.launch { state.settle(velocity, reduce) } },
                    ),
                ) {
                    Grabber(
                        Modifier.semantics {
                            contentDescription = tr("Sheet")
                            customActions = listOf(CustomAccessibilityAction(toggle) { scope.launch { state.moveTo(!state.isFull, reduce) }; true })
                        },
                    )
                    header()
                }
                Column(Modifier.weight(1f).fillMaxWidth(), content = content)
            }
        }
    }
}
