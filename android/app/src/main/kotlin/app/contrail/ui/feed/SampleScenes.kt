package app.contrail.ui.feed

import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.BlendMode
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Canvas
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.CanvasDrawScope
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.graphics.drawscope.withTransform
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.floor
import kotlin.math.max
import kotlin.math.pow
import kotlin.math.sin
import kotlin.random.Random

/**
 * The pictures of the sample feed, drawn here so nobody's photo is borrowed: `sample:0` to `sample:5` are sunrise over
 * the mountains, a city at night, a coast by day, sunset at the gate, the sky above the clouds and northern lights.
 * Each is painted once, off the main thread, at the size it is shown, and then only copied: a feed of them scrolls like
 * one of photos. Until it is ready, whatever is behind it shows.
 */
@Composable
fun SampleScene(index: Int, modifier: Modifier = Modifier) {
    BoxWithConstraints(modifier.clipToBounds()) {
        val key = SceneKey(Math.floorMod(index, scenes.size), constraints.maxWidth, constraints.maxHeight)
        if (!constraints.hasBoundedWidth || !constraints.hasBoundedHeight || key.width == 0 || key.height == 0) return@BoxWithConstraints
        val image by produceState(Painted.get(key), key) {
            value = Painted.get(key) ?: withContext(Dispatchers.Default) { paint(key) }.also { Painted.put(key, it) }
        }
        Spacer(Modifier.fillMaxSize().drawBehind {
            image?.let { drawImage(it, dstSize = IntSize(key.width, key.height), filterQuality = FilterQuality.Medium) }
        })
    }
}

private data class SceneKey(val scene: Int, val width: Int, val height: Int)

/** The last few pictures, so coming back to a post doesn't paint it again. */
private object Painted {
    private val kept = object : LinkedHashMap<SceneKey, ImageBitmap>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<SceneKey, ImageBitmap>) = size > 32
    }

    @Synchronized fun get(key: SceneKey): ImageBitmap? = kept[key]
    @Synchronized fun put(key: SceneKey, image: ImageBitmap) { kept[key] = image }
}

private fun paint(key: SceneKey): ImageBitmap {
    // Fewer pixels on a big surface: these are skies, and it saves most of the memory.
    val shrink = if (max(key.width, key.height) > LARGE) 0.6f else 1f
    val w = (key.width * shrink).toInt().coerceAtLeast(1)
    val h = (key.height * shrink).toInt().coerceAtLeast(1)
    val image = ImageBitmap(w, h)
    CanvasDrawScope().draw(Density(1f), LayoutDirection.Ltr, Canvas(image), Size(w.toFloat(), h.toFloat())) { cover(scenes[key.scene]) }
    return image
}

private const val LARGE = 900
/** Every scene is laid out this wide; its height follows from its shape. */
private const val W = 1000f

private class SceneArt(val height: Float, val draw: DrawScope.(h: Float) -> Unit)

private val scenes = listOf(
    SceneArt(750f) { sunrise(it) },
    SceneArt(1250f) { nightCity(it) },
    SceneArt(625f) { coast(it) },
    SceneArt(750f) { gateSunset(it) },
    SceneArt(500f) { aboveClouds(it) },
    SceneArt(1333f) { northernLights(it) },
)

/** Fills the space and crops the rest, as a photo would. */
private fun DrawScope.cover(scene: SceneArt) {
    val scale = max(size.width / W, size.height / scene.height)
    withTransform({
        translate((size.width - W * scale) / 2, (size.height - scene.height * scale) / 2)
        scale(scale, scale, Offset.Zero)
    }) { scene.draw(this, scene.height) }
}

// Pieces shared by the scenes

private fun Color.faded(alpha: Float) = copy(alpha = alpha.coerceIn(0f, 1f))

private fun hash(n: Int): Float {
    var x = n * 374761393 + 668265263
    x = (x xor (x ushr 13)) * 1274126177
    return ((x xor (x ushr 16)) and 0xFFFF) / 65535f
}

private fun smoothNoise(x: Float, seed: Int): Float {
    val i = floor(x).toInt()
    val f = x - i
    val s = f * f * (3 - 2 * f)
    return hash(i + seed * 7919) * (1 - s) + hash(i + 1 + seed * 7919) * s
}

/** Rough at every scale, from 0 to 1. [sharp] folds it into peaks. */
private fun noise(x: Float, seed: Int, octaves: Int = 5, sharp: Boolean = false): Float {
    var sum = 0f
    var weight = 0f
    var amp = 1f
    var freq = 1f
    repeat(octaves) { o ->
        val n = smoothNoise(x * freq, seed + o * 31)
        sum += amp * if (sharp) 1 - abs(2 * n - 1) else n
        weight += amp
        amp *= 0.5f
        freq *= 2.03f
    }
    return sum / weight
}

private fun DrawScope.sky(bottom: Float, vararg stops: Pair<Float, Color>) {
    drawRect(Brush.verticalGradient(*stops, startY = 0f, endY = bottom), Offset(-W, 0f), Size(3 * W, bottom))
}

private fun DrawScope.glow(at: Offset, radius: Float, color: Color, blend: BlendMode = BlendMode.Screen) {
    drawCircle(Brush.radialGradient(0f to color, 0.35f to color.faded(color.alpha * 0.42f), 1f to Color.Transparent, center = at, radius = radius), radius, at, blendMode = blend)
}

/** A soft ellipse: the brush stroke clouds and mist are made of. */
private fun DrawScope.puff(at: Offset, rx: Float, ry: Float, color: Color, blend: BlendMode = BlendMode.SrcOver) {
    withTransform({
        translate(at.x, at.y)
        scale(1f, ry / rx, Offset.Zero)
    }) {
        drawCircle(Brush.radialGradient(0f to color, 0.45f to color.faded(color.alpha * 0.6f), 1f to Color.Transparent, center = Offset.Zero, radius = rx), rx, Offset.Zero, blendMode = blend)
    }
}

