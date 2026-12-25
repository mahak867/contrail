package app.contrail.ui.globe

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.calculateEndPadding
import androidx.compose.foundation.layout.calculateStartPadding
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.Canvas
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.Stable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.PathFillType
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.rotate
import androidx.compose.ui.graphics.drawscope.translate
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextMeasurer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.drawText
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.contrail.core.geo.GeoMath
import app.contrail.core.geo.GlobeCamera
import app.contrail.core.geo.GlobeView
import app.contrail.core.geo.Land
import app.contrail.core.geo.SunMath
import app.contrail.core.i18n.tr
import app.contrail.core.model.Coord
import app.contrail.ui.theme.Contrail
import app.contrail.ui.theme.LocalReduceMotion
import java.time.Instant
import kotlin.math.PI
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot
import kotlin.math.sin

/** A route on the globe. The part up to [flown] (0 to 1) is solid, the rest is dashed. */
data class GlobeRoute(val from: Coord, val to: Coord, val flown: Double = 1.0, val quiet: Boolean = false)

data class GlobeMark(val place: Coord, val label: String, val strong: Boolean = false)

/** The plane itself. [live] is a position someone reported; otherwise it is drawn hollow, as an estimate. */
data class GlobePlane(val place: Coord, val bearing: Double, val live: Boolean, val label: String? = null)

data class GlobeScene(
    val routes: List<GlobeRoute> = emptyList(),
    val marks: List<GlobeMark> = emptyList(),
    val planes: List<GlobePlane> = emptyList(),
)

/** Holds the view of one globe. [goTo] glides there; a drag or a pinch takes over at once. */
@Stable
class GlobeState(start: GlobeCamera) {
    var camera by mutableStateOf(start)
        private set
    /** True once the reader has moved the globe, so the app stops moving it for them. */
    var touched by mutableStateOf(false)
        internal set
    private var turn = 0

    internal fun move(to: GlobeCamera) { turn++; camera = to }

    suspend fun goTo(target: GlobeCamera, animate: Boolean) {
        touched = false
        val mine = ++turn
        if (!animate) { camera = target; return }
        val from = camera
        Animatable(0f).animateTo(1f, tween(1100, easing = FastOutSlowInEasing)) {
            if (turn == mine) camera = GlobeCamera.between(from, target, value.toDouble())
        }
    }
}

@Composable
fun rememberGlobeState(start: GlobeCamera): GlobeState = remember { GlobeState(start) }

/**
 * The globe behind Flights, a flight and Passport: night sky, coastlines, daylight where it is day, routes in magenta.
 * Drawn on the phone from the coastlines in the app. [insets] is the part of the view covered by a sheet or bars.
 */
@Composable
fun Globe(
    state: GlobeState,
    scene: GlobeScene,
    description: String,
    now: Instant,
    modifier: Modifier = Modifier,
    insets: PaddingValues = PaddingValues(0.dp),
    interactive: Boolean = true,
    /** Turns slowly by itself until touched, when there is nothing to look at yet. */
    idle: Boolean = false,
) {
    val measurer = rememberTextMeasurer(cacheSize = 64)
    val colors = Contrail.colors
    val labelStyle = Contrail.type.tiny
    val reduce = LocalReduceMotion.current
    val direction = LocalLayoutDirection.current
    val density = LocalDensity.current

    if (idle && !reduce) {
        LaunchedEffect(state) {
            var last = withFrameMillis { it }
            while (!state.touched) {
                val t = withFrameMillis { it }
                state.move(state.camera.turned(-(t - last) / 1000.0 * 0.035, 0.0))
                last = t
            }
        }
    }

    BoxWithConstraints(modifier) {
        val left: Float; val top: Float; val width: Float; val height: Float
        with(density) {
            left = insets.calculateStartPadding(direction).toPx()
            top = insets.calculateTopPadding().toPx()
            width = (maxWidth.toPx() - left - insets.calculateEndPadding(direction).toPx()).coerceAtLeast(1f)
            height = (maxHeight.toPx() - top - insets.calculateBottomPadding().toPx()).coerceAtLeast(1f)
        }
        val gestures = if (!interactive) Modifier else Modifier.pointerInput(width, height) {
            detectTransformGestures { _, pan, zoom, _ ->
                state.touched = true
                val radius = GlobeView(state.camera, width, height).radius
                state.move(state.camera.turned((pan.x / radius).toDouble(), (pan.y / radius).toDouble()).zoomed(zoom.toDouble()))
            }
        }
        Canvas(
            Modifier.fillMaxSize().then(gestures).semantics {
                contentDescription = description
                if (interactive) customActions = listOf(
                    CustomAccessibilityAction(tr("Zoom in")) { state.touched = true; state.move(state.camera.zoomed(1.6)); true },
                    CustomAccessibilityAction(tr("Zoom out")) { state.touched = true; state.move(state.camera.zoomed(1 / 1.6)); true },
                )
            },
        ) {
            val view = GlobeView(state.camera, width, height, left + width / 2, top + height / 2)
            drawSky()
            drawGlobe(view, now)
            drawScene(view, scene, colors.route, colors.sky, measurer, labelStyle)
        }
    }
}

