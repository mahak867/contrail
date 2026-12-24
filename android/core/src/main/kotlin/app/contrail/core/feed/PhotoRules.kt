package app.contrail.core.feed

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/** How big a photo may be when it leaves the phone. Pure maths; the image work is the app's. */
object PhotoRules {
    /** Long side of the photo and of its feed-sized copy, in pixels. */
    const val LONG_SIDE = 2048
    const val THUMB_LONG_SIDE = 1080
    /** Side of the square profile photo. */
    const val AVATAR_SIDE = 640

    // The server's caps (backend/src/photos.ts and media.ts).
    const val MAX_BYTES = 1_500_000
    const val MAX_THUMB_BYTES = 250_000
    const val MIN_SIDE = 16
    const val MAX_SIDE = 4096
    const val MAX_PIXELS = 4096 * 3072
    const val MAX_ASPECT = 8

    /** What the JPEG quality steps down to reach, so a post stays light on mobile data. */
    const val TARGET_BYTES = 900_000
    const val TARGET_THUMB_BYTES = 180_000
    val qualities = listOf(82, 74, 66, 58, 50, 42)
    val thumbQualities = listOf(72, 64, 56, 48, 40)

    data class Size(val width: Int, val height: Int)
    data class Crop(val left: Int, val top: Int, val side: Int)

    /** Scaled so the long side is at most [longSide], never enlarged, in whole pixels. */
    fun fit(width: Int, height: Int, longSide: Int): Size {
        if (width <= 0 || height <= 0) return Size(0, 0)
        val scale = min(1.0, longSide.toDouble() / max(width, height))
        return Size(max(1, (width * scale).roundToInt()), max(1, (height * scale).roundToInt()))
    }

    fun target(width: Int, height: Int): Size = fit(width, height, LONG_SIDE)
    fun thumb(width: Int, height: Int): Size = fit(width, height, THUMB_LONG_SIDE)

    /** The size to try next when even the lowest quality is too heavy, or null when it is small enough already. */
    fun smaller(size: Size): Size? {
        val long = max(size.width, size.height)
        return if (long <= 640) null else fit(size.width, size.height, max(640, long * 4 / 5))
    }

    /** How far a decoder may skip pixels (a power of two) and still have enough for [target]. */
    fun sampleSize(width: Int, height: Int, target: Size): Int {
        if (target.width <= 0 || target.height <= 0) return 1
        var skip = 1
        while (width / (skip * 2) >= target.width && height / (skip * 2) >= target.height) skip *= 2
        return skip
    }

    /** The centred square a profile photo is cut from. */
    fun avatarCrop(width: Int, height: Int): Crop {
        val side = min(width, height)
        return Crop((width - side) / 2, (height - side) / 2, side)
    }

    /** Longer and narrower than 8:1, which the server refuses. */
    fun isTooNarrow(width: Int, height: Int): Boolean =
        width <= 0 || height <= 0 || max(width, height).toLong() > min(width, height).toLong() * MAX_ASPECT

    /** Why the server would refuse this photo, checked before anything is sent. */
    fun problem(width: Int, height: Int, bytes: Int): FeedProblem? = when {
        isTooNarrow(width, height) -> FeedProblems.oddShape
        bytes < 100 || min(width, height) < MIN_SIDE -> FeedProblems.badPhoto
        bytes > MAX_BYTES || max(width, height) > MAX_SIDE || width.toLong() * height > MAX_PIXELS -> FeedProblems.photoTooLarge
        else -> null
    }
}