/** A long streak of high cloud, thicker in the middle. */
private fun DrawScope.streak(x: Float, y: Float, length: Float, thick: Float, color: Color, seed: Int, slope: Float = 0f) {
    val n = 26
    for (i in 0 until n) {
        val t = i / (n - 1f)
        val body = sin(PI.toFloat() * t)
        val px = x + length * t
        puff(
            Offset(px, y + slope * length * t + (noise(t * 5, seed) - 0.5f) * thick * 2.2f),
            length / n * (1.8f + 1.4f * hash(seed + i)), thick * (0.25f + body * (0.5f + hash(seed * 3 + i))), color.faded(color.alpha * body),
        )
    }
}

private class Ridge(val top: (Float) -> Float, val path: Path)

private fun ridge(base: Float, tall: Float, freq: Float, seed: Int, floor: Float, octaves: Int = 6, sharp: Boolean = true): Ridge {
    val top = { x: Float -> base - tall * noise(x / W * freq + seed * 3.7f, seed, octaves, sharp).pow(1.35f) }
    val path = Path().apply {
        moveTo(-20f, floor)
        var x = -20f
        while (x <= W + 20) {
            lineTo(x, top(x))
            x += 2.5f
        }
        lineTo(W + 20, floor)
        close()
    }
    return Ridge(top, path)
}

/** Snow and rock: short strokes falling away from the ridge line, bright on the side the light comes from. */
private fun DrawScope.faces(r: Ridge, seed: Int, depth: Float, lit: Color, shade: Color, lightFromRight: Boolean) {
    clipPath(r.path) {
        val random = Random(seed)
        var x = -10f
        while (x < W + 10) {
            val slope = r.top(x + 6) - r.top(x - 6)
            val facesLight = if (lightFromRight) slope > 0.4f else slope < -0.4f
            val y = r.top(x)
            val length = depth * (0.35f + 0.65f * random.nextFloat())
            val lean = (if (lightFromRight) 1 else -1) * (if (facesLight) 0.55f else -0.5f) * length
            val p = Path().apply {
                moveTo(x - 3, y - 2)
                lineTo(x + 4, y - 2)
                lineTo(x + lean * 0.6f + 5, y + length * 0.55f)
                lineTo(x + lean, y + length)
                lineTo(x + lean * 0.4f - 4, y + length * 0.5f)
                close()
            }
            val color = if (facesLight) lit else shade
            drawPath(p, Brush.verticalGradient(0f to color, 1f to color.faded(0f), startY = y, endY = y + length))
            x += 3.2f
        }
    }
}

private fun DrawScope.stars(count: Int, bottom: Float, seed: Int, alpha: Float = 1f) {
    val random = Random(seed)
    repeat(count) {
        val at = Offset(random.nextFloat() * W, random.nextFloat() * bottom)
        val bright = random.nextFloat().pow(4)
        val fade = 1 - (at.y / bottom).pow(2)
        drawCircle(Color(0xFFEAF2FF).faded(alpha * fade * (0.25f + 0.75f * bright)), 0.7f + 1.5f * bright, at)
        if (bright > 0.8f) glow(at, 9f, Color(0x55BFD8FF).faded(0.3f * alpha * fade))
    }
}

// 0: sunrise over the mountains, from the window behind the wing

private fun DrawScope.sunrise(h: Float) {
    val horizon = h * 0.56f
    val sun = Offset(690f, horizon - 34)
    sky(
        h, 0f to Color(0xFF1D3468), 0.18f to Color(0xFF4A5A92), 0.34f to Color(0xFF9C7AA0), 0.46f to Color(0xFFE58F83),
        0.54f to Color(0xFFFFBE82), 0.6f to Color(0xFFFFE0A6), 1f to Color(0xFFFFD9A8),
    )
    glow(sun, 520f, Color(0x99FFB667))
    glow(sun, 210f, Color(0xCCFFE2A6))
    streak(60f, 118f, 620f, 13f, Color(0x66FFD0C0), 4, -0.03f)
    streak(420f, 176f, 560f, 10f, Color(0x77FFC3A2), 9, -0.02f)
    streak(-60f, 236f, 520f, 9f, Color(0x80FFB59A), 14, -0.015f)
    streak(560f, 262f, 420f, 7f, Color(0x99FFDFAE), 21)
    drawCircle(Color(0xFFFFF6DC), 23f, sun)
    glow(sun, 90f, Color(0xFFFFF1C8))

    // Far to near: paler and warmer in the distance, where there is more air to look through.
    class Layer(val base: Float, val tall: Float, val freq: Float, val seed: Int, val top: Color, val bottom: Color, val lit: Color, val depth: Float)
    val layers = listOf(
        Layer(horizon + 26, 74f, 5.2f, 3, Color(0xFFC98E9C), Color(0xFFF3B79B), Color(0x99FFDCC0), 20f),
        Layer(horizon + 66, 122f, 4.1f, 8, Color(0xFF9A7595), Color(0xFFDF9F98), Color(0xBBFFD2B4), 40f),
        Layer(horizon + 128, 168f, 3.1f, 15, Color(0xFF67608F), Color(0xFFB98499), Color(0xDDFFC9A8), 74f),
        Layer(horizon + 214, 214f, 2.3f, 25, Color(0xFF3B4274), Color(0xFF7C6690), Color(0xE6FFB995), 112f),
        Layer(horizon + 330, 236f, 1.7f, 34, Color(0xFF1C2850), Color(0xFF39426F), Color(0xCCF39A86), 128f),
    )
    for ((i, l) in layers.withIndex()) {
        val r = ridge(l.base, l.tall, l.freq, l.seed, h + 10)
        drawPath(r.path, Brush.verticalGradient(0f to l.top, 1f to l.bottom, startY = l.base - l.tall, endY = l.base + 60))
        faces(r, l.seed, l.depth, l.lit, l.top.faded(0.55f), lightFromRight = true)
        // Mist lying in the valley behind the next ridge.
        if (i < layers.lastIndex) {
            for (k in 0..15) {
                val x = k * 72f + 40 * hash(k + i * 50)
                puff(Offset(x, l.base + 14 + 26 * hash(k * 3 + i)), 150f, 18f + 10 * i, Color(0xFFFFD9BE).faded(0.34f - 0.05f * i))
            }
        }
    }
    glow(Offset(sun.x, horizon + 60), 420f, Color(0x55FFA860))
    wing(Offset(-30f, h * 0.99f), Offset(562f, h * 0.665f), Color(0xFF141B33), Color(0xFF3A3F63), Color(0xFFFFC596))
}