private val space = Color(0xFF04070D)
private val ocean = Color(0xFF0D2238)
private val oceanDay = Color(0xFF1A5480)
private val land = Color(0xFF3B556F)
private val shore = Color(0xFF9CC0DE)

private val stars: List<Triple<Float, Float, Float>> by lazy {
    val r = java.util.Random(11)
    List(140) { Triple(r.nextFloat(), r.nextFloat(), 0.25f + r.nextFloat() * 0.75f) }
}

private fun DrawScope.drawSky() {
    drawRect(space)
    for ((x, y, light) in stars) {
        drawCircle(Color.White.copy(alpha = 0.5f * light), radius = (0.5f + light * 0.7f) * density, center = Offset(x * size.width, y * size.height))
    }
}

private fun DrawScope.drawGlobe(view: GlobeView, now: Instant) {
    val middle = Offset(view.middleX, view.middleY)
    val r = view.radius
    val whole = r < hypot(size.width, size.height)
    if (whole) {
        // The air at the edge, brighter on the lit side.
        drawCircle(
            Brush.radialGradient(
                0.0f to Color.Transparent, 0.86f to Color.Transparent, 0.885f to Color(0xFF4FD2FF).copy(alpha = 0.34f),
                0.93f to Color(0xFF2B8FD0).copy(alpha = 0.12f), 1f to Color.Transparent,
                center = middle, radius = r * 1.13f,
            ),
            radius = r * 1.13f, center = middle,
        )
    }
    val disc = Path().apply { addOval(Rect(middle, r)) }
    val sun = SunMath.subsolarPoint(now)
    val sunUnit = FloatArray(3).also { Land.unit(sun.lat, sun.lon, it, 0) }
    val sx = view.across(sunUnit[0], sunUnit[1], sunUnit[2])
    val sy = -view.upward(sunUnit[0], sunUnit[1], sunUnit[2])
    val sz = view.depth(sunUnit[0], sunUnit[1], sunUnit[2])

    drawPath(disc, ocean)
    drawPath(disc, Brush.radialGradient(listOf(oceanDay.copy(alpha = 0.95f), oceanDay.copy(alpha = 0f)), center = middle + Offset(sx * r, sy * r), radius = r * 1.25f), alpha = ((sz + 0.9f) / 1.2f).coerceIn(0f, 1f))

    drawGraticule(view)
    drawLand(view)

    clipPath(disc) {
        // Night, in small steps from dusk to dark, so the edge is soft.
        for (step in 0..8) nightPath(view, sun, dip = step * 2.0)?.let { drawPath(it, Color(0xFF02050B).copy(alpha = 0.115f)) }
        if (whole) {
            drawPath(disc, Brush.radialGradient(0.72f to Color.Transparent, 1f to Color(0xFF02050B).copy(alpha = 0.55f), center = middle, radius = r))
        }
    }
    if (whole) drawCircle(Color(0xFF7FD9FF).copy(alpha = 0.35f), radius = r, center = middle, style = Stroke(1f * density))
}

private fun DrawScope.drawGraticule(view: GlobeView) {
    val step = when { view.camera.zoom > 9 -> 5; view.camera.zoom > 3 -> 10; else -> 30 }
    val path = Path()
    val sight = GeoMath.deg(view.sight.toDouble()) + step
    fun trace(points: Sequence<Coord>) {
        var pen = false
        for (p in points) {
            val s = view.project(p)
            if (s.visible) { if (pen) path.lineTo(s.x, s.y) else path.moveTo(s.x, s.y) }
            pen = s.visible
        }
    }
    val center = view.camera.center
    val lats = (-90 + step until 90 step step).filter { sight >= 90 || kotlin.math.abs(it - center.lat) < sight }
    for (lat in lats) trace((0..72).asSequence().map { Coord(lat.toDouble(), GlobeCamera.wrap(center.lon - 180 + it * 5.0)) })
    for (lon in -180 until 180 step step) trace((0..36).asSequence().map { Coord(-90 + it * 5.0, lon.toDouble()) })
    drawPath(path, Color(0xFF7FB4E0).copy(alpha = 0.09f), style = Stroke(1f * density))
}

/**
 * Coastlines crossing the edge of the globe follow the edge until they come back round. A shore that also surrounds
 * the point straight behind the view would come out inside out, so the whole disc is added for it (even-odd fill).
 */
