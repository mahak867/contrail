package app.contrail.ui.theme

import androidx.compose.animation.core.AnimationSpec
import androidx.compose.animation.core.FiniteAnimationSpec
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Shapes
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

/**
 * Contrail's colours, the same ones the iPhone app uses (docs/DESIGN.md): an airliner's navigation display at night,
 * with the active route in magenta and live data in cyan. Everything else stays quiet.
 */
@Immutable
data class ContrailColors(
    val isDark: Boolean,
    /** The route, your own flight, the one main action. */
    val route: Color,
    /** Magenta under white text. */
    val routeFill: Color,
    /** Live data, altitude, links between things. */
    val sky: Color,
    val ok: Color,
    val warn: Color,
    val bad: Color,
    val ground: Color,
    val sheet: Color,
    val card: Color,
    /** A card on a card, a pressed row, a text field. */
    val raised: Color,
    val line: Color,
    val ink: Color,
    val muted: Color,
    val gateTile: Color,
    val gateInk: Color,
) {
    companion object {
        val Dark = ContrailColors(
            isDark = true,
            route = Color(0xFFFF4FB8), routeFill = Color(0xFFD81B7F), sky = Color(0xFF4FD2FF),
            ok = Color(0xFF3CCF8E), warn = Color(0xFFFFB547), bad = Color(0xFFFF6B6B),
            ground = Color(0xFF070B12), sheet = Color(0xFF0A111B), card = Color(0xFF111A27), raised = Color(0xFF1A2636),
            line = Color(0xFF223044), ink = Color(0xFFF2F6FB), muted = Color(0xFF94A1B4),
            gateTile = Color(0xFF1B2738), gateInk = Color.White,
        )
        val Light = ContrailColors(
            isDark = false,
            route = Color(0xFFC2187A), routeFill = Color(0xFFC2187A), sky = Color(0xFF0A7396),
            ok = Color(0xFF1A7F4B), warn = Color(0xFF9A5B00), bad = Color(0xFFC62F2F),
            ground = Color(0xFFEEF1F5), sheet = Color(0xFFF5F7FA), card = Color.White, raised = Color(0xFFE9EDF3),
            line = Color(0xFFD5DBE3), ink = Color(0xFF0B1220), muted = Color(0xFF5A6678),
            gateTile = Color(0xFF0B1220), gateInk = Color.White,
        )
    }
}

val LocalColors = staticCompositionLocalOf { ContrailColors.Dark }

/** True when the phone's animations are off: nothing loops, and moves become short fades. */
val LocalReduceMotion = staticCompositionLocalOf { false }

/** Rounded, heavy letters for airport codes, times and counts. */
val LocalDisplayFont = staticCompositionLocalOf<FontFamily> { FontFamily.Default }

object Contrail {
    val colors: ContrailColors @Composable get() = LocalColors.current
    val type: DisplayType @Composable get() = DisplayType(LocalDisplayFont.current)
}

/** Text sizes for figures and codes. Everything else uses MaterialTheme.typography. */
@Immutable
class DisplayType(private val family: FontFamily) {
    val hero: TextStyle get() = style(44, 48, FontWeight.ExtraBold)
    val code: TextStyle get() = style(34, 38, FontWeight.ExtraBold)
    val time: TextStyle get() = style(26, 30, FontWeight.ExtraBold)
    val title: TextStyle get() = style(30, 36, FontWeight.ExtraBold)
    val figure: TextStyle get() = style(20, 24, FontWeight.ExtraBold)
    val small: TextStyle get() = style(15, 20, FontWeight.Bold)
    val tiny: TextStyle get() = style(12, 16, FontWeight.Bold)

    private fun style(size: Int, line: Int, weight: FontWeight) =
        TextStyle(fontFamily = family, fontWeight = weight, fontSize = size.sp, lineHeight = line.sp)
}

/** One 4 and 8 point grid for every screen. */
object Space {
    val xs = 4.dp
    val s = 8.dp
    val m = 12.dp
    val l = 16.dp
    val xl = 24.dp
    /** From the screen's edge to the content. */
    val edge = 16.dp
    /** The smallest thing a finger should have to hit. */
    val touch = 48.dp
    /** Text and cards stop growing here on tablets and unfolded phones. */
    val reading = 640.dp
}

object Corner {
    val card = RoundedCornerShape(20.dp)
    val inner = RoundedCornerShape(14.dp)
    val tile = RoundedCornerShape(10.dp)
    val pill = RoundedCornerShape(50)
    val sheet = RoundedCornerShape(topStart = 28.dp, topEnd = 28.dp)
}

object Motion {
    /** Taps, toggles, small state changes. */
    fun <T> snappy(reduce: Boolean): FiniteAnimationSpec<T> = if (reduce) tween(150) else spring(dampingRatio = 0.86f, stiffness = 385f)
    /** Cards appearing, progress, the camera. */
    fun <T> smooth(reduce: Boolean): FiniteAnimationSpec<T> = if (reduce) tween(150) else spring(dampingRatio = 0.9f, stiffness = 158f)
    /** A flight added, a landing, a like. */
    fun <T> bouncy(reduce: Boolean): AnimationSpec<T> = if (reduce) tween(150) else spring(dampingRatio = 0.6f, stiffness = 420f)
}

@Composable
fun ContrailTheme(dark: Boolean, displayFont: FontFamily, reduceMotion: Boolean = false, content: @Composable () -> Unit) {
    val c = if (dark) ContrailColors.Dark else ContrailColors.Light
    val scheme = if (dark) {
        darkColorScheme(
            primary = c.route, onPrimary = Color.White, primaryContainer = c.routeFill, onPrimaryContainer = Color.White,
            secondary = c.sky, onSecondary = c.ground, secondaryContainer = c.raised, onSecondaryContainer = c.ink,
            tertiary = c.ok, background = c.ground, onBackground = c.ink, surface = c.sheet, onSurface = c.ink,
            surfaceVariant = c.raised, onSurfaceVariant = c.muted, surfaceTint = c.sheet, outline = c.line, outlineVariant = c.line,
            error = c.bad, onError = c.ground,
        )
    } else {
        lightColorScheme(
            primary = c.route, onPrimary = Color.White, primaryContainer = c.routeFill, onPrimaryContainer = Color.White,
            secondary = c.sky, onSecondary = Color.White, secondaryContainer = c.raised, onSecondaryContainer = c.ink,
            tertiary = c.ok, background = c.ground, onBackground = c.ink, surface = c.sheet, onSurface = c.ink,
            surfaceVariant = c.raised, onSurfaceVariant = c.muted, surfaceTint = c.sheet, outline = c.line, outlineVariant = c.line,
            error = c.bad, onError = Color.White,
        )
    }
    val base = Typography()
    CompositionLocalProvider(LocalColors provides c, LocalReduceMotion provides reduceMotion, LocalDisplayFont provides displayFont) {
        MaterialTheme(
            colorScheme = scheme,
            shapes = Shapes(small = Corner.tile, medium = Corner.inner, large = Corner.card),
            typography = base.copy(
                titleLarge = base.titleLarge.copy(fontWeight = FontWeight.SemiBold),
                titleMedium = base.titleMedium.copy(fontWeight = FontWeight.SemiBold),
                labelLarge = base.labelLarge.copy(fontWeight = FontWeight.SemiBold),
            ),
            content = content,
        )
    }
}