/** A wing seen from the cabin: the root at the lower left, the tip turned up, light along its leading edge. */
private fun DrawScope.wing(root: Offset, tip: Offset, dark: Color, pale: Color, rim: Color) {
    val d = tip - root
    fun on(t: Float, off: Float) = Offset(root.x + d.x * t, root.y + d.y * t + off)
    val body = Path().apply {
        moveTo(root.x, root.y - 118)
        val c = on(0.5f, -62f)
        quadraticBezierTo(c.x, c.y, tip.x, tip.y - 7)
        lineTo(tip.x + 13, tip.y - 1)
        val b = on(0.52f, 46f)
        quadraticBezierTo(b.x, b.y, root.x, root.y + 150)
        close()
    }
    drawPath(body, Brush.linearGradient(listOf(pale, dark), on(0.4f, -60f), on(0.5f, 70f)))
    clipPath(body) {
        // Panels, the flap line and its fairings.
        drawLine(Color.Black.faded(0.35f), on(0f, 30f), on(1f, 0f), 3f)
        drawLine(Color.White.faded(0.09f), on(0f, 25f), on(1f, -2f), 2f)
        for (t in listOf(0.24f, 0.45f, 0.63f, 0.78f)) drawLine(Color.Black.faded(0.22f), on(t, -90f * (1 - t)), on(t + 0.03f, 70f * (1 - t)), 2f)
        drawLine(Color.White.faded(0.07f), on(0f, -40f), on(1f, -4f), 26f)
    }
    val edge = Path().apply {
        moveTo(root.x, root.y - 118)
        val c = on(0.5f, -62f)
        quadraticBezierTo(c.x, c.y, tip.x, tip.y - 7)
    }
    drawPath(edge, Brush.horizontalGradient(listOf(rim.faded(0.15f), rim), root.x, tip.x), style = Stroke(3.4f, cap = StrokeCap.Round))
    val winglet = Path().apply {
        moveTo(tip.x - 34, tip.y - 9)
        quadraticBezierTo(tip.x + 10, tip.y - 14, tip.x + 38, tip.y - 78)
        lineTo(tip.x + 52, tip.y - 80)
        quadraticBezierTo(tip.x + 36, tip.y - 8, tip.x + 6, tip.y + 1)
        close()
    }
    drawPath(winglet, Brush.linearGradient(listOf(pale, dark), Offset(tip.x + 40, tip.y - 80), Offset(tip.x, tip.y)))
    drawLine(rim, Offset(tip.x + 51, tip.y - 79), Offset(tip.x + 33, tip.y - 22), 2.6f, StrokeCap.Round)
}

// 1: a city and its bay on approach at night

