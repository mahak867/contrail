package app.contrail.core.geo

import app.contrail.core.model.Coord
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Where the globe is seen from. [zoom] is the globe's radius against half the shorter side of the view: under 1 the
 * whole globe shows, at 6 a country fills the screen.
 */
data class GlobeCamera(val center: Coord, val zoom: Double) {
    /** Turned by a drag of so many radians across and down the screen. The poles stay up. */
    fun turned(across: Double, down: Double): GlobeCamera {
        val lat = (center.lat + GeoMath.deg(down)).coerceIn(-85.0, 85.0)
        val lon = wrap(center.lon - GeoMath.deg(across) / cos(GeoMath.rad(center.lat)).coerceAtLeast(0.2))
        return copy(center = Coord(lat, lon))
    }

    fun zoomed(factor: Double): GlobeCamera = copy(zoom = (zoom * factor).coerceIn(MIN_ZOOM, MAX_ZOOM))

    companion object {
        const val MIN_ZOOM = 0.7
        const val MAX_ZOOM = 40.0

        fun wrap(lon: Double): Double = ((lon + 540) % 360 + 360) % 360 - 180

        /** Part of the way between two views: along the great circle, with an even zoom. */
        fun between(a: GlobeCamera, b: GlobeCamera, t: Double): GlobeCamera =
            GlobeCamera(GeoMath.interpolate(a.center, b.center, t), exp(ln(a.zoom) + (ln(b.zoom) - ln(a.zoom)) * t))

        /**
         * A view with every place on it. [margin] is the share of the view they may fill. Places more than a
         * hemisphere apart get the whole globe, turned to their middle.
         */
        fun fitting(places: List<Coord>, margin: Double = 0.72, closest: Double = 14.0): GlobeCamera {
            if (places.isEmpty()) return GlobeCamera(Coord(18.0, 20.0), 0.92)
            val sum = DoubleArray(3)
            val v = FloatArray(3)
            for (p in places) { Land.unit(p.lat, p.lon, v, 0); for (k in 0..2) sum[k] += v[k].toDouble() }
            val length = sqrt(sum[0] * sum[0] + sum[1] * sum[1] + sum[2] * sum[2])
            val center = if (length < 1e-6) places.first() else Coord(GeoMath.deg(asin(sum[2] / length)), GeoMath.deg(atan2(sum[1], sum[0])))
            val farthest = places.maxOf { GeoMath.distanceKm(center, it) } / GeoMath.EARTH_RADIUS_KM
            if (farthest >= Math.PI / 2 * 0.85) return GlobeCamera(center, 0.92)
            return GlobeCamera(center, min(closest, max(0.92, margin / sin(max(farthest, 1e-4)))))
        }
    }
}

/** The camera worked out for one view size: turns places into points on the screen (orthographic projection). */
class GlobeView(val camera: GlobeCamera, val width: Float, val height: Float, val middleX: Float = width / 2, val middleY: Float = height / 2) {
    val radius: Float = (min(width, height) / 2 * camera.zoom).toFloat()
    private val right = FloatArray(3)
    private val up = FloatArray(3)
    private val toward = FloatArray(3)

    init {
        val la = GeoMath.rad(camera.center.lat); val lo = GeoMath.rad(camera.center.lon)
        toward[0] = (cos(la) * cos(lo)).toFloat(); toward[1] = (cos(la) * sin(lo)).toFloat(); toward[2] = sin(la).toFloat()
        right[0] = (-sin(lo)).toFloat(); right[1] = cos(lo).toFloat(); right[2] = 0f
        up[0] = (-sin(la) * cos(lo)).toFloat(); up[1] = (-sin(la) * sin(lo)).toFloat(); up[2] = cos(la).toFloat()
    }

    fun across(x: Float, y: Float, z: Float): Float = x * right[0] + y * right[1] + z * right[2]
    fun upward(x: Float, y: Float, z: Float): Float = x * up[0] + y * up[1] + z * up[2]
    /** Above 0 the place is on the side facing the reader. */
    fun depth(x: Float, y: Float, z: Float): Float = x * toward[0] + y * toward[1] + z * toward[2]

    data class Spot(val x: Float, val y: Float, val visible: Boolean)

    fun project(place: Coord): Spot {
        val v = FloatArray(3)
        Land.unit(place.lat, place.lon, v, 0)
        return Spot(
            middleX + across(v[0], v[1], v[2]) * radius,
            middleY - upward(v[0], v[1], v[2]) * radius,
            depth(v[0], v[1], v[2]) > 0f,
        )
    }

    /** The place on the far side of the globe, straight behind the middle of the view. */
    val behind: Coord get() = Coord(-camera.center.lat, GlobeCamera.wrap(camera.center.lon + 180))

    /** How far from the middle of the view a place can be, in radians, and still be on screen. */
    val sight: Float
        get() {
            val corner = sqrt(maxOf(middleX, width - middleX).let { it * it } + maxOf(middleY, height - middleY).let { it * it })
            return if (corner >= radius) (Math.PI / 2).toFloat() else asin(corner / radius)
        }
}