private fun DrawScope.drawLand(view: GlobeView) {
    val fill = Path().apply { fillType = PathFillType.EvenOdd }
    val line = Path()
    val r = view.radius
    val near = 0.7f * density
    val sight = view.sight
    val behind = view.behind
    val limb = (PI / 2).toFloat()
    for (ring in Land.world.rings) {
        val c = ring.center
        val away = kotlin.math.acos(view.depth(c[0], c[1], c[2]).coerceIn(-1f, 1f))
        if (away - ring.reach > sight || ring.reach * r < near) continue
        val crosses = away + ring.reach > limb
        if (crosses && ring.reach > 0.3f && ring.contains(behind)) fill.addOval(Rect(Offset(view.middleX, view.middleY), r))
        var lastX = 0f; var lastY = 0f
        var started = false
        var pen = false
        val p = ring.xyz
        for (i in 0 until ring.size) {
            val x = p[i * 3]; val y = p[i * 3 + 1]; val z = p[i * 3 + 2]
            var h = view.across(x, y, z); var v = view.upward(x, y, z)
            val facing = view.depth(x, y, z) > 0f
            if (!facing) { val d = hypot(h, v).coerceAtLeast(1e-6f); h /= d; v /= d }
            val px = view.middleX + h * r; val py = view.middleY - v * r
            if (started && hypot(px - lastX, py - lastY) < near) continue
            if (!started) fill.moveTo(px, py) else fill.lineTo(px, py)
            if (facing) { if (pen) line.lineTo(px, py) else line.moveTo(px, py) }
            pen = facing
            started = true; lastX = px; lastY = py
        }
        if (started) fill.close()
    }
    drawPath(fill, land)
    drawPath(line, shore.copy(alpha = 0.55f), style = Stroke(0.8f * density, join = StrokeJoin.Round))
}

/** Where the sun is more than [dip] degrees below the horizon, as seen in this view. Null when that is nowhere on it. */
private fun nightPath(view: GlobeView, sun: Coord, dip: Double): Path? {
    val dark = Coord(-sun.lat, GlobeCamera.wrap(sun.lon + 180))
    val reach = (90 - dip) * PI / 180 * GeoMath.EARTH_RADIUS_KM
    val n = 96
    val spots = List(n) { view.project(GeoMath.destination(dark, it * 360.0 / n, reach)) }
    val first = (0 until n).firstOrNull { spots[it].visible && !spots[(it + n - 1) % n].visible }
    val path = Path()
    if (first == null) {
        if (!spots[0].visible) {
            if (view.project(dark).visible) path.addOval(Rect(Offset(view.middleX, view.middleY), view.radius)) else return null
        } else {
            spots.forEachIndexed { i, s -> if (i == 0) path.moveTo(s.x, s.y) else path.lineTo(s.x, s.y) }
            path.close()
        }
        return path
    }
    var last = spots[first]
    path.moveTo(last.x, last.y)
    var i = first
    while (spots[(i + 1) % n].visible) { i++; last = spots[i % n]; path.lineTo(last.x, last.y) }
    // Back along the edge of the globe, on the dark side.
    val d = FloatArray(3).also { Land.unit(dark.lat, dark.lon, it, 0) }
    fun angle(x: Float, y: Float) = atan2(y - view.middleY, x - view.middleX).toDouble()
    val a = angle(last.x, last.y); val b = angle(spots[first].x, spots[first].y)
    val via = atan2(-view.upward(d[0], d[1], d[2]), view.across(d[0], d[1], d[2])).toDouble()
    fun ahead(from: Double, to: Double) = ((to - from) % (2 * PI) + 2 * PI) % (2 * PI)
    val clockwise = ahead(a, via) <= ahead(a, b)
    val sweep = if (clockwise) ahead(a, b) else -ahead(b, a)
    for (k in 0..40) {
        val t = a + sweep * k / 40
        path.lineTo(view.middleX + (cos(t) * view.radius).toFloat(), view.middleY + (sin(t) * view.radius).toFloat())
    }
    path.close()
    return path
}