private fun DrawScope.nightCity(h: Float) {
    val horizon = h * 0.27f
    sky(horizon + 4, 0f to Color(0xFF050816), 0.55f to Color(0xFF121A3C), 0.85f to Color(0xFF3A2F5A), 1f to Color(0xFF8A5560))
    stars(170, horizon * 0.86f, 5)
    drawRect(Brush.verticalGradient(0f to Color(0xFF3A2A3A), 0.12f to Color(0xFF171629), 1f to Color(0xFF070914), startY = horizon, endY = h), Offset(0f, horizon), Size(W, h - horizon))
    glow(Offset(360f, horizon + 6), 520f, Color(0x66FF9A5A))

    // Depth: 0 at the horizon, 1 under the window.
    fun y(d: Float) = horizon + (h - horizon) * d
    fun shore(d: Float) = 560 + 250 * (d - 0.12f) + 210 * sin(d * 5.2f + 0.4f) * (0.35f + d) + 40 * (noise(d * 9, 77) - 0.5f)
    fun isWater(x: Float, d: Float) = x > shore(d) && !(d < 0.17f)

    val water = Path().apply {
        moveTo(W + 20, y(0.17f))
        var d = 0.17f
        while (d <= 1.02f) {
            lineTo(shore(d), y(d))
            d += 0.01f
        }
        lineTo(W + 20, h + 20)
        close()
    }

    val random = Random(11)
    val warm = listOf(Color(0xFFFFB45E), Color(0xFFFFCB86), Color(0xFFFFA048), Color(0xFFFFE3B8), Color(0xFFFFF2DA), Color(0xFFBFE3FF))
    // Loose lights everywhere, thicker towards the horizon.
    repeat(5200) {
        val d = random.nextFloat().pow(2.1f)
        val x = random.nextFloat() * W
        if (isWater(x, d) || random.nextFloat() > noise(x / 150 / (0.12f + d) + 9, 41, 3) * 1.5f) return@repeat
        val color = warm[(random.nextFloat().pow(1.6f) * warm.size).toInt().coerceAtMost(warm.lastIndex)]
        drawCircle(color.faded(0.25f + 0.65f * random.nextFloat()), 0.5f + 1.5f * d * random.nextFloat(), Offset(x, y(d)))
    }
    // Districts, each with streets that lie their own way.
    repeat(150) { k ->
        val d = 0.03f + hash(k * 3 + 500).pow(1.5f) * 1.0f
        val at = Offset(W * hash(k * 5 + 900), y(d))
        val size = (44 + 150 * hash(k + 40)) * (0.16f + d)
        val gap = size / (4 + 4 * hash(k + 77))
        val turn = hash(k * 11) * 1.5f
        val color = warm[k % warm.size]
        val streets = (size / gap).toInt()
        for (i in -streets..streets) for (across in listOf(false, true)) {
            var along = -size
            while (along < size) {
                val (u, v) = if (across) along to i * gap else i * gap to along
                val spot = Offset(at.x + u * cos(turn) - v * sin(turn), at.y + (u * sin(turn) + v * cos(turn)) * 0.42f)
                val depth = (spot.y - horizon) / (h - horizon)
                val inside = 1 - (u * u + v * v) / (size * size)
                if (inside > 0 && depth > 0.02f && !isWater(spot.x, depth) && random.nextFloat() < 0.35f + inside * 0.6f) {
                    drawCircle(color.faded((0.3f + 0.6f * random.nextFloat()) * (0.4f + inside)), 0.6f + 1.5f * depth, spot)
                }
                along += 3.6f + 5.5f * d
            }
        }
        puff(at, size * 1.3f, size * 0.6f, Color(0xFFFF9A48).faded(0.13f), BlendMode.Screen)
    }

    // A few big roads out of town, and two that ring it.
    fun road(points: List<Offset>, width: Float, color: Color) {
        for (i in 0 until points.lastIndex) {
            val (a, b) = points[i] to points[i + 1]
            val near = ((a.y - horizon) / (h - horizon)).coerceIn(0.03f, 1f)
            drawLine(color.faded(0.10f), a, b, width * near * 9, StrokeCap.Round, blendMode = BlendMode.Screen)
            drawLine(color.faded(0.22f), a, b, width * near * 3.6f, StrokeCap.Round, blendMode = BlendMode.Screen)
            drawLine(color, a, b, max(0.8f, width * near), StrokeCap.Round)
        }
    }
    fun land(points: List<Offset>) = points.takeWhile { !isWater(it.x, (it.y - horizon) / (h - horizon)) }
    for ((k, foot) in listOf(-760f, 60f, 640f).withIndex()) {
        val line = (0..60).map { i -> (0.02f + 0.98f * i / 60f).let { d -> Offset(400 + (foot - 400) * d.pow(0.9f) + 130 * (noise(d * 3.2f + k * 5, 63 + k, 2) - 0.5f) * (0.2f + d), y(d)) } }
        road(land(line), 4.2f, Color(0xFFFFC981))
    }
    for ((k, d) in listOf(0.24f, 0.63f).withIndex()) {
        val line = (0..50).map { i -> (i / 50f).let { t -> Offset(W * t, y(d + 0.11f * (0.4f + d) * sin(t * 3.6f + 1 + k * 2) + 0.05f * (noise(t * 5, 88 + k, 2) - 0.5f))) } }
        road(land(line), 3.6f, Color(0xFFFFD79C))
    }

    drawPath(water, Brush.verticalGradient(0f to Color(0xFF2B2038), 0.2f to Color(0xFF0C1024), 1f to Color(0xFF04060F), startY = y(0.16f), endY = h))
    clipPath(water) {
        // The city's light, lying on the water beside the shore.
        var d = 0.18f
        var i = 0
        while (d < 1f) {
            val x = shore(d)
            val long = 30 + 190 * d * hash(i)
            drawLine(
                Brush.horizontalGradient(listOf(Color(0xFFFFB46A).faded(0.5f * hash(i + 9)), Color.Transparent), x, x + long),
                Offset(x, y(d)), Offset(x + long, y(d)), 1.2f + 2 * d,
            )
            d += 0.006f
            i++
        }
        for (k in 0..5) {
            val at = Offset(700f + 52 * k + 40 * hash(k), y(0.24f + 0.11f * k + 0.05f * hash(k + 7)))
            drawCircle(Color(0xFFFFF0D0), 2.2f, at)
            drawLine(Brush.verticalGradient(listOf(Color(0x80FFE0A8), Color.Transparent), at.y, at.y + 34), at, at + Offset(0f, 34f), 2f)
        }
    }
    // The waterfront, and the bridge over the bay.
    road((17..100).map { i -> (i / 100f).let { Offset(shore(it) - 5, y(it)) } }, 4.6f, Color(0xFFFFD9A0))
    val bridge = (0..40).map { i -> (i / 40f).let { t -> Offset(shore(0.42f) + (W + 30 - shore(0.42f)) * t, y(0.42f) - 58 * t - 26 * sin(PI.toFloat() * t)) } }
    road(bridge, 7f, Color(0xFFFFE9C4))
    for (t in listOf(12, 26)) {
        val at = bridge[t]
        drawLine(Color(0xFFBFDFFF), at, at - Offset(0f, 46f), 3f)
        glow(at - Offset(0f, 46f), 26f, Color(0xAAFF5A5A))
        for (k in 1..7) for (side in listOf(-1, 1)) {
            val end = bridge.getOrNull(t + side * k) ?: continue
            drawLine(Color(0x55BFDFFF), at - Offset(0f, 44f), end, 1f)
        }
    }
    // The tall middle of town.
    for (k in 0..26) {
        val x = 250f + 11.5f * k + 6 * hash(k + 200)
        val foot = y(0.135f + 0.03f * hash(k + 80))
        val tall = 22 + 74 * hash(k + 31) * exp(-((k - 13) / 8f).pow(2))
        val broad = 7 + 6 * hash(k + 12)
        drawRect(Color(0xFF14152A), Offset(x, foot - tall), Size(broad, tall))
        val rnd = Random(k)
        var wy = foot - tall + 3
        while (wy < foot - 2) {
            var wx = x + 1.4f
            while (wx < x + broad - 1) {
                if (rnd.nextFloat() < 0.62f) drawRect((if (rnd.nextFloat() < 0.75f) Color(0xFFFFD08A) else Color(0xFFCFE7FF)).faded(0.5f + 0.5f * rnd.nextFloat()), Offset(wx, wy), Size(1.5f, 1.8f))
                wx += 2.6f
            }
            wy += 3.6f
        }
        if (tall > 62) glow(Offset(x + broad / 2, foot - tall - 2), 13f, Color(0xFFFF6A5A))
    }
    glow(Offset(410f, y(0.13f)), 260f, Color(0x55FFB468))
    drawRect(Brush.verticalGradient(0f to Color(0x66F0906A), 1f to Color.Transparent, startY = horizon - 6, endY = horizon + 90), Offset(0f, horizon - 6), Size(W, 96f), blendMode = BlendMode.Screen)
}

// 2: a coast by day

