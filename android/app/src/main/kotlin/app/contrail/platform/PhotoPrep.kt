package app.contrail.platform

import android.content.ContentResolver
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorSpace
import android.graphics.Matrix
import android.graphics.Paint
import android.net.Uri
import androidx.exifinterface.media.ExifInterface
import app.contrail.core.feed.PhotoRules
import app.contrail.core.feed.PreparedPhoto
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.IOException
import kotlin.math.max

/**
 * Makes a picked photo ready to post: upright, small enough, and written again from its pixels, so the place, the time
 * and the camera stored in the original never leave the phone.
 */
class PhotoPrep(private val resolver: ContentResolver) {
    private class Source(val uri: Uri, val width: Int, val height: Int, val orientation: Int) {
        /** The camera was held sideways, so width and height trade places. */
        val sideways: Boolean get() = orientation in SIDEWAYS
        val upright: PhotoRules.Size get() = if (sideways) PhotoRules.Size(height, width) else PhotoRules.Size(width, height)
    }

    /** Null when the photo can't be read or can't be made to fit. [square] cuts the middle out, for a profile photo. */
    suspend fun prepare(uri: Uri, square: Boolean): PreparedPhoto? = withContext(Dispatchers.Default) {
        try {
            val source = look(uri) ?: return@withContext null
            val whole = source.upright
            val short = minOf(whole.width, whole.height)
            val target = if (square) PhotoRules.fit(short, short, PhotoRules.AVATAR_SIDE) else PhotoRules.target(whole.width, whole.height)
            val pixels = draw(source, target, square) ?: return@withContext null
            ensureActive()
            finish(pixels, withThumb = !square)
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            // The picker's permission to read it ended.
            null
        } catch (_: IllegalArgumentException) {
            null
        } catch (_: OutOfMemoryError) {
            null
        }
    }

    /** Its size and which way is up, without decoding it. */
    private fun look(uri: Uri): Source? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        // The answer is always null here; what counts is what it left in [bounds].
        resolver.openInputStream(uri)?.use { BitmapFactory.decodeStream(it, null, bounds) }
        if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
        val orientation = try {
            resolver.openInputStream(uri)?.use { ExifInterface(it).getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL) }
        } catch (_: IOException) {
            null
        }
        return Source(uri, bounds.outWidth, bounds.outHeight, orientation ?: ExifInterface.ORIENTATION_NORMAL)
    }

    /** Decodes no more pixels than [target] needs, and fewer still when the phone has no room for that. */
    private fun decode(source: Source, target: PhotoRules.Size): Bitmap? {
        val whole = source.upright
        var skip = PhotoRules.sampleSize(whole.width, whole.height, target)
        repeat(3) {
            try {
                val options = BitmapFactory.Options().apply {
                    inSampleSize = skip
                    inPreferredConfig = Bitmap.Config.ARGB_8888
                    inPreferredColorSpace = ColorSpace.get(ColorSpace.Named.SRGB)
                }
                return resolver.openInputStream(source.uri)?.use { BitmapFactory.decodeStream(it, null, options) }
            } catch (_: OutOfMemoryError) {
                skip *= 2
            }
        }
        return null
    }

    /** Turned upright, cut and scaled in one go, on white because a JPEG has no transparency. */
    private fun draw(source: Source, target: PhotoRules.Size, square: Boolean): Bitmap? {
        val decoded = decode(source, target) ?: return null
        val width = if (source.sideways) decoded.height else decoded.width
        val height = if (source.sideways) decoded.width else decoded.height
        val matrix = Matrix().apply {
            postTranslate(-decoded.width / 2f, -decoded.height / 2f)
            turnUpright(source.orientation)
            postTranslate(width / 2f, height / 2f)
            if (square) {
                val crop = PhotoRules.avatarCrop(width, height)
                postTranslate(-crop.left.toFloat(), -crop.top.toFloat())
                postScale(target.width / crop.side.toFloat(), target.height / crop.side.toFloat())
            } else {
                postScale(target.width / width.toFloat(), target.height / height.toFloat())
            }
        }
        val out = Bitmap.createBitmap(target.width, target.height, Bitmap.Config.ARGB_8888)
        Canvas(out).apply {
            drawColor(Color.WHITE)
            drawBitmap(decoded, matrix, smooth)
        }
        decoded.recycle()
        return out
    }

    private fun Matrix.turnUpright(orientation: Int) {
        when (orientation) {
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> postScale(-1f, 1f)
            ExifInterface.ORIENTATION_ROTATE_180 -> postRotate(180f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> postScale(1f, -1f)
            ExifInterface.ORIENTATION_TRANSPOSE -> { postRotate(90f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_90 -> postRotate(90f)
            ExifInterface.ORIENTATION_TRANSVERSE -> { postRotate(-90f); postScale(-1f, 1f) }
            ExifInterface.ORIENTATION_ROTATE_270 -> postRotate(-90f)
        }
    }

    private fun finish(pixels: Bitmap, withThumb: Boolean): PreparedPhoto? {
        var shown = pixels
        var jpeg = lightest(shown, PhotoRules.qualities, PhotoRules.TARGET_BYTES)
        while (jpeg.size > PhotoRules.TARGET_BYTES) {
            val next = PhotoRules.smaller(PhotoRules.Size(shown.width, shown.height)) ?: break
            shown = scaled(shown, next)
            jpeg = lightest(shown, PhotoRules.qualities, PhotoRules.TARGET_BYTES)
        }
        if (jpeg.size > PhotoRules.MAX_BYTES) return null
        val thumb = if (withThumb) {
            lightest(scaled(shown, PhotoRules.thumb(shown.width, shown.height)), PhotoRules.thumbQualities, PhotoRules.TARGET_THUMB_BYTES)
                .takeIf { it.size <= PhotoRules.MAX_THUMB_BYTES }
        } else {
            null
        }
        return PreparedPhoto(jpeg, shown.width, shown.height, thumb, tint(shown))
    }

    /** The first quality that gets under [target], or the lowest one. */
    private fun lightest(bitmap: Bitmap, qualities: List<Int>, target: Int): ByteArray {
        val out = ByteArrayOutputStream(target)
        for (quality in qualities) {
            out.reset()
            bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)
            if (out.size() <= target) break
        }
        return out.toByteArray()
    }

    private fun scaled(bitmap: Bitmap, to: PhotoRules.Size): Bitmap =
        if (bitmap.width == to.width && bitmap.height == to.height) bitmap else Bitmap.createScaledBitmap(bitmap, to.width, to.height, true)

    /** The photo's average colour, shown while it loads: "#rrggbb". */
    private fun tint(bitmap: Bitmap): String {
        var red = 0
        var green = 0
        var blue = 0
        var count = 0
        for (y in 0 until bitmap.height step max(1, bitmap.height / GRID)) {
            for (x in 0 until bitmap.width step max(1, bitmap.width / GRID)) {
                val pixel = bitmap.getPixel(x, y)
                red += Color.red(pixel)
                green += Color.green(pixel)
                blue += Color.blue(pixel)
                count++
            }
        }
        return "#" + listOf(red, green, blue).joinToString("") { (it / count).toString(16).padStart(2, '0') }
    }

    private companion object {
        const val GRID = 32
        val SIDEWAYS = setOf(
            ExifInterface.ORIENTATION_TRANSPOSE, ExifInterface.ORIENTATION_ROTATE_90,
            ExifInterface.ORIENTATION_TRANSVERSE, ExifInterface.ORIENTATION_ROTATE_270,
        )
        val smooth = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)
    }
}