private fun DrawScope.drawScene(view: GlobeView, scene: GlobeScene, route: Color, sky: Color, measurer: TextMeasurer, style: TextStyle) {
    for (r in scene.routes) {
        val color = if (r.quiet) route.copy(alpha = 0.5f) else route
        val width = (if (r.quiet) 1.6f else 3f) * density
        val points = GeoMath.greatCircle(r.from, r.to, 128)
        val split = (r.flown.coerceIn(0.0, 1.0) * (points.size - 1)).toInt()
        fun trace(range: IntRange) = Path().apply {
            var pen = false
            for (i in range) {
                val s = view.project(points[i])
                if (s.visible) { if (pen) lineTo(s.x, s.y) else moveTo(s.x, s.y) }
                pen = s.visible
            }
        }
        if (split < points.size - 1) {
            drawPath(trace(split until points.size), color.copy(alpha = color.alpha * 0.9f), style = Stroke(width * 0.8f, cap = StrokeCap.Round, pathEffect = PathEffect.dashPathEffect(floatArrayOf(5f * density, 6f * density))))
        }
        if (split > 0) {
            val done = trace(0..split)
            if (!r.quiet) drawPath(done, color.copy(alpha = 0.22f), style = Stroke(width * 3.2f, cap = StrokeCap.Round, join = StrokeJoin.Round))
            drawPath(done, color, style = Stroke(width, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
    }

    val taken = mutableListOf<Rect>()
    // Planes first: their spot is kept clear of airport labels.
    val planes = scene.planes.mapNotNull { p -> view.project(p.place).takeIf { it.visible }?.let { p to Offset(it.x, it.y) } }
    planes.forEach { (_, at) -> taken += Rect(at, 15f * density) }

    for (m in scene.marks.sortedByDescending { it.strong }) {
        val s = view.project(m.place)
        if (!s.visible) continue
        val at = Offset(s.x, s.y)
        val dot = (if (m.strong) 4.6f else 3.4f) * density
        drawCircle(space, dot + 1.6f * density, at)
        drawCircle(route, dot, at)
        drawCircle(Color.White, dot * 0.52f, at)
        val text = measurer.measure(m.label, style.copy(fontSize = if (m.strong) 13.sp else 11.sp, color = Color.White))
        val w = text.size.width.toFloat(); val h = text.size.height.toFloat()
        val gap = dot + 4f * density
        val spots = listOf(Offset(at.x - w / 2, at.y + gap), Offset(at.x - w / 2, at.y - gap - h), Offset(at.x + gap, at.y - h / 2), Offset(at.x - gap - w, at.y - h / 2))
        val place = spots.firstOrNull { o ->
            val box = Rect(o, Size(w, h))
            box.left >= 0 && box.right <= size.width && taken.none { it.overlaps(box) }
        } ?: continue
        taken += Rect(place, Size(w, h))
        taken += Rect(at, dot)
        drawText(measurer, m.label, place + Offset(0f, 1f * density), style.copy(fontSize = if (m.strong) 13.sp else 11.sp, color = space.copy(alpha = 0.8f)))
        drawText(text, topLeft = place)
    }

    for ((p, at) in planes) {
        val nose = GeoMath.destination(p.place, p.bearing, 20.0).let { view.project(it) }
        val angle = GeoMath.deg(atan2((nose.y - at.y).toDouble(), (nose.x - at.x).toDouble())).toFloat() + 90f
        drawCircle((if (p.live) sky else route).copy(alpha = 0.2f), 17f * density, at)
        translate(at.x, at.y) {
            rotate(angle, Offset.Zero) {
                val shape = planeShape(1.05f * density)
                drawPath(shape, space, style = Stroke(5f * density, join = StrokeJoin.Round))
                if (p.live) drawPath(shape, Color.White) else {
                    drawPath(shape, space)
                    drawPath(shape, Color.White, style = Stroke(1.7f * density, join = StrokeJoin.Round))
                }
            }
        }
        p.label?.let { label ->
            val text = measurer.measure(label, style.copy(fontSize = 11.sp, color = Color.White))
            drawText(text, topLeft = Offset((at.x - text.size.width / 2).coerceIn(4f, size.width - text.size.width - 4f), at.y + 18f * density))
        }
    }
}

/** An airliner seen from above, nose up, about 22 units long. */
fun planeShape(unit: Float): Path = Path().apply {
    fun p(x: Float, y: Float) = Offset(x * unit, y * unit)
    fun to(x: Float, y: Float) = p(x, y).let { lineTo(it.x, it.y) }
    p(0f, -11f).let { moveTo(it.x, it.y) }
    cubicTo(1.1f * unit, -10.4f * unit, 1.5f * unit, -8.6f * unit, 1.5f * unit, -6.8f * unit)
    to(1.5f, -2.8f); to(10f, 3f); to(10f, 5f); to(1.5f, 2.4f); to(1.3f, 7.2f); to(4f, 9.4f); to(4f, 10.8f); to(0f, 9.8f)
    to(-4f, 10.8f); to(-4f, 9.4f); to(-1.3f, 7.2f); to(-1.5f, 2.4f); to(-10f, 5f); to(-10f, 3f); to(-1.5f, -2.8f); to(-1.5f, -6.8f)
    cubicTo(-1.5f * unit, -8.6f * unit, -1.1f * unit, -10.4f * unit, 0f, -11f * unit)
    close()
}