private fun DrawScope.coast(h: Float) {
    val horizon = h * 0.25f
    sky(horizon + 3, 0f to Color(0xFF3F8FD6), 0.6f to Color(0xFF86BEEA), 1f to Color(0xFFDCEDF5))
    for ((i, x) in listOf(80f, 260f, 610f, 830f, 960f).withIndex()) {
        for (k in 0..8) puff(Offset(x + 20 * k - 80 + 12 * hash(i * 9 + k), horizon - 17 - 14 * sin(k / 8f * PI.toFloat()) * hash(i + k * 5)), 34f, 13f, Color.White.faded(0.75f))
    }
    fun y(d: Float) = horizon + (h - horizon) * d
    drawRect(
        Brush.verticalGradient(0f to Color(0xFFBCDCEB), 0.08f to Color(0xFF6FB0D6), 0.35f to Color(0xFF2C80B8), 1f to Color(0xFF0F5590), startY = horizon, endY = h),
        Offset(0f, horizon), Size(W, h - horizon),
    )
    // Swell, finer towards the horizon.
    val random = Random(3)
    repeat(900) {
        val d = random.nextFloat().pow(1.4f)
        val x = random.nextFloat() * W
        val long = 8 + 54 * d * random.nextFloat()
        drawLine(Color.White.faded(0.05f + 0.09f * random.nextFloat()), Offset(x, y(d)), Offset(x + long, y(d) - 1.5f * d), 0.6f + 1.4f * d, StrokeCap.Round)
    }

    // The shore runs from the bottom right to a headland in the haze.
    fun shore(d: Float, seed: Int = 0): Float {
        val bays = 105 * sin(d * 7.4f + 0.7f) * (0.25f + 0.9f * d)
        return 418 + 330 * d.pow(0.8f) + bays + 46 * (noise(d * 11 + seed, 19, 4) - 0.5f) * (0.3f + d)
    }
    fun edge(off: (Float) -> Float) = Path().apply {
        moveTo(W + 40, horizon + 1)
        lineTo(shore(0.012f) + off(0f), y(0.012f))
        var d = 0.012f
        while (d < 1.06f) {
            lineTo(shore(d) + off(d), y(d))
            d += 0.006f
        }
        lineTo(W + 40, h + 60)
        close()
    }
    // Shallow water: turquoise over the sand, in several thin washes.
    for ((i, reach) in listOf(150f, 118f, 90f, 64f, 42f, 24f).withIndex()) {
        drawPath(edge { d -> -reach * (0.12f + d) * (0.75f + 0.6f * noise(d * 8 + i, 5 + i, 3)) }, Color(0xFF4FC9CF).faded(0.17f + 0.03f * i))
    }
    for ((reach, alpha) in listOf(34f to 0.35f, 15f to 0.75f)) {
        val line = Path()
        var d = 0.05f
        var pen = false
        while (d < 1.05f) {
            val at = Offset(shore(d) - reach * (0.15f + d) * (0.6f + 0.8f * noise(d * 26 + reach, 6, 3)), y(d))
            if (noise(d * 34 + reach, 13, 2) < 0.3f) pen = false else if (pen) line.lineTo(at.x, at.y) else { line.moveTo(at.x, at.y); pen = true }
            d += 0.005f
        }
        drawPath(line, Color.White.faded(alpha), style = Stroke(3.6f, cap = StrokeCap.Round))
    }
    val sand = edge { 0f }
    drawPath(sand, Brush.verticalGradient(0f to Color(0xFFD9DCCB), 0.3f to Color(0xFFEBD9AE), 1f to Color(0xFFF1DCA6), startY = horizon, endY = h))
    val land = edge { d -> 9 + 52 * d * (0.7f + 0.6f * noise(d * 7, 91, 3)) }
    drawPath(land, Brush.verticalGradient(0f to Color(0xFFA9C4C0), 0.16f to Color(0xFF7FA887), 0.5f to Color(0xFF4C8557), 1f to Color(0xFF2F6A45), startY = horizon, endY = h))
    clipPath(land) {
        // Fields, then trees, then a road and the roofs of a small town.
        repeat(150) { i ->
            val d = hash(i * 7).pow(1.3f)
            val x = shore(d) + 60 * d + (W + 60 - shore(d)) * hash(i * 13 + 1)
            val (fw, fh) = (26 + 120 * d) * (0.5f + hash(i)) to (5 + 34 * d) * (0.5f + hash(i + 3))
            val lean = 18 * d
            val field = Path().apply {
                moveTo(x, y(d)); lineTo(x + fw, y(d) - 3 * d); lineTo(x + fw + lean, y(d) + fh); lineTo(x + lean * 0.6f, y(d) + fh * 1.05f); close()
            }
            drawPath(field, listOf(Color(0xFF8DB06A), Color(0xFFC2BD75), Color(0xFF5F9A5C), Color(0xFF3E7B4C))[i % 4].faded(0.16f + 0.3f * d))
        }
        repeat(1500) { i ->
            val d = hash(i * 5 + 2).pow(1.2f)
            val x = shore(d) + 14 + 60 * d + (W - shore(d)) * hash(i * 3 + 4)
            if (noise(x / 90 + 4, 55, 3) * noise(d * 10, 56, 3) < 0.2f) return@repeat
            val r = 1.2f + 6.5f * d * hash(i)
            drawCircle(Color(0xFF16422F).faded(0.3f * (0.4f + d)), r, Offset(x + r * 0.35f, y(d) + r * 0.3f))
            drawCircle(Color(0xFF2F6E45).faded(0.35f + 0.5f * d), r * 0.85f, Offset(x, y(d)))
            drawCircle(Color(0xFF7FB06B).faded(0.35f * d), r * 0.4f, Offset(x - r * 0.25f, y(d) - r * 0.25f))
        }
        val road = Path()
        for (i in 0..80) {
            val d = 0.03f + i / 80f
            val at = Offset(shore(d) + 34 + 150 * d + 16 * sin(d * 9), y(d))
            if (i == 0) road.moveTo(at.x, at.y) else road.lineTo(at.x, at.y)
        }
        drawPath(road, Color(0xB3E9E4D4), style = Stroke(3f, cap = StrokeCap.Round))
        repeat(240) { i ->
            val d = 0.3f + 0.3f * hash(i * 11)
            val x = shore(d) + 54 + 120 * d + 190 * hash(i * 17).pow(1.4f)
            val s = 2 + 7 * d * (0.5f + hash(i))
            drawRect(Color(0x55203A30), Offset(x + 1.5f, y(d) + 1.5f), Size(s, s * 0.6f))
            drawRect(listOf(Color(0xFFF4EDE2), Color(0xFFD98C6A), Color(0xFFE7C9A8))[i % 3], Offset(x, y(d)), Size(s, s * 0.6f))
        }
    }
    // Air between the window and the far shore.
    drawRect(Brush.verticalGradient(0f to Color(0xD9E2F0F5), 0.4f to Color(0x66D6E9F2), 1f to Color.Transparent, startY = horizon - 4, endY = horizon + 170), Offset(0f, horizon - 4), Size(W, 176f))
    // One boat and its wake; two low clouds with their shadows on the water.
    val boat = Offset(236f, y(0.62f))
    drawPath(Path().apply { moveTo(boat.x, boat.y); lineTo(boat.x - 96, boat.y + 23); lineTo(boat.x - 92, boat.y + 35); close() }, Color(0x59FFFFFF))
    drawOval(Color.White, boat - Offset(3f, 3f), Size(12f, 6f))
    for ((x, d, s) in listOf(Triple(120f, 0.34f, 1f), Triple(860f, 0.8f, 1.5f))) {
        for (k in 0..9) puff(Offset(x + (k * 17 - 60) * s, y(d) + 34 * s), 40 * s, 11 * s, Color(0x22082A45))
        for (k in 0..13) {
            val t = k / 13f
            puff(Offset(x + (t * 190 - 110) * s, y(d) - 26 * s * sin(t * PI.toFloat()) * (0.4f + hash(k * 3))), (26 + 20 * hash(k)) * s, (13 + 9 * hash(k + 4)) * s, Color.White.faded(0.85f))
        }
    }
}

// 3: sunset at the gate

private fun DrawScope.gateSunset(h: Float) {
    val ground = h * 0.83f
    sky(
        ground, 0f to Color(0xFF2A2352), 0.24f to Color(0xFF5B2F63), 0.46f to Color(0xFFA83F5E), 0.66f to Color(0xFFE86A4C),
        0.84f to Color(0xFFFFA652), 1f to Color(0xFFFFD68A),
    )
    val sun = Offset(296f, ground - 92)
    glow(sun, 560f, Color(0x99FF8A48))
    drawCircle(Brush.verticalGradient(listOf(Color(0xFFFFF3C4), Color(0xFFFFC05E)), sun.y - 46, sun.y + 46), 46f, sun)
    glow(sun, 150f, Color(0xAAFFD88A))
    // Bars of cloud, dark above and lit from below.
    val bars = listOf(
        floatArrayOf(-80f, 92f, 700f, 25f), floatArrayOf(380f, 150f, 760f, 21f), floatArrayOf(-120f, 222f, 640f, 19f),
        floatArrayOf(300f, 292f, 760f, 16f), floatArrayOf(-60f, 356f, 520f, 12f), floatArrayOf(480f, 404f, 600f, 11f), floatArrayOf(60f, 456f, 460f, 7f),
    )
    for ((i, b) in bars.withIndex()) {
        val warmth = i / (bars.size - 1f)
        streak(b[0], b[1] + b[3] * 0.75f, b[2], b[3], Color(0xFFFFA25C).faded(0.35f + 0.4f * warmth), i * 7 + 3)
        streak(b[0] + 8, b[1], b[2], b[3], Color(if (warmth < 0.5f) 0xFF4A2A5C else 0xFF8E3A58).faded(0.6f), i * 7 + 3)
    }
    // A low skyline in the haze.
    val town = Path().apply {
        moveTo(-10f, ground)
        var x = -10f
        var i = 0
        while (x < W + 10) {
            val y = ground - 9 - 26 * hash(i * 3 + 70).pow(2)
            lineTo(x, y)
            x += 12 + 22 * hash(i + 9)
            lineTo(x, y)
            i++
        }
        lineTo(W + 10, ground)
        close()
    }
    drawPath(town, Color(0xFFB4524A))
    drawRect(Brush.verticalGradient(listOf(Color(0xFF5A2B40), Color(0xFF1B1428)), ground, h), Offset(0f, ground), Size(W, h - ground))
    // The low sun on the wet apron.
    for (k in 0..26) {
        val y = ground + 4 + (h - ground) * (k / 27f)
        val wide = 32 + 120 * hash(k * 5) + 4 * k
        drawLine(Brush.horizontalGradient(listOf(Color.Transparent, Color(0xFFFFB05C).faded(0.62f * (1 - k / 32f)), Color.Transparent), sun.x - wide, sun.x + wide), Offset(sun.x - wide, y), Offset(sun.x + wide, y), 2.6f)
    }

    val dark = Color(0xFF17132A)
    val rim = Color(0xFFFFA768)
    // The tail beside us, big and close, its edge catching the sun.
    val fin = Path().apply {
        moveTo(610f, ground - 118)
        cubicTo(664f, ground - 140, 690f, ground - 190, 742f, ground - 424)
        quadraticBezierTo(748f, ground - 446, 772f, ground - 446)
        lineTo(862f, ground - 446)
        quadraticBezierTo(878f, ground - 446, 876f, ground - 428)
        lineTo(846f, ground - 104)
        close()
    }
    val fuselage = Path().apply {
        moveTo(1040f, ground - 20)
        lineTo(1040f, ground - 122)
        lineTo(560f, ground - 120)
        cubicTo(500f, ground - 118, 452f, ground - 106, 424f, ground - 88)
        cubicTo(470f, ground - 56, 700f, ground - 24, 1040f, ground - 14)
        close()
    }
    val stabiliser = Path().apply {
        moveTo(640f, ground - 88); lineTo(500f, ground - 142); lineTo(472f, ground - 140); lineTo(560f, ground - 82); close()
    }
    drawPath(fin, Brush.linearGradient(listOf(Color(0xFF4A2B4E), dark), Offset(640f, ground - 300), Offset(850f, ground - 200)))
    clipPath(fin) {
        // A contrail for a livery.
        for ((k, c) in listOf(Color(0xFFD9477E), Color(0xFFFF8F6B), Color(0xFFFFD2A0)).withIndex()) {
            drawPath(Path().apply { moveTo(560f, ground - 150 - 34 * k); quadraticBezierTo(800f, ground - 190 - 34 * k, 920f, ground - 460 - 30 * k) }, c.faded(0.75f - 0.12f * k), style = Stroke(15f))
        }
        drawLine(Color.Black.faded(0.35f), Offset(816f, ground - 446), Offset(784f, ground - 110), 3f)
    }
    drawPath(fuselage, Brush.verticalGradient(0f to Color(0xFF6B3D55), 0.35f to Color(0xFF2B2038), 1f to dark, startY = ground - 124, endY = ground - 14))
    drawPath(stabiliser, Brush.linearGradient(listOf(Color(0xFF7A4256), dark), Offset(480f, ground - 142), Offset(620f, ground - 84)))
    drawPath(Path().apply { moveTo(610f, ground - 118); cubicTo(664f, ground - 140, 690f, ground - 190, 742f, ground - 424); quadraticBezierTo(748f, ground - 446, 772f, ground - 446); lineTo(860f, ground - 446) }, rim, style = Stroke(3.4f, cap = StrokeCap.Round))
    drawPath(Path().apply { moveTo(1040f, ground - 121); lineTo(560f, ground - 120); cubicTo(500f, ground - 118, 452f, ground - 106, 424f, ground - 88) }, rim.faded(0.8f), style = Stroke(2.6f, cap = StrokeCap.Round))
    drawLine(rim, Offset(472f, ground - 141), Offset(500f, ground - 143), 2.6f)
    drawLine(rim, Offset(500f, ground - 143), Offset(636f, ground - 91), 2.2f)
    for (k in 0..12) drawRoundRect(Color(0xFFFFD9A0).faded(if (k % 5 == 2) 0.35f else 0.95f), Offset(690f + 26 * k, ground - 90), Size(8.5f, 12f), CornerRadius(4f))
    drawLine(dark, Offset(900f, ground - 30), Offset(900f, ground + 22), 9f)
    for (dx in listOf(-11f, 11f)) drawCircle(dark, 14f, Offset(900f + dx, ground + 22))
    // Edge lights going away across the apron.
    for (k in 0..9) {
        val t = k / 9f
        val at = Offset(40 + 380 * t.pow(0.8f), ground + 74 - 62 * t)
        glow(at, 20 - 12 * t, if (k % 3 == 0) Color(0xCC7CC6FF) else Color(0xAAFFC98A))
        drawCircle(Color.White, 2.4f - 1.2f * t, at)
    }
    drawOval(Color.Black.faded(0.35f), Offset(560f, ground + 24), Size(560f, 26f))
}

// 4: open sky above the clouds

private fun DrawScope.aboveClouds(h: Float) {
    val horizon = h * 0.5f
    sky(horizon + 30, 0f to Color(0xFF15488F), 0.4f to Color(0xFF3479C2), 0.78f to Color(0xFF86B8E3), 1f to Color(0xFFE3F0F8))
    glow(Offset(170f, 40f), 620f, Color(0x55FFFFFF))
    streak(300f, 66f, 640f, 6f, Color(0x55FFFFFF), 31, 0.05f)
    streak(520f, 104f, 420f, 5f, Color(0x44FFFFFF), 36, 0.04f)
    drawRect(Brush.verticalGradient(0f to Color(0xFFDDEBF5), 0.3f to Color(0xFFA9C6E2), 1f to Color(0xFF6E97C4), startY = horizon, endY = h), Offset(0f, horizon), Size(W, h - horizon))
    // Rows of cloud tops, far to near. In each heap the shadow goes down first, then the body, then the sunlit crown.
    val rows = 15
    for (r in 0 until rows) {
        val t = r / (rows - 1f)
        val base = horizon + 4 + (h - horizon + 40) * t.pow(1.7f)
        val s = 0.09f + 1.05f * t.pow(1.35f)
        val step = 150 * s
        var x = -160f * hash(r * 5) - 60
        var i = 0
        while (x < W + 160) {
            val id = r * 101 + i
            val tall = (26 + 92 * noise(x / 210 + r * 3.1f, 61, 3)) * s
            val shadow = lerpColor(Color(0xFFB9D0E6), Color(0xFF7FA3CB), t)
            for (k in 0..4) puff(Offset(x + step * (hash(id + k * 7) - 0.3f), base + 20 * s * hash(id + k)), 96 * s, 46 * s, shadow.faded(0.5f))
            for (k in 0..8) {
                val a = k / 8f
                val lift = sin(a * PI.toFloat())
                puff(Offset(x + step * 1.15f * (a - 0.5f), base - tall * lift * (0.45f + 0.55f * hash(id * 3 + k))), (40 + 34 * hash(id + k * 11)) * s, (33 + 24 * hash(id + k * 13)) * s, lerpColor(Color(0xFFE8F1F9), Color(0xFFD5E3F1), hash(id + k)).faded(0.72f))
            }
            for (k in 0..5) {
                val a = 0.12f + 0.62f * k / 5f
                puff(Offset(x + step * (a - 0.56f), base - tall * sin(a * PI.toFloat()) * (0.7f + 0.45f * hash(id * 5 + k)) - 9 * s), (24 + 20 * hash(id + k * 3)) * s, (19 + 12 * hash(id + k * 5)) * s, Color.White.faded(0.85f))
            }
            x += step * (0.62f + 0.5f * hash(id + 2))
            i++
        }
        if (r < 6) drawRect(Brush.verticalGradient(listOf(Color.Transparent, Color(0xFFE6F1F8).faded(0.32f), Color.Transparent), base - 30, base + 30), Offset(0f, base - 30), Size(W, 60f))
    }
    // Someone else up here, and the line they leave.
    val plane = Offset(742f, 142f)
    for ((width, alpha) in listOf(9f to 0.22f, 3.4f to 0.9f)) for (dy in listOf(-2.4f, 2.4f)) {
        drawLine(Brush.horizontalGradient(listOf(Color.Transparent, Color.White.faded(alpha)), 330f, plane.x), Offset(330f, plane.y + 62 + dy * 2.4f), plane + Offset(-16f, dy + 2), width)
    }
    withTransform({ rotate(-8.6f, plane) }) {
        drawLine(Color(0xFFF7FAFD), plane - Offset(13f, 0f), plane + Offset(15f, 0f), 3.4f, StrokeCap.Round)
        drawPath(Path().apply { moveTo(plane.x + 4, plane.y); lineTo(plane.x - 7, plane.y - 15); lineTo(plane.x - 10, plane.y - 15); lineTo(plane.x - 4, plane.y); lineTo(plane.x - 10, plane.y + 13); lineTo(plane.x - 7, plane.y + 13); close() }, Color(0xFFDCE7F2))
        drawLine(Color(0xFFDCE7F2), plane - Offset(12f, 0f), plane - Offset(16f, 7f), 2.4f)
    }
}

private fun lerpColor(a: Color, b: Color, t: Float) = lerp(a, b, t.coerceIn(0f, 1f))

// 5: northern lights over a fjord

private fun DrawScope.northernLights(h: Float) {
    val shore = h * 0.735f
    sky(h, 0f to Color(0xFF060A1C), 0.4f to Color(0xFF0A1B33), 0.68f to Color(0xFF12403F), 0.74f to Color(0xFF1A5A4E), 1f to Color(0xFF0A2A2C))
    stars(320, shore * 0.95f, 8)
    // Curtains: thin upright rays along a wandering line, green at the foot and violet at the top.
    fun curtain(seed: Int, foot: Float, tall: Float, sway: Float, strength: Float, from: Float, to: Float) {
        var x = from
        while (x < to) {
            val t = (x - from) / (to - from)
            val fold = sin(t * 9 + seed) * 0.6f + sin(t * 21 + seed * 2) * 0.4f
            val base = foot + sway * sin(t * 4.2f + seed) + 34 * fold
            val ray = noise(x / 11, seed, 3)
            val top = base - tall * (0.45f + 0.75f * noise(x / 60, seed + 5, 3))
            val alpha = strength * (0.25f + 0.95f * ray * ray) * max(0f, sin(PI.toFloat() * t)).pow(0.55f) * (0.72f + 0.28f * abs(fold))
            drawLine(
                Brush.verticalGradient(
                    0f to Color.Transparent, 0.22f to Color(0xFF7A4FD0).faded(alpha * 0.3f), 0.52f to Color(0xFF2FC79A).faded(alpha * 0.62f),
                    0.8f to Color(0xFF8DFFC0).faded(alpha), 0.88f to Color(0xFF6CF5B0).faded(alpha * 0.72f), 1f to Color.Transparent, startY = top, endY = base + 46,
                ),
                Offset(x, top), Offset(x + 5 * fold, base + 46), 7f, blendMode = BlendMode.Screen,
            )
            x += 3.4f
        }
    }
    fun lights() {
        curtain(2, h * 0.40f, 380f, 70f, 0.30f, -160f, 860f)
        curtain(5, h * 0.52f, 520f, 105f, 0.46f, 60f, 1140f)
        curtain(9, h * 0.625f, 300f, 42f, 0.30f, -120f, 760f)
    }
    lights()
    glow(Offset(620f, h * 0.5f), 520f, Color(0x3340E0A0))

    fun range(base: Float, tall: Float, freq: Float, seed: Int, color: Color, snow: Color, depth: Float) {
        val r = ridge(base, tall, freq, seed, h)
        clipPath(Path().apply { addRect(Rect(-20f, 0f, W + 20, shore)) }) {
            drawPath(r.path, color)
            faces(r, seed, depth, snow, color.faded(0.8f), lightFromRight = true)
        }
    }
    range(shore + 6, 170f, 3.4f, 12, Color(0xFF123238), Color(0x80A6E8D2), 74f)
    range(shore + 26, 218f, 2.2f, 47, Color(0xFF0A1C26), Color(0x8CC8F2E4), 104f)

    // Still water: the sky again, darker and blurred sideways by the ripples.
    drawRect(Brush.verticalGradient(listOf(Color(0xFF0E3A3A), Color(0xFF06131F)), shore, h), Offset(0f, shore), Size(W, h - shore))
    clipPath(Path().apply { addRect(Rect(0f, shore, W, h)) }) {
        val random = Random(6)
        repeat(520) {
            val d = random.nextFloat()
            val x = random.nextFloat() * W
            val shine = noise(x / 160 + 2, 5, 3) * (1 - 0.65f * d)
            val long = 24 + 120 * random.nextFloat() * (0.3f + d)
            drawLine(
                Brush.horizontalGradient(listOf(Color.Transparent, Color(0xFF6FF0B8).faded(0.42f * shine * shine), Color.Transparent), x - long, x + long),
                Offset(x - long, shore + (h - shore) * d), Offset(x + long, shore + (h - shore) * d), 1.4f + 2.6f * d, blendMode = BlendMode.Screen,
            )
        }
        drawRect(Brush.verticalGradient(listOf(Color(0xE60A1C26), Color.Transparent), shore, shore + 74), Offset(0f, shore), Size(W, 74f))
    }
    // A cabin with its lamp on, and the near bank.
    val bank = ridge(h * 0.99f, 90f, 1.6f, 71, h + 10, sharp = false)
    drawPath(bank.path, Color(0xFF040B12))
    val cabin = Offset(262f, bank.top(262f) + 6)
    drawPath(Path().apply { moveTo(cabin.x - 34, cabin.y); lineTo(cabin.x - 34, cabin.y - 27); lineTo(cabin.x, cabin.y - 49); lineTo(cabin.x + 34, cabin.y - 27); lineTo(cabin.x + 34, cabin.y); close() }, Color(0xFF081018))
    drawLine(Color(0x99C8F2E4), Offset(cabin.x - 37, cabin.y - 25), Offset(cabin.x, cabin.y - 50), 3f)
    drawLine(Color(0x99C8F2E4), Offset(cabin.x + 37, cabin.y - 25), Offset(cabin.x, cabin.y - 50), 3f)
    glow(cabin - Offset(0f, 16f), 70f, Color(0x88FFB45A))
    for (dx in listOf(-17f, 5f)) drawRect(Color(0xFFFFCF82), cabin + Offset(dx, -22f), Size(12f, 11f))
}
